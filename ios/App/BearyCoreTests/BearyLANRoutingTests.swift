
import Network
import XCTest

// ===== LAN sync piece 2 tests: routing + id mapping =====
//
// Covers, on loopback only:
//   - transport selection: server first (2026-12-08: iCloud dropped,
//     server sync on) — cloud whenever the server is reachable; LAN
//     only as the offline fallback, still needing both a connected peer
//     AND a confirmed first sync;
//   - the lan-<uuid> id rule: deterministic in the client_req (same publish
//     -> same lan id on every peer), recorded at publish time on both sides,
//     rewritten to the cloud id once reconciled, unknown lan ids pass through;
//   - a full LAN kick through the real BearyEntrySync loop (override
//     transport): day files land, both legs write complete markers, and
//     lastCombinedSyncDate — the marker the cloud dedup shares — is set;
//   - unpair bumps the LAN epoch (in-flight LAN rounds die);
//   - first-sync confirmation survives a manager restart (persisted), and
//     unpair clears it.
//
// The BGContinuedProcessingTask probe is NOT unit-tested here: it needs a
// real device and a user tap (see BearyLANBackgroundSync).

final class BearyLANRoutingTests: XCTestCase {

    private let kickAccountId = 987654330

    override func setUp() {
        super.setUp()
        BearySyncTestHelpers.purgeSyncStores(accountId: kickAccountId)
        BearyEntrySync.shared.testTransportOverride = nil
        BearySyncRouter.onCloudDiaryRoundFinished = nil
        UserDefaults.standard.removeObject(forKey: "beary.lan.first-sync-confirmed")
    }

    override func tearDown() {
        BearyEntrySync.shared.testTransportOverride = nil
        BearySyncRouter.onCloudDiaryRoundFinished = nil
        BearySyncRouter.serverReachable = { true }
        SessionManager.shared.currentUser = nil
        UserDefaults.standard.removeObject(forKey: "beary.lan.first-sync-confirmed")
        BearyEntrySync.shared.noteLoggedOut()
        BearySyncTestHelpers.purgeSyncStores(accountId: kickAccountId)
        super.tearDown()
    }

    // MARK: Transport selection

    func testSelectTransportKindRequiresBothAvailabilityAndConfirmation() {
        // Online: cloud, whatever the LAN state is — server is the default.
        XCTAssertEqual(BearySyncRouter.selectTransportKind(lanAvailable: true, firstSyncConfirmed: true, serverReachable: true), .cloud)
        XCTAssertEqual(BearySyncRouter.selectTransportKind(lanAvailable: true, firstSyncConfirmed: false, serverReachable: true), .cloud)
        XCTAssertEqual(BearySyncRouter.selectTransportKind(lanAvailable: false, firstSyncConfirmed: true, serverReachable: true), .cloud)
        XCTAssertEqual(BearySyncRouter.selectTransportKind(lanAvailable: false, firstSyncConfirmed: false, serverReachable: true), .cloud)
        // Offline: LAN only when the peer is connected AND the first sync
        // with it was confirmed; anything else stays on cloud (and fails
        // there until the network is back — LAN never starts on pairing
        // alone, and an unconfirmed peer never serves a full sync).
        XCTAssertEqual(BearySyncRouter.selectTransportKind(lanAvailable: true, firstSyncConfirmed: true, serverReachable: false), .lan)
        XCTAssertEqual(BearySyncRouter.selectTransportKind(lanAvailable: true, firstSyncConfirmed: false, serverReachable: false), .cloud)
        XCTAssertEqual(BearySyncRouter.selectTransportKind(lanAvailable: false, firstSyncConfirmed: true, serverReachable: false), .cloud)
        XCTAssertEqual(BearySyncRouter.selectTransportKind(lanAvailable: false, firstSyncConfirmed: false, serverReachable: false), .cloud)
    }

    func testServerReachableHookDefaultsOnline() {
        // BearyReachability defaults true before its first path report;
        // the router hook must match, so a cold-start round goes cloud.
        // (The hook exists because BearyNativeCommon is not in the test
        // target — BearyEntrySync must never name BearyReachability.)
        XCTAssertTrue(BearySyncRouter.serverReachable())
    }

    // MARK: lan-<uuid> id mapping

    func testLANIdIsDeterministicInClientReq() {
        let first = BearyLANIdMap.lanId(forClientReq: "req-deterministic-1")
        XCTAssertEqual(first, BearyLANIdMap.lanId(forClientReq: "req-deterministic-1"))
        XCTAssertTrue(first.hasPrefix("lan-"))
        XCTAssertNotEqual(first, BearyLANIdMap.lanId(forClientReq: "req-deterministic-2"))
        // No client_req: random UUID fallback, still lan-prefixed.
        let randomA = BearyLANIdMap.lanId(forClientReq: nil)
        let randomB = BearyLANIdMap.lanId(forClientReq: "")
        XCTAssertTrue(randomA.hasPrefix("lan-"))
        XCTAssertTrue(randomB.hasPrefix("lan-"))
        XCTAssertNotEqual(randomA, randomB)
    }

