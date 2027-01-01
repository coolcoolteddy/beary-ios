import Network
import Security
import XCTest

// ===== LAN sync piece 1 tests =====
//
// Covers, without any real device:
//   - pairing crypto: PSK generation, SPAKE2 (RFC 9382 vector, same/
//     wrong code, sealed channel), code expiry,
//     one-time use, the 5-attempt lockout, failure backoff, surfaced failure
//     counts, Keychain round-trip + legacy-key migration, pairing surviving
//     an account switch, unpair;
//   - frame codec: JSON + media-part encode/decode, partial delivery,
//     several frames in one chunk;
//   - loopback: a real NWListener + NWConnection on localhost carrying a
//     full fetchEntries round-trip into the real merge path
//     (BearyEntrySyncStore.mergeDayPage), a publish round-trip, a chunked
//     media upload with a mid-upload cancel + resume, and both pairing
//     handshake directions (good code and wrong code).
//   - settings piece (BearyLANSyncSettingsTests, same file): the status
//     store round-trip, the status-text key selection, the pairing flow
//     state machine (display / join / unpair) with fake session + browser
//     + join runner — no real device, no real connection.
//     The preferences enum itself (BearyLANSyncEnabled) is not covered:
//     BearySettingsPreferences.swift is not in the test target (its
//     BearySettingsSync dependency pulls half the app), same as every
//     other preference enum in the repo (none is tested).
//
//
// Discovery (Bonjour browsing) and AWDL speed are NOT covered here: they
// need two real devices and run under the spike-1 instrumentation instead.
// Tests use fixed test account ids and purge the sync stores in setUp /
// tearDown; they never touch a real account bucket.

// MARK: - Test doubles

/// In-memory pairing store (substitutes for the Keychain in tests).
/// Mirrors the production store's single-bucket keying: peer device ID
/// alone, accountId ignored.
final class BearyLANTestPSKStore: BearyLANPairingPSKStore {
    private var records: [String: BearyLANPairedDevice] = [:]
    private let lock = NSLock()

    @discardableResult
    func save(_ device: BearyLANPairedDevice) -> Bool {
        lock.lock()
        records[device.peerDeviceId] = device
        lock.unlock()
        return true
    }

    func load(accountId: Int, peerDeviceId: String) -> BearyLANPairedDevice? {
        lock.lock()
        defer { lock.unlock() }
        return records[peerDeviceId]
    }

    func loadAll(accountId: Int) -> [BearyLANPairedDevice] {
        lock.lock()
        defer { lock.unlock() }
        return records.values.sorted { $0.pairedAtMs < $1.pairedAtMs }
    }

    @discardableResult
    func remove(accountId: Int, peerDeviceId: String) -> Bool {
        lock.lock()
        let removed = records.removeValue(forKey: peerDeviceId) != nil
        lock.unlock()
        return removed
    }
}

/// In-memory peer server: serves canned entries, records publishes.
final class BearyLANTestPeerServer: BearyLANPeerServing {
    var entries: [Entry]
    var publishedBodies: [[String: Any]] = []
    var deletedIds: [String] = []
    var replicaRevokedIds: [String] = []
    var supportsReplicaRevoke = true
    var failDiaryFetch = false
    var onTrashFetch: (() -> Void)?
    var onDependentExchange: (() -> Void)?
    private var purgeRecords: [BearyPurgeSyncRecord] = []

    func serveSyncPurges(_ records: [BearyPurgeSyncRecord],
                         completion: @escaping (Result<[BearyPurgeSyncRecord], APIError>) -> Void) {
        lock.lock()
        purgeRecords = BearyPurgeSyncRecord.merge(local: purgeRecords, remote: records)
        let merged = purgeRecords
        lock.unlock()
        completion(.success(merged))
    }

    var bookmarkRecords: [BearyBookmarkSyncRecord] = []
    private let lock = NSLock()

    init(entries: [Entry] = []) {
        self.entries = entries
    }

    func serveFetchEntries(
        scope: BearyAPI.Scope, limit: Int, before: Int?, beforeId: String?,
        completion: @escaping (Result<EntryList, APIError>) -> Void
    ) {
        if failDiaryFetch { completion(.failure(.notFound)); return }
        var sorted = entries.sorted {
            if $0.createdAt != $1.createdAt { return ($0.createdAt ?? 0) > ($1.createdAt ?? 0) }
            return ($0.id ?? "") > ($1.id ?? "")
        }
        if let before {
            sorted = sorted.filter { entry in
                guard let created = entry.createdAt else { return false }
                if created != before { return created < before }
                return (entry.id ?? "") < (beforeId ?? "")
            }
        }
        let page = Array(sorted.prefix(max(limit, 1)))
        completion(.success(EntryList(entries: page, mailboxCount: nil, trashCount: nil, tlCounts: nil, deliveredTotal: nil, recentPublished: nil)))
    }

    func serveFetchEntry(id: String, completion: @escaping (Result<Entry, APIError>) -> Void) {
        guard let found = entries.first(where: { $0.id == id }) else {
            completion(.failure(.notFound))
            return
        }
        completion(.success(found))
    }

    func serveFetchTrash(
        before: String?, beforeId: String?,
        completion: @escaping (Result<TrashPage, APIError>) -> Void
    ) {
        onTrashFetch?()
        guard let page = BearyLANJSON.decode(TrashPage.self, from: ["items": [[String: Any]](), "has_more": false]) else {
            completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "test trash page does not decode")))))
            return
        }
        completion(.success(page))
    }

    func servePublishEntry(body: [String: Any], completion: @escaping (Result<BearyPublishResult, APIError>) -> Void) {
        lock.lock()
        publishedBodies.append(body)
        let count = publishedBodies.count
        lock.unlock()
        guard let response = BearyLANJSON.decode(
            BearyPublishResult.self,
            from: ["id": "lan-test-\(count)", "publish_at": Date.nowMs]
        ) else {
            completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "test create response does not decode")))))
            return
        }
        completion(.success(response))
    }

    func serveUpdateEntry(id: String, body: [String: Any], completion: @escaping (Result<Void, APIError>) -> Void) {
        guard entries.contains(where: { $0.id == id }) else {
            completion(.failure(.notFound))
            return
        }
        completion(.success(()))
    }

    func serveDeleteEntry(id: String, completion: @escaping (Result<Void, APIError>) -> Void) {
        lock.lock()
        deletedIds.append(id)
        lock.unlock()
        completion(.success(()))
    }

    func servePurgeTrash(id: String, commitIfAuthorized: @escaping BearyLANPurgeCommitGate,
                         completion: @escaping (Result<Void, APIError>) -> Void) {
        completion(commitIfAuthorized { .success(()) } ?? .failure(.network(URLError(.cancelled))))
    }

    func serveRevokeReplica(id: String, completion: @escaping (Result<Void, APIError>) -> Void) {
        guard supportsReplicaRevoke else {
            completion(.failure(.http(400, nil)))
            return
        }
        lock.lock()
        replicaRevokedIds.append(id)
        lock.unlock()
        completion(.success(()))
    }

    func serveSyncBookmarks(_ records: [BearyBookmarkSyncRecord], admission: UUID,
                            commitIfAuthorized: @escaping BearyBookmarkSyncStore.RemoteCommitGate,
                            completion: @escaping (Result<[BearyBookmarkSyncRecord], APIError>) -> Void) {
        onDependentExchange?()
        var merged: [BearyBookmarkSyncRecord] = []
        let outcome = commitIfAuthorized {
            self.lock.lock()
            defer { self.lock.unlock() }
            self.bookmarkRecords = BearyBookmarkSyncRecord.merge(local: self.bookmarkRecords, remote: records)
            merged = self.bookmarkRecords
            return .changed
        }
        guard outcome == .changed else { completion(.failure(.network(URLError(.cancelled)))); return }
        completion(.success(merged))
    }

    // 头像腿已进组合态：替身成功回包（原样回调用方全集），
    // 否则默认失败会把整轮组合态压成失败、永不到已同步。
    func serveSyncProfileAssets(_ set: BearyProfileAssetsSet, avatarData: Data?, completion: @escaping (Result<(set: BearyProfileAssetsSet, avatarData: Data?), APIError>) -> Void) {
        onDependentExchange?()
        completion(.success((set: set, avatarData: avatarData)))
    }
}

// MARK: - Tests

// Both TLS endpoints run in the same process. Install the real peer authority
// before pairing and retain it until both transports have stopped.
final class BearyLANLoopbackScope {
    private let previousProof = SessionManager.shared.cleanupProof
    private let previousResolved = SessionManager.shared.identityResolved
    private let previousUser = SessionManager.shared.currentUser
    private let previousEnabled = BearyLANSyncEnabled.isEnabled
    private let previousSetting = UserDefaults.standard.object(forKey: "beary_lan_sync_enabled")

    init(accountId: Int) {
        SessionManager.shared.identityResolved = true
        SessionManager.shared.currentUser = Self.makeTestUser(id: accountId)
        let credential = UUID().uuidString
        SessionManager.shared.cleanupProof = .init(account: accountId, installed: credential,
            confirmed: BearyMeConfirmedCredential(accountId: accountId, token: credential))
        BearyLANSyncEnabled.setEnabled(true)
        XCTAssertNotNil(BearyTombstonePropagation.CleanupAdmission.capture(accountId, scope: .transport))
        XCTAssertTrue(BearyTransportCommitIdentity.captureLANPeer(accountId: accountId).isCurrentLANPeer())
    }

    func restore() {
        BearyLANSyncEnabled.setEnabled(previousEnabled)
        UserDefaults.standard.set(previousSetting, forKey: "beary_lan_sync_enabled")
        SessionManager.shared.currentUser = previousUser
        SessionManager.shared.identityResolved = previousResolved
        SessionManager.shared.cleanupProof = previousProof
    }

    private static func makeTestUser(id: Int) -> MeUser {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let response = try! decoder.decode(MeResponse.self, from: Data("{\"user\":{\"id\":\(id)}}".utf8))
        return response.user!
    }
}

/// Only uses fresh in-memory gates. No accounts, simulator state or network.
final class BearyTransportReadOrderTests: XCTestCase {
    func testReadCanFinishWhileCommitWaitsForStore() {
        let lifetime = BearyTransportLifetime()
        let store = DispatchSemaphore(value: 0)
        let entered = DispatchSemaphore(value: 0)
        let readDone = DispatchSemaphore(value: 0)
        let commitDone = DispatchSemaphore(value: 0)
        DispatchQueue(label: "test.transport.commit").async {
            let accepted = lifetime.performIfActive { () -> Bool in
                entered.signal()
                return store.wait(timeout: .now() + 8) == .success
            }
            XCTAssertEqual(accepted, true)
            commitDone.signal()
        }
        guard entered.wait(timeout: .now() + 3) == .success else {
            store.signal()
            return XCTFail("Commit did not start")
        }
        DispatchQueue(label: "test.transport.store").async {
            XCTAssertTrue(lifetime.isActive)
            XCTAssertNil(lifetime.tryPerformIfActive { true })
            readDone.signal()
        }
        // Old lock order times out here; always release the simulated store.
        let read = readDone.wait(timeout: .now() + 2)
        store.signal()
        XCTAssertEqual(read, .success)
        XCTAssertEqual(commitDone.wait(timeout: .now() + 3), .success)
    }

    func testRevokeWaitsForAdmittedWorkAndDeniesFurtherCommits() {
        let lifetime = BearyTransportLifetime()
        let start = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        let admitted = lifetime.performIfActive { () -> Bool in
            DispatchQueue(label: "test.transport.revoke").async {
                start.signal()
                lifetime.revoke()
                finished.signal()
            }
            XCTAssertEqual(start.wait(timeout: .now() + 3), .success)
            XCTAssertEqual(finished.wait(timeout: .now() + 0.1), .timedOut)
            return lifetime.isActive
        }
        XCTAssertEqual(admitted, true)
        XCTAssertEqual(finished.wait(timeout: .now() + 3), .success)
        XCTAssertFalse(lifetime.isActive)
        XCTAssertNil(lifetime.performIfActive { true })
        XCTAssertNil(lifetime.tryPerformIfActive { true })
        XCTAssertTrue(BearyTransportLifetime().isActive)
    }
}

final class BearyLANSyncTests: XCTestCase {

    private let testAccountId = 987654321
    private let otherAccountId = 987654322

    private var keychainPeerId: String?

    private var loopbackScope: BearyLANLoopbackScope?

    override func setUp() {
        super.setUp()
        BearySyncTestHelpers.purgeSyncStores(accountId: testAccountId)
        BearySyncTestHelpers.purgeSyncStores(accountId: otherAccountId)
    }

    override func tearDown() {
        BearySyncTestHelpers.purgeSyncStores(accountId: testAccountId)
        BearySyncTestHelpers.purgeSyncStores(accountId: otherAccountId)
        if let keychainPeerId {
            _ = BearyLANKeychainPSKStore().remove(accountId: testAccountId, peerDeviceId: keychainPeerId)
            self.keychainPeerId = nil
        }
        loopbackScope?.restore()
        loopbackScope = nil
        super.tearDown()
    }

    // MARK: Pairing crypto

    func testPSKGenerationIsRandom256Bit() {
        let first = BearyLANPairingManager.generatePSK()
        let second = BearyLANPairingManager.generatePSK()
        XCTAssertEqual(first.count, BearyLANPairingConstants.pskByteCount)
        XCTAssertEqual(second.count, BearyLANPairingConstants.pskByteCount)
        XCTAssertNotEqual(first, second)
    }

    /// RFC 9382 Appendix B, first vector (P256-SHA256-HKDF-HMAC,
    /// A = "server", B = "client", no AAD). Pins the group
    /// arithmetic, transcript encoding and key schedule byte for
    /// byte; if this fails, the construction has drifted from the
    /// RFC and must not ship.
    func testSPAKE2MatchesRFC9382TestVector() throws {
        let w = hexData("2ee57912099d31560b3a44b1184b9b4866e904c49d12ac5042c97dca461b1a5f")
        let x = hexData("43dd0fd7215bdcb482879fca3220c6a968e66d70b1356cac18bb26c84a78d729")
        let y = hexData("dcb60106f276b02606d8ef0a328c02e4b629f84f89786af5befb0bc75b6e66be")
        let sideA = try XCTUnwrap(BearyLANSPAKE2.start(
            w: w, ephemeral: x, isJoiner: true,
            identityA: "server", identityB: "client", aad: Data()
        ))
        let sideB = try XCTUnwrap(BearyLANSPAKE2.start(
            w: w, ephemeral: y, isJoiner: false,
            identityA: "server", identityB: "client", aad: Data()
        ))
        XCTAssertEqual(sideA.ownShare, hexData(
            "04a56fa807caaa53a4d28dbb9853b9815c61a411118a6fe516a8798434751470"
            + "f9010153ac33d0d5f2047ffdb1a3e42c9b4e6be662766e1eeb4116988ede5f912c"
        ))
        XCTAssertEqual(sideB.ownShare, hexData(
            "0406557e482bd03097ad0cbaa5df82115460d951e3451962f1eaf4367a420676"
            + "d09857ccbc522686c83d1852abfa8ed6e4a1155cf8f1543ceca528afb591a1e0b7"
        ))
        let outputA = try XCTUnwrap(sideA.finish(peerShare: sideB.ownShare))
        let outputB = try XCTUnwrap(sideB.finish(peerShare: sideA.ownShare))
        XCTAssertEqual(outputA.ke, hexData("0e0672dc86f8e45565d338b0540abe69"))
        XCTAssertEqual(outputB.ke, outputA.ke)
        XCTAssertEqual(outputA.ownConfirmation, hexData(
            "58ad4aa88e0b60d5061eb6b5dd93e80d9c4f00d127c65b3b35b1b5281fee38f0"
        ))
        XCTAssertEqual(outputB.ownConfirmation, hexData(
            "d3e2e547f1ae04f2dbdbf0fc4b79f8ecff2dff314b5d32fe9fcef2fb26dc459b"
        ))
        XCTAssertEqual(outputA.expectedPeerConfirmation, outputB.ownConfirmation)
        XCTAssertEqual(outputB.expectedPeerConfirmation, outputA.ownConfirmation)
    }

    /// Same code on both sides: same session key, confirmations
    /// cross-verify, sealed payloads open. Wrong code: keys differ
    /// and neither confirmation verifies -- and there is no offline
    /// test a captured transcript affords, which is the point.
    func testSPAKE2SameCodeAgreesAndWrongCodeDisagrees() throws {
        let joiner = try XCTUnwrap(BearyLANSPAKE2.start(code: "123456", isJoiner: true))
        let display = try XCTUnwrap(BearyLANSPAKE2.start(code: "123456", isJoiner: false))
        let joinerOutput = try XCTUnwrap(joiner.finish(peerShare: display.ownShare))
        let displayOutput = try XCTUnwrap(display.finish(peerShare: joiner.ownShare))
        XCTAssertEqual(joinerOutput.ke, displayOutput.ke)
        XCTAssertTrue(BearyLANSPAKE2.confirmationsMatch(
            joinerOutput.ownConfirmation, displayOutput.expectedPeerConfirmation
        ))
        XCTAssertTrue(BearyLANSPAKE2.confirmationsMatch(
            displayOutput.ownConfirmation, joinerOutput.expectedPeerConfirmation
        ))
        let sealed = try XCTUnwrap(BearyLANSPAKE2.seal(
            Data("hello".utf8), output: joinerOutput, fromJoiner: true
        ))
        XCTAssertEqual(
            BearyLANSPAKE2.open(sealed, output: displayOutput, fromJoiner: true),
            Data("hello".utf8)
        )
        // Reflected direction and tampered bytes both fail to open.
        XCTAssertNil(BearyLANSPAKE2.open(
            sealed, output: displayOutput, fromJoiner: false
        ))
        var tampered = sealed
        tampered[tampered.count - 1] ^= 0xff
        XCTAssertNil(BearyLANSPAKE2.open(
            tampered, output: displayOutput, fromJoiner: true
        ))

        let wrongJoiner = try XCTUnwrap(BearyLANSPAKE2.start(code: "000000", isJoiner: true))
        let wrongJoinerOutput = try XCTUnwrap(
            wrongJoiner.finish(peerShare: display.ownShare)
        )
        let displayAgainstWrong = try XCTUnwrap(
            display.finish(peerShare: wrongJoiner.ownShare)
        )
        XCTAssertNotEqual(wrongJoinerOutput.ke, displayAgainstWrong.ke)
        XCTAssertFalse(BearyLANSPAKE2.confirmationsMatch(
            wrongJoinerOutput.ownConfirmation,
            displayAgainstWrong.expectedPeerConfirmation
        ))
        XCTAssertFalse(BearyLANSPAKE2.confirmationsMatch(
            displayAgainstWrong.ownConfirmation,
            wrongJoinerOutput.expectedPeerConfirmation
        ))
        // A share that is not on the curve is rejected outright.
        var offCurve = display.ownShare
        offCurve[offCurve.count - 1] ^= 0xff
        XCTAssertNil(joiner.finish(peerShare: offCurve))
    }

