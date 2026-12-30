
import Network
import XCTest

// ===== LAN sync piece 2 tests: routing + id mapping =====
//
// Covers, on loopback only:
//   - transport selection: iCloud first when available, then LAN (needs
//     both a connected peer AND a confirmed first sync), otherwise
//     local-only; the server road is dormant and never selected;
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

    private var previousConfirmation: Any?
    private var previousOverride: BearySyncTransport?
    private var loopbackScope: BearyLANLoopbackScope?

    override func setUp() {
        super.setUp()
        previousOverride = BearyEntrySync.shared.testTransportOverride
        previousConfirmation = UserDefaults.standard.object(forKey: "beary.lan.first-sync-confirmed")
        BearyEntrySync.shared.queue.sync {}
        BearySyncTestHelpers.purgeSyncStores(accountId: kickAccountId)
        BearyEntrySync.shared.testTransportOverride = nil
        UserDefaults.standard.removeObject(forKey: "beary.lan.first-sync-confirmed")
    }

    override func tearDown() {
        BearyEntrySync.shared.testTransportOverride = nil
        UserDefaults.standard.set(previousConfirmation, forKey: "beary.lan.first-sync-confirmed")
        BearyEntrySync.shared.noteLoggedOut()
        BearyEntrySync.shared.queue.sync {}
        BearySyncTestHelpers.purgeSyncStores(accountId: kickAccountId)
        loopbackScope?.restore()
        loopbackScope = nil
        BearyEntrySync.shared.testTransportOverride = previousOverride
        previousOverride = nil
        super.tearDown()
    }

    func testConnectionByteLedgerUsesExactSessionAndSamplingBaselines() throws {
        let start = Date(timeIntervalSince1970: 100)
        var first = BearyLANByteLedger()
        var second = BearyLANByteLedger()
        // The original sampler counts handshake frames; session summary
        // begins at authenticated adoption, without resetting sampling.
        first.noteSent(20)
        first.noteReceived(10)
        XCTAssertEqual(first.sample(), BearyLANByteLedger.Totals(sent: 20, received: 10))
        first.noteSent(5)
        XCTAssertTrue(first.begin(at: start))
        first.noteSent(90)
        first.noteReceived(50)
        XCTAssertFalse(first.begin(at: start.addingTimeInterval(1)))
        XCTAssertEqual(first.sample(), BearyLANByteLedger.Totals(sent: 95, received: 50))
        XCTAssertTrue(second.begin(at: start.addingTimeInterval(1)))
        second.noteReceived(200)
        first.noteReceived(9)
        let firstEnd = try XCTUnwrap(first.finish(at: start.addingTimeInterval(3)))
        XCTAssertEqual(firstEnd.totals, .init(sent: 90, received: 59))
        XCTAssertEqual(firstEnd.elapsed, 3)
        // Old terminal callbacks and subsequent frame counts cannot reset
        // or contaminate another connection's active session.
        first.noteSent(999)
        first.noteReceived(999)
        XCTAssertNil(first.sample())
        XCTAssertNil(first.finish(at: start.addingTimeInterval(4)))
        XCTAssertFalse(first.begin(at: start.addingTimeInterval(4)))
        second.noteSent(10)
        XCTAssertEqual(second.sample(), BearyLANByteLedger.Totals(sent: 10, received: 200))
        let secondEnd = try XCTUnwrap(second.finish(at: start.addingTimeInterval(6)))
        XCTAssertEqual(secondEnd.totals, .init(sent: 10, received: 200))
        XCTAssertEqual(secondEnd.elapsed, 5)
        XCTAssertNil(second.sample())
        // An unauthenticated failed connection never gains a late session.
        var failedHandshake = BearyLANByteLedger()
        failedHandshake.noteSent(8)
        XCTAssertNil(failedHandshake.finish(at: start))
        XCTAssertFalse(failedHandshake.begin(at: start))
        XCTAssertNil(failedHandshake.sample())
    }

    // MARK: Transport selection

    func testSelectTransportKindPrefersICloudThenLANThenLocal() {
        XCTAssertEqual(BearySyncRouter.selectTransportKind(iCloudAvailable: true, lanAvailable: true, firstSyncConfirmed: true), .iCloud)
        XCTAssertEqual(BearySyncRouter.selectTransportKind(iCloudAvailable: true, lanAvailable: false, firstSyncConfirmed: false), .iCloud)
        XCTAssertEqual(BearySyncRouter.selectTransportKind(iCloudAvailable: false, lanAvailable: true, firstSyncConfirmed: true), .lan)
        XCTAssertEqual(BearySyncRouter.selectTransportKind(iCloudAvailable: false, lanAvailable: true, firstSyncConfirmed: false), .local)
        XCTAssertEqual(BearySyncRouter.selectTransportKind(iCloudAvailable: false, lanAvailable: false, firstSyncConfirmed: true), .local)
        XCTAssertEqual(BearySyncRouter.selectTransportKind(iCloudAvailable: false, lanAvailable: false, firstSyncConfirmed: false), .local)
    }

    func testSelectTransportKindPreferLANBeatsICloud() {
        // 手动同步/对端连上时优先 LAN：iCloud 可用也不饿死 LAN 对端。
        XCTAssertEqual(BearySyncRouter.selectTransportKind(iCloudAvailable: true, lanAvailable: true, firstSyncConfirmed: true, preferLAN: true), .lan)
        // 首轮未确认时 preferLAN 不绕过确认门。
        XCTAssertEqual(BearySyncRouter.selectTransportKind(iCloudAvailable: true, lanAvailable: true, firstSyncConfirmed: false, preferLAN: true), .iCloud)
        XCTAssertEqual(BearySyncRouter.selectTransportKind(iCloudAvailable: false, lanAvailable: false, firstSyncConfirmed: false, preferLAN: true), .local)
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

    func testWebDAVLegacyMapStillResolvesReadSide() throws {
        // WebDAV 写侧已退役，读侧须继续认旧 webdav_id_map.json
        // 的 …ByDavId 键（参数化核心合并后不丢旧映射）。
        let accountId = kickAccountId
        let dir = try XCTUnwrap(BearyEntrySyncStore.accountDir(accountId: accountId))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let legacy = #"{"clientReqByDavId":{"dav-legacy-1":"req-legacy"},"cloudIdByDavId":{"dav-legacy-1":"cloud-2002"}}"#
        try Data(legacy.utf8).write(to: dir.appendingPathComponent("webdav_id_map.json"))
        let entry = BearySyncTestHelpers.makeEntry(id: "dav-legacy-1", createdAtMs: 1735689600000)
        XCTAssertEqual(BearyWebDAVIdMap.resolvedEntry(entry, accountId: accountId).id, "cloud-2002")
        let unknown = BearySyncTestHelpers.makeEntry(id: "dav-unknown", createdAtMs: 1735689600000)
        XCTAssertEqual(BearyWebDAVIdMap.resolvedEntry(unknown, accountId: accountId).id, "dav-unknown")
        // LAN 映射不认 dav id，两图不串。
        XCTAssertEqual(BearyLANIdMap.resolvedEntry(entry, accountId: accountId).id, "dav-legacy-1")

        // 旧 lan_id_map.json 的 …ByLanId 键同样须认（双键解码对称）。
        let legacyLan = #"{"clientReqByLanId":{"lan-legacy-1":"req-lan"},"cloudIdByLanId":{"lan-legacy-1":"cloud-3003"}}"#
        try Data(legacyLan.utf8).write(to: dir.appendingPathComponent("lan_id_map.json"))
        let lanEntry = BearySyncTestHelpers.makeEntry(id: "lan-legacy-1", createdAtMs: 1735689600000)
        XCTAssertEqual(BearyLANIdMap.resolvedEntry(lanEntry, accountId: accountId).id, "cloud-3003")
        XCTAssertEqual(BearyLANIdMap.clientReq(forLanId: "lan-legacy-1", accountId: accountId), "req-lan")
    }

    // MARK: Deterministic publish (real store server)

    func testLANPublishReturnsDeterministicId() throws {
        let harness = makeStoreHarness()
        defer { harness.teardown() }
        guard harness.server.listeningPort != nil else {
            // Bind already failed (XCTFail recorded in makeHarness); the
            // loopback peer can never connect — fail fast instead of
            // waiting out each publish timeout.
            return
        }
        let firstId = publish(client: harness.client, clientReq: "req-det-publish-1")
        let secondId = publish(client: harness.client, clientReq: "req-det-publish-1")
        XCTAssertNotNil(firstId)
        XCTAssertEqual(firstId, secondId, "same client_req must get the same lan id")
        let thirdId = publish(client: harness.client, clientReq: "req-det-publish-2")
        XCTAssertNotEqual(firstId, thirdId)
        // The peer stored one entry for the duplicated publish, not two.
        let stored = BearyLANIdMap.localLanEntries(accountId: kickAccountId)
        XCTAssertEqual(stored.count, 2)
        XCTAssertEqual(BearyLANIdMap.clientReq(forLanId: try XCTUnwrap(firstId), accountId: kickAccountId), "req-det-publish-1")
    }

    // MARK: Full LAN kick (real sync loop, override transport)

    // Fake system clock. Ticking an old expiration is legal even after
    // endBackgroundTask, to exercise late delivery and recycled system IDs.
    private final class FallbackClock {
        var expirations: [() -> Void] = []
        var ends: [Int] = []

        func begin(_ expire: @escaping () -> Void) -> (() -> Void)? {
            let generation = expirations.count
            expirations.append(expire)
            return { self.ends.append(generation) }
        }
    }

    func testFallbackWaitsForTerminalAndIgnoresLateExpiration() throws {
        let sync = BearyEntrySync()
        let clock = FallbackClock()
        let id = kickAccountId
        let a = try XCTUnwrap(sync.beginManualFallback(accountId: id, begin: clock.begin))
        let b = try XCTUnwrap(sync.beginManualFallback(accountId: id, begin: clock.begin))
        sync.queue.sync {
            sync.syncingAccountId = id
            sync.bindManualFallback(a)
            sync.publishCombinedSyncState(for: id)
            sync.publishCombinedSyncState(for: id + 1)
            XCTAssertTrue(sync.manualFallback === a)
            sync.bindManualFallback(b)
        }
        clock.expirations[0]()
        clock.expirations[0]()
        XCTAssertEqual(clock.ends, [0])
        sync.queue.sync {
            XCTAssertTrue(sync.manualFallback === b)
            sync.syncingAccountId = nil
            sync.diaryFailedAccountId = id
            sync.publishCombinedSyncState(for: id)
            sync.publishCombinedSyncState(for: id)
            XCTAssertNil(sync.manualFallback)
        }
        let drained = expectation(description: "terminal releases only its own fallback")
        DispatchQueue.main.async {
            XCTAssertEqual(clock.ends, [0, 1])
            clock.expirations[1]()
            XCTAssertEqual(clock.ends, [0, 1])
            drained.fulfill()
        }
        wait(for: [drained], timeout: 2)
    }

    func testFallbackExpiryRejectionAndPurge() throws {
        let sync = BearyEntrySync()
        let clock = FallbackClock()
        let id = kickAccountId
        XCTAssertNil(sync.beginManualFallback(accountId: id) { _ in nil })
        XCTAssertNil(sync.beginManualFallback(accountId: id) { expire in
            expire()
            return { clock.ends.append(-1) }
        })
        let expired = try XCTUnwrap(sync.beginManualFallback(accountId: id, begin: clock.begin))
        clock.expirations[0]()
        sync.queue.sync {
            sync.bindManualFallback(expired)
            XCTAssertNil(sync.manualFallback)
        }
        let active = try XCTUnwrap(sync.beginManualFallback(accountId: id, begin: clock.begin))
        sync.queue.sync { sync.bindManualFallback(active) }
        clock.expirations[1]()
        sync.queue.sync { XCTAssertNil(sync.manualFallback) }
        let revoked = try XCTUnwrap(sync.beginManualFallback(accountId: id, begin: clock.begin))
        sync.queue.sync { sync.bindManualFallback(revoked) }
        sync.bumpPurgeGeneration(forAccountId: id)
        sync.queue.sync { XCTAssertNil(sync.manualFallback) }
        let drained = expectation(description: "expiry and purge release once")
        DispatchQueue.main.async {
            XCTAssertEqual(clock.ends, [-1, 0, 1, 2])
            drained.fulfill()
        }
        wait(for: [drained], timeout: 2)
    }

    func testFullLANKickWritesSharedCompleteMarkers() {
        let serverEntries = [
            BearySyncTestHelpers.makeEntry(id: "e2", createdAtMs: 1735776000000),
            BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: 1735689600000),
        ]
        let harness = makePeerHarness(serverEntries: serverEntries)
        defer { harness.teardown() }
        guard harness.server.listeningPort != nil else {
            // Bind already failed (XCTFail recorded in makeHarness); the
            // sync loop can never reach .synced — fail fast instead of
            // waiting out the 60s kick timeout.
            return
        }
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
        BearyEntrySync.shared.queue.sync {
            let sync = BearyEntrySync.shared
            XCTAssertEqual(sync.bookmarkSyncedAccountIdThisLaunch, kickAccountId)
            XCTAssertEqual(sync.profileAssetsSyncedAccountIdThisLaunch, kickAccountId)
            XCTAssertTrue((sync.extraLegFailed[kickAccountId] ?? []).isEmpty)
        }
        let stored = BearyEntrySyncStore.loadAllEntries(accountId: kickAccountId)
        XCTAssertEqual(stored?.map { $0.id }, ["e2", "e1"])
        XCTAssertTrue(BearyEntrySyncStore.isArchiveComplete(accountId: kickAccountId))
        XCTAssertEqual(BearyTrashSyncStore.loadAll(accountId: kickAccountId)?.count, 0)
        XCTAssertNotNil(BearyEntrySync.shared.lastCombinedSyncDate())
        // 上次局域网同步时间随轮次收尾落盘（流程断点 10-7：写函数
        // 此前无生产调用，局域网页恒显「尚未同步」）。
        let statusStore = BearyLANSyncStatusStore()
        XCTAssertNotNil(statusStore.lastSyncDate(accountId: kickAccountId, peerDeviceId: "server-peer"))
        XCTAssertNotNil(statusStore.lastLANSyncDate(accountId: kickAccountId))
        statusStore.clear(accountId: kickAccountId, peerDeviceId: "server-peer")
    }

    func testLANWaitDoesNotSpendDependentExecutionBudget() {
        let account = kickAccountId
        let sync = BearyEntrySync.shared
        let peer = BearyLANTestPeerServer(entries: [
            BearySyncTestHelpers.makeEntry(id: "slow", createdAtMs: 1735689600000)
        ])
        // Only the observation clock is virtual. Real row requests, receipts,
        // watchdog scheduling and the final exchange all use the loopback path.
        final class Clock: @unchecked Sendable {
            var now: TimeInterval = 0
            var deadlines: [String: TimeInterval] = [:]
        }
        let clock = Clock()
        peer.onTrashFetch = {
            sync.queue.async { clock.now = 360 }
        }
        let harness = makeHarness(peerServer: peer)
        defer { harness.teardown() }
        guard harness.server.listeningPort != nil else { return }
        sync.testTransportOverride = harness.client
        defer { sync.queue.sync { sync.testWatchdogScheduled = nil } }
        sync.queue.sync {
            sync.testWatchdogScheduled = { label, delay in
                if label == "trash" { clock.now = 180 }
                XCTAssertNil(clock.deadlines[label])
                clock.deadlines[label] = clock.now + delay
            }
        }
        let done = expectation(description: "slow row schedule permits full execution budget")
        let observer = NotificationCenter.default.addObserver(
            forName: .bearySyncStateDidChange, object: nil, queue: .main
        ) { _ in
            if sync.currentSyncState == .synced { done.fulfill() }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        sync.kickIfNeeded(userId: account)
        wait(for: [done], timeout: 60)
        sync.queue.sync {
            XCTAssertEqual(clock.deadlines["diary"], 300)
            XCTAssertEqual(clock.deadlines["trash"], 480)
            for leg in [BearySyncLeg.bookmark, .profileAssets, .attachments] {
                XCTAssertEqual(clock.deadlines[leg.rawValue], 660)
            }
            XCTAssertTrue(sync.extraLegWatchdogs.isEmpty)
            XCTAssertNil(sync.pendingLANExports[account])
        }
        BearyLANSyncStatusStore().clear(accountId: account, peerDeviceId: "server-peer")
    }

    func testLANWaitingCancellationAndImmediateCloudWatchdog() {
        let sync = BearyEntrySync()
        let account = kickAccountId
        sync.queue.sync {
            sync.syncingAccountId = account
            sync.bookmarkSyncingAccountId = account
            sync.bookmarkSyncIdentity[account] = BearySyncTaskIdentity(epoch: 1, generation: 10)
            sync.noteLegStartedOnQueue(.bookmark, accountId: account, runId: 10, roadKind: .lan, waitingForRows: true)
            sync.pendingLANExports[account] = [(.bookmark, 10, { _ in XCTFail("cancelled export dispatched") })]
            XCTAssertTrue(sync.extraLegWatchdogs.isEmpty)
            XCTAssertTrue(sync.extraLegSyncing[account]?.contains(.bookmark) == true)
            sync.noteLegClearedOnQueue(.bookmark, accountId: account, runId: 10)
            XCTAssertNil(sync.pendingLANExports[account])
            XCTAssertNil(sync.bookmarkSyncIdentity[account])
            sync.syncingAccountId = nil
            sync.resumeLANExportsIfReady(accountId: account)
            sync.noteLegStartedOnQueue(.bookmark, accountId: account, runId: 11, roadKind: .iCloud)
            sync.noteLegFinishedOnQueue(.bookmark, accountId: account, runId: 10, succeeded: true)
            XCTAssertEqual(sync.extraLegWatchdogs.count, 1)
            sync.noteLegClearedOnQueue(.bookmark, accountId: account, runId: 11)
            XCTAssertTrue(sync.extraLegWatchdogs.isEmpty)
        }
    }

    func testEmptyTrashMergeRetiresInFlightDiaryReply() throws {
        let source = try XCTUnwrap(BearyEntrySyncStore.RowSnapshot.capture())
        XCTAssertTrue(BearyTrashSyncStore.mergeTrashPage(accountId: kickAccountId, items: []))
        XCTAssertFalse(source.submitExport { XCTFail("stale reply submitted") })
        let fresh = try XCTUnwrap(BearyEntrySyncStore.RowSnapshot.capture())
        XCTAssertTrue(fresh.submitExport {})
    }

    func testFailedLANPullCannotReleaseExportsUsingPriorCompleteMarker() {
        let account = kickAccountId
        let peer = BearyLANTestPeerServer()
        peer.failDiaryFetch = true
        peer.onDependentExchange = { XCTFail("failed diary pull released an export") }
        let harness = makeHarness(peerServer: peer)
        defer { harness.teardown() }
        guard harness.server.listeningPort != nil else { return }
        let sync = BearyEntrySync.shared
        sync.testTransportOverride = harness.client
        sync.queue.sync {
            sync.testWatchdogScheduled = { label, _ in
                XCTAssertFalse(["bookmark", "profileAssets", "attachments"].contains(label))
            }
        }
        defer { sync.queue.sync { sync.testWatchdogScheduled = nil } }
        let prior = BearySyncTestHelpers.makeEntry(id: "prior", createdAtMs: 1735689600000)
        let grouped = BearyEntrySyncStore.groupByDay([prior]).grouped
        XCTAssertTrue(BearyEntrySyncStore.commitFullSync(accountId: account, grouped: grouped))
        XCTAssertTrue(BearyEntrySyncStore.isArchiveComplete(accountId: account))
        XCTAssertTrue(BearySyncStateStore.save(stateURL: BearyEntrySyncStore.stateFileURL(accountId: account),
                                              status: "complete", itemCount: 1))
        let failed = expectation(description: "LAN failure settles without exporting")
        let observer = NotificationCenter.default.addObserver(
            forName: .bearySyncDidComplete, object: nil, queue: .main
        ) { note in
            guard note.userInfo?["accountId"] as? Int == account else { return }
            XCTAssertEqual(note.userInfo?["diaryFailed"] as? Bool, true)
            failed.fulfill()
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        sync.kickIfNeeded(userId: account, force: true)
        wait(for: [failed], timeout: 60)
        sync.queue.sync {
            XCTAssertEqual(sync.diaryFailedAccountId, account)
            XCTAssertEqual(sync.trashSyncedAccountIdThisLaunch, account)
            XCTAssertNil(sync.pendingLANExports[account])
            XCTAssertNil(sync.bookmarkSyncedAccountIdThisLaunch)
            XCTAssertNil(sync.profileAssetsSyncedAccountIdThisLaunch)
        }
        XCTAssertNil(sync.lastCombinedSyncDate())
        XCTAssertEqual(BearyEntrySyncStore.loadAllEntries(accountId: account)?.map { $0.id }, ["prior"])
    }

    private func installGuestSession() -> () -> Void {
        let session = SessionManager.shared
        let user = session.currentUser
        let prior = session.hasPriorSession
        let cached = session.hasCachedSession
        let resolved = session.identityResolved
        let handoff = session.handoffConfirmedAccountId
        session.currentUser = nil
        session.hasPriorSession = false
        session.hasCachedSession = false
        session.handoffConfirmedAccountId = nil
        session.identityResolved = true
        XCTAssertTrue(session.isConfirmedLocalGuest)
        XCTAssertEqual(session.handoffLocalOwner(), BearyGuestLANIdentity.accountId)
        return {
            session.identityResolved = resolved
            session.handoffConfirmedAccountId = handoff
            session.hasCachedSession = cached
            session.hasPriorSession = prior
            session.currentUser = user
        }
    }

    /// 游客轮次（accountId -1、无 currentUser）的组合态发布广播必须发得
    /// 出来，局域网页靠它刷新上次同步时间；守卫后的主线程快照仍不被
    /// 游客轮次改动（旧广播口径不变）。
    func testGuestSyncStatePublishBroadcastsBeforeCurrentUserGuard() {
        let restoreSession = installGuestSession()
        defer { restoreSession() }
        let sync = BearyEntrySync.shared
        // 上个测试 tearDown 的 noteLoggedOut 是异步的（同步队列→主线程
        // 把 currentSyncState 重置为 usingLocal），不清干净会落进本测试
        // 的 wait 里，把 stateBefore 的 synced 改掉造成假红。先排空
        // 同步队列与主线程再取基线。
        sync.queue.sync {}
        let drained = expectation(description: "main queue drained")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 5)
        let stateBefore = sync.currentSyncState
        sync.syncingAccountId = BearyGuestLANIdentity.accountId
        defer {
            sync.syncingAccountId = nil
            sync.lastCombinedSyncState = .usingLocal
            sync.publishedSyncStates.removeValue(forKey: BearyGuestLANIdentity.accountId)
            sync.publishedFailedLegTitles.removeValue(forKey: BearyGuestLANIdentity.accountId)
        }

        let published = expectation(description: "guest sync state published")
        let observer = NotificationCenter.default.addObserver(
            forName: .bearySyncStateDidPublish, object: nil, queue: .main
        ) { note in
            guard note.userInfo?["accountId"] as? Int == BearyGuestLANIdentity.accountId else { return }
            XCTAssertEqual(note.userInfo?["state"] as? String, BearySyncState.syncing.rawValue)
            published.fulfill()
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        sync.publishCombinedSyncState(for: BearyGuestLANIdentity.accountId)
        wait(for: [published], timeout: 5)
        XCTAssertEqual(sync.currentSyncState, stateBefore)
        // 按账号存的发布快照供局域网页直读，游客 -1 单独成键。
        XCTAssertEqual(sync.publishedSyncStates[BearyGuestLANIdentity.accountId], .syncing)
    }

    /// 游客轮次（accountId -1、无 currentUser）组合态离开 .syncing 时
    /// 完成广播必须发得出来，时间线靠它自动刷新；守卫后的主线程快照
    /// 仍不被游客轮次改动（旧广播口径不变）。
    func testGuestSyncDidCompleteBroadcastsOnLeavingSyncing() {
        let restoreSession = installGuestSession()
        defer { restoreSession() }
        let sync = BearyEntrySync.shared
        // 上个测试 tearDown 的 noteLoggedOut 是异步的（同步队列→主线程
        // 把 currentSyncState 重置为 usingLocal），不清干净会落进本测试
        // 的 wait 里，把 stateBefore 改掉造成假红。先排空再取基线。
        sync.queue.sync {}
        let drained = expectation(description: "main queue drained")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 5)
        let stateBefore = sync.currentSyncState
        sync.syncingAccountId = BearyGuestLANIdentity.accountId
        defer {
            sync.syncingAccountId = nil
            sync.syncedAccountIdThisLaunch = nil
            sync.trashSyncedAccountIdThisLaunch = nil
            sync.lastCombinedSyncState = .usingLocal
        }
        sync.publishCombinedSyncState(for: BearyGuestLANIdentity.accountId)

        let completed = expectation(description: "guest sync did complete")
        let observer = NotificationCenter.default.addObserver(
            forName: .bearySyncDidComplete, object: nil, queue: .main
        ) { note in
            guard note.userInfo?["accountId"] as? Int == BearyGuestLANIdentity.accountId else { return }
            XCTAssertEqual(note.userInfo?["diaryFailed"] as? Bool, false)
            completed.fulfill()
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        sync.syncingAccountId = nil
        sync.syncedAccountIdThisLaunch = BearyGuestLANIdentity.accountId
        sync.trashSyncedAccountIdThisLaunch = BearyGuestLANIdentity.accountId
        sync.publishCombinedSyncState(for: BearyGuestLANIdentity.accountId)
        wait(for: [completed], timeout: 5)
        XCTAssertEqual(sync.currentSyncState, stateBefore)
    }

    // MARK: 一个状态（七条腿组合态）

    /// 草稿等外腿失败不再假装已同步：日记与回收站都成功，
    /// 任一外腿失败即失败；外腿在途即同步中。
    func testCombinedStateExtraLegFailureBeatsSynced() {
        let synced = BearyEntrySync.combinedSyncState(
            diarySyncing: false, trashSyncing: false, extraSyncing: [],
            diaryFailed: false, trashFailed: false, extraFailed: [],
            diarySynced: true, trashSynced: true, roadKind: .lan)
        XCTAssertEqual(synced, .synced)
        for leg in BearySyncLeg.allCases {
            let failed = BearyEntrySync.combinedSyncState(
                diarySyncing: false, trashSyncing: false, extraSyncing: [],
                diaryFailed: false, trashFailed: false, extraFailed: [leg],
                diarySynced: true, trashSynced: true, roadKind: .lan)
            XCTAssertEqual(failed, .failed, "\(leg) failure must show failed")
            let syncing = BearyEntrySync.combinedSyncState(
                diarySyncing: false, trashSyncing: false, extraSyncing: [leg],
                diaryFailed: false, trashFailed: false, extraFailed: [leg],
                diarySynced: true, trashSynced: true, roadKind: .lan)
            XCTAssertEqual(syncing, .syncing, "\(leg) in flight must show syncing")
        }
    }

    /// 外腿汇报进组合态发布：草稿腿开始即同步中、失败即失败，
    /// 失败腿标题带草稿；旧 runId 迟到收尾不改登记。
    func testExtraLegReportPublishesCombinedState() {
        // Exercise the real reporting pipeline without shared guest runs,
        // late singleton logout cleanup or other tests' sync legs. The
        // guest-specific broadcast cases above still cover the -1 key.
        let sync = BearyEntrySync()
        let accountId = kickAccountId + 42
        XCTAssertNotEqual(SessionManager.shared.currentUser?.id, accountId)
        sync.queue.sync {
            sync.syncedAccountIdThisLaunch = accountId
            sync.trashSyncedAccountIdThisLaunch = accountId
            sync.roadKindLock.lock()
            sync.roadKindByAccount[accountId] = .iCloud
            sync.roadKindLock.unlock()
        }
        let failed = expectation(description: "draft leg failure published")
        let observer = NotificationCenter.default.addObserver(
            forName: .bearySyncStateDidPublish, object: nil, queue: .main
        ) { note in
            guard note.userInfo?["accountId"] as? Int == accountId,
                  note.userInfo?["state"] as? String == BearySyncState.failed.rawValue else { return }
            let titles = note.userInfo?["failedLegTitles"] as? [String] ?? []
            XCTAssertTrue(titles.contains(BearySyncLeg.drafts.title))
            failed.fulfill()
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        sync.reportLegStarted(.drafts, accountId: accountId, runId: 424242, roadKind: .iCloud)
        sync.queue.sync {
            XCTAssertEqual(sync.lastCombinedSyncState, .syncing)
            XCTAssertEqual(sync.extraLegSyncing[accountId], Set([.drafts]))
        }
        sync.reportLegFinished(.drafts, accountId: accountId, runId: 424242, succeeded: false)
        sync.queue.sync {
            XCTAssertEqual(sync.lastCombinedSyncState, .failed)
            XCTAssertEqual(sync.extraLegFailed[accountId], Set([.drafts]))
            XCTAssertTrue(sync.extraLegSyncing[accountId]?.isEmpty == true)
        }
        wait(for: [failed], timeout: 5)
        XCTAssertEqual(sync.publishedSyncStates[accountId], .failed)
        // iCloud 路的失败不进局域网页快照（2026-12-20 设置未完成误显）。
        XCTAssertEqual(sync.publishedLANFailedLegTitles[accountId] ?? [], [])
        // 旧轮次迟到成功不把失败改回去。
        sync.reportLegFinished(.drafts, accountId: accountId, runId: 424241, succeeded: true)
        sync.queue.sync {
            XCTAssertEqual(sync.lastCombinedSyncState, .failed)
            XCTAssertEqual(sync.extraLegFailed[accountId], Set([.drafts]))
        }
        let drained = expectation(description: "main queue drained")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 5)
        XCTAssertEqual(sync.publishedSyncStates[accountId], .failed)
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
        let peer = BearyLANTestPeerServer(entries: serverEntries)
        let account = kickAccountId
        peer.onTrashFetch = {
            XCTAssertTrue(BearyEntrySyncStore.isArchiveComplete(accountId: account))
        }
        peer.onDependentExchange = {
            // The peer and client share a process. Neither leg may negotiate
            // against a row ticket from before this kick's archive/trash writes.
            XCTAssertTrue(BearyEntrySyncStore.isArchiveComplete(accountId: account))
            XCTAssertNotNil(BearyTrashSyncStore.loadAll(accountId: account))
        }
        return makeHarness(peerServer: peer)
    }

    private func makeHarness(peerServer: BearyLANPeerServing) -> LoopbackHarness {
        loopbackScope = BearyLANLoopbackScope(accountId: kickAccountId)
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
        guard let port = startServerListener(server) else {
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
            temperature: nil, liveVideos: nil, imgDims: nil, visibility: "private", tags: nil,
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

    /// Starts the loopback server listener, retrying once: on a loaded CI
    /// runner the NWListener can take >10s to reach .ready (or stall in
    /// .waiting), which is not a product failure — the listener binds an
    /// ephemeral port, so this is not a port collision. A listener that is
    /// genuinely broken still fails, after two attempts instead of one.
    private func startServerListener(_ server: BearyLANSync) -> NWEndpoint.Port? {
        server.startListenerOnly()
        if let port = pollPort(of: server) { return port }
        // One retry: cancel the stalled listener and start a fresh one.
        // stop() runs async on the LAN serial queue, so the 0.5s pause lets
        // the cancel land before the new listener is created.
        server.stop()
        Thread.sleep(forTimeInterval: 0.5)
        server.startListenerOnly()
        return pollPort(of: server, timeout: 20)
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