    func testIdMapNoteAndResolve() {
        let accountId = kickAccountId
        let lanId = BearyLANIdMap.lanId(forClientReq: "req-map-1")
        BearyLANIdMap.notePublished(accountId: accountId, lanId: lanId, clientReq: "req-map-1")
        XCTAssertEqual(BearyLANIdMap.clientReq(forLanId: lanId, accountId: accountId), "req-map-1")
        XCTAssertNil(BearyLANIdMap.cloudId(forLanId: lanId, accountId: accountId))

        // Unknown lan id passes through untouched.
        let unknown = BearySyncTestHelpers.makeEntry(id: "lan-unknown-id", createdAtMs: 1735689600000)
        XCTAssertEqual(BearyLANIdMap.resolvedEntry(unknown, accountId: accountId).id, "lan-unknown-id")

        // Reconciled: the entry id rewrites to the cloud id.
        BearyLANIdMap.noteCloudId(accountId: accountId, lanId: lanId, cloudId: "cloud-1001")
        XCTAssertEqual(BearyLANIdMap.cloudId(forLanId: lanId, accountId: accountId), "cloud-1001")
        let entry = BearySyncTestHelpers.makeEntry(id: lanId, createdAtMs: 1735689600000)
        XCTAssertEqual(BearyLANIdMap.resolvedEntry(entry, accountId: accountId).id, "cloud-1001")
        XCTAssertEqual(BearyLANIdMap.lanId(forCloudId: "cloud-1001", accountId: accountId), lanId)

        // A plain cloud id is never rewritten.
        let cloudEntry = BearySyncTestHelpers.makeEntry(id: "cloud-1001", createdAtMs: 1735689600000)
        XCTAssertEqual(BearyLANIdMap.resolvedEntry(cloudEntry, accountId: accountId).id, "cloud-1001")

        // Trash items resolve the same way.
        let trash = BearySyncTestHelpers.makeTrashItem(id: lanId, deletedAtMs: 1735689600000)
        XCTAssertEqual(BearyLANIdMap.resolvedTrashItems([trash], accountId: accountId).first?.id, "cloud-1001")
    }

    // MARK: Deterministic publish (real store server)

    func testLANPublishReturnsDeterministicId() {
        let harness = makeStoreHarness()
        defer { harness.teardown() }
        let firstId = publish(client: harness.client, clientReq: "req-det-publish-1")
        let secondId = publish(client: harness.client, clientReq: "req-det-publish-1")
        XCTAssertNotNil(firstId)
        XCTAssertEqual(firstId, secondId, "same client_req must get the same lan id")
        let thirdId = publish(client: harness.client, clientReq: "req-det-publish-2")
        XCTAssertNotEqual(firstId, thirdId)
        // The peer stored one entry for the duplicated publish, not two.
        let stored = BearyLANIdMap.localLanEntries(accountId: kickAccountId)
        XCTAssertEqual(stored.count, 2)
        XCTAssertEqual(BearyLANIdMap.clientReq(forLanId: firstId!, accountId: kickAccountId), "req-det-publish-1")
    }

    // MARK: Full LAN kick (real sync loop, override transport)

    func testFullLANKickWritesSharedCompleteMarkers() {
        let serverEntries = [
            BearySyncTestHelpers.makeEntry(id: "e2", createdAtMs: 1735776000000),
            BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: 1735689600000),
        ]
        let harness = makePeerHarness(serverEntries: serverEntries)
        defer { harness.teardown() }
        SessionManager.shared.currentUser = makeTestUser(id: kickAccountId)
        BearyEntrySync.shared.testTransportOverride = harness.client

