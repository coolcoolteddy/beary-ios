import Network
import Security
import XCTest

// ===== LAN sync piece 1 tests =====
//
// Covers, without any real device:
//   - pairing crypto: PSK generation, code-derived PSK, code expiry,
//     one-time use, the 5-attempt lockout, failure backoff, surfaced failure
//     counts, Keychain round-trip, account-switch invalidation, unpair;
//   - frame codec: JSON + media-part encode/decode, partial delivery,
//     several frames in one chunk;
//   - loopback: a real NWListener + NWConnection on localhost carrying a
//     full fetchEntries round-trip into the real merge path
//     (BearyEntrySyncStore.mergeDayPage), a publish round-trip, a chunked
//     media upload with a mid-upload cancel + resume, and both pairing
//     handshake directions (good code and wrong code).
//
// Discovery (Bonjour browsing) and AWDL speed are NOT covered here: they
// need two real devices and run under the spike-1 instrumentation instead.
// Tests use fixed test account ids and purge the sync stores in setUp /
// tearDown; they never touch a real account bucket.

// MARK: - Test doubles

/// In-memory pairing store (substitutes for the Keychain in tests).
final class BearyLANTestPSKStore: BearyLANPairingPSKStore {
    private var records: [String: BearyLANPairedDevice] = [:]
    private let lock = NSLock()

    private func key(accountId: Int, peerDeviceId: String) -> String {
        return "\(accountId)/\(peerDeviceId)"
    }

    @discardableResult
    func save(_ device: BearyLANPairedDevice) -> Bool {
        lock.lock()
        records[key(accountId: device.accountId, peerDeviceId: device.peerDeviceId)] = device
        lock.unlock()
        return true
    }

    func load(accountId: Int, peerDeviceId: String) -> BearyLANPairedDevice? {
        lock.lock()
        defer { lock.unlock() }
        return records[key(accountId: accountId, peerDeviceId: peerDeviceId)]
    }

    func loadAll(accountId: Int) -> [BearyLANPairedDevice] {
        lock.lock()
        defer { lock.unlock() }
        return records.values.filter { $0.accountId == accountId }
            .sorted { $0.pairedAtMs < $1.pairedAtMs }
    }

    @discardableResult
    func remove(accountId: Int, peerDeviceId: String) -> Bool {
        lock.lock()
        let removed = records.removeValue(forKey: key(accountId: accountId, peerDeviceId: peerDeviceId)) != nil
        lock.unlock()
        return removed
    }
}

/// In-memory peer server: serves canned entries, records publishes.
final class BearyLANTestPeerServer: BearyLANPeerServing {
    var entries: [Entry]
    var publishedBodies: [[String: Any]] = []
    var deletedIds: [String] = []
    private let lock = NSLock()

    init(entries: [Entry] = []) {
        self.entries = entries
    }

    func serveFetchEntries(
        scope: BearyAPI.Scope, limit: Int, before: Int?, beforeId: String?,
        completion: @escaping (Result<EntryList, APIError>) -> Void
    ) {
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
            from: ["id": "lan-test-\(count)", "publish_at": Int(Date().timeIntervalSince1970 * 1000)]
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

    func servePurgeTrash(id: String, completion: @escaping (Result<Void, APIError>) -> Void) {
        completion(.success(()))
    }
}

// MARK: - Tests

final class BearyLANSyncTests: XCTestCase {

    private let testAccountId = 987654321
    private let otherAccountId = 987654322

    private var keychainPeerId: String?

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

    func testPairingPSKDerivationIsDeterministicAndCodeSensitive() {
        let derived = BearyLANPairingManager.derivePairingPSK(code: "123456")
        XCTAssertEqual(derived, BearyLANPairingManager.derivePairingPSK(code: "123456"))
        XCTAssertEqual(derived.count, BearyLANPairingConstants.pskByteCount)
        XCTAssertNotEqual(derived, BearyLANPairingManager.derivePairingPSK(code: "123457"))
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
        XCTAssertNil(store.load(accountId: otherAccountId, peerDeviceId: peerId))
        XCTAssertTrue(store.remove(accountId: testAccountId, peerDeviceId: peerId))
        XCTAssertNil(store.load(accountId: testAccountId, peerDeviceId: peerId))
        keychainPeerId = nil
    }

    func testAccountSwitchInvalidatesPairing() {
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
        // The peer switched accounts after pairing: the pairing is invalid
        // and must be redone, even though the PSK is unchanged.
        XCTAssertFalse(manager.isPairingValid(
            accountId: testAccountId, peerDeviceId: "other-peer", peerAccountId: otherAccountId
        ))
        XCTAssertFalse(manager.isPairingValid(
            accountId: otherAccountId, peerDeviceId: "other-peer", peerAccountId: testAccountId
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

    // MARK: Loopback sync round-trip

    func testLoopbackFetchEntriesIntoRealMergePath() {
        let dayMs = 1735660800000
        let entries = [
            BearySyncTestHelpers.makeEntry(id: "lan-e1", createdAtMs: dayMs),
            BearySyncTestHelpers.makeEntry(id: "lan-e2", createdAtMs: dayMs + 60000),
        ]
        let harness = makeLoopbackHarness(serverEntries: entries)
        defer { harness.teardown() }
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
            temperature: nil, liveVideos: nil, visibility: "private", tags: ["lan"],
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
        // The display side counted the failed attempt (poll: the TLS failure
        // is observed asynchronously on the listener).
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

    private func makeLoopbackHarness(serverEntries: [Entry]) -> LoopbackHarness {
        let psk = BearyLANPairingManager.generatePSK()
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