    /// Hex string to Data, for the RFC vector above.
    private func hexData(_ hex: String) -> Data {
        var data = Data()
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            data.append(UInt8(hex[index..<next], radix: 16) ?? 0)
            index = next
        }
        return data
    }

    func testCodeFormatAndWellFormedCheck() {
        let manager = makeManager(peerId: "format-peer")
        let code = manager.generateCode()
        XCTAssertEqual(code.code.count, BearyLANPairingPolicy.codeLength)
        XCTAssertTrue(BearyLANPairingPolicy.isWellFormedCode(code.code))
        XCTAssertFalse(BearyLANPairingPolicy.isWellFormedCode("12345"))
        XCTAssertFalse(BearyLANPairingPolicy.isWellFormedCode("1234567"))
        XCTAssertFalse(BearyLANPairingPolicy.isWellFormedCode("12345a"))
        XCTAssertFalse(BearyLANPairingPolicy.isWellFormedCode(""))
        for malformed in ["１２３４５６", "١٢٣٤٥٦", "¹²³⁴⁵⁶", "12345６"] {
            XCTAssertFalse(BearyLANPairingPolicy.isWellFormedCode(malformed))
            XCTAssertFalse(BearyLANPairingPolicy.isWellFormedCode(BearyLANPairingPolicy.inputDigits(malformed)))
        }
        XCTAssertEqual(BearyLANPairingPolicy.inputDigits("00-42 17"), "004217")
        XCTAssertEqual(BearyLANPairingPolicy.inputDigits("1234567"), "123456")
    }

    func testQRPayloadRoundTripAndRejectsForeignCodes() {
        let payload = BearyLANPairingQRPayload(code: "004217", deviceName: "Li's iPad & Co")
        XCTAssertEqual(BearyLANPairingQRPayload.decode(payload.encoded), payload)
        let noName = BearyLANPairingQRPayload(code: "123456", deviceName: nil)
        XCTAssertEqual(BearyLANPairingQRPayload.decode(noName.encoded), noName)
        let withPeer = BearyLANPairingQRPayload(
            code: "654321", deviceName: "iPad", peerID: "peer-uuid-1"
        )
        XCTAssertEqual(BearyLANPairingQRPayload.decode(withPeer.encoded), withPeer)
        // 旧版码无 peer：解出 peerID 为 nil，退回按名字对。
        XCTAssertNil(
            BearyLANPairingQRPayload.decode("beary-pair://v1?code=123456&name=iPad")?.peerID
        )
        XCTAssertNil(BearyLANPairingQRPayload.decode("https://example.com"))
        XCTAssertNil(BearyLANPairingQRPayload.decode("beary-pair://v2?code=123456"))
        XCTAssertNil(BearyLANPairingQRPayload.decode("beary-pair://v1?code=12345"))
        XCTAssertNil(BearyLANPairingQRPayload.decode("beary-pair://v1?code=12345a"))
        XCTAssertNil(BearyLANPairingQRPayload.decode("123456"))
        XCTAssertNil(BearyLANPairingQRPayload.decode(""))
    }

    func testCodeExpiresAfterFiveMinutes() {
        let manager = makeManager(peerId: "expiry-peer")
        let now = Date()
        let code = manager.generateCode(now: now)
        if case .success = manager.verifyTypedCode(code.code, now: now) {
            // Expected.
        } else {
            XCTFail("expected the code to verify at once")
        }
        // A fresh code verified past its window is expired, not merely wrong.
        _ = manager.generateCode(now: now)
        guard let fresh = manager.currentCode else {
            XCTFail("expected a current code")
            return
        }
        let late = now.addingTimeInterval(BearyLANPairingPolicy.codeValiditySeconds + 1)
        if case .expired = manager.verifyTypedCode(fresh.code, now: late) {
            // Expected.
        } else {
            XCTFail("expected .expired past the validity window")
        }
        XCTAssertNil(manager.currentCode)
    }

    func testCodeIsOneTimeUse() {
        let manager = makeManager(peerId: "onetime-peer")
        let code = manager.generateCode()
        if case .success = manager.verifyTypedCode(code.code) {
            // Expected.
        } else {
            XCTFail("expected first verification to succeed")
        }
        XCTAssertNil(manager.currentCode)
        if case .voided = manager.verifyTypedCode(code.code) {
            // Expected: a consumed code verifies as voided.
        } else {
            XCTFail("expected second verification to be voided")
        }
    }

    func testFiveFailedAttemptsVoidCode() {
        let manager = makeManager(peerId: "lockout-peer")
        var observedCounts: [Int] = []
        manager.onPairingFailureCountChanged = { observedCounts.append($0) }
        var code = manager.generateCode()
        if code.code == "000000" {
            code = manager.generateCode()
        }
        // Wrong code five times: the first four report remaining guesses,
        // the fifth voids the code.
        for attempt in 1...BearyLANPairingPolicy.maxFailedAttempts {
            let outcome = manager.verifyTypedCode("000000", now: Date().addingTimeInterval(TimeInterval(attempt * 20)))
            if attempt < BearyLANPairingPolicy.maxFailedAttempts {
                if case .mismatch(let remaining, _) = outcome {
                    XCTAssertEqual(remaining, BearyLANPairingPolicy.maxFailedAttempts - attempt)
                } else {
                    XCTFail("expected .mismatch on attempt \(attempt)")
                }
            } else {
                if case .voided = outcome {
                    // Expected.
                } else {
                    XCTFail("expected .voided on the fifth failure")
                }
            }
        }
        XCTAssertEqual(code.code.count, BearyLANPairingPolicy.codeLength)
        XCTAssertNil(manager.currentCode)
        XCTAssertEqual(manager.pairingFailureCount, 0)
        XCTAssertEqual(observedCounts, [1, 2, 3, 4, 0])
        if case .voided = manager.verifyTypedCode("000000") {
            // Expected: voided codes stay voided.
        } else {
            XCTFail("expected .voided after the code was voided")
        }
    }

    func testFailureBackoffGrows() {
        XCTAssertEqual(BearyLANPairingPolicy.backoffAfter(failedAttempts: 0), 0)
        XCTAssertEqual(BearyLANPairingPolicy.backoffAfter(failedAttempts: 1), 1)
        XCTAssertEqual(BearyLANPairingPolicy.backoffAfter(failedAttempts: 2), 2)
        XCTAssertEqual(BearyLANPairingPolicy.backoffAfter(failedAttempts: 3), 4)
        XCTAssertEqual(BearyLANPairingPolicy.backoffAfter(failedAttempts: 4), 8)
        XCTAssertEqual(BearyLANPairingPolicy.backoffAfter(failedAttempts: 5), 16)
        XCTAssertEqual(BearyLANPairingPolicy.backoffAfter(failedAttempts: 99), 16)

        // A correct code inside the backoff window reports .tooSoon; after
        // the window it succeeds.
        let manager = makeManager(peerId: "backoff-peer")
        let now = Date()
        let code = manager.generateCode(now: now)
        _ = manager.verifyTypedCode("000000", now: now)
        if case .tooSoon = manager.verifyTypedCode(code.code, now: now.addingTimeInterval(0.5)) {
            // Expected.
        } else {
            XCTFail("expected .tooSoon inside the backoff window")
        }
        if case .success = manager.verifyTypedCode(code.code, now: now.addingTimeInterval(2)) {
            // Expected.
        } else {
            XCTFail("expected success after the backoff window")
        }
    }

    func testPairingHandshakeRateLimitGate() {
        // The listener refuses new handshakes during the failure backoff
        // and after expiry; refusals do not count as failed attempts.
        let manager = makeManager(peerId: "rate-limit-peer")
        let now = Date()
        XCTAssertFalse(manager.pairingHandshakeAllowed(now: now))
        _ = manager.generateCode(now: now)
        XCTAssertTrue(manager.pairingHandshakeAllowed(now: now))
        XCTAssertTrue(manager.recordFailedHandshake(now: now))
        XCTAssertFalse(manager.pairingHandshakeAllowed(now: now.addingTimeInterval(0.5)))
        XCTAssertEqual(manager.pairingFailureCount, 1)
        XCTAssertTrue(manager.pairingHandshakeAllowed(now: now.addingTimeInterval(1.5)))
        let late = now.addingTimeInterval(BearyLANPairingPolicy.codeValiditySeconds + 1)
        XCTAssertFalse(manager.pairingHandshakeAllowed(now: late))
        // Voiding the code closes the gate for good.
        _ = manager.generateCode(now: now)
        for _ in 1...BearyLANPairingPolicy.maxFailedAttempts {
            _ = manager.recordFailedHandshake(now: now)
        }
        XCTAssertNil(manager.currentCode)
        XCTAssertFalse(manager.pairingHandshakeAllowed(now: now))
    }

    func testKeychainStoreRoundTrip() throws {
        // The CI test bundle runs unsigned with no host app, and the
        // simulator keychain refuses it there (SecItemAdd fails outright,
        // while the identical query works from the signed app). Probe first
        // and skip rather than failing the suite for the host; the store
        // itself is exercised on device, and the manager logic is covered
        // by the in-memory-store tests below.
        guard Self.keychainAvailableForTests() else {
            throw XCTSkip("Keychain unavailable in this test host")
        }
        let store = BearyLANKeychainPSKStore()
        let peerId = "test-peer-" + UUID().uuidString
        keychainPeerId = peerId
        let psk = BearyLANPairingManager.generatePSK()
        let record = BearyLANPairedDevice(
            accountId: testAccountId, peerDeviceId: peerId, peerDeviceName: "Test Peer",
            peerAccountId: testAccountId, pskBase64: psk.base64EncodedString(),
            pairedAtMs: Date().timeIntervalSince1970 * 1000
        )
        XCTAssertTrue(store.save(record))
        let loaded = store.load(accountId: testAccountId, peerDeviceId: peerId)
        XCTAssertEqual(loaded?.pskData, psk)
        XCTAssertEqual(loaded?.peerDeviceName, "Test Peer")
        XCTAssertEqual(store.loadAll(accountId: testAccountId).map { $0.peerDeviceId }, [peerId])
        // Single bucket: the record is keyed by peer alone, so reading it
        // under another account (or as guest) finds the same pairing.
        XCTAssertEqual(store.load(accountId: otherAccountId, peerDeviceId: peerId)?.pskData, psk)
        XCTAssertEqual(store.load(accountId: 0, peerDeviceId: peerId)?.pskData, psk)
        XCTAssertTrue(store.remove(accountId: otherAccountId, peerDeviceId: peerId))
        XCTAssertNil(store.load(accountId: testAccountId, peerDeviceId: peerId))
        keychainPeerId = nil
    }

    func testKeychainLegacyKeyMigratesOnRead() throws {
        guard Self.keychainAvailableForTests() else {
            throw XCTSkip("Keychain unavailable in this test host")
        }
        let store = BearyLANKeychainPSKStore()
        let peerId = "test-peer-" + UUID().uuidString
        keychainPeerId = peerId
        let psk = BearyLANPairingManager.generatePSK()
        let record = BearyLANPairedDevice(
            accountId: testAccountId, peerDeviceId: peerId, peerDeviceName: "Legacy Peer",
            peerAccountId: testAccountId, pskBase64: psk.base64EncodedString(),
            pairedAtMs: Date().timeIntervalSince1970 * 1000
        )
        // Plant the record under the pre-single-bucket key only, as an
        // upgraded install would find it.
        let legacyName = "beary.lan.\(testAccountId).\(peerId)"
        let plant: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.teddyhn.beary.account-vault",
            kSecAttrAccount as String: legacyName,
            kSecValueData as String: try JSONEncoder().encode(record),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        XCTAssertEqual(SecItemAdd(plant as CFDictionary, nil), errSecSuccess)
        // Reading under a different account (switched since pairing) still
        // finds it, moves it to the peer-only key, and drops the legacy item.
        XCTAssertEqual(store.load(accountId: otherAccountId, peerDeviceId: peerId)?.pskData, psk)
        let legacyQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.teddyhn.beary.account-vault",
            kSecAttrAccount as String: legacyName,
        ]
        XCTAssertEqual(
            SecItemCopyMatching(legacyQuery as CFDictionary, nil), errSecItemNotFound
        )
        XCTAssertEqual(store.load(accountId: 0, peerDeviceId: peerId)?.pskData, psk)
        XCTAssertTrue(store.remove(accountId: testAccountId, peerDeviceId: peerId))
        XCTAssertNil(store.load(accountId: testAccountId, peerDeviceId: peerId))
        keychainPeerId = nil
    }

    func testAccountSwitchKeepsPairing() {
        let store = BearyLANTestPSKStore()
        let manager = makeManager(peerId: "switch-peer", store: store)
        let psk = BearyLANPairingManager.generatePSK()
        XCTAssertTrue(manager.savePairing(
            accountId: testAccountId, peerDeviceId: "other-peer",
            peerDeviceName: "Other", peerAccountId: testAccountId, psk: psk
        ))
        XCTAssertTrue(manager.isPairingValid(
            accountId: testAccountId, peerDeviceId: "other-peer", peerAccountId: testAccountId
        ))
        // Single bucket: either side switching accounts (or going guest)
        // keeps the pairing; the PSK is the whole credential.
        XCTAssertTrue(manager.isPairingValid(
            accountId: testAccountId, peerDeviceId: "other-peer", peerAccountId: otherAccountId
        ))
        XCTAssertTrue(manager.isPairingValid(
            accountId: otherAccountId, peerDeviceId: "other-peer", peerAccountId: testAccountId
        ))
        XCTAssertTrue(manager.isPairingValid(
            accountId: 0, peerDeviceId: "other-peer", peerAccountId: 0
        ))
        XCTAssertEqual(
            manager.pairedDevices(accountId: otherAccountId).map { $0.peerDeviceId },
            ["other-peer"]
        )
        // An unpaired peer is still invalid, whatever account it claims.
        XCTAssertFalse(manager.isPairingValid(
            accountId: testAccountId, peerDeviceId: "stranger-peer", peerAccountId: testAccountId
        ))
    }

    func testUnpairDeletesPSK() {
        let store = BearyLANTestPSKStore()
        let manager = makeManager(peerId: "unpair-peer", store: store)
        let psk = BearyLANPairingManager.generatePSK()
        XCTAssertTrue(manager.savePairing(
            accountId: testAccountId, peerDeviceId: "other-peer",
            peerDeviceName: "Other", peerAccountId: testAccountId, psk: psk
        ))
        XCTAssertTrue(manager.unpair(accountId: testAccountId, peerDeviceId: "other-peer"))
        XCTAssertNil(store.load(accountId: testAccountId, peerDeviceId: "other-peer"))
        XCTAssertFalse(manager.isPairingValid(
            accountId: testAccountId, peerDeviceId: "other-peer", peerAccountId: testAccountId
        ))
    }

    func testFirstSyncNeedsExplicitConfirmation() {
        let manager = makeManager(peerId: "confirm-peer")
        XCTAssertFalse(manager.isFirstSyncConfirmed(peerDeviceId: "other-peer"))
        manager.markFirstSyncConfirmed(peerDeviceId: "other-peer")
        XCTAssertTrue(manager.isFirstSyncConfirmed(peerDeviceId: "other-peer"))
    }

    // MARK: Frames

    func testFrameJSONRoundTrip() {
        let message = BearyLANMessage(
            id: "req-1", kind: BearyLANMessage.Kind.request,
            op: "fetchEntries", payload: ["scope": "timeline", "limit": 50]
        )
        guard let encoded = message.encode() else {
            XCTFail("message did not encode")
            return
        }
        var decoder = BearyLANFrameDecoder()
        let frames = decoder.append(BearyLANFrameCodec.encode(.json(encoded)))
        XCTAssertEqual(frames.count, 1)
        if case .json(let data) = frames.first {
            let decoded = BearyLANMessage.decode(data)
            XCTAssertEqual(decoded?.id, "req-1")
            XCTAssertEqual(decoded?.op, "fetchEntries")
            XCTAssertEqual(decoded?.payload?["scope"] as? String, "timeline")
        } else {
            XCTFail("expected a JSON frame")
        }
    }

    func testFrameMediaPartRoundTrip() {
        let bytes = Data((0..<1024).map { UInt8($0 % 251) })
        let header = BearyLANMediaPartHeader(
            uploadId: "up-1", partNumber: 2, offset: 1024, length: bytes.count,
            sha256: BearyCrypto.sha256Hex(bytes)
        )
        guard let headerData = try? JSONSerialization.data(withJSONObject: header.dictionary) else {
            XCTFail("header did not encode")
            return
        }
        var decoder = BearyLANFrameDecoder()
        let frames = decoder.append(BearyLANFrameCodec.encode(.mediaPart(header: headerData, bytes: bytes)))
        XCTAssertEqual(frames.count, 1)
        if case .mediaPart(let decodedHeaderData, let decodedBytes) = frames.first {
            guard let object = try? JSONSerialization.jsonObject(with: decodedHeaderData),
                  let dict = object as? [String: Any],
                  let decodedHeader = BearyLANMediaPartHeader.decode(dict) else {
                XCTFail("header did not decode")
                return
            }
            XCTAssertEqual(decodedHeader.uploadId, "up-1")
            XCTAssertEqual(decodedHeader.partNumber, 2)
            XCTAssertEqual(decodedHeader.offset, 1024)
            XCTAssertEqual(decodedHeader.sha256, BearyCrypto.sha256Hex(bytes))
            XCTAssertEqual(decodedBytes, bytes)
        } else {
            XCTFail("expected a media-part frame")
        }
    }

    func testFrameDecoderHandlesPartialDelivery() {
        let message = BearyLANMessage(id: "req-2", kind: BearyLANMessage.Kind.request, op: "hello")
        guard let encoded = message.encode() else {
            XCTFail("message did not encode")
            return
        }
        let wire = BearyLANFrameCodec.encode(.json(encoded))
        var decoder = BearyLANFrameDecoder()
        let firstHalf = decoder.append(Data(wire.prefix(wire.count / 2)))
        XCTAssertEqual(firstHalf.count, 0, "a half frame must not decode yet")
        let secondHalf = decoder.append(Data(wire.suffix(wire.count - wire.count / 2)))
        XCTAssertEqual(secondHalf.count, 1)
    }

    func testFrameDecoderHandlesMultipleFramesInOneChunk() {
        var wire = Data()
        for index in 0..<3 {
            let message = BearyLANMessage(id: "req-\(index)", kind: BearyLANMessage.Kind.request, op: "hello")
            guard let encoded = message.encode() else {
                XCTFail("message did not encode")
                return
            }
            wire.append(BearyLANFrameCodec.encode(.json(encoded)))
        }
        var decoder = BearyLANFrameDecoder()
        let frames = decoder.append(wire)
        XCTAssertEqual(frames.count, 3)
    }

    func testInterfaceClassification() {
        XCTAssertEqual(BearyLANInterface.kind(name: "awdl0", type: .other), .awdl)
        XCTAssertEqual(BearyLANInterface.kind(name: "en0", type: .wifi), .wifi)
        XCTAssertEqual(BearyLANInterface.kind(name: "lo0", type: .loopback), .loopback)
        XCTAssertEqual(BearyLANInterface.kind(name: "pdp_ip0", type: .cellular), .other)
    }

    // MARK: Local-store server fail-closed (unreadable archive != empty)

    func testLocalStoreServerFailsClosedWhenArchiveUnreadable() {
        // setUp purged the stores: no completion marker, no trash bucket.
        // nil from loadAllEntries/loadAll means "unreadable", never "empty",
        // so both serves must fail instead of returning an empty success
        // the requester would finalize as "peer cleared everything".
        let server = BearyLANLocalStoreServer(accountId: testAccountId)
        var entriesResult: Result<EntryList, APIError>?
        server.serveFetchEntries(scope: .timeline, limit: 50, before: nil, beforeId: nil) {
            entriesResult = $0
        }
        guard case .failure = entriesResult else {
            XCTFail("unreadable diary archive must fail, not return empty success")
            return
        }
        var trashResult: Result<TrashPage, APIError>?
        server.serveFetchTrash(before: nil, beforeId: nil) {
            trashResult = $0
        }
        guard case .failure = trashResult else {
            XCTFail("missing trash bucket must fail, not return empty success")
            return
        }
    }

    func testLocalStoreServerServesGenuinelyEmptyArchive() {
        // Marker count 0 + empty trash file is the real "synced, empty"
        // state and must still succeed with empty pages.
        XCTAssertTrue(BearyEntrySyncStore.writeCompletion(accountId: testAccountId, entryCount: 0))
        XCTAssertTrue(BearyTrashSyncStore.saveAll(accountId: testAccountId, items: []))
        let server = BearyLANLocalStoreServer(accountId: testAccountId)
        var entriesResult: Result<EntryList, APIError>?
        server.serveFetchEntries(scope: .timeline, limit: 50, before: nil, beforeId: nil) {
            entriesResult = $0
        }
        guard case .success(let list) = entriesResult else {
            XCTFail("genuinely empty diary archive must succeed")
            return
        }
        XCTAssertEqual(list.entries?.count, 0)
        var trashResult: Result<TrashPage, APIError>?
        server.serveFetchTrash(before: nil, beforeId: nil) {
            trashResult = $0
        }
        guard case .success(let page) = trashResult else {
            XCTFail("genuinely empty trash bucket must succeed")
            return
        }
        XCTAssertEqual(page.items.count, 0)
    }

    func testLocalStoreServerTrashQuotesUseSharedReferenceProof() throws {
        let date = 1735689600000
        let approvedID = "lan-quote-approved"
        let privateID = "lan-quote-local-only"
        let lockedID = "lan-quote-locked"
        var approved = BearySyncTestHelpers.makeEntry(id: approvedID, createdAtMs: date)
        approved.isMine = true
        var restricted = BearySyncTestHelpers.makeEntry(id: privateID, createdAtMs: date)
        restricted.isMine = true
        restricted.deviceOnly = true
        var locked = BearySyncTestHelpers.makeEntry(id: lockedID, createdAtMs: date)
        locked.isMine = true
        locked.faceLocked = 1
        XCTAssertTrue(BearyEntrySyncStore.commitFullSync(accountId: testAccountId,
            grouped: ["2025-01-01": [approved, restricted, locked]]))
        let refs = [approvedID, privateID, lockedID, "lan-quote-missing"]
        let items = try refs.enumerated().map { index, source -> TrashItem in
            let id = "lan-quote-trash-\(index)"
            var outer = BearySyncTestHelpers.makeEntry(id: id, createdAtMs: date)
            outer.isMine = true
            outer.quoteId = source
            outer.quote = try JSONDecoder().decode(Quote.self, from: Data("""
               {"content":"synthetic-canary","images":["synthetic-media-key"]}
               """.utf8))
            var item = BearySyncTestHelpers.makeTrashItem(id: id, deletedAtMs: date + index + 1)
            item.entrySnapshot = outer
            return item
        }
        XCTAssertTrue(BearyTrashSyncStore.saveAll(accountId: testAccountId, items: items))
        let server = BearyLANLocalStoreServer(accountId: testAccountId)
        func served() throws -> TrashPage {
            var result: Result<TrashPage, APIError>?
            server.serveFetchTrash(before: nil, beforeId: nil) { result = $0 }
            guard case .success(let page) = result else { throw URLError(.badServerResponse) }
            return page
        }
        let page = try served()
        XCTAssertEqual(page.items.count, 4)
        let proof = try XCTUnwrap(BearyEntrySync.diaryAdmission(accountId: testAccountId))
        for (index, item) in items.enumerated() {
            let projected = try XCTUnwrap(page.items.first { $0.id == item.id })
            XCTAssertNil(projected.entrySnapshot?.quote)
            XCTAssertEqual(projected.entrySnapshot?.quoteId, index == 0 ? approvedID : nil)
            XCTAssertTrue(BearyCloudKitRecord.isTrashProjectionEcho(
                BearyClockClamp.trashItem(projected), local: BearyClockClamp.trashItem(item), proof: proof))
            var changed = projected
            changed.entrySnapshot?.updatedAt = date + 10000
            XCTAssertFalse(BearyCloudKitRecord.isTrashProjectionEcho(
                changed, local: item, proof: proof))
        }
        approved.deviceOnly = true
        approved.updatedAt = date + 1
        XCTAssertTrue(BearyEntrySyncStore.upsertEntry(accountId: testAccountId, entry: approved))
        let reread = try served()
        XCTAssertTrue(reread.items.allSatisfy { $0.entrySnapshot?.quote == nil && $0.entrySnapshot?.quoteId == nil })
        let old = try XCTUnwrap(BearyTrashSyncStore.loadAll(accountId: testAccountId))
        XCTAssertEqual(old.count, 4)
        XCTAssertTrue(old.allSatisfy { $0.entrySnapshot?.quote?.content == "synthetic-canary" })
        XCTAssertTrue(old.allSatisfy { $0.entrySnapshot?.quote?.images == ["synthetic-media-key"] })
    }

    func testLocalStoreServerDeleteFailsClosedWhenTrashBucketCorrupt() throws {
        // A disk transaction, not a wall-clock latency assertion. Use the
        // same bounded queue fence and deadline as replica withdrawal.
        let diskDeadline: TimeInterval = 30
        func fenceDiskQueue(_ stage: String) -> Bool {
            let drained = expectation(description: "LAN corrupt-trash disk queue: \(stage)")
            BearyEntrySync.shared.queue.async { drained.fulfill() }
            guard XCTWaiter.wait(for: [drained], timeout: diskDeadline) == .completed else {
                XCTFail("LAN delete disk queue did not drain: \(stage)")
                return false
            }
            return true
        }
        guard fenceDiskQueue("before fixture") else { return }
        // All account IDs map to the local diary bucket; ensure queued writes
        // from prior tests have completed before replacing the fixture.
        BearySyncTestHelpers.purgeSyncStores(accountId: testAccountId)
        let id = "lan-del-\(UUID().uuidString)"
        let dayMs = 1735660800000
        let entry = BearySyncTestHelpers.makeEntry(id: id, createdAtMs: dayMs)
        defer {
            BearyEntrySync.shared.bumpPurgeGeneration(forAccountId: testAccountId)
            if fenceDiskQueue("before cleanup") {
                BearySyncTestHelpers.purgeSyncStores(accountId: testAccountId)
            }
        }
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: "2025-01-01", entries: [entry]))
        let trashURL = try XCTUnwrap(BearyTrashSyncStore.fileURL(accountId: testAccountId))
        let backupURL = try XCTUnwrap(BearyTrashSyncStore.backupFileURL(accountId: testAccountId))
        try FileManager.default.createDirectory(at: trashURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let corrupt = Data("not-json".utf8)
        try corrupt.write(to: trashURL)
        XCTAssertEqual(try Data(contentsOf: trashURL), corrupt)
        XCTAssertFalse(FileManager.default.fileExists(atPath: backupURL.path))
        XCTAssertNil(BearyTrashSyncStore.completeExportItems(accountId: testAccountId))
        let server = BearyLANLocalStoreServer(accountId: testAccountId)

        func delete(_ stage: String, succeeds: Bool) -> Bool {
            let finished = expectation(description: stage)
            finished.assertForOverFulfill = true
            var outcome: Result<Void, APIError>?
            server.serveDeleteEntry(id: id) { result in
                outcome = result
                finished.fulfill()
            }
            guard XCTWaiter.wait(for: [finished], timeout: diskDeadline) == .completed else {
                XCTFail("LAN delete completion missing: \(stage)")
                return false
            }
            if succeeds {
                guard case .success? = outcome else {
                    XCTFail("LAN delete must succeed: \(stage) \(String(describing: outcome))")
                    return false
                }
            } else {
                guard case .failure? = outcome else {
                    XCTFail("LAN delete must fail: \(stage) \(String(describing: outcome))")
                    return false
                }
            }
            return true
        }

        // Corrupt bucket must never be interpreted as empty or overwritten.
        guard delete("corrupt trash bucket", succeeds: false) else { return }
        XCTAssertEqual(try Data(contentsOf: trashURL), corrupt)
        XCTAssertEqual(BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-01")?.map { $0.id }, [id])

        // Genuinely absent bucket (no main or backup) permits the transaction.
        try FileManager.default.removeItem(at: trashURL)
        if FileManager.default.fileExists(atPath: backupURL.path) {
            try FileManager.default.removeItem(at: backupURL)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: trashURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: backupURL.path))
        XCTAssertEqual(BearyTrashSyncStore.completeExportItems(accountId: testAccountId)?.count, 0)
        guard delete("missing trash bucket creates verified snapshot", succeeds: true) else { return }
        XCTAssertEqual(BearyTrashSyncStore.loadAll(accountId: testAccountId)?.map { $0.id }, [id])
        XCTAssertEqual(BearyTrashSyncStore.completeExportItems(accountId: testAccountId)?.first?.entrySnapshot?.content, entry.content)
        XCTAssertTrue(BearyEntrySyncStore.loadEntries(accountId: testAccountId, byIds: [id])?.isEmpty == true)
    }

    func testLANDeleteAndRestoreRespectWriteFailureAndRetry() throws {
        let id = "lan-transaction-fixture"
        let date = 1735660800000
        let entry = BearySyncTestHelpers.makeEntry(id: id, createdAtMs: date, content: "newest offline text")
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: "2025-01-01", entries: [entry]))
        XCTAssertTrue(BearyTrashSyncStore.saveAll(accountId: testAccountId, items: []))
        let trashURL = try XCTUnwrap(BearyTrashSyncStore.fileURL(accountId: testAccountId))
        let server = BearyLANLocalStoreServer(accountId: testAccountId)
        func futureSchema() throws -> Data {
            let original = try Data(contentsOf: trashURL)
            var object = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
            object["schemaVersion"] = BearyStoreSchema.currentVersion + 1
            try JSONSerialization.data(withJSONObject: object).writeAtomically(to: trashURL)
            return original
        }
        func run(_ operation: (@escaping (Result<Void, APIError>) -> Void) -> Void,
                 succeeds: Bool, label: String) {
            let finished = expectation(description: label)
            operation { result in
                switch result {
                case .success: XCTAssertTrue(succeeds)
                case .failure: XCTAssertFalse(succeeds)
                }
                finished.fulfill()
            }
            wait(for: [finished], timeout: 3)
        }
        let emptyTrash = try futureSchema()
        // Readable but unwritable destination: the old LAN path lost the live entry here.
        run({ server.serveDeleteEntry(id: id, completion: $0) }, succeeds: false, label: "trash write rejected")
        XCTAssertEqual(BearyEntrySyncStore.loadEntries(accountId: testAccountId, byIds: [id])?.first?.content, entry.content)
        XCTAssertEqual(BearyTrashSyncStore.loadAll(accountId: testAccountId)?.count, 0)
        try emptyTrash.writeAtomically(to: trashURL)
        run({ server.serveDeleteEntry(id: id, completion: $0) }, succeeds: true, label: "delete retry")
        run({ server.serveDeleteEntry(id: id, completion: $0) }, succeeds: true, label: "delete idempotent")
        XCTAssertEqual(BearyTrashSyncStore.loadAll(accountId: testAccountId)?.first?.entrySnapshot?.content, entry.content)
        XCTAssertTrue(BearyEntrySyncStore.loadEntries(accountId: testAccountId, byIds: [id])?.isEmpty == true)
        let fullTrash = try futureSchema()
        run({ server.serveRestoreTrash(id: id, completion: $0) }, succeeds: false, label: "restore cleanup rejected")
        XCTAssertTrue(BearyEntrySyncStore.loadEntries(accountId: testAccountId, byIds: [id])?.isEmpty == true)
        XCTAssertEqual(BearyTrashSyncStore.loadAll(accountId: testAccountId)?.first?.entrySnapshot?.content, entry.content)
        try fullTrash.writeAtomically(to: trashURL)
        run({ server.serveRestoreTrash(id: id, completion: $0) }, succeeds: true, label: "restore retry")
        run({ server.serveRestoreTrash(id: id, completion: $0) }, succeeds: true, label: "restore idempotent")
        XCTAssertEqual(BearyEntrySyncStore.loadEntries(accountId: testAccountId, byIds: [id])?.first?.content, entry.content)
        XCTAssertEqual(BearyTrashSyncStore.loadAll(accountId: testAccountId)?.count, 0)
    }

    func testLANPurgeFailsClosedAndRetriesVerifiedAttachmentCleanup() throws {
        func fence() -> Bool {
            let drained = expectation(description: "LAN purge disk queue")
            BearyEntrySync.shared.queue.async { drained.fulfill() }
            return XCTWaiter.wait(for: [drained], timeout: 30) == .completed
        }
        guard fence() else { XCTFail("disk queue blocked"); return }
        BearySyncTestHelpers.purgeSyncStores(accountId: testAccountId)
        let defaults = UserDefaults.standard
        let scope = BearyLANLoopbackScope(accountId: testAccountId)
        defer { scope.restore() }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        func user(_ id: Int) throws -> MeUser {
            try XCTUnwrap(decoder.decode(MeResponse.self, from: Data("{\"user\":{\"id\":\(id)}}".utf8)).user)
        }
        let fixtureUser = try user(testAccountId)
        let otherUser = try user(testAccountId + 1)
        let ownerKey = "beary.tombstone.pending.-1"
        let attachmentKey = "beary.attachment.tombstones.-1"
        func related(_ key: String) -> Bool {
            key == ownerKey || key.hasPrefix(ownerKey + ".")
                || key == attachmentKey || key.hasPrefix(attachmentKey + ".")
        }
        let saved = defaults.dictionaryRepresentation().filter { related($0.key) }
        for key in defaults.dictionaryRepresentation().keys where related(key) { defaults.removeObject(forKey: key) }
        let id = "lan-purge-" + UUID().uuidString
        let protectedId = "lan-private-" + UUID().uuidString
        let absentId = "lan-absent-" + UUID().uuidString
        let historicalId = "lan-historical-" + UUID().uuidString
        let date = 1735689600000
        let dir = try XCTUnwrap(BearyDiaryAttachmentStore.entryDirectory(entryId: id, accountId: testAccountId))
        defer {
            BearyEntrySync.shared.bumpPurgeGeneration(forAccountId: testAccountId)
            if fence() {
                try? FileManager.default.removeItem(at: dir)
                for key in defaults.dictionaryRepresentation().keys where related(key) { defaults.removeObject(forKey: key) }
                for (key, value) in saved { defaults.set(value, forKey: key) }
                BearySyncTestHelpers.purgeSyncStores(accountId: testAccountId)
            }
        }
        var privateEntry = BearySyncTestHelpers.makeEntry(id: protectedId, createdAtMs: date)
        privateEntry.authorId = testAccountId
        privateEntry.isMine = true
        privateEntry.deviceOnly = true
        XCTAssertTrue(BearyEntrySyncStore.commitFullSync(accountId: testAccountId,
                                                         grouped: ["2025-01-01": [privateEntry]]))
        var item = BearySyncTestHelpers.makeTrashItem(id: id, deletedAtMs: date)
        item.entrySnapshot = BearySyncTestHelpers.makeEntry(id: id, createdAtMs: date)
        item.entrySnapshot?.authorId = testAccountId
        item.entrySnapshot?.isMine = true
        let privateTrash = BearySyncTestHelpers.makeTrashItem(id: protectedId, deletedAtMs: date)
        XCTAssertTrue(BearyTrashSyncStore.saveAll(accountId: testAccountId, items: [item, privateTrash]))
        let trashURL = try XCTUnwrap(BearyTrashSyncStore.fileURL(accountId: testAccountId))
        let goodTrash = try Data(contentsOf: trashURL)
        let attachmentId = UUID().uuidString
        let storedName = attachmentId + ".pdf"
        let media = Data("synthetic bytes".utf8)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent(storedName)
        try media.writeAtomically(to: file)
        BearyDiaryAttachmentStore.saveEntryAttachments([
            BearyDiaryAttachment(id: attachmentId, fileName: "fixture.pdf", storedName: storedName,
                                 size: media.count, mimeType: "application/pdf")
        ], entryId: id, accountId: testAccountId)
        XCTAssertEqual(BearyDiaryAttachmentStore.completeExportAttachments(entryId: id, accountId: testAccountId)?.count, 1)
        let server = BearyLANLocalStoreServer(accountId: testAccountId)
        func purge(_ target: String, label: String, success: Bool, protected: Bool = false,
                   gate: BearyLANPurgeCommitGate? = nil) -> Bool {
            let finished = expectation(description: label)
            var result: Result<Void, APIError>?
            let lifetime = BearyTransportLifetime()
            server.servePurgeTrash(id: target, commitIfAuthorized: gate ?? { commit in
                lifetime.performIfActive(commit)
            }) { result = $0; finished.fulfill() }
            guard XCTWaiter.wait(for: [finished], timeout: 30) == .completed else {
                XCTFail("LAN purge result missing")
                return false
            }
            switch result {
            case .success(_)?:
                XCTAssertTrue(success, label)
                return success
            case .failure(.notFound)?:
                XCTAssertTrue(protected, label)
                return protected
            case .failure(_)?:
                XCTAssertFalse(success || protected, label)
                return !success && !protected
            case nil:
                XCTFail("LAN purge returned no outcome")
                return false
            }
        }
        let confirmed = SessionManager.shared.cleanupProof
        SessionManager.shared.cleanupProof = nil
        let denied = purge(id, label: "account alone cannot authorize deletion", success: false)
        SessionManager.shared.cleanupProof = confirmed
        guard denied else { return }
        XCTAssertEqual(try Data(contentsOf: trashURL), goodTrash)
        XCTAssertEqual(try Data(contentsOf: file), media)
        XCTAssertNil(defaults.object(forKey: ownerKey))
        let revoked = BearyTransportLifetime()
        guard purge(id, label: "revoked peer cannot commit queued purge", success: false, gate: { commit in
            revoked.revoke()
            return revoked.performIfActive(commit)
        }) else { return }
        for change in [0, 1, 2] {
            guard purge(id, label: "current identity invalidated at gate", success: false, gate: { commit in
                if change == 0 { SessionManager.shared.currentUser = otherUser }
                if change == 1 { BearyLANSyncEnabled.setEnabled(false) }
                if change == 2 { BearySyncRouter.invalidateLANRuns() }
                return commit()
            }) else { return }
            SessionManager.shared.currentUser = fixtureUser
            BearyLANSyncEnabled.setEnabled(true)
            XCTAssertNil(defaults.object(forKey: ownerKey))
            XCTAssertEqual(try Data(contentsOf: file), media)
            XCTAssertEqual(try Data(contentsOf: trashURL), goodTrash)
        }
        XCTAssertNil(defaults.object(forKey: ownerKey))
        XCTAssertEqual(try Data(contentsOf: file), media)
        XCTAssertEqual(try Data(contentsOf: trashURL), goodTrash)
        guard purge(protectedId, label: "private live owner with trash duplicate", success: false, protected: true) else { return }
        XCTAssertNil(defaults.object(forKey: ownerKey))
        XCTAssertEqual(try Data(contentsOf: trashURL), goodTrash)
        var future = try XCTUnwrap(JSONSerialization.jsonObject(with: goodTrash) as? [String: Any])
        future["schemaVersion"] = BearyStoreSchema.currentVersion + 1
        let futureData = try JSONSerialization.data(withJSONObject: future)
        for broken in [Data("bad trash".utf8), futureData] {
            try broken.writeAtomically(to: trashURL)
            guard purge(id, label: "corrupt or future trash", success: false) else { return }
            XCTAssertNil(defaults.object(forKey: ownerKey))
            XCTAssertEqual(try Data(contentsOf: file), media)
            XCTAssertEqual(try Data(contentsOf: trashURL), broken)
        }
        try goodTrash.writeAtomically(to: trashURL)
        defaults.set("corrupt owner barrier", forKey: ownerKey)
        guard purge(id, label: "unverified owner barrier", success: false) else { return }
        XCTAssertEqual(defaults.string(forKey: ownerKey), "corrupt owner barrier")
        XCTAssertEqual(try Data(contentsOf: file), media)
        XCTAssertEqual(try Data(contentsOf: trashURL), goodTrash)
        defaults.removeObject(forKey: ownerKey)
        defaults.set("corrupt attachment barrier", forKey: attachmentKey)
        guard purge(id, label: "attachment failure after committed owner", success: false) else { return }
        XCTAssertTrue(BearyTombstoneStore.ids(.purge, accountId: testAccountId).contains(id))
        XCTAssertEqual(try Data(contentsOf: file), media)
        XCTAssertEqual(defaults.string(forKey: attachmentKey), "corrupt attachment barrier")
        XCTAssertTrue(BearyTrashSyncStore.completeExportItems(accountId: testAccountId)?.contains(where: { $0.id == id }) ?? false)
        defaults.removeObject(forKey: attachmentKey)
        let attachmentBackup = BearyAuxStoreGuard.lastGoodKey(forKey: attachmentKey)
        let metaURL = dir.appendingPathComponent("meta.json")
        let metaBackupURL = BearyAuxStoreGuard.lastGoodURL(for: metaURL)
        let originalMeta = try Data(contentsOf: metaURL)
        let originalMetaBackup = try Data(contentsOf: metaBackupURL)
        let orphan = dir.appendingPathComponent(UUID().uuidString + ".pdf")
        let orphanMedia = Data("unlisted synthetic bytes".utf8)
        try orphanMedia.writeAtomically(to: orphan)
        guard purge(id, label: "valid but incomplete meta cannot erase orphan", success: false) else { return }
        XCTAssertEqual(try Data(contentsOf: orphan), orphanMedia)
        XCTAssertEqual(try Data(contentsOf: file), media)
        XCTAssertNil(defaults.object(forKey: attachmentKey))
        let emptyMeta = try XCTUnwrap(BearyStoreSchema.encodeArray([BearyDiaryAttachment](), encoder: JSONEncoder()))
        try emptyMeta.writeAtomically(to: metaURL)
        try emptyMeta.writeAtomically(to: metaBackupURL)
        guard purge(id, label: "valid empty meta cannot erase original attachment", success: false) else { return }
        XCTAssertEqual(try Data(contentsOf: orphan), orphanMedia)
        XCTAssertEqual(try Data(contentsOf: file), media)
        try FileManager.default.removeItem(at: orphan)
        try originalMeta.writeAtomically(to: metaURL)
        try originalMetaBackup.writeAtomically(to: metaBackupURL)
        let emptyTombstones = try XCTUnwrap(BearyStoreSchema.encodeArray([BearyAttachmentSyncRecord](), encoder: JSONEncoder()))
        defaults.set(emptyTombstones, forKey: attachmentKey)
        var futureAttachment = try XCTUnwrap(JSONSerialization.jsonObject(with: emptyTombstones) as? [String: Any])
        futureAttachment["schemaVersion"] = BearyStoreSchema.currentVersion + 1
        let futureAttachmentData = try JSONSerialization.data(withJSONObject: futureAttachment)
        defaults.set(futureAttachmentData, forKey: attachmentBackup)
        guard purge(id, label: "future tombstone recovery copy preserved", success: false) else { return }
        XCTAssertEqual(defaults.data(forKey: attachmentBackup), futureAttachmentData)
        XCTAssertEqual(defaults.data(forKey: attachmentKey), emptyTombstones)
        XCTAssertEqual(try Data(contentsOf: file), media)
        defaults.removeObject(forKey: attachmentBackup)
        defaults.removeObject(forKey: attachmentKey)
        let partialLifetime = BearyTransportLifetime()
        var commits = 0
        guard purge(id, label: "lease revoked between owner and media commits", success: false, gate: { commit in
            commits += 1
            if commits == 2 { partialLifetime.revoke() }
            return partialLifetime.performIfActive(commit)
        }) else { return }
        XCTAssertEqual(commits, 2)
        XCTAssertEqual(try Data(contentsOf: file), media)
        XCTAssertNil(defaults.object(forKey: attachmentKey))
        var permissionChecks = 0
        XCTAssertFalse(BearyDiaryAttachmentStore.deleteEntryAttachmentsForVerifiedPurge(
            entryId: id, accountId: testAccountId, mayRemove: {
                permissionChecks += 1
                if permissionChecks == 2 { try? orphanMedia.writeAtomically(to: orphan) }
                return true
            }))
        XCTAssertEqual(try Data(contentsOf: orphan), orphanMedia)
        try FileManager.default.removeItem(at: orphan)
        let symlinkId = "lan-symlink-" + UUID().uuidString
        let symlinkURL = try XCTUnwrap(BearyDiaryAttachmentStore.entryDirectory(
            entryId: symlinkId, accountId: testAccountId))
        // An entry directory that points to another synthetic directory
        // never authorizes its contents to be erased.
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: dir)
        defer { try? FileManager.default.removeItem(at: symlinkURL) }
        guard purge(symlinkId, label: "directory symlink cannot authorize deletion", success: false) else { return }
        XCTAssertTrue(FileManager.default.fileExists(atPath: metaURL.path))
        guard purge(id, label: "retained owner retries cleanup", success: true),
              purge(id, label: "already purged idempotent", success: true) else { return }
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path))
        XCTAssertTrue(BearyDiaryAttachmentStore.completeExportTombstones()?.contains(where: {
            $0.attachmentId == attachmentId && $0.entryId == id && $0.deleted != 0
        }) == true)
        let trashBeforeAbsent = try Data(contentsOf: trashURL)
        guard purge(absentId, label: "strictly absent id", success: true) else { return }
        XCTAssertTrue(BearyTombstoneStore.ids(.purge, accountId: testAccountId).contains(absentId))
        XCTAssertEqual(try Data(contentsOf: trashURL), trashBeforeAbsent)
        BearyTombstoneStore.record(.purge, entryId: historicalId, accountId: testAccountId, localOnly: true)
        guard purge(historicalId, label: "peer cannot promote historical local purge", success: false) else { return }
        XCTAssertTrue(BearyTombstoneStore.ids(.purge, accountId: testAccountId).contains(historicalId))
        XCTAssertFalse(BearyTombstoneStore.purgeRecords(accountId: testAccountId).contains { $0.entryId == historicalId })
    }

    func testReplicaWithdrawalRemovesOnlyReplicaAndNeverPublishesPurge() throws {
        let previousUser = SessionManager.shared.currentUser
        let previousEnabled = BearyLANSyncEnabled.isEnabled
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        func user(_ id: Int) throws -> MeUser {
            try XCTUnwrap(decoder.decode(MeResponse.self, from: Data("{\"user\":{\"id\":\(id)}}".utf8)).user)
        }
        let fixtureUser = try user(testAccountId)
        SessionManager.shared.currentUser = fixtureUser
        BearyLANSyncEnabled.setEnabled(true)
        defer {
            SessionManager.shared.currentUser = previousUser
            BearyLANSyncEnabled.setEnabled(previousEnabled)
        }
        // This is a disk-transaction test, not a 3-second latency test. Other
        // LAN integration tests use 30 seconds on shared CI runners. Fence the
        // real serial queue before creating fixtures (the local bucket is
        // shared), and after the final callback before deleting fixtures.
        let diskDeadline: TimeInterval = 30
        func fenceDiskQueue(_ stage: String) -> Bool {
            let drained = expectation(description: "replica disk queue: \(stage)")
            BearyEntrySync.shared.queue.async { drained.fulfill() }
            guard XCTWaiter.wait(for: [drained], timeout: diskDeadline) == .completed else {
                XCTFail("replica disk queue did not drain: \(stage)")
                return false
            }
            return true
        }
        guard fenceDiskQueue("before fixture") else { return }
        // setUp ran before this fence; discard any prior test write that
        // had still been queued when it purged the synthetic local bucket.
        BearySyncTestHelpers.purgeSyncStores(accountId: testAccountId)
        let id = "replica-\(UUID().uuidString)"
        let otherId = "retained-\(UUID().uuidString)"
        let dayMs = 1735660800000
        var entry = BearySyncTestHelpers.makeEntry(id: id, createdAtMs: dayMs)
        entry.authorId = testAccountId
        entry.isMine = true
        var privateEntry = BearySyncTestHelpers.makeEntry(id: otherId, createdAtMs: dayMs)
        privateEntry.authorId = testAccountId
        privateEntry.isMine = true
        privateEntry.deviceOnly = true
        XCTAssertTrue(BearyEntrySyncStore.saveDay(
            accountId: testAccountId, dayKey: "2025-01-01", entries: [entry, privateEntry]))
        var replica = BearySyncTestHelpers.makeTrashItem(id: id, deletedAtMs: dayMs)
        replica.entrySnapshot = entry
        XCTAssertTrue(BearyTrashSyncStore.saveAll(
            accountId: testAccountId, items: [
                replica
            ]))
        let dir = try XCTUnwrap(BearyDiaryAttachmentStore.entryDirectory(entryId: id, accountId: testAccountId))
        let retainedDir = try XCTUnwrap(BearyDiaryAttachmentStore.entryDirectory(entryId: otherId, accountId: testAccountId))
        defer {
            // A timed-out queued operation must not start during later tests.
            // An in-flight mutation finishes before we remove the fixtures.
            BearyEntrySync.shared.bumpPurgeGeneration(forAccountId: testAccountId)
            if fenceDiskQueue("before cleanup") {
                try? FileManager.default.removeItem(at: dir)
                try? FileManager.default.removeItem(at: retainedDir)
                BearyTombstoneStore.clearAll(accountId: testAccountId)
            }
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("replica bytes".utf8).write(to: dir.appendingPathComponent("test.txt"))
        try FileManager.default.createDirectory(at: retainedDir, withIntermediateDirectories: true)
        let retainedFile = retainedDir.appendingPathComponent("test.txt")
        let retainedBytes = Data("device-only bytes".utf8)
        try retainedBytes.write(to: retainedFile)
        let server = BearyLANLocalStoreServer(accountId: testAccountId)

        // Wait for each real completion, then inspect the disk state. On a
        // timeout or error, stop immediately; do not issue a second request
        // or inspect a partly executed transaction as if it had completed.
        func withdraw(_ target: String, stage: String, expectProtected: Bool) -> Bool {
            let done = expectation(description: stage)
            done.assertForOverFulfill = true
            var outcome: Result<Void, APIError>?
            server.serveRevokeReplica(id: target) { result in
                outcome = result
                done.fulfill()
            }
            guard XCTWaiter.wait(for: [done], timeout: diskDeadline) == .completed else {
                XCTFail("replica withdrawal completion missing: \(stage)")
                return false
            }
            if expectProtected {
                guard case .failure(.notFound)? = outcome else {
                    XCTFail("device-only replica must be withheld: \(stage)")
                    return false
                }
            } else {
                guard case .success(_)? = outcome else {
                    XCTFail("withdrawal failed: \(stage) \(String(describing: outcome))")
                    return false
                }
            }
            return true
        }
        func assertReplicaState() {
            XCTAssertEqual(Set(BearyEntrySyncStore.loadDay(
                accountId: testAccountId, dayKey: "2025-01-01")?.compactMap { $0.id } ?? []), [otherId])
            XCTAssertFalse(BearyTrashSyncStore.loadAll(accountId: testAccountId)?.contains { $0.id == id } ?? true)
            XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path))
            XCTAssertFalse(BearyTombstoneStore.ids(.purge, accountId: testAccountId).contains(id))
            XCTAssertFalse(BearyDiaryAttachmentStore.attachmentTombstones().contains { $0.entryId == id })
            XCTAssertTrue(BearyEntrySyncStore.loadEntries(
                accountId: testAccountId, byIds: [otherId])?.first?.isDeviceOnly == true)
            XCTAssertEqual(try? Data(contentsOf: retainedFile), retainedBytes)
        }
        guard withdraw(id, stage: "initial replica withdrawal", expectProtected: false) else { return }
        assertReplicaState()
        guard withdraw(id, stage: "idempotent replica withdrawal", expectProtected: false) else { return }
        assertReplicaState()
        // The same request must not remove a device-only diary or attachments.
        guard withdraw(otherId, stage: "device-only copy stays on peer", expectProtected: true) else { return }
        assertReplicaState()
        XCTAssertFalse(BearyTombstoneStore.ids(.purge, accountId: testAccountId).contains(otherId))
        XCTAssertFalse(BearyDiaryAttachmentStore.attachmentTombstones().contains { $0.entryId == otherId })
    }

    // MARK: Loopback sync round-trip

    func testLoopbackReplicaWithdrawalUsesDistinctOperationAndFailsClosedForOldPeer() {
        let harness = makeLoopbackHarness(serverEntries: [])
        defer { harness.teardown() }
        let success = expectation(description: "replica withdrawal op round-trip")
        harness.client.revokeReplica(id: "replica-one") {
            if case .failure(let error) = $0 { XCTFail("withdrawal failed: \(error)") }
            success.fulfill()
        }
        wait(for: [success], timeout: 5)
        XCTAssertEqual(harness.serverPeer.replicaRevokedIds, ["replica-one"])
        XCTAssertTrue(harness.serverPeer.deletedIds.isEmpty)
        harness.serverPeer.supportsReplicaRevoke = false
        let older = expectation(description: "unsupported op must fail closed")
        harness.client.revokeReplica(id: "replica-two") {
            if case .success = $0 { XCTFail("unsupported peer must not acknowledge withdrawal") }
            older.fulfill()
        }
        wait(for: [older], timeout: 5)
        XCTAssertEqual(harness.serverPeer.replicaRevokedIds, ["replica-one"])
        XCTAssertTrue(harness.serverPeer.deletedIds.isEmpty)
    }


    func testPreferenceNamespaceExcludesProtocolMarkerAndDiary() {
        for key in BearySettingsSyncKeys.bucketed.union(["future", "beary.localNotifications.pastSelfDelivery"]) {
            XCTAssertTrue(BearyCloudKitSync.isDevicePreference("setting-" + key))
        }
        XCTAssertFalse(BearyCloudKitSync.isDevicePreference("setting-__e2e__"))
        XCTAssertFalse(BearyCloudKitSync.isDevicePreference("entry-setting-demo"))
        XCTAssertNil(BearySyncLeg(rawValue: "settings"))
    }

    func testLegacyPreferenceExchangeIsEmptyAndDiaryStillTransfers() throws {
        let entry = BearySyncTestHelpers.makeEntry(id: "local-prefs", createdAtMs: 1735660800000)
        let harness = makeLoopbackHarness(serverEntries: [entry])
        defer { harness.teardown() }
        let key = "beary_sound_enabled"
        let before = UserDefaults.standard.object(forKey: key) as? Bool
        let remote = BearySettingsSyncEntry(key: key, value: before == false ? "true" : "false",
                                            updatedAtMs: Int64(Date.nowMs))
        guard let rows = BearyLANJSON.array(from: [remote]) else { return XCTFail("fixture") }
        let reply = expectation(description: "old peer gets no preferences")
        let blocked = expectation(description: "updated client cannot request preferences")
        harness.client.sendRequest(op: "syncSettings", payload: ["settings": rows]) { result in
            defer { blocked.fulfill() }
            guard case .failure(.cancelled) = result else { return XCTFail("outbound not blocked") }
        }
        wait(for: [blocked], timeout: 5)
        // Emulate the old binary at the wire boundary on the authenticated fixture.
        let socket = try XCTUnwrap(harness.client.liveConnection())
        var request = BearyLANMessage(id: UUID().uuidString, kind: BearyLANMessage.Kind.request,
                                      op: "syncSettings", payload: ["settings": rows])
        request.submission = harness.client.exportSubmission(on: socket, rows: false)
        socket.request(request) { result in
            defer { reply.fulfill() }
            guard case .success(let message) = result,
                  let list = message.decodePayload(BearySettingsSyncList.self) else {
                return XCTFail("legacy response must decode")
            }
            XCTAssertTrue(list.settings.isEmpty)
        }
        wait(for: [reply], timeout: 5)
        let diary = expectation(description: "same session still serves diary")
        harness.client.fetchEntries(scope: .timeline, limit: 50, before: nil, beforeId: nil,
                                    since: nil, sinceId: nil, vis: nil, forceRefresh: false) { result in
            defer { diary.fulfill() }
            guard case .success(let page) = result else { return XCTFail("diary unavailable") }
            XCTAssertEqual(page.entries?.map { $0.id }, ["local-prefs"])
        }
        wait(for: [diary], timeout: 30)
        XCTAssertEqual(UserDefaults.standard.object(forKey: key) as? Bool, before)
    }

    func testLoopbackPurgeFailureStopsFirstPage() {
        let harness = makeLoopbackHarness(serverEntries: [
            BearySyncTestHelpers.makeEntry(id: "denied", createdAtMs: 1735689600000)
        ])
        defer { harness.teardown() }
        SessionManager.shared.cleanupProof = nil
        let stopped = expectation(description: "missing verified owner stops first page")
        harness.client.fetchEntries(scope: .timeline, limit: 50, before: nil, beforeId: nil,
                                    since: nil, sinceId: nil, vis: nil, forceRefresh: false) { result in
            defer { stopped.fulfill() }
            guard case .failure(.network(let error)) = result else {
                XCTFail("expected purge admission failure")
                return
            }
            XCTAssertEqual((error as NSError).code, NSURLErrorCannotWriteToFile)
        }
        wait(for: [stopped], timeout: 30)
    }

    func testLoopbackFetchEntriesIntoRealMergePath() {
        let dayMs = 1735660800000
        let entries = [
            BearySyncTestHelpers.makeEntry(id: "lan-e1", createdAtMs: dayMs),
            BearySyncTestHelpers.makeEntry(id: "lan-e2", createdAtMs: dayMs + 60000),
        ]
        let harness = makeLoopbackHarness(serverEntries: entries)
        defer { harness.teardown() }
        let sync = BearyEntrySync.shared
        let start = sync.queue.sync { sync.diaryWriteSequence }
        let fetchExpectation = expectation(description: "fetchEntries round-trip")
        var fetched: [Entry] = []
        harness.client.fetchEntries(scope: .timeline, limit: 50, before: nil, beforeId: nil, since: nil, sinceId: nil, vis: nil, forceRefresh: false) { result in
            if case .success(let list) = result {
                fetched = list.entries ?? []
            }
            fetchExpectation.fulfill()
        }
        // Loopback fetch can stall past 10s on a loaded CI runner (NSURLErrorDomain -1001).
        wait(for: [fetchExpectation], timeout: 30)
        XCTAssertEqual(fetched.map { $0.id }, ["lan-e2", "lan-e1"])
        XCTAssertEqual(sync.queue.sync { sync.diaryWriteSequence }, start,
                       "A settled preflight must leave the first diary page eligible to merge")
        // Into the real merge path: group + mergeDayPage, then read back.
        let grouped = BearyEntrySyncStore.groupByDay(fetched)
        XCTAssertEqual(grouped.skippedCount, 0)
        XCTAssertTrue(BearyEntrySyncStore.mergeDayPage(accountId: testAccountId, grouped: grouped.grouped))
        let stored = BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-01")
        XCTAssertEqual(stored?.map { $0.id }, ["lan-e2", "lan-e1"])
    }

    func testLoopbackPublishEntryRoundTrip() {
        let harness = makeLoopbackHarness(serverEntries: [])
        defer { harness.teardown() }
        let publishExpectation = expectation(description: "publishEntry round-trip")
        var createdId: String?
        harness.client.publishEntry(
            content: "loopback diary", images: ["a/b.jpg"], weather: nil,
            quoteId: nil, published: 0, mentionedUserId: nil, title: nil,
            clientReq: "req-loopback-1", locationName: nil, locationDistrict: nil,
            locationLatitude: nil, locationLongitude: nil, locationCountry: nil,
            locationRegion: nil, locationCity: nil, locationStreet: nil,
            temperature: nil, liveVideos: nil, imgDims: nil, visibility: "private", tags: ["lan"],
            date: nil, timeZoneName: "Asia/Shanghai", video: nil, publishQuote: false,
            uploadProgress: nil
        ) { result in
            if case .success(let response) = result {
                createdId = response.id
            }
            publishExpectation.fulfill()
        }
        wait(for: [publishExpectation], timeout: 30)
        XCTAssertNotNil(createdId)
        XCTAssertEqual(harness.serverPeer.publishedBodies.count, 1)
        XCTAssertEqual(harness.serverPeer.publishedBodies.first?["content"] as? String, "loopback diary")
        XCTAssertEqual(harness.serverPeer.publishedBodies.first?["images"] as? [String], ["a/b.jpg"])
        XCTAssertEqual(harness.serverPeer.publishedBodies.first?["client_req"] as? String, "req-loopback-1")
    }

    func testBookmarkJSONRoundTrip() {
        let records = [
            BearyBookmarkSyncRecord(entryId: "e1", bookmarkedAt: 1735689600000, deleted: 0),
            BearyBookmarkSyncRecord(entryId: "e2", bookmarkedAt: 1735689601000, deleted: 1),
        ]
        guard let dicts = BearyLANJSON.array(from: records) else {
            XCTFail("bookmark records do not encode")
            return
        }
        let list = BearyLANJSON.decode(BearyBookmarkSyncList.self, from: ["bookmarks": dicts])
        XCTAssertEqual(list?.bookmarks, records)
    }

    func testBusyTableDefersOriginalBookmarkFrameExactlyOnce() throws {
        try exerciseBusyFrame(retire: false, cancel: false)
    }

    func testRetirementDuringBusyTableCannotRecaptureFrame() throws {
        try exerciseBusyFrame(retire: true, cancel: false)
    }

    func testClosedConnectionCannotResumeBusyFrame() throws {
        try exerciseBusyFrame(retire: false, cancel: true)
    }

    private func exerciseBusyFrame(retire: Bool, cancel: Bool) throws {
        let harness = makeLoopbackHarness(serverEntries: [])
        defer { harness.teardown() }
        let connection = try XCTUnwrap(harness.client.liveConnection())
        var request = BearyLANMessage(id: UUID().uuidString, kind: BearyLANMessage.Kind.request,
                                      op: BearyLANSync.opSyncBookmarks, payload: ["bookmarks": [[String: Any]]()])
        request.submission = harness.client.exportSubmission(on: connection, rows: true)
        let delivered = expectation(description: "only unchanged authority reaches peer")
        delivered.isInverted = retire || cancel
        delivered.assertForOverFulfill = true
        harness.serverPeer.onDependentExchange = { delivered.fulfill() }
        let done = expectation(description: "exact request settled")
        done.assertForOverFulfill = true
        let rev = BearyTombstoneStore.currentPeopleExposureRevision()
        let held = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            XCTAssertTrue(BearyTombstoneStore.performIfPeopleExposureCurrent(rev) {
                held.signal()
                XCTAssertEqual(release.wait(timeout: .now() + 3), .success)
            })
        }
        guard held.wait(timeout: .now() + 2) == .success else { XCTFail("table not held"); return }
        connection.request(request) { result in
            switch result {
            case .success: XCTAssertFalse(retire || cancel)
            case .failure: XCTAssertTrue(retire || cancel)
            }
            done.fulfill()
        }
        if retire { BearyPeoplePublicationFence.shared.retirePreparedRow() }
        if cancel { connection.close() }
        release.signal()
        wait(for: [done], timeout: 5)
        wait(for: [delivered], timeout: 0.5)
    }

    func testLoopbackSyncBookmarksRoundTrip() throws {
        let harness = makeLoopbackHarness(serverEntries: [])
        defer { harness.teardown() }
        let connection = try XCTUnwrap(harness.client.liveConnection())
        let stale = harness.client.exportSubmission(on: connection, rows: true)
        var restricted = BearySyncTestHelpers.makeEntry(id: "restricted", createdAtMs: 1735689600002)
        restricted.deviceOnly = true
        let days = BearyEntrySyncStore.groupByDay([
            BearySyncTestHelpers.makeEntry(id: "client-e1", createdAtMs: 1735689600000),
            BearySyncTestHelpers.makeEntry(id: "server-e1", createdAtMs: 1735689600001),
            restricted,
        ])
        XCTAssertEqual(days.skippedCount, 0)
        XCTAssertTrue(BearyEntrySyncStore.commitFullSync(accountId: testAccountId, grouped: days.grouped))
        XCTAssertFalse(stale { XCTFail("pre-write ticket submitted") })
        let proof = try XCTUnwrap(BearyEntrySync.diaryAdmission(accountId: testAccountId))
        XCTAssertTrue(proof.permits(.bookmark, "client-e1"))
        XCTAssertTrue(proof.permits(.bookmark, "server-e1"))
        for id in ["unknown", "restricted"] {
            let rejected = expectation(description: "reject bookmark without diary admission")
            harness.client.syncBookmarks([
                BearyBookmarkSyncRecord(entryId: id, bookmarkedAt: 1735689601000, deleted: 0),
            ]) { result in
                guard case .failure(.cancelled) = result else {
                    XCTFail("unauthorized bookmark was not rejected at admission")
                    rejected.fulfill()
                    return
                }
                rejected.fulfill()
            }
            wait(for: [rejected], timeout: 30)
            XCTAssertTrue(harness.serverPeer.bookmarkRecords.isEmpty)
        }
        harness.serverPeer.bookmarkRecords = [
            BearyBookmarkSyncRecord(entryId: "server-e1", bookmarkedAt: 1735689600000, deleted: 0),
        ]
        let syncExpectation = expectation(description: "syncBookmarks round-trip")
        var merged: [BearyBookmarkSyncRecord] = []
        harness.client.syncBookmarks([
            BearyBookmarkSyncRecord(entryId: "client-e1", bookmarkedAt: 1735689601000, deleted: 0),
        ]) { result in
            if case .success(let list) = result {
                merged = list
            }
            syncExpectation.fulfill()
        }
        wait(for: [syncExpectation], timeout: 30)
        XCTAssertEqual(Set(merged.map { $0.entryId }), ["server-e1", "client-e1"])
        XCTAssertEqual(Set(harness.serverPeer.bookmarkRecords.map { $0.entryId }), ["server-e1", "client-e1"])
    }

    #if DEBUG
    private enum ProfileBoundary { case valid, validComment, delayed, commit, legacy, fetch, promotion }

    func testLocalNicknameSurvivesCredentialRemovalOnlyForBoundOwner() throws {
        let suite = "local-name-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let ticket = try XCTUnwrap(BearyLocalClearDurableState.captureLocalMutation())
        let late = try JSONDecoder().decode(MeUser.self, from: Data(#"{"id":17,"displayName":"remote"}"#.utf8))
        let fresh = BearyLocalDisplayName.retainingLocalProfile(late, current: nil)
        XCTAssertFalse(BearyLocalDisplayName.saveAccountName("bad", owner: 17, ticket: nil, defaults: defaults))
        XCTAssertTrue(BearyLocalDisplayName.saveAccountName("mine", owner: 17, ticket: ticket, defaults: defaults))
        let reopened = try XCTUnwrap(UserDefaults(suiteName: suite))
        func name(_ owner: Int?) -> String? {
            BearyLocalDisplayName.presenting(fresh, owner: owner, defaults: reopened)?.displayName
        }
        XCTAssertNil(name(nil))
        XCTAssertNil(name(18))
        XCTAssertEqual(name(17), "mine")
        XCTAssertNil(fresh.displayName)
        BearyLocalDisplayName.removeAccountName(18, defaults: reopened)
        XCTAssertEqual(name(17), "mine")
        BearyLocalDisplayName.removeAccountName(17, defaults: reopened)
        XCTAssertNil(name(17))
        XCTAssertTrue(BearyLocalDisplayName.saveAccountName("", owner: 17, ticket: ticket, defaults: reopened))
        XCTAssertEqual(name(17), "")
        XCTAssertTrue(BearyLocalDisplayName.clearAccountNames(defaults: reopened))
        XCTAssertNil(name(17))
    }

    func testMixedLegacyRecordPreservesRemoteAvatarAndLocalIdentity() throws {
        let avatar = BearyAvatarSyncRecord(hash: String(repeating: "a", count: 64), updatedAt: 12, deviceId: "remote")
        let old = BearyProfileAssetsSet(avatar: avatar, comments: [])
        let record = try XCTUnwrap(BearyCloudKitRecord.record(forProfileAssets: old))
        let comment = BearyCommentSyncRecord(uuid: "c", entryId: "e", content: "fixture", imageHash: nil, createdAt: 1, deleted: false)
        XCTAssertTrue(BearyCloudKitRecord.replaceComments(in: record, with: .init(avatar: .empty, comments: [comment])))
        let decoded = try XCTUnwrap(BearyCloudKitRecord.profileAssets(from: record))
        XCTAssertEqual(decoded.avatar, avatar)
        XCTAssertEqual(decoded.comments, [comment])
        XCTAssertTrue(BearyCloudKitSync.isDevicePreference(BearyCloudKitRecord.avatarRecordName))
        XCTAssertFalse(BearyCloudKitSync.isDevicePreference(BearyCloudKitRecord.profileAssetsRecordName))

        var prior = try JSONDecoder().decode(MeUser.self, from: Data(#"{"id":1}"#.utf8))
        prior.displayName = "local"
        prior.avatar = "local-image"
        var late = prior
        late.displayName = "remote"
        late.avatar = nil
        let kept = BearyLocalDisplayName.retainingLocalProfile(late, current: prior)
        XCTAssertEqual(kept.displayName, prior.displayName)
        XCTAssertEqual(kept.avatar, prior.avatar)
        late.id = 2
        XCTAssertNil(BearyLocalDisplayName.retainingLocalProfile(late, current: prior).displayName)
        XCTAssertNil(BearyLocalDisplayName.retainingLocalProfile(late, current: prior).avatar)
    }

    func testProfileValidCommentStillStoresImage() throws { try exerciseProfileBoundary(.validComment) }
    func testProfileValidCommitIgnoresLegacyAvatar() throws { try exerciseProfileBoundary(.valid) }
    func testProfileLateCommitAfterClear() throws { try exerciseProfileBoundary(.delayed) }
    func testProfileClearInsideCommitReply() throws { try exerciseProfileBoundary(.commit) }
    func testProfileClearInsideLegacyReply() throws { try exerciseProfileBoundary(.legacy) }
    func testProfileClearInsideAssetReply() throws { try exerciseProfileBoundary(.fetch) }
    func testProfileClearBeforeCachePromotion() throws { try exerciseProfileBoundary(.promotion) }

    // Only the no-host fixture marker changes. No notification, sweep or live account.
    private func exerciseProfileBoundary(_ mode: ProfileBoundary) throws {
        typealias Clear = BearyLocalClearDurableState
        try XCTSkipIf(Clear.hasUnresolved || BearyPaths.restoreAdmission.blocked, "Requires clean no-host fixture")
        let original = try XCTUnwrap(Clear.captureLocalMutation())
        let harness = makeLoopbackHarness(serverEntries: [])
        defer { harness.teardown() }
        let socket = try XCTUnwrap(harness.client.liveConnection())
        let peer = try XCTUnwrap(harness.server.liveConnection())
        let receive = try XCTUnwrap(BearyLANSync.queue.sync { peer.onMessage })
        let bytes = Data(UUID().uuidString.utf8)
        let hash = BearyCrypto.sha256Hex(bytes)
        XCTAssertFalse(BearyProfileAssetsStore.hasAssetData(forHash: hash))
        defer {
            if let url = BearyProfileAssetsStore.persistentFileURL(forHash: hash) {
                try? FileManager.default.removeItem(at: url)
            }
            if let url = BearyCloudKitSync.localMediaFileURL(forKey: hash) {
                try? FileManager.default.removeItem(at: url)
            }
        }
        let avatar = BearyAvatarSyncRecord(hash: hash, updatedAt: 1, deviceId: "fixture")
        let comment = BearyCommentSyncRecord(uuid: "c", entryId: "e", content: "fixture", imageHash: hash, createdAt: 1, deleted: false)
        let hasComment = mode == .fetch || mode == .validComment
        let remote = BearyProfileAssetsSet(avatar: avatar, comments: hasComment ? [comment] : [])
        let dict = try XCTUnwrap(BearyLANJSON.dictionary(from: remote))
        if mode == .promotion {
            XCTAssertEqual(BearyCloudKitSync.cacheMediaData(bytes), hash)
            XCTAssertNil(BearyProfileAssetsStore.persistentFileURL(forHash: hash))
        }
        let held = XCTestExpectation(description: "commit held on peer")
        let done = expectation(description: "unique profile terminal")
        done.assertForOverFulfill = true
        var release: (() -> Void)?
        var boundaries = 0
        func retire() {
            Clear.markUnresolved()
            Clear.markCompleted()
            XCTAssertFalse(Clear.acceptsLocalMutation(original))
            XCTAssertNotNil(Clear.captureLocalMutation())
        }
        BearyLANSync.queue.sync {
            socket.testBeforeProfileMutation = {
                boundaries += 1
                if mode != .valid && mode != .validComment && mode != .delayed { retire() }
            }
            peer.onMessage = { [weak peer] request in
                func reply(_ payload: [String: Any]) {
                    peer?.sendMessage(BearyLANMessage(id: request.id, kind: BearyLANMessage.Kind.response,
                                                     op: request.op, payload: payload))
                }
                if request.op == BearyLANSync.opFetchProfileAsset {
                    XCTAssertTrue(hasComment)
                    reply(["dataBase64": bytes.base64EncodedString(), "hash": hash])
                    return
                }
                guard request.op == BearyLANSync.opSyncProfileAssets else { return receive(request) }
                XCTAssertNil(request.payload?["avatarDataBase64"])
                let wire = request.payload?["profileAssets"] as? [String: Any] ?? [:]
                XCTAssertEqual(BearyLANJSON.decode(BearyProfileAssetsSet.self, from: wire)?.avatar, BearyAvatarSyncRecord.empty)
                if request.payload?["phase"] as? String == "negotiate" && mode != .legacy {
                    reply(["profileAssets": dict, "wantHashes": [String](),
                           "offerHashes": [hash]])
                    return
                }
                XCTAssertFalse(mode == .fetch || mode == .promotion)
                let respond = { reply(["profileAssets": dict, "avatarDataBase64": bytes.base64EncodedString()]) }
                if mode == .delayed {
                    release = respond
                    held.fulfill()
                } else { respond() }
            }
        }
        if mode == .promotion {
            BearyLANSync.queue.sync {
                let scope = BearyLANSync.MediaAdmission(harness.client, profile: true)
                XCTAssertNil(scope.profileData(for: hash, on: harness.client))
            }
            done.fulfill()
        } else {
            let local = BearyProfileAssetsSet(avatar: avatar, comments: [])
            harness.client.syncProfileAssets(local) { result in
                switch result {
                case .success(let received):
                    XCTAssertTrue(mode == .valid || mode == .validComment)
                    XCTAssertEqual(received.avatar, .empty)
                    XCTAssertEqual(received.comments, remote.comments)
                case .failure(.cancelled): XCTAssertFalse(mode == .valid || mode == .validComment)
                default: XCTFail("unexpected profile terminal")
                }
                done.fulfill()
            }
        }
        if mode == .delayed {
            wait(for: [held], timeout: 8)
            retire()
            BearyLANSync.queue.sync { release?() }
        }
        wait(for: [done], timeout: 12)
        BearyLANSync.queue.sync {
            socket.testBeforeProfileMutation = nil
            XCTAssertEqual(boundaries, mode == .delayed ? 0 : (mode == .validComment ? 2 : 1))
        }
        if mode == .validComment {
            let url = try XCTUnwrap(BearyProfileAssetsStore.persistentFileURL(forHash: hash))
            XCTAssertEqual(try Data(contentsOf: url), bytes)
        } else {
            XCTAssertNil(BearyProfileAssetsStore.persistentFileURL(forHash: hash))
        }
        XCTAssertEqual(BearyCloudKitSync.localMediaData(forKey: hash),
                       mode == .validComment || mode == .promotion ? bytes : nil)
    }

    private enum DraftBoundary { case valid, negotiateClear, sessionABA, queuedFile, betweenFiles }

    func testDraftBatchTwoValidFiles() throws { try exerciseDraftBatch(.valid) }
    func testDraftBatchClearDuringNegotiate() throws { try exerciseDraftBatch(.negotiateClear) }
    func testDraftBatchSameAccountABA() throws { try exerciseDraftBatch(.sessionABA) }
    func testDraftBatchClearAfterOpen() throws { try exerciseDraftBatch(.queuedFile) }
    func testDraftBatchClearBeforeSecondFile() throws { try exerciseDraftBatch(.betweenFiles) }

    // No-host only. Stub the draft exchange, never the actual TLS media frames.
    private func exerciseDraftBatch(_ mode: DraftBoundary) throws {
        typealias Clear = BearyLocalClearDurableState
        try XCTSkipIf(Clear.hasUnresolved || Clear.captureLocalMutation() == nil, "Requires clean no-host fixture")
        let initial = try XCTUnwrap(Clear.captureLocalMutation())
        let harness = makeLoopbackHarness(serverEntries: [])
        defer { harness.teardown() }
        let client = harness.client
        let socket = try XCTUnwrap(client.liveConnection())
        let peer = try XCTUnwrap(harness.server.liveConnection())
        let store = try XCTUnwrap(harness.server.mediaStore)
        let receive = try XCTUnwrap(BearyLANSync.queue.sync { peer.onMessage })
        let part = try XCTUnwrap(BearyLANSync.queue.sync { peer.onMediaPart })
        let inbound = try XCTUnwrap(BearyLANSync.queue.sync { socket.onMessage })
        let hashes = (0..<2).map { _ in BearyCloudKitSync.cacheMediaData(Data(UUID().uuidString.utf8)) }
        defer {
            for hash in hashes {
                if let url = BearyCloudKitSync.localMediaFileURL(forKey: hash) {
                    try? FileManager.default.removeItem(at: url)
                }
            }
        }
        let draft = BearyDraft(
            draftId: "synthetic", content: "test",
            images: hashes.map { BearyDraftImageItem(localFile: nil, serverKey: $0, state: .uploaded) },
            clientReq: "test", updatedAt: 1,
            weather: nil, recipientId: nil, recipientName: nil, recipientAvatar: nil,
            quoteId: nil, quoteAuthorName: nil, quoteAuthorAvatar: nil, quoteCreatedAt: nil,
            quoteContent: nil, quoteImages: [], quoteIsPublic: nil, quoteDeleted: false)
        let row = try XCTUnwrap(BearyDraftSync.record(for: draft))
        XCTAssertEqual(Set(BearyDraftSync.mediaHashes(inPayload: row.payload)), Set(hashes))
        let held = XCTestExpectation(description: "TLS boundary")
        let done = expectation(description: "single draft terminal")
        done.assertForOverFulfill = true
        var release: (() -> Void)?
        var starts = 0, parts = 0, finishes = 0, commits = 0
        let barrier = UUID().uuidString
        BearyLANSync.queue.sync {
            socket.onMessage = { message in
                if message.id == barrier { held.fulfill() } else { inbound(message) }
            }
            peer.onMediaPart = { header, data in
                XCTAssertEqual(BearyCrypto.sha256Hex(data), hashes[min(parts, 1)])
                parts += 1
                part(header, data)
            }
            peer.onMessage = { [weak peer] request in
                func reply(_ payload: [String: Any]) {
                    peer?.sendMessage(BearyLANMessage(id: request.id, kind: BearyLANMessage.Kind.response,
                                                     op: request.op, payload: payload))
                }
                if request.op == BearyLANSync.opSyncDrafts {
                    if request.payload?["phase"] as? String == "negotiate" {
                        XCTAssertEqual(Set(request.payload?["presentHashes"] as? [String] ?? []), Set(hashes))
                        let respond = { reply(["drafts": [Any](), "wantHashes": hashes, "offerHashes": [String]()]) }
                        if mode == .negotiateClear || mode == .sessionABA {
                            release = respond
                            held.fulfill()
                        } else {
                            respond()
                            // Ordered after the synchronous negotiate callback that opens the FD.
                            if mode == .queuedFile {
                                peer?.sendMessage(BearyLANMessage(id: barrier, kind: BearyLANMessage.Kind.request,
                                                                 op: "fixture-barrier"))
                            }
                        }
                    } else {
                        commits += 1
                        reply(["drafts": [Any]()])
                    }
                    return
                }
                if request.op == BearyLANSync.opMediaInit { starts += 1 }
                if request.op == BearyLANSync.opMediaComplete {
                    finishes += 1
                    if mode == .betweenFiles && finishes == 1 {
                        guard let payload = store.handleComplete(payload: request.payload ?? [:]) else {
                            return XCTFail("first file rejected")
                        }
                        release = { reply(payload) }
                        held.fulfill()
                        return
                    }
                }
                receive(request)
            }
        }
        if mode == .queuedFile { client.uploadQueue.suspend() }
        client.syncDrafts([row]) { result in
            switch result {
            case .success: XCTAssertEqual(mode, .valid)
            case .failure(.cancelled): XCTAssertNotEqual(mode, .valid)
            default: XCTFail("unexpected draft terminal")
            }
            done.fulfill()
        }
        if mode != .valid {
            wait(for: [held], timeout: 8)
            if mode == .sessionABA {
                let user = SessionManager.shared.currentUser
                SessionManager.shared.currentUser = nil
                SessionManager.shared.currentSessionGeneration &+= 1
                SessionManager.shared.currentUser = user
                XCTAssertTrue(Clear.acceptsLocalMutation(initial))
            } else {
                Clear.markUnresolved()
                Clear.markCompleted()
                XCTAssertFalse(Clear.acceptsLocalMutation(initial))
                XCTAssertNotNil(Clear.captureLocalMutation())
            }
            if mode == .queuedFile { client.uploadQueue.resume() }
            else { BearyLANSync.queue.sync { release?() } }
        }
        wait(for: [done], timeout: 12)
        let expected = mode == .valid ? 2 : (mode == .betweenFiles ? 1 : 0)
        BearyLANSync.queue.sync {
            XCTAssertEqual([starts, parts, finishes, commits], [expected, expected, expected, mode == .valid ? 1 : 0])
        }
    }

    private enum LostAck { case absent, stored, cancelled, owner, clear, clearLateACK, purge, sessionABA, route, wrongHash }

    func testLoopbackMissingPartRestartsOnce() throws { try exerciseLostAck(.absent) }
    func testLoopbackStoredPartUsesConfirmedSHA() throws { try exerciseLostAck(.stored) }
    func testLoopbackDifferentConfirmedSHAStops() throws { try exerciseLostAck(.wrongHash) }
    func testLoopbackCancellationStopsRecovery() throws { try exerciseLostAck(.cancelled) }
    func testLoopbackOwnerChangeStopsRecovery() throws { try exerciseLostAck(.owner) }
    func testLoopbackPurgeStopsRecovery() throws { try exerciseLostAck(.purge) }
    func testLoopbackSameAccountSessionABAStopsRecovery() throws { try exerciseLostAck(.sessionABA) }
    func testLoopbackCompletedClearRejectsLateSuccess() throws { try exerciseLostAck(.clearLateACK) }
    func testLoopbackClearStopsRecovery() throws { try exerciseLostAck(.clear) }
    func testLoopbackRouteChangeStopsRecovery() throws { try exerciseLostAck(.route) }

    private func exerciseLostAck(_ mode: LostAck) throws {
        typealias Clear = BearyLocalClearDurableState
        if mode == .clear || mode == .clearLateACK {
            try XCTSkipIf(Clear.hasUnresolved || Clear.captureLocalMutation() == nil, "Requires clean no-host fixture")
        }
        let initialTicket = try XCTUnwrap(Clear.captureLocalMutation())
        let harness = makeLoopbackHarness(serverEntries: [])
        defer { harness.teardown() }
        let client = harness.client
        let socket = try XCTUnwrap(client.liveConnection())
        let peer = try XCTUnwrap(harness.server.liveConnection())
        let store = try XCTUnwrap(harness.server.mediaStore)
        let receive = try XCTUnwrap(BearyLANSync.queue.sync { peer.onMediaPart })
        let message = try XCTUnwrap(BearyLANSync.queue.sync { peer.onMessage })
        let data = Data(repeating: 0x36, count: BearyLANConstants.mediaPartBytes + 1024)
        let digest = BearyCrypto.sha256Hex(data)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let held = expectation(description: "withheld original reply")
        let done = expectation(description: "one terminal result")
        done.assertForOverFulfill = true
        let stop = mode != .stored && mode != .absent && mode != .wrongHash
        let flag = NSLock()
        var cancelled = false
        var requests: [String] = []
        var sessions: [String] = []
        var completes = 0
        var seconds: [String] = []
        BearyLANSync.queue.sync {
            var old: BearyLANMediaPartHeader?
            peer.onMessage = { [weak peer] request in
                if request.op == BearyLANSync.opMediaComplete { completes += 1 }
                if request.op == BearyLANSync.opMediaInit {
                    requests.append(request.id)
                    sessions.append(request.payload?["uploadId"] as? String ?? "")
                    if mode == .stored, let old {
                        // Queue the old success behind the actual JSON proof.
                        message(request)
                        peer?.sendMessage(BearyLANMessage(id: "\(old.uploadId):2", kind: BearyLANMessage.Kind.response,
                            op: BearyLANSync.opMediaPartAck, payload: ["partNumber": 2, "sha256": old.sha256]))
                        return
                    }
                }
                message(request)
            }
            peer.onMediaPart = { header, bytes in
                guard header.partNumber == 2 else { return receive(header, bytes) }
                seconds.append(header.uploadId)
                if let old {
                    XCTAssertEqual(mode, .absent)
                    XCTAssertNotEqual(header.uploadId, old.uploadId)
                    receive(old, Data())
                    receive(header, bytes)
                    return
                }
                old = header
                if mode == .stored || mode == .wrongHash {
                    var stored = header
                    let payload = mode == .stored ? bytes : Data(repeating: 0x37, count: bytes.count)
                    stored.sha256 = BearyCrypto.sha256Hex(payload)
                    XCTAssertEqual(store.handlePart(header: stored, bytes: payload), stored.sha256)
                }
                held.fulfill()
            }
        }
        var checkpoints: [BearyMediaResumeState] = []
        let poster = Data([0xff, 0xd8, 0xff])
        client.uploadMediaFile(fileURL: url, mimeType: "video/mp4", duration: 10,
            width: 1280, height: 720, fileSize: data.count, posterData: poster,
            resume: BearyMediaResumeState(), progress: { _, _ in
                socket.testPartTimeout = checkpoints.count == 2 ? (stop ? 2 : 0.5) : nil
            }, onResumeState: { checkpoints.append($0) }, isCancelled: {
                flag.lock()
                defer { flag.unlock() }
                return cancelled
            }) { result in
                socket.testPartTimeout = nil
                switch result {
                case .success(let uploaded):
                    XCTAssertFalse(stop || mode == .wrongHash)
                    XCTAssertEqual(uploaded.key, digest)
                    XCTAssertEqual(uploaded.posterKey, BearyCrypto.sha256Hex(poster))
                case .failure(.cancelled): XCTAssertTrue(stop)
                case .failure(.http(400, _)): XCTAssertEqual(mode, .wrongHash)
                default: XCTFail("unexpected recovery result")
                }
                done.fulfill()
            }
        wait(for: [held], timeout: 60)
        let originalUser = SessionManager.shared.currentUser
        defer { if mode == .owner { SessionManager.shared.currentUser = originalUser } }
        switch mode {
        case .owner: SessionManager.shared.currentUser = nil
        case .route: BearySyncRouter.invalidateLANRuns()
        case .purge: BearyEntrySync.shared.bumpPurgeGeneration(forAccountId: testAccountId)
        case .clear, .clearLateACK:
            // Real runtime and durable marker, without a UI notification or sweep.
            let peerBefore = BearyTransportCommitIdentity.captureLANPeer(accountId: testAccountId)
            Clear.markUnresolved()
            XCTAssertNil(Clear.captureLocalMutation())
            Clear.markCompleted()
            XCTAssertNotNil(Clear.captureLocalMutation())
            XCTAssertFalse(Clear.acceptsLocalMutation(initialTicket))
            if mode == .clearLateACK {
                let id = try XCTUnwrap(BearyLANSync.queue.sync { seconds.first })
                let sha = BearyCrypto.sha256Hex(Data(data.suffix(1024)))
                peer.sendMessage(BearyLANMessage(id: "\(id):2", kind: BearyLANMessage.Kind.response,
                    op: BearyLANSync.opMediaPartAck, payload: ["partNumber": 2, "sha256": sha]))
            }
            XCTAssertTrue(peerBefore.isCurrentLANPeer())
        case .sessionABA:
            // No-host SessionManager double. Same account and auth epoch,
            // only the session generation distinguishes the new login.
            let peerBefore = BearyTransportCommitIdentity.captureLANPeer(accountId: testAccountId)
            SessionManager.shared.currentUser = nil
            SessionManager.shared.currentSessionGeneration &+= 1
            SessionManager.shared.currentUser = originalUser
            XCTAssertTrue(peerBefore.isCurrentLANPeer())
            XCTAssertTrue(Clear.acceptsLocalMutation(initialTicket))
        case .cancelled:
            flag.lock()
            cancelled = true
            flag.unlock()
        default: break
        }
        wait(for: [done], timeout: 60)
        let first = try XCTUnwrap(checkpoints.first?.uploadId)
        // A delivered response consumes the pending waiter. Only a real
        // timeout retires the wire key. Neither may publish stale progress.
        XCTAssertEqual(socket.partRetired(uploadId: first, partNumber: 2), mode != .clearLateACK)
        BearyLANSync.queue.sync {
            XCTAssertEqual(completes, stop || mode == .wrongHash ? 0 : 1)
            XCTAssertEqual(Set(requests).count, requests.count)
            XCTAssertEqual(sessions.count, stop ? 1 : (mode == .absent ? 3 : 2))
            XCTAssertEqual(Array(sessions.prefix(2)), stop ? [first] : [first, first])
            XCTAssertEqual(seconds, mode == .absent ? [first, sessions.last ?? ""] : [first])
            if mode == .absent {
                XCTAssertNotEqual(sessions.last, first)
                XCTAssertEqual(checkpoints.last?.uploadId, sessions.last)
            }
        }
        if stop || mode == .wrongHash {
            XCTAssertEqual(checkpoints.map { $0.nextPartIndex }, [0, 1])
            return
        }
        XCTAssertEqual(checkpoints.map { $0.nextPartIndex }, mode == .stored ? [0, 1, 2] : [0, 1, 0, 1, 2])
        let installed = try XCTUnwrap(BearyCloudKitSync.localMediaFileURL(forKey: digest))
        XCTAssertEqual(BearyCrypto.sha256Hex(try Data(contentsOf: installed)), digest)
    }

    func testLoopbackLateMismatchCannotSettleAnotherPartOrResumedConnection() throws {
        let psk = BearyLANPairingManager.generatePSK()
        let harness = makeLoopbackHarness(serverEntries: [], psk: psk)
        defer { harness.teardown() }
        let client = harness.client
        let socket = try XCTUnwrap(client.liveConnection())
        let peer = try XCTUnwrap(harness.server.liveConnection())
        let port = try XCTUnwrap(pollPort(of: harness.server))
        let data = Data(repeating: 0x35, count: BearyLANConstants.mediaPartBytes + 1024)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let digest = BearyCrypto.sha256Hex(data)
        let held = expectation(description: "withheld second part")
        let released = expectation(description: "legacy mismatch before unrelated valid ACK")
        released.assertForOverFulfill = true
        // Negative control: emulate the former discard/re-register timeout.
        // The real v1 decoder routes the late mismatch to the replacement.
        let probe = "legacy-probe"
        let discard = try XCTUnwrap(socket.registerPartAck(uploadId: probe, partNumber: 1) { _ in XCTFail() })
        discard()
        let stale = expectation(description: "legacy replacement consumes old 400")
        let cleanup = try XCTUnwrap(socket.registerPartAck(uploadId: probe, partNumber: 1) { result in
            if case .failure(.http(400, _)) = result { stale.fulfill() } else { XCTFail("expected mismatch") }
        })
        peer.sendMessage(BearyLANMessage(id: "legacy-probe:1", kind: BearyLANMessage.Kind.response,
            op: BearyLANSync.opMediaPartAck, payload: ["partNumber": 1], errorCode: "mismatch"))
        wait(for: [stale], timeout: 10)
        cleanup()

        let receive = try XCTUnwrap(BearyLANSync.queue.sync { peer.onMediaPart })
        BearyLANSync.queue.sync {
            var withheld = 0
            var old: BearyLANMediaPartHeader?
            peer.onMediaPart = { header, bytes in
                if header.partNumber == 2 {
                    withheld += 1
                    // Exhaust both the original deadline and the sole restart.
                    if withheld == 1 { return }
                    guard let expired = old else {
                        old = header
                        held.fulfill()
                        return
                    }
                    XCTAssertNotEqual(header.uploadId, expired.uploadId)
                    // Real receiver sends a v1 mismatch for the held frame, then
                    // the valid ACK for the new ID on the same ordered TLS stream.
                    receive(expired, Data())
                    released.fulfill()
                }
                receive(header, bytes)
            }
        }

        func upload(_ state: BearyMediaResumeState, shortDeadline: Bool = false,
                    checkpoint: @escaping (BearyMediaResumeState) -> Void = { _ in },
                    done: @escaping (Result<BearyMediaUploadSuccess, APIError>) -> Void) {
            client.uploadMediaFile(fileURL: url, mimeType: "video/mp4", duration: 10,
                width: 1280, height: 720, fileSize: data.count, posterData: Data([0xff, 0xd8, 0xff]),
                resume: state, progress: { _, _ in
                    if shortDeadline { socket.testPartTimeout = 0.5 }
                }, onResumeState: checkpoint, isCancelled: { false }, completion: done)
        }

        let timedOut = expectation(description: "one timeout")
        timedOut.assertForOverFulfill = true
        var saved: BearyMediaResumeState?
        upload(BearyMediaResumeState(), shortDeadline: true, checkpoint: { saved = $0 }) { result in
            socket.testPartTimeout = nil
            if case .failure(.network(let error)) = result {
                XCTAssertEqual((error as NSError).code, URLError.Code.timedOut.rawValue)
            } else { XCTFail("expected uncertain part timeout") }
            timedOut.fulfill()
        }
        wait(for: [held, timedOut], timeout: 60)
        let resume = try XCTUnwrap(saved)
        let id = try XCTUnwrap(resume.uploadId)
        XCTAssertEqual(resume.nextPartIndex, 1)
        XCTAssertEqual(resume.etags.count, 1)
        XCTAssertNil(socket.registerPartAck(uploadId: id, partNumber: 2) { _ in XCTFail("late ACK escaped") })
        let refused = expectation(description: "same connection cannot reuse uncertain part")
        upload(resume) { result in
            guard case .failure(.network) = result else { return XCTFail("expected reconnect required") }
            refused.fulfill()
        }
        wait(for: [refused], timeout: 30)
        let fresh = expectation(description: "independent upload unaffected")
        upload(BearyMediaResumeState()) { result in
            XCTAssertEqual((try? result.get())?.key, digest)
            fresh.fulfill()
        }
        wait(for: [released, fresh], timeout: 60)

        BearyLANSync.queue.sync {
            client.closeCurrentConnection(reason: "fixture reconnect")
            harness.server.closeCurrentConnection(reason: "fixture reconnect")
        }
        let connected = expectation(description: "new TLS connection")
        client.connect(to: .hostPort(host: .ipv4(IPv4Address.loopback), port: port),
                       psk: psk, peerDeviceId: "server-peer") { result in
            if case .failure = result { XCTFail("reconnect failed") }
            connected.fulfill()
        }
        wait(for: [connected], timeout: 30)
        let replacement = try XCTUnwrap(client.liveConnection())
        XCTAssertFalse(replacement === socket)
        let finished = expectation(description: "checkpoint finishes once")
        finished.assertForOverFulfill = true
        var indices: [Int] = []
        upload(resume, checkpoint: { state in
            XCTAssertEqual(state.uploadId, id)
            indices.append(state.nextPartIndex)
        }) { result in
            XCTAssertEqual((try? result.get())?.key, digest)
            finished.fulfill()
        }
        wait(for: [finished], timeout: 60)
        XCTAssertEqual(indices, [1, 2])
    }
    #endif

    func testLoopbackMediaUploadWithResume() {
        let harness = makeLoopbackHarness(serverEntries: [])
        defer { harness.teardown() }
        // Two parts: just over one 5 MiB part so the cancel lands between parts.
        let partSize = BearyLANConstants.mediaPartBytes
        let fileSize = partSize + 1024
        var fileData = Data(count: fileSize)
        for index in 0..<fileSize {
            fileData[index] = UInt8((index * 7) % 251)
        }
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("lan-test-\(UUID().uuidString).bin")
        try! fileData.write(to: fileURL)
        defer { try? FileManager.default.removeItem(at: fileURL) }

        // First attempt: cancel once the first part is confirmed.
        var cancelAfterFirstPart = false
        var capturedResume: BearyMediaResumeState?
        let cancelExpectation = expectation(description: "first upload cancels")
        var firstError: APIError?
        harness.client.uploadMediaFile(
            fileURL: fileURL, mimeType: "video/mp4", duration: 10,
            width: 1280, height: 720, fileSize: fileSize,
            posterData: Data([0xFF, 0xD8, 0xFF]),
            resume: BearyMediaResumeState(),
            progress: { sent, _ in
                if sent >= Int64(partSize) {
                    cancelAfterFirstPart = true
                }
            },
            onResumeState: { capturedResume = $0 },
            isCancelled: { cancelAfterFirstPart }
        ) { result in
            if case .failure(let error) = result {
                firstError = error
            }
            cancelExpectation.fulfill()
        }
        wait(for: [cancelExpectation], timeout: 60)
        if case .cancelled = firstError {
            // Expected: the cancel path reports .cancelled.
        } else {
            XCTFail("expected the first upload to report .cancelled, got \(String(describing: firstError))")
        }
        guard let resume = capturedResume, resume.nextPartIndex == 1 else {
            XCTFail("expected a resume state at part 2, got \(String(describing: capturedResume))")
            return
        }
        XCTAssertEqual(resume.etags.count, 1)

        // Second attempt: resume from the captured state and finish.
        let resumeExpectation = expectation(description: "resumed upload completes")
        var uploadKey: String?
        harness.client.uploadMediaFile(
            fileURL: fileURL, mimeType: "video/mp4", duration: 10,
            width: 1280, height: 720, fileSize: fileSize,
            posterData: Data([0xFF, 0xD8, 0xFF]),
            resume: resume,
            progress: { _, _ in },
            onResumeState: { _ in },
            isCancelled: { false }
        ) { result in
            if case .success(let success) = result {
                uploadKey = success.key
            }
            resumeExpectation.fulfill()
        }
        wait(for: [resumeExpectation], timeout: 60)
        XCTAssertEqual(uploadKey, BearyCrypto.sha256Hex(fileData))
    }

    // MARK: Loopback pairing handshake

    func testOrdinaryReplicaReferenceDoesNotSerializeEmbeddedSource() throws {
        let original = try XCTUnwrap(BearyLANJSON.decode(Entry.self, from: [
            "id": "synthetic-host", "content": "host", "created_at": 1_800_000_000_000,
            "updated_at": 1_800_000_000_001, "quote_id": "synthetic-source",
            "quote": ["id": "synthetic-source", "content": "nested-synthetic-only",
                      "images": ["nested-synthetic-image"]]
        ]))
        let projection = BearyEntrySyncStore.referenceOnlyLiveReplica(original)
        let wire = try XCTUnwrap(BearyLANJSON.dictionary(from: projection))
        XCTAssertNil(wire["quote"])
        XCTAssertEqual(projection.quoteId, "synthetic-source")
        XCTAssertEqual(original.quote?.content, "nested-synthetic-only")
        let echo = try XCTUnwrap(BearyLANJSON.decode(Entry.self, from: wire))
        XCTAssertEqual(BearyEntrySyncStore.preservingLocalQuoteProjection(echo, local: original).quote?.content,
                       "nested-synthetic-only")
        var newer = echo
        newer.updatedAt = (echo.updatedAt ?? 0) + 1
        newer.quoteId = nil
        XCTAssertNil(BearyEntrySyncStore.preservingLocalQuoteProjection(newer, local: original).quote)
        newer = echo
        newer.content = "changed"
        XCTAssertNil(BearyEntrySyncStore.preservingLocalQuoteProjection(newer, local: original).quote)
    }

    func testLoopbackOrdinaryDiaryQuoteIsReferenceOnly() throws {
        let row = try XCTUnwrap(BearyLANJSON.decode(Entry.self, from: [
            "id": "synthetic-quote-host", "content": "fixture", "created_at": 1_800_000_000_000,
            "quote_id": "synthetic-source", "quote": ["id": "synthetic-source",
                "content": "never transmit", "images": ["synthetic-nested-key"]]
        ]))
        let harness = makeLoopbackHarness(serverEntries: [row])
        defer { harness.teardown() }
        let pageDone = expectation(description: "reference-only live page")
        harness.client.fetchEntries(scope: .timeline, limit: 50, before: nil, beforeId: nil,
            since: nil, sinceId: nil, vis: nil, forceRefresh: false) { result in
            defer { pageDone.fulfill() }
            guard case .success(let page) = result else { return XCTFail("live page unavailable") }
            XCTAssertEqual(page.entries?.first?.quoteId, "synthetic-source")
            XCTAssertNil(page.entries?.first?.quote)
        }
        wait(for: [pageDone], timeout: 30)
        let singleDone = expectation(description: "reference-only live entry")
        harness.client.fetchEntry(id: "synthetic-quote-host") { result in
            defer { singleDone.fulfill() }
            guard case .success(let entry) = result else { return XCTFail("live entry unavailable") }
            XCTAssertEqual(entry.quoteId, "synthetic-source")
            XCTAssertNil(entry.quote)
        }
        wait(for: [singleDone], timeout: 30)
    }

    func testLoopbackPairingHandshake() {
        let displayManager = makeManager(peerId: "display-peer")
        let joinManager = makeManager(peerId: "join-peer")
        // Loopback has no AWDL; with peer-to-peer on, simulator connects
        // stall in .waiting (EADDRNOTAVAIL). Production keeps it on.
        displayManager.peerToPeerEnabled = false
        joinManager.peerToPeerEnabled = false
        let code = displayManager.generateCode()
        guard let session = displayManager.startDisplaying(accountId: testAccountId) else {
            XCTFail("expected a pairing session")
            return
        }
        guard let endpoint = waitForEndpoint(session: session) else {
            XCTFail("pairing listener did not bind")
            return
        }
        var pairedResult: BearyLANPairingResult?
        let pairedExpectation = expectation(description: "display side paired")
        session.onPaired = { result in
            pairedResult = result
            pairedExpectation.fulfill()
        }
        let joinExpectation = expectation(description: "join side paired")
        var joinResult: Result<BearyLANPairingResult, BearyLANPairingError>?
        joinManager.join(code: code.code, endpoint: endpoint, accountId: testAccountId) { result in
            joinResult = result
            joinExpectation.fulfill()
        }
        wait(for: [joinExpectation, pairedExpectation], timeout: 30)
        if case .success(let result) = joinResult {
            XCTAssertEqual(result.peerDeviceId, "display-peer")
            XCTAssertTrue(result.awaitingSyncConfirmation)
        } else {
            XCTFail("expected the join to succeed, got \(String(describing: joinResult))")
        }
        XCTAssertEqual(pairedResult?.peerDeviceId, "join-peer")
        XCTAssertTrue(pairedResult?.awaitingSyncConfirmation ?? false)
        // Both sides stored the pairing; the code is consumed.
        XCTAssertTrue(displayManager.isPairingValid(
            accountId: testAccountId, peerDeviceId: "join-peer", peerAccountId: testAccountId
        ))
        XCTAssertTrue(joinManager.isPairingValid(
            accountId: testAccountId, peerDeviceId: "display-peer", peerAccountId: testAccountId
        ))
        XCTAssertNil(displayManager.currentCode)
        // Pairing alone never confirms the first sync.
        XCTAssertFalse(displayManager.isFirstSyncConfirmed(peerDeviceId: "join-peer"))
        XCTAssertFalse(joinManager.isFirstSyncConfirmed(peerDeviceId: "display-peer"))
    }

    func testLoopbackWrongCodeFailsHandshake() {
        let displayManager = makeManager(peerId: "display-peer-2")
        let joinManager = makeManager(peerId: "join-peer-2")
        displayManager.peerToPeerEnabled = false
        joinManager.peerToPeerEnabled = false
        _ = displayManager.generateCode()
        if displayManager.currentCode?.code == "000000" {
            _ = displayManager.generateCode()
        }
        guard let session = displayManager.startDisplaying(accountId: testAccountId) else {
            XCTFail("expected a pairing session")
            return
        }
        guard let endpoint = waitForEndpoint(session: session) else {
            XCTFail("pairing listener did not bind")
            return
        }
        let joinExpectation = expectation(description: "wrong-code join fails")
        var joinError: BearyLANPairingError?
        joinManager.join(code: "000000", endpoint: endpoint, accountId: testAccountId) { result in
            if case .failure(let error) = result {
                joinError = error
            }
            joinExpectation.fulfill()
        }
        wait(for: [joinExpectation], timeout: 30)
        XCTAssertNotNil(joinError)
        // The display side counted the failed attempt (poll: the
        // confirmation failure is observed asynchronously).
        let counted = poll(timeout: 10) { displayManager.pairingFailureCount == 1 }
        XCTAssertTrue(counted, "expected the display side to count one failure")
        XCTAssertNotNil(displayManager.currentCode, "one failure must not void the code")
    }

    // MARK: - Harness

    /// Probe: can this test host write the keychain at all? Same service,
    /// class and accessibility as the pairing store, throwaway account.
    private static func keychainAvailableForTests() -> Bool {
        let probe = "beary.lan.probe." + UUID().uuidString
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.teddyhn.beary.account-vault",
            kSecAttrAccount as String: probe,
            kSecValueData as String: Data([1]),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        guard SecItemAdd(query as CFDictionary, nil) == errSecSuccess else { return false }
        SecItemDelete(query as CFDictionary)
        return true
    }

    private func makeManager(peerId: String, store: BearyLANPairingPSKStore? = nil) -> BearyLANPairingManager {
        return BearyLANPairingManager(
            store: store ?? BearyLANTestPSKStore(),
            localPeerID: peerId, localDeviceName: peerId
        )
    }

    private struct LoopbackHarness {
        let server: BearyLANSync
        let client: BearyLANSync
        let serverPeer: BearyLANTestPeerServer

        func teardown() {
            server.stop()
            client.stop()
        }
    }

    private func makeLoopbackHarness(serverEntries: [Entry], psk: Data = BearyLANPairingManager.generatePSK()) -> LoopbackHarness {
        loopbackScope = BearyLANLoopbackScope(accountId: testAccountId)
        let serverManager = makeManager(peerId: "server-peer")
        let clientManager = makeManager(peerId: "client-peer")
        _ = serverManager.savePairing(
            accountId: testAccountId, peerDeviceId: "client-peer",
            peerDeviceName: "Client", peerAccountId: testAccountId, psk: psk
        )
        _ = clientManager.savePairing(
            accountId: testAccountId, peerDeviceId: "server-peer",
            peerDeviceName: "Server", peerAccountId: testAccountId, psk: psk
        )
        let serverPeer = BearyLANTestPeerServer(entries: serverEntries)
        let server = BearyLANSync(
            accountId: testAccountId, peerServer: serverPeer, pairingManager: serverManager
        )
        let client = BearyLANSync(
            accountId: testAccountId,
            peerServer: BearyLANTestPeerServer(entries: []),
            pairingManager: clientManager
        )
        // Loopback has no AWDL; see peerToPeerEnabled.
        server.peerToPeerEnabled = false
        client.peerToPeerEnabled = false
        server.startListenerOnly()
        guard let port = pollPort(of: server) else {
            XCTFail("server listener did not bind")
            return LoopbackHarness(server: server, client: client, serverPeer: serverPeer)
        }
        let connectExpectation = expectation(description: "loopback connect")
        var connectError: APIError?
        client.connect(
            to: .hostPort(host: .ipv4(IPv4Address.loopback), port: port),
            psk: psk, peerDeviceId: "server-peer"
        ) { result in
            if case .failure(let error) = result {
                connectError = error
            }
            connectExpectation.fulfill()
        }
        // Loopback TLS connect can stall past 10s on a loaded CI runner.
        wait(for: [connectExpectation], timeout: 30)
        XCTAssertNil(connectError, "loopback connect failed: \(String(describing: connectError))")
        XCTAssertTrue(client.isAvailable)
        return LoopbackHarness(server: server, client: client, serverPeer: serverPeer)
    }

    private func pollPort(of sync: BearyLANSync, timeout: TimeInterval = 10) -> NWEndpoint.Port? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let port = sync.listeningPort {
                return port
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return nil
    }

    private func waitForEndpoint(session: BearyLANPairingSession, timeout: TimeInterval = 10) -> NWEndpoint? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let endpoint = session.listeningEndpoint {
                return endpoint
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return nil
    }

    private func poll(timeout: TimeInterval, condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return condition()
    }
}

// MARK: - Settings piece tests (piece 3)

/// Fake LAN session: records start/stop, controllable availability.
final class BearyLANTestSyncSession: BearyLANSyncSessioning {
    var startedAccountIds: [Int] = []
    var stopCount = 0
    var isAvailable = false
    var onAvailabilityChanged: ((Bool) -> Void)?
    var onPeerConnected: ((BearyLANSync.PeerInfo) -> Void)?
    var onPeerDisconnected: ((String) -> Void)?

    func start(accountId: Int) {
        startedAccountIds.append(accountId)
    }

    func stop() {
        stopCount += 1
    }
}

/// Fake pairing browser: answers start() with canned endpoints, synchronously.
final class BearyLANTestPairingBrowser: BearyLANPairingBrowsing {
    var onEndpointsChanged: (([BearyLANPairingEndpoint]) -> Void)?
    var startCount = 0
    var stopCount = 0
    var cannedEndpoints: [BearyLANPairingEndpoint] = []

    func start() {
        startCount += 1
        onEndpointsChanged?(cannedEndpoints)
    }

    func stop() {
        stopCount += 1
    }
}

final class BearyLANSyncSettingsTests: XCTestCase {

    private let testAccountId = 987654321
    private let suiteName = "test.beary.lan.sync.status"

    private var store: BearyLANSyncStatusStore!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        store = BearyLANSyncStatusStore(defaults: defaults)
        SessionManager.shared.currentUser = nil
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        SessionManager.shared.currentUser = nil
        super.tearDown()
    }

    private func makeManager(peerId: String) -> BearyLANPairingManager {
        let manager = BearyLANPairingManager(
            store: BearyLANTestPSKStore(),
            localPeerID: peerId, localDeviceName: peerId
        )
        manager.peerToPeerEnabled = false
        return manager
    }

    private func makeViewModel(
        manager: BearyLANPairingManager,
        session: BearyLANTestSyncSession = BearyLANTestSyncSession(),
        browser: BearyLANTestPairingBrowser = BearyLANTestPairingBrowser(),
        joinRunner: BearyLANJoinRunner? = nil
    ) -> BearyLANSyncViewModel {
        BearyLANSyncViewModel(
            accountId: testAccountId,
            pairingManager: manager,
            session: session,
            statusStore: store,
            browserFactory: { browser },
            joinRunner: joinRunner
        )
    }

    private func savePairing(
        manager: BearyLANPairingManager,
        peerDeviceId: String,
        peerDeviceName: String = "Test iPad"
    ) {
        _ = manager.savePairing(
            accountId: testAccountId, peerDeviceId: peerDeviceId,
            peerDeviceName: peerDeviceName, peerAccountId: testAccountId,
            psk: BearyLANPairingManager.generatePSK()
        )
    }

    // MARK: - Status store

    func testStatusStoreRoundTripPerPeer() {
        let first = Date(timeIntervalSince1970: 1_700_000_000)
        let second = Date(timeIntervalSince1970: 1_700_000_600)
        store.noteSyncCompleted(accountId: testAccountId, peerDeviceId: "peer-a", date: first)
        store.noteSyncCompleted(accountId: testAccountId, peerDeviceId: "peer-b", date: second)
        XCTAssertEqual(store.lastSyncDate(accountId: testAccountId, peerDeviceId: "peer-a"), first)
        XCTAssertEqual(store.lastSyncDate(accountId: testAccountId, peerDeviceId: "peer-b"), second)
        XCTAssertEqual(store.lastLANSyncDate(accountId: testAccountId), second)
        XCTAssertNil(store.lastSyncDate(accountId: testAccountId, peerDeviceId: "peer-missing"))
        XCTAssertNil(store.lastFailureDate(accountId: testAccountId, peerDeviceId: "peer-a"))
    }

    func testStatusStoreFailureAndClear() {
        let failureDate = Date(timeIntervalSince1970: 1_700_000_100)
        store.noteSyncFailed(accountId: testAccountId, peerDeviceId: "peer-a", date: failureDate)
        XCTAssertEqual(store.lastFailureDate(accountId: testAccountId, peerDeviceId: "peer-a"), failureDate)
        // A failure does not fake a sync.
        XCTAssertNil(store.lastSyncDate(accountId: testAccountId, peerDeviceId: "peer-a"))
        XCTAssertNil(store.lastLANSyncDate(accountId: testAccountId))
        store.noteSyncCompleted(accountId: testAccountId, peerDeviceId: "peer-a")
        store.clear(accountId: testAccountId, peerDeviceId: "peer-a")
        XCTAssertNil(store.lastSyncDate(accountId: testAccountId, peerDeviceId: "peer-a"))
        XCTAssertNil(store.lastFailureDate(accountId: testAccountId, peerDeviceId: "peer-a"))
    }

    // MARK: - Status text (test bundle has no catalog: NSLocalizedString
    // returns the key itself, so assertions pin the key chosen per branch)

    func testStatusTextNeverSynced() {
        XCTAssertEqual(BearyLANSyncStatusText.neverSynced(), "settings.lan_sync.never_synced")
    }

    func testStatusTextSyncingDetail() {
        XCTAssertEqual(
            BearyLANSyncStatusText.syncingDetail(progress: nil),
            "settings.lan_sync.syncing"
        )
        XCTAssertEqual(
            BearyLANSyncStatusText.syncingDetail(progress: 0.42),
            "settings.lan_sync.syncing_progress"
        )
    }

    func testStatusTextDeviceDetail() {
        XCTAssertEqual(
            BearyLANSyncStatusText.deviceDetail(online: true, lastSync: "Dec 7, 10:00 AM"),
            "settings.lan_sync.device_online_last_sync"
        )
        XCTAssertEqual(
            BearyLANSyncStatusText.deviceDetail(online: true, lastSync: nil),
            "settings.lan_sync.device_online_never"
        )
        XCTAssertEqual(
            BearyLANSyncStatusText.deviceDetail(online: false, lastSync: "Dec 7, 10:00 AM"),
            "settings.lan_sync.device_offline_last_sync"
        )
        XCTAssertEqual(
            BearyLANSyncStatusText.deviceDetail(online: false, lastSync: nil),
            "settings.lan_sync.device_offline_never"
        )
    }

    func testPairingEndpointDeviceNameFromServiceName() {
        let service = BearyLANPairingEndpoint(
            endpoint: .service(name: "Li iPhone", type: "_beary-pair._tcp", domain: "local.", interface: nil)
        )
        XCTAssertEqual(service.deviceName, "Li iPhone")
        let hostPort = BearyLANPairingEndpoint(
            endpoint: .hostPort(host: .ipv4(IPv4Address.loopback), port: 12345)
        )
        XCTAssertNil(hostPort.deviceName)
    }

    // MARK: - Switch

    func testApplyEnabledChangeStartsAndStopsSession() {
        let session = BearyLANTestSyncSession()
        let viewModel = makeViewModel(manager: makeManager(peerId: "switch-peer"), session: session)
        viewModel.applyEnabledChange(isOn: true)
        XCTAssertEqual(session.startedAccountIds, [testAccountId])
        viewModel.applyEnabledChange(isOn: false)
        XCTAssertEqual(session.stopCount, 1)
    }

    func testGuestViewModelStartsSessionWithGuestAccountId() {
        let session = BearyLANTestSyncSession()
        let viewModel = BearyLANSyncViewModel(
            accountId: nil,
            pairingManager: makeManager(peerId: "guest-peer"),
            session: session,
            statusStore: store
        )
        XCTAssertTrue(viewModel.pairedDevices.isEmpty)
        viewModel.applyEnabledChange(isOn: true)
        XCTAssertEqual(session.startedAccountIds, [BearyGuestLANIdentity.accountId])
        viewModel.applyEnabledChange(isOn: false)
        XCTAssertEqual(session.stopCount, 1)
    }

    // MARK: - Display side

    func testStartDisplayingShowsSixDigitCode() {
        let viewModel = makeViewModel(manager: makeManager(peerId: "display-peer"))
        viewModel.startDisplaying()
        guard case .showingCode(let code, let failures) = viewModel.flow else {
            XCTFail("expected showingCode, got \(viewModel.flow)")
            return
        }
        XCTAssertEqual(code.count, 6)
        XCTAssertTrue(code.allSatisfy { $0.isNumber })
        XCTAssertTrue(BearyLANPairingPolicy.isWellFormedCode(code))
        XCTAssertEqual(failures, 0)
        viewModel.cancelDisplaying()
        XCTAssertEqual(viewModel.flow, .idle)
    }

    func testDisplayFailureCountSurfacesAndVoidsAfterFive() {
        let manager = makeManager(peerId: "display-peer-2")
        let viewModel = makeViewModel(manager: manager)
        viewModel.startDisplaying()
        for _ in 1..<BearyLANPairingPolicy.maxFailedAttempts {
            _ = manager.recordFailedHandshake()
        }
        guard case .showingCode(_, let failures) = viewModel.flow else {
            XCTFail("expected showingCode after 4 failures, got \(viewModel.flow)")
            return
        }
        XCTAssertEqual(failures, BearyLANPairingPolicy.maxFailedAttempts - 1)
        XCTAssertNotNil(manager.currentCode)
        _ = manager.recordFailedHandshake()
        XCTAssertEqual(viewModel.flow, .codeVoided)
        XCTAssertNil(manager.currentCode)
    }

    // MARK: - Join side

    func testStartJoiningFindsOneEndpointAndAutoSelectsIt() {
        let browser = BearyLANTestPairingBrowser()
        browser.cannedEndpoints = [
            BearyLANPairingEndpoint(
                endpoint: .service(name: "Display iPhone", type: "_beary-pair._tcp", domain: "local.", interface: nil)
            ),
        ]
        let viewModel = makeViewModel(manager: makeManager(peerId: "join-peer"), browser: browser)
        viewModel.startJoining()
        guard case .enteringCode(let endpoints) = viewModel.flow else {
            XCTFail("expected enteringCode, got \(viewModel.flow)")
            return
        }
        XCTAssertEqual(endpoints.count, 1)
        XCTAssertEqual(viewModel.selectedJoinEndpoint, endpoints[0])
        XCTAssertEqual(browser.startCount, 1)
        viewModel.cancelJoining()
        XCTAssertEqual(viewModel.flow, .idle)
        XCTAssertEqual(browser.stopCount, 1)
    }

    func testStartJoiningWithNoEndpointsStaysBrowsing() {
        let viewModel = makeViewModel(manager: makeManager(peerId: "join-peer-2"))
        viewModel.startJoining()
        XCTAssertEqual(viewModel.flow, .browsingJoin)
        viewModel.cancelJoining()
        XCTAssertEqual(viewModel.flow, .idle)
    }

    func testJoinMalformedCodeFailsWithoutConnecting() {
        let browser = BearyLANTestPairingBrowser()
        browser.cannedEndpoints = [
            BearyLANPairingEndpoint(
                endpoint: .service(name: "Display iPhone", type: "_beary-pair._tcp", domain: "local.", interface: nil)
            ),
        ]
        var joinCalls = 0
        let viewModel = makeViewModel(
            manager: makeManager(peerId: "join-peer-3"),
            browser: browser,
            joinRunner: { _, _, _, _ in joinCalls += 1 }
        )
        viewModel.startJoining()
        for malformed in ["12ab", "１２３４５６", "١٢٣٤٥٦", "¹²³⁴⁵⁶"] {
            viewModel.join(code: malformed)
            XCTAssertEqual(viewModel.flow, .failed(.malformedCode))
            XCTAssertEqual(joinCalls, 0)
        }
    }

    func testJoinSuccessPairsAndListsDevice() {
        let manager = makeManager(peerId: "join-peer-4")
        let browser = BearyLANTestPairingBrowser()
        browser.cannedEndpoints = [
            BearyLANPairingEndpoint(
                endpoint: .service(name: "Display iPhone", type: "_beary-pair._tcp", domain: "local.", interface: nil)
            ),
        ]
        let runner: BearyLANJoinRunner = { _, _, accountId, completion in
            _ = manager.savePairing(
                accountId: accountId, peerDeviceId: "display-peer",
                peerDeviceName: "Display iPhone", peerAccountId: accountId,
                psk: BearyLANPairingManager.generatePSK()
            )
            completion(.success(BearyLANPairingResult(
                peerDeviceId: "display-peer",
                peerDeviceName: "Display iPhone",
                peerAccountId: accountId
            )))
        }
        let viewModel = makeViewModel(manager: manager, browser: browser, joinRunner: runner)
        viewModel.startJoining()
        viewModel.join(code: "123456")
        guard case .paired(let deviceName) = viewModel.flow else {
            XCTFail("expected paired, got \(viewModel.flow)")
            return
        }
        XCTAssertEqual(deviceName, "Display iPhone")
        XCTAssertEqual(viewModel.pairedDevices.map { $0.peerDeviceId }, ["display-peer"])
    }

    func testGuestJoinPassesGuestAccountId() {
        let manager = makeManager(peerId: "guest-peer-2")
        let browser = BearyLANTestPairingBrowser()
        browser.cannedEndpoints = [
            BearyLANPairingEndpoint(
                endpoint: .service(name: "Display iPhone", type: "_beary-pair._tcp", domain: "local.", interface: nil)
            ),
        ]
        var seenAccountId: Int?
        let runner: BearyLANJoinRunner = { _, _, accountId, completion in
            seenAccountId = accountId
            _ = manager.savePairing(
                accountId: accountId, peerDeviceId: "display-peer",
                peerDeviceName: "Display iPhone", peerAccountId: accountId,
                psk: BearyLANPairingManager.generatePSK()
            )
            completion(.success(BearyLANPairingResult(
                peerDeviceId: "display-peer",
                peerDeviceName: "Display iPhone",
                peerAccountId: accountId
            )))
        }
        let viewModel = BearyLANSyncViewModel(
            accountId: nil,
            pairingManager: manager,
            session: BearyLANTestSyncSession(),
            statusStore: store,
            browserFactory: { browser },
            joinRunner: runner
        )
        viewModel.startJoining()
        viewModel.join(code: "123456")
        XCTAssertEqual(seenAccountId, BearyGuestLANIdentity.accountId)
        guard case .paired(let deviceName) = viewModel.flow else {
            XCTFail("expected paired, got \(viewModel.flow)")
            return
        }
        XCTAssertEqual(deviceName, "Display iPhone")
        XCTAssertEqual(viewModel.pairedDevices.map { $0.peerDeviceId }, ["display-peer"])
    }

    func testJoinFailureReportsHandshakeFailed() {
        let browser = BearyLANTestPairingBrowser()
        browser.cannedEndpoints = [
            BearyLANPairingEndpoint(
                endpoint: .service(name: "Display iPhone", type: "_beary-pair._tcp", domain: "local.", interface: nil)
            ),
        ]
        let runner: BearyLANJoinRunner = { _, _, _, completion in
            completion(.failure(.handshakeFailed))
        }
        let viewModel = makeViewModel(
            manager: makeManager(peerId: "join-peer-5"),
            browser: browser,
            joinRunner: runner
        )
        viewModel.startJoining()
        viewModel.join(code: "123456")
        XCTAssertEqual(viewModel.flow, .failed(.handshakeFailed))
        XCTAssertTrue(viewModel.pairedDevices.isEmpty)
    }

    func testCancelledJoinCannotCommitPairingOrCancelReplacement() {
        let manager = makeManager(peerId: "cancelled-join")
        let attempt = BearyLANJoinAttempt()
        attempt.cancel()
        var cancellationCount = 0
        attempt.installCancellation { cancellationCount += 1 }
        XCTAssertEqual(cancellationCount, 1)
        XCTAssertFalse(attempt.commit {
            XCTFail("cancelled attempt reached durable save")
            return manager.savePairing(accountId: testAccountId, peerDeviceId: "old-peer",
                peerDeviceName: nil, peerAccountId: testAccountId,
                psk: BearyLANPairingManager.generatePSK())
        })
        XCTAssertFalse(manager.isPairingValid(accountId: testAccountId, peerDeviceId: "old-peer", peerAccountId: testAccountId))
        let replacement = BearyLANJoinAttempt()
        XCTAssertTrue(replacement.commit {
            manager.savePairing(accountId: testAccountId, peerDeviceId: "new-peer",
                peerDeviceName: nil, peerAccountId: testAccountId,
                psk: BearyLANPairingManager.generatePSK())
        })
        replacement.cancel()
        XCTAssertFalse(replacement.commit { XCTFail("committed twice"); return true })
        XCTAssertTrue(manager.isPairingValid(accountId: testAccountId, peerDeviceId: "new-peer", peerAccountId: testAccountId))
    }

    func testLateCancelledJoinResultCannotReplaceNewFlow() {
        let browser = BearyLANTestPairingBrowser()
        let endpoint = BearyLANPairingEndpoint(endpoint: .service(
            name: "Synthetic device", type: "_beary-pair._tcp", domain: "local.", interface: nil))
        browser.cannedEndpoints = [endpoint]
        var completions: [(Result<BearyLANPairingResult, BearyLANPairingError>) -> Void] = []
        let viewModel = makeViewModel(manager: makeManager(peerId: "stale-flow"),
            browser: browser, joinRunner: { _, _, _, completion in completions.append(completion) })
        viewModel.startJoining()
        viewModel.join(code: "123456")
        XCTAssertEqual(completions.count, 1)
        viewModel.cancelJoining()
        completions[0](.failure(.timeout))
        XCTAssertEqual(viewModel.flow, .idle)
        viewModel.startJoining()
        viewModel.join(code: "654321")
        XCTAssertEqual(completions.count, 2)
        completions[0](.success(BearyLANPairingResult(peerDeviceId: "old-peer",
            peerDeviceName: "Old", peerAccountId: testAccountId)))
        XCTAssertEqual(viewModel.flow, .joining(endpoint: endpoint))
        completions[1](.success(BearyLANPairingResult(peerDeviceId: "new-peer",
            peerDeviceName: "New", peerAccountId: testAccountId)))
        XCTAssertEqual(viewModel.flow, .paired(deviceName: "New"))
    }

    func testJoinRetryAfterFailureInSameSheet() {
        let browser = BearyLANTestPairingBrowser()
        browser.cannedEndpoints = [
            BearyLANPairingEndpoint(
                endpoint: .service(name: "Display iPhone", type: "_beary-pair._tcp", domain: "local.", interface: nil)
            ),
        ]
        var attempts = 0
        let manager = makeManager(peerId: "join-peer-retry")
        let runner: BearyLANJoinRunner = { _, _, accountId, completion in
            attempts += 1
            if attempts == 1 {
                completion(.failure(.handshakeFailed))
            } else {
                _ = manager.savePairing(
                    accountId: accountId, peerDeviceId: "display-peer",
                    peerDeviceName: "Display iPhone", peerAccountId: accountId,
                    psk: BearyLANPairingManager.generatePSK()
                )
                completion(.success(BearyLANPairingResult(
                    peerDeviceId: "display-peer",
                    peerDeviceName: "Display iPhone",
                    peerAccountId: accountId
                )))
            }
        }
        let viewModel = makeViewModel(manager: manager, browser: browser, joinRunner: runner)
        viewModel.startJoining()
        viewModel.join(code: "123456")
        XCTAssertEqual(viewModel.flow, .failed(.handshakeFailed))
        // 同一 sheet 内改码重试：失败态须能再跑，不用关页重开。
        viewModel.join(code: "654321")
        XCTAssertEqual(attempts, 2)
        guard case .paired = viewModel.flow else {
            XCTFail("expected paired after retry, got \(viewModel.flow)")
            return
        }
    }

    func testStartJoiningAfterPairedResetsTerminalFlow() {
        let browser = BearyLANTestPairingBrowser()
        browser.cannedEndpoints = [
            BearyLANPairingEndpoint(
                endpoint: .service(name: "Display iPhone", type: "_beary-pair._tcp", domain: "local.", interface: nil)
            ),
        ]
        let manager = makeManager(peerId: "join-peer-again")
        let runner: BearyLANJoinRunner = { _, _, accountId, completion in
            _ = manager.savePairing(
                accountId: accountId, peerDeviceId: "display-peer",
                peerDeviceName: "Display iPhone", peerAccountId: accountId,
                psk: BearyLANPairingManager.generatePSK()
            )
            completion(.success(BearyLANPairingResult(
                peerDeviceId: "display-peer",
                peerDeviceName: "Display iPhone",
                peerAccountId: accountId
            )))
        }
        let viewModel = makeViewModel(manager: manager, browser: browser, joinRunner: runner)
        viewModel.startJoining()
        viewModel.join(code: "123456")
        guard case .paired = viewModel.flow else {
            XCTFail("expected paired, got \(viewModel.flow)")
            return
        }
        // 同页再配一台：终态自动复位，不被 idle guard 静默挡下。
        viewModel.startJoining()
        guard case .enteringCode = viewModel.flow else {
            XCTFail("expected enteringCode on second pairing, got \(viewModel.flow)")
            return
        }
        viewModel.cancelJoining()
    }

    // MARK: - Unpair

    func testUnpairRemovesDeviceAndClearsStatus() {
        let manager = makeManager(peerId: "unpair-peer")
        savePairing(manager: manager, peerDeviceId: "peer-a")
        store.noteSyncCompleted(accountId: testAccountId, peerDeviceId: "peer-a")
        let viewModel = makeViewModel(manager: manager)
        XCTAssertEqual(viewModel.pairedDevices.count, 1)
        XCTAssertNotNil(store.lastSyncDate(accountId: testAccountId, peerDeviceId: "peer-a"))
        viewModel.unpair(peerDeviceId: "peer-a")
        XCTAssertTrue(viewModel.pairedDevices.isEmpty)
        XCTAssertNil(store.lastSyncDate(accountId: testAccountId, peerDeviceId: "peer-a"))
        XCTAssertNil(store.lastLANSyncDate(accountId: testAccountId))
    }

}

/// No listener, network start, pairing or account state.
final class BearyLANPartAckTests: XCTestCase {
    func testPartExpiryIsTokenAndSocketScoped() throws {
        let socket = NWConnection(host: "127.0.0.1", port: 9, using: .tcp)
        let connection = BearyLANConnection(nwConnection: socket, isServer: false)
        defer { connection.close() }
        let old = try XCTUnwrap(connection.registerPartAttempt(uploadId: "one", partNumber: 1) { _ in XCTFail() })
        old.discard()
        let live = try XCTUnwrap(connection.registerPartAttempt(uploadId: "one", partNumber: 1) { _ in XCTFail() })
        old.expire()
        XCTAssertFalse(connection.partRetired(uploadId: "one", partNumber: 1))
        live.expire()
        XCTAssertNil(connection.registerPartAck(uploadId: "one", partNumber: 1) { _ in XCTFail() })
        let other = try XCTUnwrap(connection.registerPartAck(uploadId: "one", partNumber: 2) { _ in XCTFail() })
        other()
    }

    func testRejectedMediaSubmissionSettlesOnceAndCannotCancelReplacement() throws {
        let socket = NWConnection(host: "127.0.0.1", port: 9, using: .tcp)
        let connection = BearyLANConnection(nwConnection: socket, isServer: false)
        var failures = 0
        let attempt = try XCTUnwrap(connection.registerPartAttempt(uploadId: "fixture", partNumber: 1) { result in
            guard case .failure(.cancelled) = result else { return XCTFail("unexpected ACK") }
            failures += 1
        })
        let header = BearyLANMediaPartHeader(uploadId: "fixture", partNumber: 1, offset: 0, length: 1, sha256: "fixture")
        connection.sendMediaPart(header: header, bytes: Data([1]), admission: .init(attempt: { _, _ in false })) { sent in
            XCTAssertFalse(sent)
            attempt.reject()
        }
        XCTAssertEqual(failures, 1)
        let replacement = try XCTUnwrap(connection.registerPartAttempt(uploadId: "fixture", partNumber: 1) { _ in
            XCTFail("stale rejection")
        })
        attempt.reject()
        XCTAssertNil(connection.registerPartAck(uploadId: "fixture", partNumber: 1) { _ in })
        replacement.discard()
        XCTAssertEqual(failures, 1)
    }

    func testAssignmentCompletionRequiresCurrentPersistedCursor() {
        for stage in 0...3 {
            var current = stage != 0
            var results = [Bool]()
            BearyBookSync.finishAssignmentPush(isCurrent: { current }, persist: {
                XCTAssertNotEqual(stage, 0)
                if stage == 2 { current = false }
                return stage != 1
            }, completion: { results.append($0) })
            XCTAssertEqual(results, [stage == 3])
        }
    }

    func testOldTimeoutCannotRemoveRetryAndCloseSettlesOnlyLiveWaiter() throws {
        let socket = NWConnection(host: "127.0.0.1", port: 9, using: .tcp)
        let connection = BearyLANConnection(nwConnection: socket, isServer: false)
        let discard = try XCTUnwrap(connection.registerPartAck(uploadId: "fixture", partNumber: 1) { _ in
            XCTFail("expired waiter fired")
        })
        XCTAssertNil(connection.registerPartAck(uploadId: "fixture", partNumber: 1) { _ in
            XCTFail("duplicate replaced the active waiter")
        })
        discard()

        var cancellations = 0
        let discardRetry = try XCTUnwrap(connection.registerPartAck(uploadId: "fixture", partNumber: 1) { result in
            guard case .failure(.cancelled) = result else {
                XCTFail("expected cancellation")
                return
            }
            cancellations += 1
        })
        discard()
        connection.close()
        connection.close()
        discardRetry()
        XCTAssertEqual(cancellations, 1)
        XCTAssertNil(connection.registerPartAck(uploadId: "fixture", partNumber: 1) { _ in
            XCTFail("registered after close")
        })
    }
}