        let syncedExpectation = expectation(description: "LAN kick reaches .synced")
        let observer = NotificationCenter.default.addObserver(
            forName: .bearySyncStateDidChange, object: nil, queue: .main
        ) { _ in
            if BearyEntrySync.shared.currentSyncState == .synced {
                syncedExpectation.fulfill()
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        BearyEntrySync.shared.kickIfNeeded(userId: kickAccountId)
        // Full real sync loop through both legs; 15s flakes on a loaded CI runner.
        wait(for: [syncedExpectation], timeout: 60)

        // Day files landed, both legs complete, and the shared dedup
        // timestamp exists — the same marker a later cloud
        // fetchEntriesSince reads (empty page, stops).
        let stored = BearyEntrySyncStore.loadAllEntries(accountId: kickAccountId)
        XCTAssertEqual(stored?.map { $0.id }, ["e2", "e1"])
        XCTAssertTrue(BearyEntrySyncStore.isArchiveComplete(accountId: kickAccountId))
        XCTAssertEqual(BearyTrashSyncStore.loadAll(accountId: kickAccountId)?.count, 0)
        XCTAssertNotNil(BearyEntrySync.shared.lastCombinedSyncDate())
    }

    // MARK: LAN epoch + first-sync persistence

    func testUnpairBumpsLANEpoch() {
        let epochBefore = BearySyncRouter.lanEpoch
        let manager = makeManager(peerId: "epoch-peer")
        _ = manager.savePairing(
            accountId: kickAccountId, peerDeviceId: "epoch-peer-2",
            peerDeviceName: "Peer", peerAccountId: kickAccountId,
            psk: BearyLANPairingManager.generatePSK()
        )
        XCTAssertTrue(manager.unpair(accountId: kickAccountId, peerDeviceId: "epoch-peer-2"))
        XCTAssertEqual(BearySyncRouter.lanEpoch, epochBefore + 1)
    }

    func testFirstSyncConfirmationPersistsAcrossManagers() {
        let first = makeManager(peerId: "persist-peer")
        XCTAssertFalse(first.isFirstSyncConfirmed(peerDeviceId: "persist-peer-2"))
        first.markFirstSyncConfirmed(peerDeviceId: "persist-peer-2")
        // A fresh manager (new launch) reads the persisted confirmation.
        let second = makeManager(peerId: "persist-peer")
        XCTAssertTrue(second.isFirstSyncConfirmed(peerDeviceId: "persist-peer-2"))
        // Unpair clears it (a manager created after the unpair sees it gone;
        // the live `second` instance still holds its in-memory snapshot).
        _ = first.savePairing(
            accountId: kickAccountId, peerDeviceId: "persist-peer-2",
            peerDeviceName: "Peer", peerAccountId: kickAccountId,
            psk: BearyLANPairingManager.generatePSK()
        )
        XCTAssertTrue(first.unpair(accountId: kickAccountId, peerDeviceId: "persist-peer-2"))
        let third = makeManager(peerId: "persist-peer")
        XCTAssertFalse(third.isFirstSyncConfirmed(peerDeviceId: "persist-peer-2"))
    }

    // MARK: - Helpers

    private func makeTestUser(id: Int) -> MeUser {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let response = try! decoder.decode(MeResponse.self, from: Data("{\"user\":{\"id\":\(id)}}".utf8))
        return response.user!
    }

    private func makeManager(peerId: String) -> BearyLANPairingManager {
        return BearyLANPairingManager(
            store: BearyLANTestPSKStore(),
            localPeerID: peerId, localDeviceName: peerId
        )
    }

    private struct LoopbackHarness {
        let server: BearyLANSync
        let client: BearyLANSync

        func teardown() {
            server.stop()
            client.stop()
        }
    }

    /// Loopback pair whose SERVER serves the real local store (deterministic
    /// publish ids, real day files) instead of the in-memory test peer.
    private func makeStoreHarness() -> LoopbackHarness {
        return makeHarness(peerServer: BearyLANLocalStoreServer(accountId: kickAccountId))
    }

    /// Loopback pair whose SERVER serves the given in-memory entries
    /// (full-kick test: the client pulls them through the real sync loop).
    private func makePeerHarness(serverEntries: [Entry]) -> LoopbackHarness {
        return makeHarness(peerServer: BearyLANTestPeerServer(entries: serverEntries))
    }

    private func makeHarness(peerServer: BearyLANPeerServing) -> LoopbackHarness {
        let psk = BearyLANPairingManager.generatePSK()
        let serverManager = makeManager(peerId: "server-peer")
        let clientManager = makeManager(peerId: "client-peer")
        _ = serverManager.savePairing(
            accountId: kickAccountId, peerDeviceId: "client-peer",
            peerDeviceName: "Client", peerAccountId: kickAccountId, psk: psk
        )
        _ = clientManager.savePairing(
            accountId: kickAccountId, peerDeviceId: "server-peer",
            peerDeviceName: "Server", peerAccountId: kickAccountId, psk: psk
        )
        let server = BearyLANSync(
            accountId: kickAccountId, peerServer: peerServer, pairingManager: serverManager
        )
        let client = BearyLANSync(
            accountId: kickAccountId,
            peerServer: BearyLANTestPeerServer(entries: []),
            pairingManager: clientManager
        )
        server.peerToPeerEnabled = false
        client.peerToPeerEnabled = false
        server.startListenerOnly()
        guard let port = pollPort(of: server) else {
            XCTFail("server listener did not bind")
            return LoopbackHarness(server: server, client: client)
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
        return LoopbackHarness(server: server, client: client)
    }

    private func publish(client: BearyLANSync, clientReq: String) -> String? {
        let publishExpectation = expectation(description: "publish \(clientReq)")
        var createdId: String?
        client.publishEntry(
            content: "routing test", images: [], weather: nil,
            quoteId: nil, published: 0, mentionedUserId: nil, title: nil,
            clientReq: clientReq, locationName: nil, locationDistrict: nil,
            locationLatitude: nil, locationLongitude: nil, locationCountry: nil,
            locationRegion: nil, locationCity: nil, locationStreet: nil,
            temperature: nil, liveVideos: nil, visibility: "private", tags: nil,
            date: nil, timeZoneName: "Asia/Shanghai", video: nil, publishQuote: false,
            uploadProgress: nil
        ) { result in
            if case .success(let response) = result {
                createdId = response.id
            }
            publishExpectation.fulfill()
        }
        wait(for: [publishExpectation], timeout: 30)
        return createdId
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
}
