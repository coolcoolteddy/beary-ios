import Darwin
import CryptoKit
import XCTest

// ===== Beary iCloud sync engine tests (P1) =====
//
// CI 测试进程无 iCloud entitlement：任何 CloudKit API 调用都会杀掉
// xctest host（见 icloud-p1/STATUS.md）。所以本文件绝不碰 CloudKit：
//   - transport 构造、媒体缓存、哈希判定、上传缓存都是纯本地；
//   - 可用性探针只认 ubiquityIdentityToken（CI 里为 nil，探针在
//     accountStatus 之前即返回）；
//   - 同步环路接线用 stub BearySyncTransport（transportKind == .iCloud，
//     经 testTransportOverride 注入，与 LAN full-kick 测试同款），
//     从不用真引擎。
// SecTask* 在 iOS target 下编译不过，绝不用；CKContainer.default()
// 测试里是 nil，一律不用。
// 注意：本文件不测路由的 iCloudTransport(for:) 创建路径——创建即启动
// 探针，真机上有 iCloud 账号时会异步触发 kick、进而建真引擎，测试进程
// 无 entitlement 会崩；创建路径走真机验（见 PR 正文）。

final class BearyCloudKitSyncTests: XCTestCase {

    private let accountId = 987654331

    override func setUp() {
        super.setUp()
        BearySyncTestHelpers.purgeSyncStores(accountId: accountId)
        BearyEntrySync.shared.testTransportOverride = nil
        UserDefaults.standard.removeObject(forKey: "beary.icloudSync.enabled")
        BearyICloudAccountGate.resetForTests()
        BearyICloudAccountGate.onGateNeeded = nil
    }

    override func tearDown() {
        BearyEntrySync.shared.testTransportOverride = nil
        BearySyncTestHelpers.purgeSyncStores(accountId: accountId)
        UserDefaults.standard.removeObject(forKey: "beary.icloudSync.enabled")
        BearyICloudAccountGate.resetForTests()
        BearyICloudAccountGate.onGateNeeded = nil
        SessionManager.shared.currentUser = nil
        super.tearDown()
    }

    private func makeTestUser(id: Int) -> MeUser {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let response = try! decoder.decode(MeResponse.self, from: Data("{\"user\":{\"id\":\(id)}}".utf8))
        return response.user!
    }

    // MARK: - Construction + availability (no CloudKit calls)

    func testStoppedTransportNeverRebuildsEngineAfterReenable() {
        let old = BearyCloudKitSync(accountId: accountId)
        old.stop()
        BearyCloudKitSync.isEnabled = false
        BearyCloudKitSync.isEnabled = true
        XCTAssertFalse(old.isLifecycleActive)
        XCTAssertTrue(BearyCloudKitSync(accountId: accountId).isLifecycleActive)
        let done = expectation(description: "revoked engine rejected before CloudKit access")
        old.syncTemplates([]) { result in
            if case .success = result { XCTFail("revoked transport accepted") }
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
    }

    func testRealDraftCallbackDropsRevokedLifetimeAndNewEpochStillCommits() throws {
        SessionManager.shared.currentUser = makeTestUser(id: accountId)
        let drafts = BearyDraftSync.shared
        drafts.noteLoggedOut()
        let old = StubICloudTransport(entries: [])
        let fresh = StubICloudTransport(entries: [])
        let oldId = UUID().uuidString
        let freshId = UUID().uuidString
        defer {
            drafts.noteLoggedOut()
            if let snapshot = BearyDraftStore.syncSnapshot(forAccount: accountId) {
                _ = BearyDraftStore.applySyncedDrafts(upserts: [], deletedIds: [oldId, freshId],
                    forAccount: accountId, expectedVersion: snapshot.version)
            }
        }
        func record(_ id: String) throws -> BearyDraftSyncRecord {
            let draft = BearyDraft(draftId: id, content: "fixture", images: [],
                clientReq: UUID().uuidString, updatedAt: Date().timeIntervalSince1970,
                quoteImages: [], quoteDeleted: false)
            return try XCTUnwrap(BearyDraftSync.record(for: draft))
        }
        let staleRecord = try record(oldId)
        let freshRecord = try record(freshId)
        let first = expectation(description: "old real draft request captured")
        var oldCallback: ((Result<[BearyDraftSyncRecord], APIError>) -> Void)?
        old.draftExchange = { _, callback in
            oldCallback = callback
            first.fulfill()
        }
        let identity = BearyTransportCommitIdentity(accountId: accountId, transport: old)
        XCTAssertTrue(identity.isCurrent(transport: old))
        XCTAssertFalse(identity.isCurrent(transport: fresh))
        drafts.kickIfNeeded(userId: accountId, force: true, road: (.iCloud, old))
        wait(for: [first], timeout: 5)
        old.lifecycle?.revoke()
        BearySyncRouter.invalidateICloudRuns()
        try XCTUnwrap(oldCallback)(.success([staleRecord]))
        // The synchronous peer negotiation drains the real draft queue.
        _ = drafts.serveNegotiate(remote: [], presentHashes: [], accountId: accountId,
                                  owner: BearyDraftExchangeOwner(accountId: accountId))
        XCTAssertFalse(BearyDraftStore.loadAll(forAccount: accountId).contains { $0.draftId == oldId })
        let second = expectation(description: "fresh real draft request captured")
        var freshCallback: ((Result<[BearyDraftSyncRecord], APIError>) -> Void)?
        fresh.draftExchange = { _, callback in
            freshCallback = callback
            second.fulfill()
        }
        drafts.kickIfNeeded(userId: accountId, force: true, road: (.iCloud, fresh))
        wait(for: [second], timeout: 5)
        try XCTUnwrap(freshCallback)(.success([freshRecord]))
        _ = drafts.serveNegotiate(remote: [], presentHashes: [], accountId: accountId,
                                  owner: BearyDraftExchangeOwner(accountId: accountId))
        XCTAssertTrue(BearyDraftStore.loadAll(forAccount: accountId).contains { $0.draftId == freshId })

        // A valid transport lifetime is not sufficient: deletion can commit
        // while a request is in flight without changing the transport epoch.
        let third = expectation(description: "same-epoch request captured before local delete")
        let sameEpochIdentity = BearyTransportCommitIdentity(accountId: accountId, transport: fresh)
        var lateCallback: ((Result<[BearyDraftSyncRecord], APIError>) -> Void)?
        fresh.draftExchange = { _, callback in
            lateCallback = callback
            third.fulfill()
        }
        drafts.kickIfNeeded(userId: accountId, force: true, road: (.iCloud, fresh))
        wait(for: [third], timeout: 5)
        let snapshot = try XCTUnwrap(BearyDraftStore.syncSnapshot(forAccount: accountId))
        XCTAssertTrue(BearyDraftStore.applySyncedDrafts(upserts: [], deletedIds: [freshId],
            forAccount: accountId, expectedVersion: snapshot.version))
        XCTAssertTrue(sameEpochIdentity.isCurrent(transport: fresh))
        try XCTUnwrap(lateCallback)(.success([freshRecord]))
        _ = drafts.serveNegotiate(remote: [], presentHashes: [], accountId: accountId,
                                  owner: BearyDraftExchangeOwner(accountId: accountId))
        XCTAssertFalse(BearyDraftStore.loadAll(forAccount: accountId).contains { $0.draftId == freshId })
    }

    func testReceivedDraftExchangeOwnerCannotAcquireNewClearEpoch() throws {
        SessionManager.shared.currentUser = makeTestUser(id: accountId)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let old = BearyDraftExchangeOwner(accountId: accountId)
        XCTAssertTrue(old.isCurrent())
        // Isolated checkpoint fixture only; no app archive or CloudKit.
        _ = BearyCloudKitCheckpointStore.clear(directory: root)
        XCTAssertFalse(old.isCurrent())
        let fresh = BearyDraftExchangeOwner(accountId: accountId)
        XCTAssertTrue(fresh.isCurrent())
        let sync = BearyDraftSync.shared
        XCTAssertNil(sync.serveNegotiate(remote: [], presentHashes: [], accountId: accountId, owner: old))
        XCTAssertNil(sync.serveExchange(remote: [], accountId: accountId, owner: old))
        SessionManager.shared.currentUser = makeTestUser(id: accountId + 1)
        XCTAssertFalse(fresh.isCurrent())
    }

    func testDraftExchangeCapturedDuringDurableClearNeverBecomesAdmitted() {
        SessionManager.shared.currentUser = makeTestUser(id: accountId)
        // This XCTest runner's isolated defaults, restored even on failure.
        let key = BearyLocalClearDurableState.inflightKey
        let prior = UserDefaults.standard.object(forKey: key)
        defer {
            if let prior { UserDefaults.standard.set(prior, forKey: key) }
            else { UserDefaults.standard.removeObject(forKey: key) }
        }
        BearyLocalClearDurableState.markCompleted()
        let before = BearyDraftExchangeOwner(accountId: accountId)
        XCTAssertTrue(before.isCurrent())
        BearyLocalClearDurableState.markUnresolved()
        XCTAssertFalse(before.isCurrent())
        let during = BearyDraftExchangeOwner(accountId: accountId)
        XCTAssertFalse(during.isCurrent())
        XCTAssertNil(BearyDraftSync.shared.serveExchange(remote: [], accountId: accountId, owner: during))
        BearyLocalClearDurableState.markCompleted()
        XCTAssertFalse(during.isCurrent())
        XCTAssertTrue(BearyDraftExchangeOwner(accountId: accountId).isCurrent())
    }

    func testCommitIdentityRejectsAccountPurgeAndRouteChangesIndependently() {
        let identity = BearyTransportCommitIdentity(accountId: 1, kind: .lan, routeEpoch: 2, authEpoch: 3, purgeGeneration: 4)
        func valid(account: Int = 1, route: Int = 2, auth: Int = 3, purge: Int = 4, active: Bool = true) -> Bool {
            identity.matches(accountId: account, kind: .lan, routeEpoch: route,
                             authEpoch: auth, purgeGeneration: purge, transportActive: active)
        }
        XCTAssertTrue(valid())
        XCTAssertFalse(valid(account: 9))
        XCTAssertFalse(valid(route: 9))
        XCTAssertFalse(valid(auth: 9))
        XCTAssertFalse(valid(purge: 9))
        XCTAssertFalse(valid(active: false))
    }

    func testConstructionDoesNotTouchCloudKit() {
        // 测试进程无 entitlement：构造 transport 绝不能调任何 CloudKit
        // API（调了即杀 host）。本测试能跑完即是断言；isAvailable 在
        // token 门控的探针跑过之前恒为 false（这里不跑探针）。
        let transport = BearyCloudKitSync(accountId: accountId)
        XCTAssertEqual(transport.transportKind, .iCloud)
        XCTAssertFalse(transport.isAvailable)
    }

    func testIsEnabledDefaultsOnAndRoundTrips() {
        UserDefaults.standard.removeObject(forKey: "beary.icloudSync.enabled")
        XCTAssertTrue(BearyCloudKitSync.isEnabled)
        BearyCloudKitSync.isEnabled = false
        XCTAssertFalse(BearyCloudKitSync.isEnabled)
        BearyCloudKitSync.isEnabled = true
        XCTAssertTrue(BearyCloudKitSync.isEnabled)
    }

    func testRouterReturnsNilWhenICloudDisabled() {
        BearyCloudKitSync.isEnabled = false
        XCTAssertNil(BearySyncRouter.iCloudTransport(for: accountId))
    }

    func testICloudEpochBumpsOnInvalidate() {
        let before = BearySyncRouter.iCloudEpoch
        BearySyncRouter.invalidateICloudRuns()
        XCTAssertEqual(BearySyncRouter.iCloudEpoch, before + 1)
        XCTAssertEqual(BearySyncRouter.epoch(for: .iCloud), BearySyncRouter.iCloudEpoch)
        XCTAssertEqual(BearySyncRouter.epoch(for: .lan), BearySyncRouter.lanEpoch)
        XCTAssertEqual(BearySyncRouter.epoch(for: .cloud), BearyAPI.shared.authEpoch)
    }

    // MARK: - Account fingerprint gate (D22, pure logic, no CloudKit)

    func testAccountGateDecision() {
        // 从未记过指纹（新装／升级首跑）以当前账号为基线，不弹；
        // 对得上放行；对不上即换账号，停同步确认。
        XCTAssertEqual(
            BearyICloudAccountGate.decision(stored: nil, current: "abc"),
            .baseline)
        XCTAssertEqual(
            BearyICloudAccountGate.decision(stored: "", current: "abc"),
            .baseline)
        XCTAssertEqual(
            BearyICloudAccountGate.decision(stored: "abc", current: "abc"),
            .matched)
        XCTAssertEqual(
            BearyICloudAccountGate.decision(stored: "abc", current: "xyz"),
            .changed)
    }

    func testAccountGateFingerprintIsHashNotRawId() {
        let fingerprint = BearyICloudAccountGate.fingerprint(
            userRecordName: "_0123456789abcdef")
        XCTAssertEqual(fingerprint.count, 64)
        XCTAssertTrue(BearyCloudKitSync.isContentHash(fingerprint))
        XCTAssertFalse(fingerprint.contains("0123456789abcdef"))
        XCTAssertEqual(
            fingerprint,
            BearyICloudAccountGate.fingerprint(
                userRecordName: "_0123456789abcdef"))
        XCTAssertNotEqual(
            fingerprint,
            BearyICloudAccountGate.fingerprint(userRecordName: "_other"))
    }

    func testZoneMissingGateMatrix() {
        // 本机无日记、区从未建过：新装首同步直接建区，不弹。
        XCTAssertFalse(BearyICloudAccountGate.zoneMissingNeedsGate(
            localHasEntries: false))
        // 本机有日记而当前账号无区：首次上传（含暗格）先确认。
        XCTAssertTrue(BearyICloudAccountGate.zoneMissingNeedsGate(
            localHasEntries: true))
        // 区曾经存在被删：本机空了也不自动重建，先确认。
        BearyICloudAccountGate.noteZoneReady()
        XCTAssertTrue(BearyICloudAccountGate.zoneMissingNeedsGate(
            localHasEntries: false))
        // 用户确认继续后允许重建；重建就绪后恢复删区判定。
        BearyICloudAccountGate.notePending(
            reason: .zoneDeleted, currentFingerprint: "fp-current")
        BearyICloudAccountGate.acceptCurrentAccount()
        XCTAssertFalse(BearyICloudAccountGate.zoneMissingNeedsGate(
            localHasEntries: true))
        XCTAssertEqual(BearyICloudAccountGate.storedFingerprint, "fp-current")
        XCTAssertFalse(BearyICloudAccountGate.isPending)
        BearyICloudAccountGate.noteZoneReady()
        XCTAssertTrue(BearyICloudAccountGate.zoneMissingNeedsGate(
            localHasEntries: false))
    }

    func testNoteCloudDataDeletedResetsGateKeepsFingerprint() {
        BearyICloudAccountGate.recordBaseline("fp-current")
        BearyICloudAccountGate.noteZoneReady()
        XCTAssertTrue(BearyICloudAccountGate.zoneMissingNeedsGate(
            localHasEntries: true))
        BearyICloudAccountGate.notePending(
            reason: .zoneDeleted, currentFingerprint: "fp-current")
        XCTAssertTrue(BearyICloudAccountGate.isPending)
        // App 内主动删云端成功后：待确认清、指纹不动、给重建许可，
        // 下次同步当新容器不弹确认；新区就绪后删区门恢复。
        BearyICloudAccountGate.noteCloudDataDeleted()
        XCTAssertFalse(BearyICloudAccountGate.isPending)
        XCTAssertEqual(BearyICloudAccountGate.storedFingerprint, "fp-current")
        XCTAssertFalse(BearyICloudAccountGate.zoneKnown)
        XCTAssertTrue(BearyICloudAccountGate.zoneRecreateApproved)
        XCTAssertFalse(BearyICloudAccountGate.zoneMissingNeedsGate(
            localHasEntries: true))
        BearyICloudAccountGate.noteZoneReady()
        XCTAssertTrue(BearyICloudAccountGate.zoneMissingNeedsGate(
            localHasEntries: true))
    }

    func testConfirmedCloudDeleteCheckpointFailureBlocksRecreationAndRetriesOnlyCleanup() {
        BearyICloudAccountGate.recordBaseline("fp-current")
        BearyICloudAccountGate.noteZoneReady()
        var localClearAttempts = 0
        XCTAssertFalse(BearyICloudAccountGate.noteCloudDataDeleted(clearCheckpoint: {
            localClearAttempts += 1
            return false
        }))
        XCTAssertTrue(BearyICloudAccountGate.hasPendingCloudDeleteCheckpoint)
        XCTAssertTrue(BearyCloudKitSync.isDeletingCloudData)
        XCTAssertFalse(BearyICloudAccountGate.zoneRecreateApproved)
        XCTAssertTrue(BearyICloudAccountGate.zoneMissingNeedsGate(localHasEntries: false))
        XCTAssertFalse(BearyICloudAccountGate.finishPendingCloudDeleteCheckpoint(clearCheckpoint: {
            localClearAttempts += 1
            return false
        }))
        XCTAssertTrue(BearyICloudAccountGate.hasPendingCloudDeleteCheckpoint)
        XCTAssertTrue(BearyICloudAccountGate.finishPendingCloudDeleteCheckpoint(clearCheckpoint: {
            localClearAttempts += 1
            return true
        }))
        XCTAssertFalse(BearyICloudAccountGate.hasPendingCloudDeleteCheckpoint)
        XCTAssertFalse(BearyCloudKitSync.isDeletingCloudData)
        XCTAssertFalse(BearyICloudAccountGate.zoneRecreateApproved)
        XCTAssertTrue(BearyICloudAccountGate.zoneMissingNeedsGate(localHasEntries: false))
        XCTAssertEqual(BearyICloudAccountGate.storedFingerprint, "fp-current")
        XCTAssertTrue(BearyICloudAccountGate.finishPendingCloudDeleteCheckpoint(clearCheckpoint: {
            XCTFail("Already settled receipt must not clear checkpoints again")
            return false
        }))
        XCTAssertEqual(localClearAttempts, 3)
    }

    func testCloudDeleteAuthorityDoesNotRebindAfterIdentityReplacement() {
        let original = NSString(string: "synthetic-original")
        let replacement = NSString(string: "synthetic-replacement")
        let authority = BearyCloudKitSync.CloudDeleteAuthority(token: original)
        XCTAssertTrue(authority.matches(NSString(string: "synthetic-original")))
        XCTAssertFalse(authority.matches(replacement))
        XCTAssertFalse(authority.matches(nil))

        var current: BearyCloudKitSync.CloudDeleteAuthority.Token? = replacement
        var clears = 0
        XCTAssertFalse(authority.clearCheckpointIfCurrent(currentToken: { current }, clear: {
            clears += 1
            return true
        }))
        XCTAssertEqual(clears, 0, "A stale receipt must not clear the replacement identity")
        current = original
        XCTAssertFalse(authority.clearCheckpointIfCurrent(currentToken: { current }, clear: {
            clears += 1
            current = replacement
            return true
        }))
        XCTAssertEqual(clears, 1, "An in-flight identity change invalidates the cleanup receipt")
        current = original
        XCTAssertTrue(authority.clearCheckpointIfCurrent(currentToken: { current }, clear: {
            clears += 1
            return true
        }))
        XCTAssertEqual(clears, 2)
    }

    func testConfirmedCloudDeleteAuthorityChangedDoesNotApproveRecreate() {
        BearyICloudAccountGate.recordBaseline("fp-old")
        XCTAssertTrue(BearyICloudAccountGate.noteCloudDataDeleted(allowRecreate: false, clearCheckpoint: { true }))
        XCTAssertFalse(BearyICloudAccountGate.hasPendingCloudDeleteCheckpoint)
        XCTAssertFalse(BearyICloudAccountGate.zoneRecreateApproved)
        XCTAssertTrue(BearyICloudAccountGate.zoneMissingNeedsGate(localHasEntries: false))
        XCTAssertEqual(BearyICloudAccountGate.storedFingerprint, "fp-old")
    }

    func testAccountGatePendingBlocksAvailabilityAndLocalOnlyKeepsFingerprint() {
        BearyICloudAccountGate.recordBaseline("fp-old")
        BearyICloudAccountGate.notePending(
            reason: .accountChanged, currentFingerprint: "fp-new")
        XCTAssertTrue(BearyICloudAccountGate.isPending)
        XCTAssertEqual(BearyICloudAccountGate.pendingReason, .accountChanged)
        // 待确认时整路不可用（选路不走 iCloud）。
        let transport = BearyCloudKitSync(accountId: accountId)
        XCTAssertFalse(transport.isAvailable)
        // 选仅本地只清待确认：指纹保留旧账号，日后重开再检出。
        BearyICloudAccountGate.dismissPending()
        XCTAssertFalse(BearyICloudAccountGate.isPending)
        XCTAssertEqual(BearyICloudAccountGate.storedFingerprint, "fp-old")
        XCTAssertEqual(
            BearyICloudAccountGate.decision(
                stored: BearyICloudAccountGate.storedFingerprint,
                current: "fp-new"),
            .changed)
    }

    // MARK: - Device-only gate (never leaves the device)

    func testDeviceOnlyEntriesNeverPush() {
        // 只留本机不上云：三条写路都经 recordForPublish 组装记录，
        // 这道门是唯一的放行判断；归档的篇照常同步（标记随 mapping 走）。
        var deviceOnly = BearySyncTestHelpers.makeEntry(id: "e-device-only", createdAtMs: 1735689600000)
        deviceOnly.deviceOnly = true
        XCTAssertFalse(BearyCloudKitSync.shouldPushEntry(deviceOnly))

        var archived = BearySyncTestHelpers.makeEntry(id: "e-archived", createdAtMs: 1735689600000)
        archived.archived = 1
        archived.archivedAt = 1735690000000
        XCTAssertTrue(BearyCloudKitSync.shouldPushEntry(archived))

        let plain = BearySyncTestHelpers.makeEntry(id: "e-plain", createdAtMs: 1735689600000)
        XCTAssertTrue(BearyCloudKitSync.shouldPushEntry(plain))

        // 本地独有照常随对端同步（isSyncable 档），只挡只留本机；
        // 与回收站、附件和墓碑同一传播档。
        var localOrigin = BearySyncTestHelpers.makeEntry(id: "e-local-origin", createdAtMs: 1735689600000)
        localOrigin.localOrigin = true
        XCTAssertTrue(BearyCloudKitSync.shouldPushEntry(localOrigin))
    }

    func testSyncExclusionPredicateTiers() {
        // 对端传播与本地保留是正交的判定；Entry 与 TrashItem 同口径。
        func entry(id: String = "e-tier", deviceOnly: Bool, localOrigin: Bool) -> Entry {
            var e = BearySyncTestHelpers.makeEntry(id: id, createdAtMs: 1735689600000)
            e.deviceOnly = deviceOnly ? true : nil
            e.localOrigin = localOrigin ? true : nil
            return e
        }
        func trash(deviceOnly: Bool, localOrigin: Bool) -> TrashItem {
            TrashItem(id: "t-tier", content: nil, createdAt: nil, publishAt: nil,
                      deletedAt: nil, daysLeft: nil,
                      isDeviceOnly: deviceOnly, isLocalOrigin: localOrigin)
        }
        for (deviceOnly, localOrigin, isLocalOnly, isSyncable) in [
            (false, false, false, true),
            (true, false, true, false),
            (false, true, true, true),
            (true, true, true, false),
        ] {
            let e = entry(deviceOnly: deviceOnly, localOrigin: localOrigin)
            XCTAssertEqual(e.isLocalOnly, isLocalOnly)
            XCTAssertEqual(e.isLocalOnlyEntry, isLocalOnly)
            XCTAssertEqual(e.isSyncable, isSyncable)
            let t = trash(deviceOnly: deviceOnly, localOrigin: localOrigin)
            XCTAssertEqual(t.isLocalOnly, isLocalOnly)
            XCTAssertEqual(t.isSyncable, isSyncable)
        }
        XCTAssertEqual(Entry.deviceOnlyIds(in: [
            entry(id: "e-device", deviceOnly: true, localOrigin: false),
            entry(id: "e-local", deviceOnly: false, localOrigin: true),
            entry(id: "e-plain", deviceOnly: false, localOrigin: false),
        ]), ["e-device"])
    }

    func testVerifiedEmptyDiaryCanExchangeBooksButMissingMarkerCannot() throws {
        XCTAssertTrue(BearyEntrySyncStore.commitFullSync(accountId: accountId, grouped: [:]))
        let proof = try XCTUnwrap(BearyEntrySync.diaryAdmission(accountId: accountId))
        XCTAssertFalse(proof.permits(.comment, "unknown"))
        XCTAssertNotNil(BearyBookSync.shared.localSnapshot(accountId: accountId))
        let marker = try XCTUnwrap(BearyEntrySyncStore.completionMarkerURL(accountId: accountId))
        try FileManager.default.removeItem(at: marker)
        XCTAssertNil(BearyBookSync.shared.localSnapshot(accountId: accountId))
    }

    func testAvatarOnlyDoesNotRewriteUnresolvedLegacyPayloadAndConvergesAfterRestart() throws {
        XCTAssertTrue(BearyEntrySyncStore.commitFullSync(accountId: accountId, grouped: [:]))
        let proof = try XCTUnwrap(BearyEntrySync.diaryAdmission(accountId: accountId))
        let unknown = BearyCommentSyncRecord(uuid: "fixture-id", entryId: "fixture-owner",
            content: "private-canary", imageHash: nil, createdAt: 10, deleted: false)
        let old = BearyProfileAssetsSet(avatar: .empty, comments: [unknown])
        let bytes = try JSONEncoder().encode(old)
        let local = BearyProfileAssetsSet(avatar: .init(hash: String(repeating: "a", count: 64),
            updatedAt: 20, deviceId: "fixture"), comments: [unknown])
        let plan = local.legacyExchange(remote: old, proof: proof)
        XCTAssertNil(plan.outgoing)
        XCTAssertEqual(plan.deferred, [unknown.entryId])
        let avatar = try XCTUnwrap(local.avatarChange(over: old))
        XCTAssertTrue(avatar.isAvatarOnly)
        XCTAssertFalse(local.isAvatarOnly)
        let encoded = try JSONEncoder().encode(avatar)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("private-canary"))
        let restarted = try JSONDecoder().decode(BearyProfileAssetsSet.self, from: encoded)
        let legacy = try JSONDecoder().decode(BearyProfileAssetsSet.self, from: bytes)
        XCTAssertEqual(legacy, old)
        let combined = legacy.resolvingAvatar(restarted.avatar)
        XCTAssertEqual(combined.comments, [unknown])
        XCTAssertEqual(combined.avatar, local.avatar)
        XCTAssertNil(local.avatarChange(over: combined))
        var removed = combined
        removed.avatar = .init(hash: nil, updatedAt: 21, deviceId: "fixture")
        XCTAssertEqual(removed.resolvingAvatar(restarted.avatar), removed)
        XCTAssertNil(restarted.avatarChange(over: removed))
        XCTAssertTrue(try XCTUnwrap(removed.avatarChange(over: combined)).isAvatarOnly)
        let row = BearySyncTestHelpers.makeEntry(id: unknown.entryId, createdAtMs: 1735689600000)
        XCTAssertTrue(BearyEntrySyncStore.upsertEntry(accountId: accountId, entry: row))
        XCTAssertFalse(proof.current)
        XCTAssertNil(local.legacyExchange(remote: combined, proof: proof).outgoing)
        let current = try XCTUnwrap(BearyEntrySync.diaryAdmission(accountId: accountId))
        XCTAssertEqual(local.legacyExchange(remote: combined, proof: current).outgoing, combined)
        XCTAssertTrue(avatar.acceptsAvatarReceipt(local.avatar, proof: current, lifetimeCurrent: true))
        XCTAssertFalse(avatar.acceptsAvatarReceipt(.empty, proof: current, lifetimeCurrent: true))
        XCTAssertFalse(avatar.acceptsAvatarReceipt(local.avatar, proof: current, lifetimeCurrent: false))
        BearySyncTestHelpers.purgeSyncStores(accountId: accountId)
        XCTAssertFalse(avatar.acceptsAvatarReceipt(local.avatar, proof: current, lifetimeCurrent: true))
    }

    func testDiaryDependentRetryAndDamagedDay() throws {
        let date = 1735689600000
        let id = "queued-dependent"
        var row = BearySyncTestHelpers.makeEntry(id: id, createdAtMs: date)
        XCTAssertTrue(BearyEntrySyncStore.commitFullSync(accountId: accountId, grouped: ["2025-01-01": [row]]))
        let original = try XCTUnwrap(BearyEntrySync.diaryAdmission(accountId: accountId))
        XCTAssertTrue(original.permits(.attachment, id))
        XCTAssertFalse(original.permits(nil, id))
        let frame = try XCTUnwrap(BearyEntrySyncStore.RowSnapshot.capture())
        var sent = 0
        XCTAssertTrue(frame.submitExport { sent += 1 })
        let aggregate = BearyProfileAssetsSet(
            avatar: BearyAvatarSyncRecord(hash: nil, updatedAt: 12, deviceId: "fixture"),
            comments: [id, "unknown"].map {
                BearyCommentSyncRecord(uuid: $0, entryId: $0, content: "fixture",
                                       imageHash: nil, createdAt: 11, deleted: false)
            })
        let plan = aggregate.legacyExchange(remote: .empty, proof: original)
        XCTAssertEqual(plan.deferred, ["unknown"])
        let wire = try JSONEncoder().encode(XCTUnwrap(plan.outgoing))
        let decoded = try JSONDecoder().decode(BearyProfileAssetsSet.self, from: wire)
        XCTAssertEqual(decoded.avatar, aggregate.avatar)
        XCTAssertEqual(decoded.comments.map { $0.entryId }, [id])
        XCTAssertNil(decoded.legacyExchange(remote: aggregate, proof: original).outgoing)
        XCTAssertEqual(aggregate.comments.count, 2)
        row.deviceOnly = true
        row.updatedAt = date + 1
        XCTAssertTrue(BearyEntrySyncStore.upsertEntry(accountId: accountId, entry: row))
        XCTAssertFalse(frame.submitExport { sent += 1 })
        XCTAssertEqual(sent, 1)
        XCTAssertNil(aggregate.legacyExchange(remote: .empty, proof: original).outgoing)
        XCTAssertFalse(original.permits(.attachment, id))
        let local = try XCTUnwrap(BearyEntrySync.diaryAdmission(accountId: accountId))
        XCTAssertFalse(local.permits(.assignment, id))
        let filtered = try XCTUnwrap(aggregate.legacyExchange(remote: decoded, proof: local).outgoing)
        XCTAssertTrue(filtered.comments.isEmpty)
        XCTAssertEqual(filtered.avatar, aggregate.avatar)
        let file = try XCTUnwrap(BearyEntrySyncStore.dayFileURL(accountId: accountId, dayKey: "2025-01-01"))
        try Data([0xff]).write(to: file)
        XCTAssertNil(BearyEntrySync.diaryAdmission(accountId: accountId))
        try FileManager.default.removeItem(at: file)
        XCTAssertNil(BearyEntrySync.diaryAdmission(accountId: accountId))
    }

    func testCloudTrashQuoteReferenceProjectionAndEcho() throws {
        let date = 1735689600000
        let outerID = "quoted-outer"
        let sourceID = "quoted-source"
        var source = BearySyncTestHelpers.makeEntry(id: sourceID, createdAtMs: date)
        source.isMine = true
        var outer = BearySyncTestHelpers.makeEntry(id: outerID, createdAtMs: date)
        outer.isMine = true
        outer.quoteId = sourceID
        outer.quote = try JSONDecoder().decode(Quote.self, from: Data("""
            {"id":"quoted-source","content":"synthetic-private-canary","images":["synthetic-image-key"]}
            """.utf8))
        var item = BearySyncTestHelpers.makeTrashItem(id: outerID, deletedAtMs: date + 100)
        item.entrySnapshot = outer
        XCTAssertTrue(BearyEntrySyncStore.commitFullSync(accountId: accountId, grouped: ["2025-01-01": [source]]))
        XCTAssertTrue(BearyTrashSyncStore.saveAll(accountId: accountId, items: [item]))

        let allowed = try XCTUnwrap(BearyEntrySync.diaryAdmission(accountId: accountId))
        XCTAssertTrue(allowed.permitsQuoteReference(sourceID))
        XCTAssertFalse(allowed.permitsQuoteReference("missing"))
        let record = try XCTUnwrap(BearyCloudKitRecord.record(forTrash: item, quoteProof: allowed))
        let allowedReply = try XCTUnwrap(BearyCloudKitRecord.trashItem(from: record, verifyingIdentity: true))
        XCTAssertNil(allowedReply.entrySnapshot?.quote)
        XCTAssertEqual(allowedReply.entrySnapshot?.quoteId, sourceID)
        XCTAssertTrue(BearyCloudKitRecord.admitsTrashPayload(record, proof: allowed))
        XCTAssertTrue(BearyCloudKitRecord.isTrashProjectionEcho(allowedReply, local: item, proof: allowed))
        var newer = allowedReply
        newer.entrySnapshot?.updatedAt = date + 500
        XCTAssertFalse(BearyCloudKitRecord.isTrashProjectionEcho(newer, local: item, proof: allowed))

        // A previously queued permissive v1 payload must fail the real send gate.
        let old = try XCTUnwrap(BearyCloudKitRecord.record(forTrash: item))
        old["payload"] = String(decoding: try JSONEncoder().encode(item), as: UTF8.self) as NSString
        XCTAssertFalse(BearyCloudKitRecord.admitsTrashPayload(old, proof: allowed))

        source.deviceOnly = true
        source.updatedAt = date + 1
        XCTAssertTrue(BearyEntrySyncStore.upsertEntry(accountId: accountId, entry: source))
        let restricted = try XCTUnwrap(BearyEntrySync.diaryAdmission(accountId: accountId))
        XCTAssertFalse(allowed.permitsQuoteReference(sourceID))
        XCTAssertFalse(restricted.permitsQuoteReference(sourceID))
        XCTAssertFalse(BearyCloudKitRecord.admitsTrashPayload(record, proof: restricted))
        XCTAssertTrue(BearyCloudKitRecord.update(record, withTrash: item, quoteProof: restricted))
        let stripped = try XCTUnwrap(BearyCloudKitRecord.trashItem(from: record, verifyingIdentity: true))
        XCTAssertNil(stripped.entrySnapshot?.quote)
        XCTAssertNil(stripped.entrySnapshot?.quoteId)
        XCTAssertTrue(BearyCloudKitRecord.admitsTrashPayload(record, proof: restricted))
        XCTAssertTrue(BearyCloudKitRecord.isTrashProjectionEcho(stripped, local: item, proof: restricted))
        XCTAssertEqual(item.entrySnapshot?.quote?.content, "synthetic-private-canary")
        XCTAssertEqual(item.entrySnapshot?.quote?.images, ["synthetic-image-key"])
        var receipt = try BearyEntrySyncStore.admittedTrash(stripped, account: accountId)
        receipt.projectedLegacySnapshot = true
        XCTAssertTrue(BearyTrashSyncStore.mergeTrashPage(accountId: accountId, items: [receipt]))
        let saved = try XCTUnwrap(BearyTrashSyncStore.loadAll(accountId: accountId)?.first)
        XCTAssertEqual(saved.entrySnapshot?.quoteId, sourceID)
        XCTAssertEqual(saved.entrySnapshot?.quote?.content, "synthetic-private-canary")
    }

    func testDeviceOnlyTrashRestoreAndPurgeNeverAuthorizeDependents() throws {
        let date = 1735689600000
        let id = "private-lifecycle"
        defer { BearyTombstoneStore.clearAll(accountId: accountId) }
        XCTAssertTrue(BearyEntrySyncStore.commitFullSync(accountId: accountId, grouped: [:]))
        var item = BearySyncTestHelpers.makeTrashItem(id: id, deletedAtMs: date)
        item.isDeviceOnly = true
        XCTAssertTrue(BearyTrashSyncStore.saveAll(accountId: accountId, items: [item]))
        let trash = try XCTUnwrap(BearyEntrySync.diaryAdmission(accountId: accountId))
        XCTAssertFalse(trash.permits(.bookmark, id))
        XCTAssertFalse(trash.permitsTrash(id))
        var row = BearySyncTestHelpers.makeEntry(id: id, createdAtMs: date)
        row.deviceOnly = true
        XCTAssertTrue(BearyEntrySyncStore.commitFullSync(accountId: accountId, grouped: ["2025-01-01": [row]]))
        XCTAssertTrue(BearyTrashSyncStore.saveAll(accountId: accountId, items: []))
        let restored = try XCTUnwrap(BearyEntrySync.diaryAdmission(accountId: accountId))
        XCTAssertFalse(restored.permits(.comment, id))
        BearyTombstoneStore.record(.purge, entryId: id, accountId: accountId, localOnly: true)
        XCTAssertFalse(BearyTombstoneStore.purgeRecords(accountId: accountId).contains { $0.entryId == id })
        let purged = try XCTUnwrap(BearyEntrySync.diaryAdmission(accountId: accountId))
        XCTAssertTrue(purged.excluded.contains(id))
        XCTAssertFalse(purged.permits(.attachment, id))
    }

    func testPendingOriginKeepsPeerAttachmentsAndPurgeAuthority() throws {
        BearyTombstoneStore.clearAll(accountId: accountId)
        defer { BearyTombstoneStore.clearAll(accountId: accountId) }
        let date = 1735689600000
        var ordinary = BearySyncTestHelpers.makeEntry(id: "origin-plain", createdAtMs: date)
        ordinary.authorId = accountId
        ordinary.isMine = true
        var pending = BearySyncTestHelpers.makeEntry(id: "origin-pending", createdAtMs: date)
        pending.authorId = accountId
        pending.isMine = true
        var device = BearySyncTestHelpers.makeEntry(id: "origin-device-only", createdAtMs: date)
        device.authorId = accountId
        device.isMine = true
        XCTAssertTrue(BearyEntrySyncStore.commitFullSync(accountId: accountId, grouped: [
            "2025-01-01": [ordinary, pending, device]
        ]))
        XCTAssertTrue(BearyTrashSyncStore.saveAll(accountId: accountId, items: []))
        // These entries already existed in the synchronized archive before the offline edits.
        pending.localOrigin = true
        pending.updatedAt = date + 1
        pending.archived = 1
        pending.faceLocked = 1
        device.localOrigin = true
        device.deviceOnly = true
        XCTAssertTrue(BearyEntrySyncStore.upsertEntry(accountId: accountId, entry: pending))
        XCTAssertTrue(BearyEntrySyncStore.upsertEntry(accountId: accountId, entry: device))
        for id in ["origin-plain", "origin-pending", "origin-device-only"] {
            let dir = try XCTUnwrap(BearyDiaryAttachmentStore.entryDirectory(entryId: id, accountId: accountId))
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let file = UUID().uuidString + ".pdf"
            let data = Data("fixture".utf8)
            try data.write(to: dir.appendingPathComponent(file))
            BearyDiaryAttachmentStore.saveEntryAttachments([
                BearyDiaryAttachment(id: UUID().uuidString, fileName: "fixture.pdf",
                                    storedName: file, size: data.count, mimeType: "application/pdf")
            ], entryId: id, accountId: accountId)
        }
        defer {
            for id in ["origin-plain", "origin-pending", "origin-device-only"] {
                _ = BearyDiaryAttachmentStore.revokeEntryAttachmentReplica(entryId: id, accountId: accountId)
            }
        }
        func assertAttachmentScope() throws {
            let excluded = try XCTUnwrap(BearyEntrySync.syncExcludedEntryIds(accountId: accountId))
            XCTAssertFalse(excluded.contains("origin-pending"))
            XCTAssertFalse(excluded.contains("origin-plain"))
            XCTAssertTrue(excluded.contains("origin-device-only"))
            let records = BearyDiaryAttachmentStore.syncRecords(accountId: accountId, excludedEntryIds: excluded)
            let owners = Set(records.filter { $0.deleted == 0 }.map { $0.entryId })
            XCTAssertTrue(owners.contains("origin-pending"))
            XCTAssertTrue(owners.contains("origin-plain"))
            XCTAssertFalse(owners.contains("origin-device-only"))
        }
        try assertAttachmentScope()
        for entry in [pending, device, ordinary] {
            XCTAssertTrue(BearyTombstonePropagation.writeDeleteTombstone(
                accountId: accountId, entry: entry, retentionDays: 30))
        }
        try assertAttachmentScope()
        let trash = try XCTUnwrap(BearyTrashSyncStore.loadAll(accountId: accountId))
        let pendingTrash = try XCTUnwrap(trash.first { $0.id == "origin-pending" })
        let deviceTrash = try XCTUnwrap(trash.first { $0.id == "origin-device-only" })
        let ordinaryTrash = try XCTUnwrap(trash.first { $0.id == "origin-plain" })
        XCTAssertTrue(pendingTrash.isLocalOrigin)
        XCTAssertTrue(pendingTrash.isSyncable)
        XCTAssertTrue(pendingTrash.isVaulted)
        XCTAssertTrue(pendingTrash.isFaceLocked)
        XCTAssertNotNil(BearyCloudKitRecord.record(forTrash: pendingTrash))
        XCTAssertNotNil(BearyCloudKitRecord.record(forTrash: ordinaryTrash))
        XCTAssertNil(BearyCloudKitRecord.record(forTrash: deviceTrash))
        // Restore and delete again: the local pending marker must not turn a syncable
        // entry into private-only intent, including when hidden/locked.
        let restored = try XCTUnwrap(pendingTrash.entrySnapshot)
        XCTAssertTrue(restored.isSyncable)
        XCTAssertTrue(BearyTombstonePropagation.writeRestore(accountId: accountId, entry: restored))
        XCTAssertTrue(BearyTombstonePropagation.writeDeleteTombstone(
            accountId: accountId, entry: restored, retentionDays: 30))
        let afterRestore = try XCTUnwrap(BearyTrashSyncStore.loadAll(accountId: accountId))
        for item in afterRestore {
            XCTAssertTrue(BearyTombstonePropagation.writePurge(accountId: accountId, admission: .fixture(accountId, check: { true }), item: item))
        }
        // Ambiguous historical local-only purge records retain their confidentiality.
        BearyTombstoneStore.record(.purge, entryId: "historical-local", accountId: accountId, localOnly: true)
        XCTAssertEqual(BearyTombstoneStore.ids(.purge, accountId: accountId),
                       ["origin-pending", "origin-plain", "origin-device-only", "historical-local"])
        XCTAssertEqual(Set(BearyTombstoneStore.purgeRecords(accountId: accountId).map { $0.entryId }),
                       ["origin-pending", "origin-plain"])
        // Old peer's edit cannot resurrect a permanently deleted pending entry.
        pending.updatedAt = date + 10
        XCTAssertTrue(BearyEntrySyncStore.mergeDayPage(accountId: accountId, grouped: [
            "2025-01-01": [pending]
        ]))
        XCTAssertFalse(BearyEntrySyncStore.loadDay(accountId: accountId, dayKey: "2025-01-01")?
            .contains { $0.id == "origin-pending" } ?? false)
    }

    func testReplicaMediaProofRejectsMissingAndCorruptedBytes() throws {
        var entry = BearySyncTestHelpers.makeEntry(id: "replica-proof", createdAtMs: 1735689600000)
        entry.deviceOnly = true
        let bytes = Data("fixture image".utf8)
        let key = BearyCrypto.sha256Hex(bytes)
        let local = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: local) }
        entry.images = [key]
        func complete(_ attachments: [BearyDiaryAttachment]?) -> Bool {
            BearyPrivateReplicaSafety.completeMedia(
                entry: entry, accountId: accountId, mediaURL: { _ in local },
                inlineAsset: { _, _ in false }, voiceURL: { _, _ in nil },
                attachments: { attachments }, attachmentURL: { _ in local })
        }
        XCTAssertFalse(complete([]))
        try bytes.write(to: local)
        XCTAssertTrue(complete([]))
        XCTAssertFalse(complete(nil))
        let goodAttachment = BearyDiaryAttachment(
            id: UUID().uuidString, fileName: "fixture.pdf", storedName: UUID().uuidString + ".pdf",
            size: bytes.count, mimeType: "application/pdf", contentHash: key)
        XCTAssertTrue(complete([goodAttachment]))
        try Data(repeating: 1, count: bytes.count).write(to: local)
        XCTAssertFalse(complete([]))
        XCTAssertFalse(complete([goodAttachment]))
        try bytes.write(to: local)
        entry.voiceKey = String(repeating: "a", count: 64)
        XCTAssertFalse(complete([]))
    }

    func testCommittedPrivateReplicaBlocksQueuedCleanupUntilMediaProofReturns() throws {
        // Only synthetic local fixtures. No engine or network operations.
        SessionManager.shared.currentUser = makeTestUser(id: accountId)
        let id = "replica-proof-" + UUID().uuidString
        let bytes = Data(UUID().uuidString.utf8)
        let key = BearyCrypto.sha256Hex(bytes)
        let media = BearyCloudKitSync.mediaCacheDirectory().appendingPathComponent(key)
        defer {
            try? FileManager.default.removeItem(at: media)
            BearyTombstoneStore.clearAll(accountId: accountId)
            BearyDeviceOnlyRemotePurge.cancel(entryId: id, accountId: accountId)
        }
        let date = 1735689600000
        var entry = BearySyncTestHelpers.makeEntry(id: id, createdAtMs: date)
        entry.images = [key]
        XCTAssertTrue(BearyTrashSyncStore.saveAll(accountId: accountId, items: []))
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: accountId, dayKey: "2025-01-01", entries: [entry]))
        let transport = BearyCloudKitSync(accountId: accountId)
        XCTAssertEqual(BearyPrivateReplicaSafety.localStatus(entryId: id, accountId: accountId), .ordinary)
        XCTAssertFalse(transport.maySendDiaryDeletion(entryId: id, trashRecord: false))
        XCTAssertTrue(transport.maySendDiaryDeletion(entryId: id, trashRecord: true))
        entry.deviceOnly = true
        entry.updatedAt = date + 1
        XCTAssertTrue(BearyEntrySyncStore.commitPrivacyEntry(accountId: accountId, proposal: entry))
        XCTAssertEqual(BearyPrivateReplicaSafety.localStatus(entryId: id, accountId: accountId), .incomplete)
        XCTAssertFalse(transport.maySendDiaryDeletion(entryId: id, trashRecord: false))
        XCTAssertFalse(transport.maySendDiaryDeletion(entryId: id, trashRecord: true))
        // Drain the actual proof before installing the media. No late verifier
        // can observe the next state, even when an assertion fails.
        typealias Purge = BearyDeviceOnlyRemotePurge
        var jobs: [() -> Void] = []
        var proofs: [BearyPrivateReplicaSafety.Status] = []
        var attempts: [Purge.Road] = []
        var replies: [[Purge.Road]] = []
        let probe = Purge.VerificationProbe(
            capture: { jobs.append($0) },
            didVerify: { proofs.append($0) },
            wouldSend: { attempts.append($0) })
        BearyDeviceOnlyRemotePurge.purge(entryId: id, accountId: accountId, includeServer: true,
                                         probe: probe) { replies.append($0) }
        XCTAssertEqual(jobs.count, 1)
        XCTAssertTrue(replies.isEmpty)
        XCTAssertTrue(proofs.isEmpty)
        XCTAssertTrue(attempts.isEmpty)
        XCTAssertEqual(Purge.pendingRoads(entryId: id, accountId: accountId), [.server])
        let verify = try XCTUnwrap(jobs.popLast())
        verify()
        XCTAssertTrue(jobs.isEmpty)
        XCTAssertEqual(proofs, [.incomplete])
        XCTAssertEqual(replies, [[.server]])
        XCTAssertTrue(attempts.isEmpty)
        XCTAssertEqual(Purge.pendingRoads(entryId: id, accountId: accountId), [.server])
        try bytes.write(to: media)
        XCTAssertEqual(BearyPrivateReplicaSafety.localStatus(entryId: id, accountId: accountId), .ready)
        XCTAssertTrue(transport.maySendDiaryDeletion(entryId: id, trashRecord: false))
        XCTAssertTrue(transport.maySendDiaryDeletion(entryId: id, trashRecord: true))
        // Positive control: the same probe sees a real send attempt only after
        // proof returns. It leaves the road pending without calling a transport.
        BearyDeviceOnlyRemotePurge.purge(entryId: id, accountId: accountId, includeServer: true,
                                         probe: probe) { replies.append($0) }
        XCTAssertEqual(jobs.count, 1)
        let retry = try XCTUnwrap(jobs.popLast())
        retry()
        XCTAssertTrue(jobs.isEmpty)
        XCTAssertEqual(proofs, [.incomplete, .ready])
        XCTAssertEqual(attempts, [.server])
        XCTAssertEqual(replies, [[.server], [.server]])
        XCTAssertEqual(Purge.pendingRoads(entryId: id, accountId: accountId), [.server])
        // Actual equal-length corruption must deny both queued cleanup paths.
        try Data(repeating: 0, count: bytes.count).write(to: media)
        XCTAssertEqual(BearyPrivateReplicaSafety.localStatus(entryId: id, accountId: accountId), .incomplete)
        XCTAssertFalse(transport.maySendDiaryDeletion(entryId: id, trashRecord: false))
        try bytes.write(to: media)
        XCTAssertTrue(transport.maySendDiaryDeletion(entryId: id, trashRecord: false))
        // Corrupt the main diary file even though its media is now correct.
        let day = try XCTUnwrap(BearyEntrySyncStore.dayFileURL(accountId: accountId, dayKey: "2025-01-01"))
        let original = try Data(contentsOf: day)
        try Data("invalid diary".utf8).write(to: day)
        XCTAssertEqual(BearyPrivateReplicaSafety.localStatus(entryId: id, accountId: accountId), .incomplete)
        XCTAssertFalse(transport.maySendDiaryDeletion(entryId: id, trashRecord: false))
        try original.write(to: day)
        XCTAssertTrue(transport.maySendDiaryDeletion(entryId: id, trashRecord: false))
        // A genuine permanent deletion still has its independent tombstone
        // authorization even without a local media copy.
        let purged = "purged-proof-" + UUID().uuidString
        BearyTombstoneStore.record(.purge, entryId: purged, accountId: accountId)
        XCTAssertTrue(transport.maySendDiaryDeletion(entryId: purged, trashRecord: false))
        XCTAssertTrue(transport.maySendDiaryDeletion(entryId: purged, trashRecord: true))
    }

    @MainActor
    func testQueuedReplicaCleanupRejectsDifferentOwner() async {
        typealias Purge = BearyDeviceOnlyRemotePurge
        let id = "replica-owner-" + UUID().uuidString
        SessionManager.shared.currentUser = makeTestUser(id: accountId + 1)
        defer { Purge.cancel(entryId: id, accountId: accountId) }

        // No capture: exercise the live serial utility queue. The owner check
        // must reject this job without reading a diary or contacting any road.
        let probe = Purge.VerificationProbe(
            capture: nil,
            didVerify: { _ in XCTFail("verified another owner's replica") },
            wouldSend: { _ in XCTFail("attempted another owner's purge") })
        let remaining: [Purge.Road] = await withCheckedContinuation { continuation in
            BearyDeviceOnlyRemotePurge.purge(entryId: id, accountId: accountId, includeServer: true,
                                             probe: probe) { roads in
                XCTAssertFalse(Thread.isMainThread)
                continuation.resume(returning: roads)
            }
        }
        XCTAssertEqual(remaining, [.server])
        XCTAssertEqual(Purge.pendingRoads(entryId: id, accountId: accountId), [.server])
    }

    // MARK: - Media cache (content-addressed)

    func testContentHashDetection() {
        let emptyHash = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        XCTAssertTrue(BearyCloudKitSync.isContentHash(emptyHash))
        XCTAssertTrue(BearyCloudKitSync.isContentHash(String(repeating: "A", count: 64)))
        XCTAssertFalse(BearyCloudKitSync.isContentHash(String(emptyHash.dropLast())))
        XCTAssertFalse(BearyCloudKitSync.isContentHash(emptyHash + "0"))
        XCTAssertFalse(BearyCloudKitSync.isContentHash("beary/img1.jpg"))
        XCTAssertFalse(BearyCloudKitSync.isContentHash(String(repeating: "g", count: 64)))
        XCTAssertFalse(BearyCloudKitSync.isContentHash(""))
    }

    func testMediaCacheRoundTrip() {
        let data = Data("beary-icloud-media-test".utf8)
        let key = BearyCloudKitSync.cacheMediaData(data)
        var hasher = SHA256()
        hasher.update(data: data)
        let expected = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(key, expected)
        XCTAssertTrue(BearyCloudKitSync.isContentHash(key))
        XCTAssertEqual(BearyCloudKitSync.localMediaData(forKey: key), data)
        // Second write dedups: same key, same bytes.
        XCTAssertEqual(BearyCloudKitSync.cacheMediaData(data), key)
        // Server keys never resolve from the media cache.
        XCTAssertNil(BearyCloudKitSync.localMediaData(forKey: "beary/img1.jpg"))
        XCTAssertNil(BearyCloudKitSync.localMediaFileURL(forKey: "beary/img1.jpg"))
    }

    // MARK: - Media persistence (P0-1: persistent dir + verified migration)

    private func makeMediaTempDir() -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("beary-media-migration-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testMediaCacheDirectoryIsPersistentNotCaches() {
        let dir = BearyCloudKitSync.mediaCacheDirectory()
        XCTAssertTrue(dir.path.contains("Application Support"), dir.path)
        XCTAssertFalse(dir.path.contains("/Caches/"), dir.path)
        let data = Data("beary-persistent-media-test".utf8)
        let key = BearyCloudKitSync.cacheMediaData(data)
        let url = BearyCloudKitSync.localMediaFileURL(forKey: key)
        XCTAssertEqual(url?.deletingLastPathComponent().path, dir.path)
        XCTAssertTrue(BearyCloudKitSync.ensurePersistentMedia(forKey: key))
        XCTAssertTrue(BearyCloudKitSync.verifyMediaFile(
            at: url!, expectedHash: key, expectedSize: Int64(data.count)))
    }

    func testLegacyMigrationMovesVerifiedFileAndDeletesOld() {
        let source = makeMediaTempDir()
        let dest = makeMediaTempDir()
        defer {
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: dest)
        }
        let data = Data("beary-legacy-media-bytes".utf8)
        let hash = BearyCrypto.sha256Hex(data)
        try! data.write(to: source.appendingPathComponent(hash))
        // Non-hash files are not media and must be left alone.
        try! Data("tmp".utf8).write(to: source.appendingPathComponent("leftover.tmp"))
        let result = BearyCloudKitSync.migrateLegacyMedia(from: [source], to: dest)
        XCTAssertEqual(result.migrated, 1)
        XCTAssertEqual(result.kept, 0)
        XCTAssertEqual(try! Data(contentsOf: dest.appendingPathComponent(hash)), data)
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.appendingPathComponent(hash).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.appendingPathComponent("leftover.tmp").path))
    }

    func testLegacyMigrationKeepsCorruptSource() {
        let source = makeMediaTempDir()
        let dest = makeMediaTempDir()
        defer {
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: dest)
        }
        // Filename claims a hash the bytes do not match: never install,
        // never delete the only copy.
        let hash = BearyCrypto.sha256Hex(Data("expected".utf8))
        try! Data("corrupt".utf8).write(to: source.appendingPathComponent(hash))
        let result = BearyCloudKitSync.migrateLegacyMedia(from: [source], to: dest)
        XCTAssertEqual(result.migrated, 0)
        XCTAssertEqual(result.kept, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.appendingPathComponent(hash).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dest.appendingPathComponent(hash).path))
    }

    func testLegacyMigrationPreservesDifferentHistoricalSourceEvenWhenDestinationIsGood() {
        let source = makeMediaTempDir()
        let dest = makeMediaTempDir()
        defer {
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: dest)
        }
        let plaintext = Data("current-good-image".utf8)
        let old = Data("unverified-historical-original".utf8)
        let hash = BearyCrypto.sha256Hex(plaintext)
        try! plaintext.write(to: dest.appendingPathComponent(hash))
        try! old.write(to: source.appendingPathComponent(hash))
        let result = BearyCloudKitSync.migrateLegacyMedia(from: [source], to: dest)
        XCTAssertEqual(result.migrated, 0)
        XCTAssertEqual(result.kept, 1)
        XCTAssertEqual(try! Data(contentsOf: dest.appendingPathComponent(hash)), plaintext)
        XCTAssertEqual(try! Data(contentsOf: source.appendingPathComponent(hash)), old)
    }

    func testLegacyMigrationReplacesCorruptDestination() {
        let source = makeMediaTempDir()
        let dest = makeMediaTempDir()
        defer {
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: dest)
        }
        let data = Data("beary-good-legacy-bytes".utf8)
        let hash = BearyCrypto.sha256Hex(data)
        try! data.write(to: source.appendingPathComponent(hash))
        try! Data("bad".utf8).write(to: dest.appendingPathComponent(hash))
        let result = BearyCloudKitSync.migrateLegacyMedia(from: [source], to: dest)
        XCTAssertEqual(result.migrated, 1)
        XCTAssertEqual(try! Data(contentsOf: dest.appendingPathComponent(hash)), data)
        XCTAssertEqual(try! Data(contentsOf: dest.appendingPathComponent("rescue").appendingPathComponent(hash)), Data("bad".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.appendingPathComponent(hash).path))
    }

    func testLegacyMigrationDoesNotReplaceWhenRescueSlotIsOccupied() {
        let source = makeMediaTempDir()
        let dest = makeMediaTempDir()
        defer {
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: dest)
        }
        let data = Data("synthetic-good-photo".utf8)
        let hash = BearyCrypto.sha256Hex(data)
        let rescueDir = dest.appendingPathComponent("rescue")
        try! FileManager.default.createDirectory(at: rescueDir, withIntermediateDirectories: true)
        let existing = Data("old-destination".utf8)
        let other = Data("independent-old-rescue".utf8)
        try! data.write(to: source.appendingPathComponent(hash))
        try! existing.write(to: dest.appendingPathComponent(hash))
        try! other.write(to: rescueDir.appendingPathComponent(hash))
        let result = BearyCloudKitSync.migrateLegacyMedia(from: [source], to: dest)
        XCTAssertEqual(result.migrated, 0)
        XCTAssertEqual(result.kept, 1)
        XCTAssertEqual(try! Data(contentsOf: dest.appendingPathComponent(hash)), existing)
        XCTAssertEqual(try! Data(contentsOf: source.appendingPathComponent(hash)), data)
        XCTAssertEqual(try! Data(contentsOf: rescueDir.appendingPathComponent(hash)), other)
    }

    func testLegacyMigrationDeletesOldWhenDestinationAlreadyGood() {
        let source = makeMediaTempDir()
        let dest = makeMediaTempDir()
        defer {
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: dest)
        }
        let data = Data("beary-already-persistent".utf8)
        let hash = BearyCrypto.sha256Hex(data)
        try! data.write(to: source.appendingPathComponent(hash))
        try! data.write(to: dest.appendingPathComponent(hash))
        let result = BearyCloudKitSync.migrateLegacyMedia(from: [source], to: dest)
        XCTAssertEqual(result.migrated, 1)
        XCTAssertEqual(try! Data(contentsOf: dest.appendingPathComponent(hash)), data)
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.appendingPathComponent(hash).path))
    }

    func testLocalMediaLookupForImageURL() {
        let data = Data("beary-icloud-image-url-test".utf8)
        let key = BearyCloudKitSync.cacheMediaData(data)
        XCTAssertEqual(
            BearyCloudKitSync.localMediaData(forImageURL: URL(string: "https://teddyhn.com/beary/api/images/\(key)")!),
            data)
        XCTAssertEqual(
            BearyCloudKitSync.localMediaData(forImageURL: URL(string: "https://teddyhn.com/beary/api/images/\(key)_t")!),
            data)
        XCTAssertNil(BearyCloudKitSync.localMediaData(
            forImageURL: URL(string: "https://teddyhn.com/beary/api/images/beary/img1.jpg")!))
        XCTAssertNil(BearyCloudKitSync.localMediaData(
            forImageURL: URL(string: "https://example.com/beary/api/images/\(key)")!))
        XCTAssertNil(BearyCloudKitSync.localMediaData(
            forImageURL: URL(string: "https://teddyhn.com/beary/api/images/\(String(repeating: "0", count: 64))")!))
    }

    func testUploadMediaCachesByContentHash() {
        let transport = BearyCloudKitSync(accountId: accountId)
        let imageData = Data("beary-icloud-upload-image".utf8)
        let liveData = Data("beary-icloud-upload-live".utf8)
        let done = expectation(description: "uploadMedia completes")
        transport.uploadMedia(
            data: imageData, mimeType: "image/jpeg", width: 1600, height: 1200,
            thumbData: nil, liveVideoData: liveData, fingerprint: nil, progress: nil
        ) { result in
            switch result {
            case .success(let uploaded):
                XCTAssertEqual(uploaded.key, BearyCloudKitSync.cacheMediaData(imageData))
                XCTAssertEqual(uploaded.liveKey, BearyCloudKitSync.cacheMediaData(liveData))
            case .failure(let error):
                XCTFail("uploadMedia should succeed, got \(error)")
            }
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
    }

    func testUploadMediaFileStreamsFromDisk() {
        let transport = BearyCloudKitSync(accountId: accountId)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("beary-icloud-upload-test-\(UUID().uuidString).bin")
        let bytes = Data(repeating: 0xAB, count: 3 * 1024 * 1024 + 123)
        try! bytes.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let done = expectation(description: "uploadMediaFile completes")
        var resumeState: BearyMediaResumeState?
        transport.uploadMediaFile(
            fileURL: url, mimeType: "video/mp4", duration: 42, width: 1280, height: 720,
            fileSize: bytes.count, posterData: Data("poster".utf8),
            resume: BearyMediaResumeState(),
            progress: { _, _ in },
            onResumeState: { state in resumeState = state },
            isCancelled: { false }
        ) { result in
            switch result {
            case .success(let uploaded):
                XCTAssertTrue(BearyCloudKitSync.isContentHash(uploaded.key))
                XCTAssertEqual(BearyCloudKitSync.localMediaData(forKey: uploaded.key), bytes)
                XCTAssertNotNil(uploaded.posterKey)
                XCTAssertEqual(resumeState?.nextPartIndex, 1)
                XCTAssertEqual(resumeState?.totalParts, 1)
            case .failure(let error):
                XCTFail("uploadMediaFile should succeed, got \(error)")
            }
            done.fulfill()
        }
        // 3MB 本机流式落盘正常毫秒级；30s 给满载 CI runner 留
        // 余量（同文件 full-kick 测试同口径），真卡死仍会红。
        wait(for: [done], timeout: 30)
    }

    // MARK: - Sync-loop wiring (stub transport, real BearyEntrySync loop)

    #if DEBUG
    func testManualConfirmedDualRoad() { checkRoad(manual: true, confirmed: true, expected: .lan) }
    func testAutomaticConfirmedDualRoad() { checkRoad(manual: false, confirmed: true, expected: .iCloud) }
    func testAutomaticUnconfirmedDualRoad() { checkRoad(manual: false, confirmed: false, expected: .iCloud) }

    func testUnconfirmedPeerCannotWinEvenWithLANPreference() {
        checkRoad(manual: false, confirmed: false, expected: .iCloud, preferLAN: true)
    }

    private func checkRoad(manual: Bool, confirmed: Bool, expected: BearySyncTransportKind, preferLAN: Bool = false) {
        let key = "beary.lan.first-sync-confirmed"
        let saved = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(saved, forKey: key) }
        let peer = UUID().uuidString
        let pairing = BearyLANPairingManager(store: BearyLANTestPSKStore(),
                                             localPeerID: UUID().uuidString, localDeviceName: "fixture")
        if confirmed { pairing.markFirstSyncConfirmed(peerDeviceId: peer) }
        XCTAssertEqual(pairing.isFirstSyncConfirmed(peerDeviceId: peer), confirmed)
        let sync = BearyEntrySync()
        let cloud = StubICloudTransport(entries: [])
        let lan = StubICloudTransport(entries: [])
        lan.transportKind = .lan
        var resolutions = 0
        sync.testRoads = .init(cloud: cloud, lan: lan, pairing: pairing, peer: peer,
                               resolved: { resolutions += 1 })
        SessionManager.shared.currentUser = makeTestUser(id: accountId)
        let done = expectation(description: "both diary and trash finished")
        done.assertForOverFulfill = false
        let token = NotificationCenter.default.addObserver(forName: .bearySyncStateDidChange,
                                                            object: nil, queue: .main) { _ in
            if sync.currentSyncState == .synced {
                done.fulfill()
            }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        if manual { sync.syncNow() } else { sync.kickForCurrentUser(preferLAN: preferLAN, reason: .save) }
        wait(for: [done], timeout: 60)
        sync.queue.sync {
            XCTAssertEqual(resolutions, 1)
            XCTAssertEqual(sync.roadKind(for: self.accountId), expected)
            XCTAssertEqual([lan.diaryRequests, lan.trashRequests], expected == .lan ? [1, 1] : [0, 0])
            XCTAssertEqual([cloud.diaryRequests, cloud.trashRequests], expected == .iCloud ? [1, 1] : [0, 0])
        }
    }
    #endif

    func testICloudKickRunsTrashLegAndSyncsDiary() {
        let serverEntries = [
            BearySyncTestHelpers.makeEntry(id: "e2", createdAtMs: 1735776000000),
            BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: 1735689600000),
        ]
        let stub = StubICloudTransport(entries: serverEntries)
        SessionManager.shared.currentUser = makeTestUser(id: accountId)
        BearyEntrySync.shared.testTransportOverride = stub

        let syncedExpectation = expectation(description: "iCloud kick reaches .synced")
        let observer = NotificationCenter.default.addObserver(
            forName: .bearySyncStateDidChange, object: nil, queue: .main
        ) { _ in
            if BearyEntrySync.shared.currentSyncState == .synced {
                syncedExpectation.fulfill()
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        BearyEntrySync.shared.kickIfNeeded(userId: accountId)
        // Full real sync loop through diary + trash legs; 15s flakes on a
        // loaded CI runner (same allowance as the LAN full-kick test).
        wait(for: [syncedExpectation], timeout: 60)

        let stored = BearyEntrySyncStore.loadAllEntries(accountId: accountId)
        XCTAssertEqual(stored?.map { $0.id }, ["e2", "e1"])
        XCTAssertTrue(BearyEntrySyncStore.isArchiveComplete(accountId: accountId))
        // Trash leg runs on the iCloud road (batch3 D): the stub's
        // fetchTrash was called and returned an empty page, so the
        // combined state still reaches .synced with a combined date.
        XCTAssertTrue(stub.fetchTrashCalled)
        XCTAssertEqual(BearyTrashSyncStore.loadAll(accountId: accountId)?.count ?? 0, 0)
        XCTAssertNotNil(BearyEntrySync.shared.lastCombinedSyncDate())
        XCTAssertEqual(BearyEntrySync.shared.currentRoadKind, .iCloud)
    }

    func testLocalRoadKickStartsNoLegs() {
        // No iCloud (disabled here), no LAN peer, no override: the kick must
        // stay local — no legs run, no server request, state stays .usingLocal.
        //
        // Self-contained clean baseline first: the whole suite shares the
        // BearyEntrySync singleton under this same accountId, and setUp
        // does not clear its in-memory flags. Leftover synced/trash-synced
        // flags from the iCloud kick test above make this kick publish
        // .synced instead of .usingLocal (leftover syncing/failed flags
        // publish those states), so waiting for a .usingLocal publish
        // times out (flaked 2026-12-10/11/15, and 2026-12-15 as a 60s
        // wait timeout). noteLoggedOut clears the flags on the sync
        // queue and resets currentSyncState on the main queue; drain
        // both queues (same pattern as BearyLANRoutingTests) so the
        // reset has landed before this kick starts.
        let sync = BearyEntrySync.shared
        sync.noteLoggedOut()
        sync.queue.sync {}
        let baselineDrained = expectation(description: "main queue drained to baseline")
        DispatchQueue.main.async { baselineDrained.fulfill() }
        wait(for: [baselineDrained], timeout: 30)
        XCTAssertEqual(sync.currentSyncState, .usingLocal)

        // kickIfNeeded returns without publishing at all when the
        // wifi-only preference blocks an automatic round, so pin it off
        // for this test and restore whatever was there afterwards.
        let wifiOnlyBefore = BearySyncPreferences.wifiOnly
        BearySyncPreferences.wifiOnly = false
        defer { BearySyncPreferences.wifiOnly = wifiOnlyBefore }

        BearyCloudKitSync.isEnabled = false
        SessionManager.shared.currentUser = makeTestUser(id: accountId)
        // Wait for this kick's own state publish, not a fixed delay: on a
        // loaded runner the local publish can take longer than any fixed
        // sleep to reach the main thread. The publish notification posts
        // on the main queue just before currentSyncState updates in the
        // same block, so the observer only matches account + published
        // state; the snapshot and road are asserted after the wait (and
        // a final drain) instead of being re-checked at notify time.
        let settled = expectation(description: "local kick publishes usingLocal")
        var settledFulfilled = false
        let observer = NotificationCenter.default.addObserver(
            forName: .bearySyncStateDidPublish, object: nil, queue: .main
        ) { note in
            guard !settledFulfilled,
                  note.userInfo?["accountId"] as? Int == self.accountId,
                  note.userInfo?["state"] as? String == BearySyncState.usingLocal.rawValue
            else { return }
            settledFulfilled = true
            settled.fulfill()
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        sync.kickIfNeeded(userId: accountId)
        wait(for: [settled], timeout: 60)
        // Drain once more so the kick's own queue block and its main-queue
        // publish block have both landed before asserting the snapshot,
        // even if a stale publish satisfied the wait first.
        sync.queue.sync {}
        let publishDrained = expectation(description: "main queue drained after kick")
        DispatchQueue.main.async { publishDrained.fulfill() }
        wait(for: [publishDrained], timeout: 30)
        XCTAssertEqual(sync.currentSyncState, .usingLocal)
        XCTAssertNil(sync.lastCombinedSyncDate())
        XCTAssertEqual(sync.currentRoadKind, .local)
    }

    // MARK: - sendPending 串行化 + 剩余 save 处置（2026-12-19 假成功修复）

    func testDiaryHandoffSupportsResolvedLocalSessionAndRejectsOldOwner() {
        let local = SessionManager.localAccountId
        let original = BearyTransportCommitIdentity(accountId: local, kind: .iCloud,
                                                     routeEpoch: 4, authEpoch: 3, purgeGeneration: 1)
        func accepts(_ account: Int?, auth: Int?, epoch: Int = 3, route: Int = 4, purge: Int = 1) -> Bool {
            original.matches(accountId: account, kind: .iCloud, routeEpoch: route,
                             authEpoch: epoch, purgeGeneration: purge, transportActive: true)
                && BearyCloudBatchBoundary.matchesDiaryAccount(original.accountId, auth: auth)
        }
        XCTAssertTrue(accepts(local, auth: nil))
        XCTAssertFalse(accepts(nil, auth: nil))
        XCTAssertFalse(accepts(local, auth: 42))
        XCTAssertFalse(accepts(42, auth: 42))
        XCTAssertFalse(accepts(local, auth: nil, epoch: 5))
        XCTAssertFalse(accepts(local, auth: nil, route: 5))
        XCTAssertFalse(accepts(local, auth: nil, purge: 2))
        XCTAssertTrue(BearyCloudBatchBoundary.matchesDiaryAccount(42, auth: 42))
        XCTAssertFalse(BearyCloudBatchBoundary.matchesDiaryAccount(42, auth: nil))
    }

    func testDiaryBuildRejectsSameRecordABAWithoutBlockingAnotherBuild() async {
        var builds = BearyCloudBatchBoundary.DiaryBuilds<String>()
        let a = "entry-synthetic-a"
        let b = "entry-synthetic-b"
        let original = a
        let healthy = b
        let empty = [String: String]()
        let first = UUID(), other = UUID()
        builds.begin(first)
        builds.begin(other)
        let stale: String? = await BearyCloudBatchBoundary.build(make: {
            await Task.yield()
            builds.replaced(a) // save -> delete
            builds.replaced(a) // delete -> same save, even the same identity
            return original
        }, validateAfterBuild: {
            builds.accepts(first, saves: [a], deletes: [],
                                          pendingSaves: [a: original], pendingDeletes: [], recordID: { $0 })
        })
        XCTAssertNil(stale)
        XCTAssertFalse(builds.unchanged(first, ids: [a]))
        XCTAssertTrue(builds.accepts(other, saves: [b], deletes: [],
                                          pendingSaves: [b: healthy], pendingDeletes: [], recordID: { $0 }))
        builds.end(first)
        builds.end(other)
        XCTAssertFalse(builds.unchanged(other, ids: [b]))
        let retry = UUID()
        builds.begin(retry)
        XCTAssertFalse(builds.accepts(retry, saves: [a], deletes: [],
                                          pendingSaves: [a: healthy], pendingDeletes: [], recordID: { $0 }))
        XCTAssertTrue(builds.accepts(retry, saves: [a], deletes: [],
                                          pendingSaves: [a: original], pendingDeletes: [], recordID: { $0 }))
        XCTAssertFalse(builds.accepts(retry, saves: [a], deletes: [],
                                          pendingSaves: empty, pendingDeletes: [a], recordID: { $0 }))
    }

    func testDiaryBuildRevokedAfterInnerValidationAndOnEngineReset() async {
        var builds = BearyCloudBatchBoundary.DiaryBuilds<String>()
        let id = "entry-synthetic-delete"
        let record = id
        let empty = [String: String]()
        let batch = UUID()
        builds.begin(batch)
        let result: String? = await BearyCloudBatchBoundary.build(make: {
            await Task.yield()
            return id
        }, validateAfterBuild: {
            builds.accepts(batch, saves: [], deletes: [id],
                                          pendingSaves: empty, pendingDeletes: [id], recordID: { $0 })
        })
        XCTAssertEqual(result, id)
        XCTAssertFalse(builds.accepts(batch, saves: [], deletes: [id],
                                          pendingSaves: empty, pendingDeletes: [], recordID: { $0 }))
        XCTAssertFalse(builds.accepts(batch, saves: [], deletes: [id],
                                          pendingSaves: [id: record], pendingDeletes: [id], recordID: { $0 }))
        builds.replaced(id)
        XCTAssertFalse(builds.accepts(batch, saves: [], deletes: [id],
                                          pendingSaves: empty, pendingDeletes: [id], recordID: { $0 }))
        let fresh = UUID()
        builds.begin(fresh)
        XCTAssertTrue(builds.accepts(fresh, saves: [], deletes: [id],
                                          pendingSaves: empty, pendingDeletes: [id], recordID: { $0 }))
        builds = .init()
        XCTAssertFalse(builds.accepts(fresh, saves: [], deletes: [id],
                                          pendingSaves: empty, pendingDeletes: [id], recordID: { $0 }))
    }

    func testBatchDeletionProofIsFreshAfterSuspendingConstruction() async {
        let requested: Set<String> = ["private", "ordinary-purge"]
        var pending = requested
        var privateReady = true
        var rejected = Set<String>()
        var proofReads = 0
        func maySubmit(_ id: String) -> Bool {
            proofReads += 1
            return id == "ordinary-purge" || privateReady
        }
        XCTAssertTrue(BearyCloudBatchBoundary.rejected(
            requested: requested, pending: pending, maySubmit: maySubmit).isEmpty)
        // The fake SDK construction suspends, then the previously valid
        // private media proof fails before its already-constructed batch returns.
        let blocked: Set<String>? = await BearyCloudBatchBoundary.build(make: {
            await Task.yield()
            privateReady = false
            return requested
        }, validateAfterBuild: {
            rejected = BearyCloudBatchBoundary.rejected(
                requested: requested, pending: pending, maySubmit: maySubmit)
            return rejected.isEmpty
        })
        XCTAssertNil(blocked)
        XCTAssertEqual(rejected, ["private"])
        XCTAssertEqual(pending, requested) // no loss of the original pending intent
        XCTAssertGreaterThan(proofReads, 2) // validation really happened again
        privateReady = true
        // A newer save supersedes the delete during construction, even though
        // the proof itself would have allowed the old request.
        let superseded: Set<String>? = await BearyCloudBatchBoundary.build(make: {
            await Task.yield()
            pending.remove("private")
            return requested
        }, validateAfterBuild: {
            rejected = BearyCloudBatchBoundary.rejected(
                requested: requested, pending: pending, maySubmit: maySubmit)
            return rejected.isEmpty
        })
        XCTAssertNil(superseded)
        XCTAssertEqual(rejected, ["private"])
        XCTAssertEqual(pending, ["ordinary-purge"])
        // Retry only the legitimate ordinary purge; do not restore the old delete.
        let retry: Set<String>? = await BearyCloudBatchBoundary.build(make: {
            await Task.yield()
            return pending
        }, validateAfterBuild: {
            BearyCloudBatchBoundary.rejected(
                requested: pending, pending: pending, maySubmit: maySubmit).isEmpty
        })
        XCTAssertEqual(retry, ["ordinary-purge"])
        // A stopped engine cannot yield even an otherwise valid batch.
        var active = true
        let stopped: Set<String>? = await BearyCloudBatchBoundary.build(make: {
            await Task.yield()
            active = false
            return pending
        }, validateAfterBuild: { active })
        XCTAssertNil(stopped)
    }

    func testAsyncSerialQueueRunsFIFOWithoutOverlap() async {
        let queue = BearyAsyncSerialQueue()
        let recorder = SerialRecorder()
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<5 {
                group.addTask {
                    _ = try? await queue.run {
                        await recorder.begin(index)
                        try? await Task.sleep(nanoseconds: 20_000_000)
                        await recorder.end(index)
                    }
                }
            }
        }
        let events = await recorder.events
        // 不重叠：每个 begin 的下一事件必是同 index 的 end。
        XCTAssertEqual(events.count, 10)
        for pair in stride(from: 0, to: events.count, by: 2) {
            XCTAssertTrue(events[pair].hasPrefix("begin-"), "\(events)")
            XCTAssertEqual(events[pair + 1],
                           "end-" + String(events[pair].dropFirst("begin-".count)))
        }
    }

    func testAsyncSerialQueueFailureDoesNotBlockNext() async {
        let queue = BearyAsyncSerialQueue()
        do {
            _ = try await queue.run { throw NSError(domain: "test", code: 1) }
            XCTFail("expected throw")
        } catch {}
        let value = try? await queue.run { 42 }
        XCTAssertEqual(value, 42)
    }

    // MARK: - 同步失败统一分类（CKError／LAN 共用层，纯逻辑不碰 CloudKit）

    func testSyncFailureRoundTripAndRetryDelay() {
        let throttled = APIError.syncFailure(BearySyncFailure(
            kind: .throttled, retryAfterSeconds: 600, failedEntryIds: ["e1"]))
        XCTAssertEqual(throttled.syncFailure?.kind, .throttled)
        XCTAssertEqual(throttled.syncFailure?.retryAfterSeconds, 600)
        XCTAssertEqual(throttled.syncFailure?.failedEntryIds, ["e1"])
        // 限流认 retryAfter 下限、封顶 6 小时；本地退避更大时认本地。
        XCTAssertEqual(throttled.syncFailure?.retryDelaySeconds(backoffSeconds: 30), 600)
        XCTAssertEqual(throttled.syncFailure?.retryDelaySeconds(backoffSeconds: 900), 900)
        let huge = BearySyncFailure(kind: .throttled, retryAfterSeconds: 999_999)
        XCTAssertEqual(huge.retryDelaySeconds(backoffSeconds: 30), 6 * 3600)
        // 空间满／暂停停自动重试；部分失败走本地退避。
        XCTAssertNil(BearySyncFailure(kind: .storageFull)
            .retryDelaySeconds(backoffSeconds: 30))
        XCTAssertNil(BearySyncFailure(kind: .paused)
            .retryDelaySeconds(backoffSeconds: 30))
        XCTAssertEqual(BearySyncFailure(kind: .partial, failedEntryIds: ["e2"])
            .retryDelaySeconds(backoffSeconds: 60), 60)
        // 非分类错误不冒充分类。
        XCTAssertNil(APIError.network(URLError(.notConnectedToInternet)).syncFailure)
        XCTAssertNil(APIError.notFound.syncFailure)
    }

    func testPlainSyncFailureReasonDistinguishesKinds() {
        func reason(_ kind: BearySyncFailureKind,
                    road: BearySyncTransportKind = .iCloud) -> String {
            BearyEntrySync.plainSyncFailureReason(
                .syncFailure(BearySyncFailure(kind: kind)), kind: road)
        }
        // 四类与断网文案互不相同，用户看得出真原因。
        let texts = [reason(.throttled), reason(.storageFull),
                     reason(.assetMissing), reason(.partial),
                     reason(.unreachable), reason(.paused)]
        XCTAssertEqual(Set(texts).count, texts.count, "\(texts)")
        // 空间满按路分清理对象：iCloud 与对方设备不同句。
        XCTAssertNotEqual(reason(.storageFull, road: .iCloud),
                          reason(.storageFull, road: .lan))
        // 真断网仍说检查网络，与限流区分。
        XCTAssertNotEqual(reason(.unreachable), reason(.throttled))
    }

    func testLANWireErrorCodesRoundTripClassification() {
        XCTAssertEqual(BearyLANSync.apiError(for: "storage-full").syncFailure?.kind,
                       .storageFull)
        XCTAssertEqual(BearyLANSync.apiError(for: "rate-limited").syncFailure?.kind,
                       .throttled)
        XCTAssertEqual(BearyLANSync.apiError(for: "asset-missing").syncFailure?.kind,
                       .assetMissing)
        XCTAssertEqual(BearyLANSync.apiError(for: "partial").syncFailure?.kind,
                       .partial)
        XCTAssertEqual(BearyLANSync.errorCode(
            for: .syncFailure(BearySyncFailure(kind: .storageFull))), "storage-full")
        XCTAssertEqual(BearyLANSync.errorCode(
            for: .syncFailure(BearySyncFailure(kind: .throttled))), "rate-limited")
        XCTAssertEqual(BearyLANSync.errorCode(for: .unauthorized), "auth")
        // 旧码表不变，向后兼容。
        XCTAssertEqual(BearyLANSync.errorCode(for: .notFound), "not-found")
        if case .notFound = BearyLANSync.apiError(for: "not-found") {} else {
            XCTFail("not-found should stay notFound")
        }
    }

    // MARK: - Engine checkpoint (incremental sync, pure file logic)

    private func makeCheckpointDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("beary-checkpoint-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func saveCheckpointPair(
        directory: URL, fingerprint: String = "fp-a",
        zoneName: String = "BearySync",
        mirrorGeneration: Int64 = 100, stateMirrorGeneration: Int64 = 100
    ) {
        let mirror = BearyCloudKitCheckpointStore.MirrorEnvelope(
            version: BearyCloudKitCheckpointStore.currentVersion,
            fingerprint: fingerprint, zoneName: zoneName,
            generation: mirrorGeneration,
            recordsByKind: ["entry": ["entry-e1": Data([1, 2, 3])]],
            savedAtMs: 1000)
        let state = BearyCloudKitCheckpointStore.StateEnvelope(
            version: BearyCloudKitCheckpointStore.currentVersion,
            fingerprint: fingerprint, zoneName: zoneName,
            mirrorGeneration: stateMirrorGeneration,
            stateData: Data([4, 5, 6]), savedAtMs: 1000)
        XCTAssertTrue(BearyCloudKitCheckpointStore.saveMirror(
            mirror, directory: directory))
        XCTAssertTrue(BearyCloudKitCheckpointStore.saveState(
            state, directory: directory))
    }

    func testCheckpointRoundTripAndFingerprintIsolation() throws {
        let dir = try makeCheckpointDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        saveCheckpointPair(directory: dir)
        let loaded = BearyCloudKitCheckpointStore.load(
            fingerprint: "fp-a", zoneName: "BearySync", directory: dir)
        XCTAssertEqual(loaded?.mirror.recordsByKind["entry"]?["entry-e1"],
                       Data([1, 2, 3]))
        XCTAssertEqual(loaded?.state.stateData, Data([4, 5, 6]))
        // 换 Apple ID：指纹对不上整份丢弃并清文件，不半恢复。
        saveCheckpointPair(directory: dir)
        XCTAssertNil(BearyCloudKitCheckpointStore.load(
            fingerprint: "fp-b", zoneName: "BearySync", directory: dir))
        XCTAssertNil(BearyCloudKitCheckpointStore.load(
            fingerprint: "fp-a", zoneName: "BearySync", directory: dir))
        // zone 对不上同口径丢弃。
        saveCheckpointPair(directory: dir)
        XCTAssertNil(BearyCloudKitCheckpointStore.load(
            fingerprint: "fp-a", zoneName: "OtherZone", directory: dir))
    }

    func testCheckpointGenerationOrder() throws {
        let dir = try makeCheckpointDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        // 崩在先镜像后 token 两写之间：镜像比 token 新，合法，
        // 下次增量重拉幂等。
        saveCheckpointPair(directory: dir, mirrorGeneration: 200,
                           stateMirrorGeneration: 100)
        XCTAssertNotNil(BearyCloudKitCheckpointStore.load(
            fingerprint: "fp-a", zoneName: "BearySync", directory: dir))
        // 镜像比 token 旧是写序破坏：整份丢弃全量重建。
        saveCheckpointPair(directory: dir, mirrorGeneration: 100,
                           stateMirrorGeneration: 200)
        XCTAssertNil(BearyCloudKitCheckpointStore.load(
            fingerprint: "fp-a", zoneName: "BearySync", directory: dir))
    }

    func testCheckpointCorruptFallsBackToFullSync() throws {
        let dir = try makeCheckpointDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        // 两文件都不在：首次同步常态，回 nil 不崩。
        XCTAssertNil(BearyCloudKitCheckpointStore.load(
            fingerprint: "fp-a", zoneName: "BearySync", directory: dir))
        saveCheckpointPair(directory: dir)
        // 镜像文件损坏：回 nil 并清残文件，下次全量重建。
        let mirrorURL = dir.appendingPathComponent("icloud-engine-mirror.json")
        try Data("not json".utf8).write(to: mirrorURL)
        XCTAssertNil(BearyCloudKitCheckpointStore.load(
            fingerprint: "fp-a", zoneName: "BearySync", directory: dir))
        XCTAssertFalse(FileManager.default.fileExists(atPath: mirrorURL.path))
        // 只剩一个文件（半份检查点）：同样丢弃。
        saveCheckpointPair(directory: dir)
        try FileManager.default.removeItem(
            at: dir.appendingPathComponent("icloud-engine-state.json"))
        XCTAssertNil(BearyCloudKitCheckpointStore.load(
            fingerprint: "fp-a", zoneName: "BearySync", directory: dir))
    }

    func testCheckpointClearAndPurgeScope() throws {
        let dir = try makeCheckpointDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        saveCheckpointPair(directory: dir)
        XCTAssertTrue(BearyCloudKitCheckpointStore.clear(directory: dir))
        XCTAssertNil(BearyCloudKitCheckpointStore.load(
            fingerprint: "fp-a", zoneName: "BearySync", directory: dir))
    }

    /// 清本机残留闸（专家 A 组）：clear() 必须递增 clearEpoch，
    /// 清除前拍下代次的在途提交凭旧代次写不回来——只删文件
    /// 不够，在途 commit 会把镜像＋token 整份写回盘上。
    func testCheckpointClearEpochBlocksStaleSave() throws {
        let dir = try makeCheckpointDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        saveCheckpointPair(directory: dir)
        let staleEpoch = BearyCloudKitCheckpointStore.currentClearEpoch
        XCTAssertTrue(BearyCloudKitCheckpointStore.clear(directory: dir))
        XCTAssertGreaterThan(BearyCloudKitCheckpointStore.currentClearEpoch,
                             staleEpoch)
        let mirror = BearyCloudKitCheckpointStore.MirrorEnvelope(
            version: BearyCloudKitCheckpointStore.currentVersion,
            fingerprint: "fp-a", zoneName: "BearySync",
            generation: 100,
            recordsByKind: ["entry": ["entry-e1": Data([1, 2, 3])]],
            savedAtMs: 1000)
        let state = BearyCloudKitCheckpointStore.StateEnvelope(
            version: BearyCloudKitCheckpointStore.currentVersion,
            fingerprint: "fp-a", zoneName: "BearySync",
            mirrorGeneration: 100,
            stateData: Data([4, 5, 6]), savedAtMs: 1000)
        XCTAssertFalse(BearyCloudKitCheckpointStore.saveMirror(
            mirror, directory: dir, clearEpoch: staleEpoch))
        XCTAssertFalse(BearyCloudKitCheckpointStore.saveState(
            state, directory: dir, clearEpoch: staleEpoch))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: dir.appendingPathComponent(
                "icloud-engine-mirror.json").path))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: dir.appendingPathComponent(
                "icloud-engine-state.json").path))
    }

    func testCheckpointClearPartialFailureReportsFalseAndOtherFileStillClears() throws {
        let dir = try makeCheckpointDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        saveCheckpointPair(directory: dir)
        let staleEpoch = BearyCloudKitCheckpointStore.currentClearEpoch
        let result = BearyCloudKitCheckpointStore.clear(directory: dir, remove: { url in
            if url.lastPathComponent == "icloud-engine-mirror.json" {
                throw CocoaError(.fileWriteNoPermission)
            }
            try FileManager.default.removeItem(at: url)
        })
        XCTAssertFalse(result)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("icloud-engine-mirror.json").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("icloud-engine-state.json").path))
        XCTAssertGreaterThan(BearyCloudKitCheckpointStore.currentClearEpoch, staleEpoch)
        XCTAssertTrue(BearyCloudKitCheckpointStore.clear(directory: dir))
        XCTAssertTrue(BearyCloudKitCheckpointStore.clear(directory: dir)) // both absent is verified success
    }

    func testCheckpointClearSuccessfulRemoveReturnButFileStillExistsIsFailure() throws {
        let dir = try makeCheckpointDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        saveCheckpointPair(directory: dir)
        let result = BearyCloudKitCheckpointStore.clear(directory: dir, remove: { url in
            if url.lastPathComponent == "icloud-engine-state.json" { return } // injected false success
            try FileManager.default.removeItem(at: url)
        })
        XCTAssertFalse(result)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("icloud-engine-mirror.json").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("icloud-engine-state.json").path))
    }

    func testCheckpointClearUnknownAttributesIsFailureAndNonRegularTargetNotRemoved() throws {
        let dir = try makeCheckpointDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        saveCheckpointPair(directory: dir)
        let result = BearyCloudKitCheckpointStore.clear(directory: dir, attributes: { url in
            if url.lastPathComponent == "icloud-engine-mirror.json" {
                throw CocoaError(.fileReadNoPermission)
            }
            return try FileManager.default.attributesOfItem(atPath: url.path)
        })
        XCTAssertFalse(result)
        let mirror = dir.appendingPathComponent("icloud-engine-mirror.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: mirror.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("icloud-engine-state.json").path))
        try FileManager.default.removeItem(at: mirror)
        try FileManager.default.createDirectory(at: mirror, withIntermediateDirectories: true)
        let unexpected = mirror.appendingPathComponent("synthetic-child")
        try Data([0]).write(to: unexpected)
        XCTAssertFalse(BearyCloudKitCheckpointStore.clear(directory: dir))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unexpected.path))
    }

    // MARK: - Quiet probe (no-change sync bar suppression)

    func testHoldSyncingPublicationMatrix() {
        typealias Hold = BearyEntrySync
        // iCloud 自动轮次、无变化：抑制正在同步。
        XCTAssertTrue(Hold.shouldHoldSyncingPublication(
            state: .syncing, roadKind: .iCloud,
            manual: false, observedChanges: false))
        // 真有变化／手动同步：照常显。
        XCTAssertFalse(Hold.shouldHoldSyncingPublication(
            state: .syncing, roadKind: .iCloud,
            manual: false, observedChanges: true))
        XCTAssertFalse(Hold.shouldHoldSyncingPublication(
            state: .syncing, roadKind: .iCloud,
            manual: true, observedChanges: false))
        // LAN 路不抑制；失败／已同步终态永远照常发布。
        XCTAssertFalse(Hold.shouldHoldSyncingPublication(
            state: .syncing, roadKind: .lan,
            manual: false, observedChanges: false))
        XCTAssertFalse(Hold.shouldHoldSyncingPublication(
            state: .failed, roadKind: .iCloud,
            manual: false, observedChanges: false))
        XCTAssertFalse(Hold.shouldHoldSyncingPublication(
            state: .synced, roadKind: .iCloud,
            manual: false, observedChanges: false))
    }

    func testICloudSyncActivityResetAndNote() {
        BearyICloudSyncActivity.reset()
        XCTAssertFalse(BearyICloudSyncActivity.hasObservedChanges)
        BearyICloudSyncActivity.noteChanges(accountId: accountId)
        XCTAssertTrue(BearyICloudSyncActivity.hasObservedChanges)
        BearyICloudSyncActivity.reset()
        XCTAssertFalse(BearyICloudSyncActivity.hasObservedChanges)
    }
    func testRemainingSaveDisposition() {
        let disposition = BearySyncOutbox.remainingSaveDisposition(
            remainingSaveIds: ["a", "b", "c"], localPendingIds: ["b", "d"])
        XCTAssertEqual(disposition.stale, ["a", "c"])
        XCTAssertEqual(disposition.unconfirmed, ["b"])
        let empty = BearySyncOutbox.remainingSaveDisposition(
            remainingSaveIds: [], localPendingIds: ["b"])
        XCTAssertTrue(empty.stale.isEmpty && empty.unconfirmed.isEmpty)
    }

}

private actor SerialRecorder {
    private(set) var events: [String] = []
    func begin(_ index: Int) { events.append("begin-\(index)") }
    func end(_ index: Int) { events.append("end-\(index)") }
}

// MARK: - Stub iCloud transport (in-memory entries, no CloudKit)

private final class StubICloudTransport: BearySyncTransport {
    private let lifetime = BearyTransportLifetime()
    var lifecycle: BearyTransportLifetime? { lifetime }
    var draftExchange: (([BearyDraftSyncRecord], @escaping (Result<[BearyDraftSyncRecord], APIError>) -> Void) -> Void)?
    func syncDrafts(_ local: [BearyDraftSyncRecord], completion: @escaping (Result<[BearyDraftSyncRecord], APIError>) -> Void) {
        if let draftExchange { draftExchange(local, completion) } else { completion(.success(local)) }
    }
    var transportKind: BearySyncTransportKind = .iCloud
    private(set) var diaryRequests = 0
    private(set) var trashRequests = 0
    var isAvailable: Bool { true }
    let entries: [Entry]
    var fetchTrashCalled = false

    init(entries: [Entry]) {
        self.entries = entries
    }

    func fetchEntries(
        scope: BearyAPI.Scope, limit: Int, before: Int?, beforeId: String?,
        since: Int?, sinceId: String?, vis: String?, forceRefresh: Bool,
        completion: @escaping (Result<EntryList, APIError>) -> Void
    ) {
        diaryRequests += 1
        completion(.success(EntryList(entries: entries, mailboxCount: nil, trashCount: nil,
                                      tlCounts: nil, deliveredTotal: nil, recentPublished: nil)))
    }

    func fetchEntry(id: String, completion: @escaping (Result<Entry, APIError>) -> Void) {
        if let entry = entries.first(where: { $0.id == id }) {
            completion(.success(entry))
        } else {
            completion(.failure(.notFound))
        }
    }

    func fetchTrash(before: String?, beforeId: String?, completion: @escaping (Result<TrashPage, APIError>) -> Void) {
        trashRequests += 1
        fetchTrashCalled = true
        completion(.success(TrashPage(items: [], hasMore: false)))
    }

    // 收藏／头像腿已进组合态：替身须像真 transport 一样成功回包，
    // 否则默认失败会把整轮组合态压成失败、永不到已同步。
    func syncBookmarks(_ local: [BearyBookmarkSyncRecord], completion: @escaping (Result<[BearyBookmarkSyncRecord], APIError>) -> Void) {
        completion(.success(local))
    }

    func syncProfileAssets(_ local: BearyProfileAssetsSet, completion: @escaping (Result<BearyProfileAssetsSet, APIError>) -> Void) {
        completion(.success(local))
    }

    func publishEntry(
        content: String, images: [String], weather: String?, quoteId: String?,
        published: Int?, mentionedUserId: Int?, title: String?, clientReq: String,
        locationName: String?, locationDistrict: String?,
        locationLatitude: Double?, locationLongitude: Double?,
        locationCountry: String?, locationRegion: String?, locationCity: String?,
        locationStreet: String?, temperature: Int?,
        liveVideos: [String: String]?, imgDims: [String: [Int]]?, visibility: String?, tags: [String]?,
        date: String?, timeZoneName: String?, video: EntryVideo?, publishQuote: Bool,
        uploadProgress: ((Int64, Int64) -> Void)?,
        completion: @escaping (Result<BearyPublishResult, APIError>) -> Void
    ) {
        completion(.success(BearyPublishResult(id: clientReq, publishAt: published, editDeadline: nil, deduped: false)))
    }

    func updateEntry(
        id: String, content: String, images: [String], weather: String?,
        quoteId: String?, title: String?, mentionedUserId: Int?,
        clearMentioned: Bool, locationName: String?, locationDistrict: String?,
        clearLocationName: Bool, clearLocationDistrict: Bool,
        locationLatitude: Double?, locationLongitude: Double?,
        clearLocationCoords: Bool, locationCountry: String?, locationRegion: String?,
        locationCity: String?, locationStreet: String?, clearLocationDetail: Bool,
        temperature: Int?, liveVideos: [String: String]?, tags: [String]?,
        baselineUpdatedAt: Int?, force: Bool, silentImageSwap: Bool,
        video: EntryVideo?, clearVideo: Bool,
        completion: @escaping (Result<Void, APIError>) -> Void
    ) {
        completion(.success(()))
    }

    func deleteEntry(id: String, completion: @escaping (Result<Void, APIError>) -> Void) {
        completion(.success(()))
    }

    func purgeTrash(id: String, completion: @escaping (Result<Void, APIError>) -> Void) {
        completion(.success(()))
    }

    @discardableResult
    func uploadImage(
        dataUrl: String, width: Int, height: Int, thumbDataUrl: String?,
        videoDataUrl: String?, fingerprint: String?,
        uploadProgress: ((Int64, Int64) -> Void)?,
        completion: @escaping (Result<BearyUploadResult, APIError>) -> Void
    ) -> URLSessionDataTask? {
        completion(.failure(.network(NSError(domain: "BearyCloudKitSyncTests", code: 0, userInfo: nil))))
        return nil
    }

    func uploadMedia(
        data: Data, mimeType: String, width: Int, height: Int,
        thumbData: Data?, liveVideoData: Data?, fingerprint: String?,
        progress: ((Int64, Int64) -> Void)?,
        completion: @escaping (Result<BearyUploadResult, APIError>) -> Void
    ) {
        completion(.failure(.network(NSError(domain: "BearyCloudKitSyncTests", code: 0, userInfo: nil))))
    }

    func uploadMediaFile(
        fileURL: URL, mimeType: String, duration: Int, width: Int, height: Int,
        fileSize: Int, posterData: Data, resume: BearyMediaResumeState,
        progress: @escaping (_ sentBytes: Int64, _ totalBytes: Int64) -> Void,
        onResumeState: @escaping (_ state: BearyMediaResumeState) -> Void,
        isCancelled: @escaping () -> Bool,
        completion: @escaping (Result<BearyMediaUploadSuccess, APIError>) -> Void
    ) {
        completion(.failure(.network(NSError(domain: "BearyCloudKitSyncTests", code: 0, userInfo: nil))))
    }
}

final class BearyDAVR9Tests: XCTestCase {
    func testSettingsActionsRejectKnownInFlightStateBeforeWork() {
        let ready = BearyWebDAV.Config(account:91,endpoint:"https://fixture.invalid/dav/",user:"fixture",password:"fixture",key:Data(repeating:7,count:32),create:false)
        XCTAssertTrue(ready.canIncludeExistingEntries)
        XCTAssertTrue(ready.canEditStandaloneBookEnrollment)
        XCTAssertTrue(ready.canDisconnect)

        var automatic = ready
        automatic.automatic = true
        XCTAssertFalse(automatic.canIncludeExistingEntries)
        XCTAssertFalse(automatic.canEditStandaloneBookEnrollment)

        var installing = ready
        installing.installTip = "fixture"
        XCTAssertFalse(installing.canIncludeExistingEntries)
        XCTAssertFalse(installing.canEditStandaloneBookEnrollment)
        XCTAssertFalse(installing.canDisconnect)

        var staged = ready
        staged.staged = .init(operation:UUID(),binding:"fixture",hashes:[])
        XCTAssertFalse(staged.canEditStandaloneBookEnrollment)
        XCTAssertFalse(staged.canDisconnect)

        var transaction = ready
        transaction.transaction = .init(version:2,owner:"fixture",tip:"fixture",expected:[:],rows:[],installed:[])
        XCTAssertFalse(transaction.canDisconnect)

        var cleaning = ready
        cleaning.cleanup = ["fixture"]
        XCTAssertFalse(cleaning.canDisconnect)
        cleaning.cleanup = []
        XCTAssertTrue(cleaning.canDisconnect)
    }

    func testSealedIntentSurvivesReopenAndRejectsWrongScope() throws {
        let bytes = Data("fixture".utf8)
        let digest = BearyWebDAV.hash(bytes)
        var tx = BearyWebDAV.Config.Transaction(version:2,owner:"round",tip:digest,expected:[:],rows:[],installed:[])
        tx.binding = "library"
        tx.objects[digest] = bytes
        tx.sent.insert(digest)
        var restarted = try JSONDecoder().decode(BearyWebDAV.Config.Transaction.self,from:JSONEncoder().encode(tx))
        XCTAssertNoThrow(try restarted.validate("round","library"))
        XCTAssertThrowsError(try restarted.validate("round","other"))
        XCTAssertThrowsError(try restarted.validate("other","library"))
        restarted.objects[digest] = Data("different".utf8)
        XCTAssertThrowsError(try restarted.validate("round","library"))
    }

    func testDAVTransactionReopenPartialAndWrongKey() throws {
        var config = BearyWebDAV.Config(account:91,endpoint:"https://fixture.invalid/dav/",user:"fixture",password:"fixture",key:Data(repeating:7,count:32),create:false)
        let note = BearyWebDAV.Note(id:"fixture",born:1,edited:2,title:nil,body:"synthetic")
        config.transaction = .init(version:1,owner:"original",tip:"tip",expected:[note.id:"ref"],rows:[note],installed:[])
        var payload = config
        payload.key = Data()
        payload.password = ""
        let bytes = try config.journalBytes(payload,key:config.key)
        let reopened = try config.decodeJournal(bytes)
        XCTAssertEqual(reopened.transaction,config.transaction)
        XCTAssertTrue(reopened.key.isEmpty)
        XCTAssertTrue(reopened.password.isEmpty)
        config.key = Data(repeating:8,count:32)
        XCTAssertThrowsError(try config.decodeJournal(bytes))
    }

    func testDAVRawSiblingAndEnvelopeRetention() throws {
        let bytes = Data(#"{"schemaVersion":1,"extra":17,"items":[{"id":"a","content":"old","created_at":100,"future":true},{"id":"b","created_at":101,"nested":{"x":42}}]}"#.utf8)
        let row = BearySyncTestHelpers.makeEntry(id:"a",createdAtMs:100,updatedAtMs:102,content:"new")
        let patched = try XCTUnwrap(BearyEntrySyncStore.davPatch(bytes,row:row,adding:false))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with:patched) as? [String:Any])
        let items = try XCTUnwrap(object["items"] as? [[String:Any]])
        XCTAssertEqual(object["extra"] as? Int,17)
        XCTAssertEqual(items[0]["future"] as? Bool,true)
        XCTAssertEqual(items[1]["nested"] as? [String:Int],["x":42])
        XCTAssertNil(BearyEntrySyncStore.davPatch(bytes,row:row,adding:true))
    }

    func testDAVIntentRestartAndRouteSeparation() throws {
        var config = BearyWebDAV.Config(account:91,endpoint:"https://fixture.invalid/dav/",user:"fixture",password:"fixture",key:Data(repeating:2,count:32),create:false)
        config.receipt = "committed"
        config.intent = "pending"
        config.cleanup = ["unconfirmed"]
        config.originalScope = "first-round"
        let restarted = try JSONDecoder().decode(BearyWebDAV.Config.self,from:JSONEncoder().encode(config))
        XCTAssertEqual(restarted,config)
        XCTAssertNotEqual(restarted.intent,restarted.receipt)
        config.route = UUID()
        XCTAssertNotEqual(restarted,config)
    }

    func testTwoDeviceRevisionsAndDeletionConflict() throws {
        typealias DAV = BearyWebDAV
        let first = DAV.Note(id:"fixture",born:100,edited:100,title:nil,body:"one")
        let second = DAV.Note(id:"fixture",born:100,edited:200,title:nil,body:"two")
        let a = try first.revision(), b = try second.revision()
        XCTAssertEqual(try DAV.decide(a,nil,nil),.send)
        XCTAssertEqual(try DAV.decide(nil,a,nil),.receive)
        XCTAssertEqual(try DAV.decide(a,b,a),.receive)
        XCTAssertEqual(try DAV.decide(b,a,a),.send)
        XCTAssertThrowsError(try DAV.decide(b,"other",a))
        XCTAssertThrowsError(try DAV.decide(nil,a,a))
        XCTAssertThrowsError(try DAV.decide(a,nil,a))
        XCTAssertEqual(try DAV.decide(b,b,a),.equal)
    }
    func testEncryptedRevisionAndPrivateExclusions() throws {
        var c = BearyWebDAV.Config(account:91,endpoint:"https://fixture.invalid/dav/",user:"fixture",password:"fixture",key:Data(repeating:3,count:32),create:true)
        c.start = 10
        let note = BearyWebDAV.Note(id:"a",born:100,edited:100,title:nil,body:"one")
        let box = try c.seal(note,"note|a")
        XCTAssertEqual(try c.open(box,"note|a") as BearyWebDAV.Note,note)
        XCTAssertThrowsError(try c.open(box,"note|b") as BearyWebDAV.Note)
        var e = BearySyncTestHelpers.makeEntry(id:"a",createdAtMs:100)
        e.authorId = 91
        XCTAssertTrue(BearyWebDAV.eligible(e,c))
        e.deviceOnly = true
        XCTAssertFalse(BearyWebDAV.eligible(e,c))
        e.deviceOnly = false
        e.images = ["fixture"]
        XCTAssertFalse(BearyWebDAV.eligible(e,c))
    }
}

final class DAVRouteTests: XCTestCase {
    func testIndependentRouteAndCursorTie() {
        let rows = ["b","a","c"].map { BearySyncTestHelpers.makeEntry(id:$0,createdAtMs:100) }
        XCTAssertEqual(BearyDAVTransport.page(rows,before:nil,id:nil,limit:2).compactMap { $0.id },["c","b"])
        XCTAssertEqual(BearyDAVTransport.page(rows,before:100,id:"b",limit:2).compactMap { $0.id },["a"])
        XCTAssertFalse(BearySyncRouter.allowsBearyServerSync(kind:.webDAV))
    }
}

final class DAVGenerationTests: XCTestCase {
    func testStandaloneBooksStopPreservesCompleteRemoteAndProjectsOnlyAdmittedInstall() throws {
        typealias G = DAVGeneration
        var remote = G.empty()
        let associated = BearyBookSyncRecord(bookId:"used",name:"used",coverTheme:"plain",sortOrder:0,updatedAt:10,deleted:0)
        let old = BearyBookSyncRecord(bookId:"old",name:"standalone",coverTheme:"plain",coverHash:"cover",sortOrder:1,updatedAt:10,deleted:0)
        let removed = BearyBookSyncRecord(bookId:"removed",name:"",coverTheme:"",sortOrder:2,updatedAt:20,deleted:1)
        let a = BearyBookAssignmentRecord(entryId:"entry",bookId:"used",updatedAt:10,deleted:0)
        remote["book"] = [try G.Row("old",old,["cover"]),try G.Row("used",associated),try G.Row("removed",removed)]
        remote["assignment"] = [try G.Row("entry",a)]
        remote["entry"] = [try G.Row("entry",BearySyncTestHelpers.makeEntry(id:"entry",createdAtMs:100))]
        remote["media"] = [try G.Row("cover","opaque")]
        let on = G.BookScope(standalone:true,legacy:[],associated:[],denied:[])
        XCTAssertEqual(try G.bookProjection(remote,scope:on),remote)
        let stop = G.BookScope(standalone:false,legacy:["old"],associated:["removed"],denied:[])
        let projected = try G.bookProjection(remote,scope:stop)
        XCTAssertEqual(Set(projected["book",default:[]].map(\.id)),["used","removed"])
        XCTAssertEqual(projected["assignment"],remote["assignment"])
        XCTAssertTrue(projected["media",default:[]].isEmpty)
        XCTAssertEqual(Set(remote["book",default:[]].map(\.id)),["old","used","removed"])
        XCTAssertEqual(remote["media",default:[]].map(\.id),["cover"])
        var changedLocal = remote
        var edited = old; edited.name = "local only"; edited.updatedAt = 99
        changedLocal["book"] = [try G.Row("old",edited,["cover"]),try G.Row("used",associated),try G.Row("removed",removed)]
        let stoppedLocal = try G.bookProjection(changedLocal,scope:stop)
        let merged = try G.merge(stoppedLocal,remote,base:try G.stamps(remote))
        XCTAssertEqual(try G.stamps(merged),try G.stamps(remote))
        XCTAssertEqual(try G.stamps(G.bookProjection(merged,scope:stop)),try G.stamps(projected))
        // The original complete generation and a pinned local policy survive
        // serialization/restart; replay does not reinterpret false as nil/true.
        let encoded = try G.encode(stop)
        let resumed = try JSONDecoder().decode(G.BookScope.self,from:encoded)
        XCTAssertEqual(try G.bookProjection(remote,scope:resumed),projected)
        let legacy = G.BookScope(standalone:nil,legacy:["old"],associated:[],denied:[])
        XCTAssertTrue(try G.bookProjection(remote,scope:legacy)["book",default:[]].contains(where:{$0.id == "old"}))
        let protected = G.BookScope(standalone:true,legacy:["old"],associated:[],denied:["old","used"])
        let denied = try G.bookProjection(remote,scope:protected)
        XCTAssertTrue(denied["media",default:[]].isEmpty)
        XCTAssertTrue(denied["assignment",default:[]].isEmpty)
        XCTAssertFalse(denied["book",default:[]].contains(where:{$0.id == "old" || $0.id == "used"}))
    }

    func testDAVLocalBookOffsetDoesNotChangeRemoteGenerationOrResumePlan() throws {
        typealias G = DAVGeneration
        let scope = G.BookScope(standalone:false,legacy:[],associated:[],denied:[])
        for (remoteOffset,localOffset) in [(1,0),(0,1)] {
            var remote = G.empty()
            let used = BearyBookSyncRecord(bookId:"used",name:"Used",coverTheme:"plain",
                                           sortOrder:remoteOffset,updatedAt:10,deleted:0)
            let old = BearyBookSyncRecord(bookId:"old",name:"Standalone",coverTheme:"plain",
                                          sortOrder:1-remoteOffset,updatedAt:10,deleted:0)
            remote["book"] = [try G.Row("old",old),try G.Row("used",used)]
            remote["entry"] = [try G.Row("entry",BearySyncTestHelpers.makeEntry(id:"entry",createdAtMs:100))]
            remote["assignment"] = [try G.Row("entry",BearyBookAssignmentRecord(entryId:"entry",bookId:"used",updatedAt:10,deleted:0))]
            let projected = try G.bookProjection(remote,scope:scope)
            var physical = projected
            var actual = used;actual.sortOrder = localOffset
            physical["book"] = [try G.Row("used",actual)]
            XCTAssertNotEqual(try G.stamps(projected),try G.stamps(physical))
            XCTAssertEqual(G.localBookContent(used),G.localBookContent(actual))
            XCTAssertEqual(try G.localReadbackStamps(projected),try G.localReadbackStamps(physical))
            // On the next round the local ordinal differs, but equal content
            // and version retain the authenticated remote order, avoiding churn.
            let next = try G.merge(physical,remote,base:G.stamps(remote))
            XCTAssertEqual(next,remote)
            let resumed = try JSONDecoder().decode(G.Inventory.self,from:G.encode(remote))
            XCTAssertEqual(try G.stamps(resumed),try G.stamps(remote))
            XCTAssertEqual(try G.localReadbackStamps(G.bookProjection(resumed,scope:scope)),
                           try G.localReadbackStamps(physical))
            var changes = [BearyBookSyncRecord]()
            var changed = actual;changed.name = "Changed";changes.append(changed)
            changed = actual;changed.updatedAt += 1;changes.append(changed)
            changed = actual;changed.deleted = 1;changes.append(changed)
            changed = actual;changed.coverHash = String(repeating:"a",count:64);changes.append(changed)
            for changed in changes {
                physical["book"] = [try G.Row("used",changed)]
                XCTAssertNotEqual(G.localBookContent(used),G.localBookContent(changed))
                XCTAssertNotEqual(try G.localReadbackStamps(projected),try G.localReadbackStamps(physical))
            }
            physical["book"] = [try G.Row("used",actual,["different-dependency"])]
            XCTAssertNotEqual(try G.localReadbackStamps(projected),try G.localReadbackStamps(physical))
        }
    }

    func testTwoDevicesMissingChunkAndCompetingHead() throws {
        var files = [String:Data]()
        let io:DAVGeneration.IO = { name,body,tag in
            let old = files[name]
            let etag = old.map { "\"" + BearyWebDAV.hash($0) + "\"" }
            if let body {
                guard tag == (etag ?? "*") else { return .init(status:412,bytes:Data(),tag:"") }
                files[name] = body
                return .init(status:201,bytes:Data(),tag:"")
            }
            return .init(status:old == nil ? 404:200,bytes:old ?? Data(),tag:etag ?? "")
        }
        let secret = Data(repeating:13,count:32)
        let a = DAVGeneration(library:"fixture",key:.init(data:secret),io:io)
        let b = DAVGeneration(library:"fixture",key:.init(data:secret),io:io)
        XCTAssertThrowsError(try b.read())
        var input = [Data([1,2]),Data([3])].makeIterator()
        let media = try a.upload(mime:"application/pdf",revision:"a") { input.next() }
        var rows = Dictionary(uniqueKeysWithValues:DAVGeneration.kinds.map { ($0,[DAVGeneration.Row]()) })
        let entry = BearySyncTestHelpers.makeEntry(id:"historic",createdAtMs:100)
        rows["entry"] = [try .init("historic",entry)]
        rows["media"] = [media]
        let doc = BearyAttachmentSyncRecord(attachmentId:"doc",entryId:"historic",contentHash:media.id,fileName:"a.pdf",storedName:"a.pdf",size:3,mimeType:"application/pdf",updatedAt:10,deleted:0)
        rows["attachment"] = [try .init("doc",doc,[media.id])]
        let first = try a.publish(rows,revision:"a",base:nil)
        XCTAssertEqual(try b.read().rows,rows)
        XCTAssertThrowsError(try b.publish(rows,revision:"a",base:nil))
        XCTAssertEqual(try b.read().tip,first.tip)
        var locked = entry; locked.faceLocked = 1
        rows["entry"] = [try .init("historic",locked)]
        XCTAssertThrowsError(try a.publish(rows,revision:"a",base:first))
        let chunks = try media.value(DAVGeneration.Media.self).chunks
        files.removeValue(forKey:"beary14-"+chunks[0])
        XCTAssertThrowsError(try b.read())
    }
}

final class DAVRoundReplayTests: XCTestCase {
    typealias G = DAVGeneration
    private final class Server {
        var files = [String:Data]()
        var authorized = true
        var cutAfterCAS = false
        func device() -> G {
            G(library:"mixed",key:.init(data:Data(repeating:41,count:32))) { [self] name,data,condition in
                guard authorized else { throw G.Fault.forbidden }
                let previous = files[name]
                let tag = previous.map { "\"" + BearyWebDAV.hash($0) + "\"" }
                if let data {
                    guard condition == (tag ?? "*") else { return .init(status:412,bytes:Data(),tag:"") }
                    files[name] = data
                    if name == "beary14-head" && cutAfterCAS { cutAfterCAS = false;throw G.Fault.incomplete }
                    return .init(status:201,bytes:Data(),tag:"")
                }
                return .init(status:previous == nil ? 404:200,bytes:previous ?? Data(),tag:tag ?? "")
            }
        }
    }
    func testR18PagedAttachmentRestoreCannotRebindToLaterHead() throws {
        let server = Server(),a = server.device(),b = server.device()
        var catalog = G.empty()
        catalog["entry"] = try (0..<1025).map { index in
            let id = String(format:"fixture-%05d",index)
            return try G.Row(id,BearySyncTestHelpers.makeEntry(id:id,createdAtMs:1000+index))
        }
        let id = "restoring",row = BearySyncTestHelpers.makeEntry(id:id,createdAtMs:17)
        var trash = BearySyncTestHelpers.makeTrashItem(id:id,deletedAtMs:20)
        trash.createdAt = 17;trash.entrySnapshot = row
        catalog["trash"] = [try G.Row(id,trash)]
        let bytes = Data(repeating:58,count:1048577)
        var parts = [Data(bytes.prefix(1<<20)),Data(bytes.suffix(1))].makeIterator()
        let blob = try a.upload(mime:"application/pdf",revision:"A") { parts.next() }
        let doc = BearyAttachmentSyncRecord(attachmentId:"attachment",entryId:id,contentHash:blob.id,fileName:"fixture.pdf",storedName:UUID().uuidString+".pdf",size:Int64(bytes.count),mimeType:"application/pdf",updatedAt:18,deleted:0)
        catalog["media"] = [blob];catalog["attachment"] = [try G.Row(doc.attachmentId,doc,[blob.id])]
        let initial = try a.publish(catalog,revision:"A",base:nil)
        XCTAssertEqual(initial.roots["entry"]?.pages.count,33)
        let remote = try b.read()
        var live = remote.rows;live["trash"] = [];live["entry",default:[]].append(try G.Row(id,row))
        let restored = try b.publish(live,revision:"B",base:remote)
        let observed = try a.read()
        XCTAssertEqual(try G.merge(catalog,observed.rows,base:G.stamps(initial.rows)),live)
        let hashes = try DAVRestoreJournal.fingerprints(trash,row)
        XCTAssertEqual(hashes.0,try G.stamps(initial.rows)["trash/"+id])
        XCTAssertEqual(hashes.1,try G.stamps(observed.rows)["entry/"+id])
        let marker = BearyTombstoneStore.DAVDelete(account:18,id:id,token:UUID()),route = UUID()
        func binding(_ tip:String) -> DAVRestoreJournal.Binding {
            .init(marker:marker,owner:"synthetic-A",clear:1,route:route,tip:tip,trash:hashes.0,target:hashes.1)
        }
        let root = FileManager.default.temporaryDirectory,secret = Data(repeating:38,count:32)
        let intent = try DAVRestoreJournal(root:root,binding:binding(observed.tip),secret:secret)
        defer { try? FileManager.default.removeItem(at:intent.url) }
        XCTAssertTrue(intent.advance(.prepared,count:1025,authorized:{true}))
        var downloaded = Data()
        try a.verify(blob,observed.revision) { downloaded.append($0) }
        XCTAssertEqual(downloaded,bytes)
        let latest = try b.publish(live,revision:"C",base:restored)
        XCTAssertThrowsError(try DAVRestoreJournal(root:root,binding:binding(latest.tip),secret:secret))
        let reopened = try DAVRestoreJournal(root:root,binding:binding(observed.tip),secret:secret)
        XCTAssertEqual(reopened.phase,.prepared)
        server.authorized = false
        XCTAssertFalse(reopened.advance(.day,authorized:{server.authorized}))
        XCTAssertThrowsError(try a.read())
    }
    func testLargeCatalogPagesAndCompetingRestoreWithAttachment() throws {
        let server = Server(),a = server.device(),b = server.device()
        var catalog = G.empty()
        let history = try (0..<1025).map { i -> G.Row in
            let id = String(format:"e%05d",i)
            return try G.Row(id,BearySyncTestHelpers.makeEntry(id:id,createdAtMs:100+i))
        }
        catalog["entry"] = history
        let id = "recycle"
        var e = BearySyncTestHelpers.makeEntry(id:id,createdAtMs:10,updatedAtMs:11)
        var trash = BearySyncTestHelpers.makeTrashItem(id:id,deletedAtMs:12)
        trash.createdAt = 10;trash.entrySnapshot = e
        catalog["trash"] = [try G.Row(id,trash)]
        let data = Data(repeating:42,count:65537)
        var blocks = [Data(data.prefix(65536)),Data(data.suffix(1))].makeIterator()
        let m = try a.upload(mime:"application/pdf",revision:"one") { blocks.next() }
        catalog["media"] = [m]
        let attachment = BearyAttachmentSyncRecord(attachmentId:"file",entryId:id,contentHash:m.id,fileName:"paper.pdf",storedName:UUID().uuidString+".pdf",size:Int64(data.count),mimeType:"application/pdf",updatedAt:11,deleted:0)
        catalog["attachment"] = [try G.Row("file",attachment,[m.id])]
        let initial = try a.publish(catalog,revision:"one",base:nil)
        XCTAssertEqual(initial.roots["entry"]?.pages.count,33)
        let seen = try b.read()
        var next = seen.rows
        next["trash"] = []
        e.updatedAt = 13
        next["entry",default:[]].append(try G.Row(id,e))
        let updated = try b.publish(next,revision:"two",base:seen)
        XCTAssertEqual(initial.roots["entry"]?.pages.first?.hash,updated.roots["entry"]?.pages.first?.hash)
        let merged = try G.merge(catalog,a.read().rows,base:G.stamps(initial.rows))
        XCTAssertEqual(merged,next)
        var read = Data()
        try a.verify(m,updated.revision) { read.append($0) }
        XCTAssertEqual(read,data)
        var permanent = G.empty()
        permanent["purge"] = [try G.Row(id,BearyPurgeSyncRecord(entryId:id,purgedAt:14,deviceId:"A"))]
        let rejected = try G.merge(permanent,merged,base:G.stamps(initial.rows))
        XCTAssertEqual(rejected["entry"],history)
        XCTAssertEqual(rejected["attachment"],[])
        XCTAssertEqual(rejected["media"],[])
    }
    func testMixedHistoryEmptyPeerAndReturnEdit() throws {
        let server = Server(),a = server.device(),b = server.device(),route = UUID()
        let start = try a.publish(G.empty(),revision:"initial",base:nil)
        let pdf = Data("fixture document".utf8),photo = Data("fixture raw photo".utf8)
        let pending = try a.prepare(base:start,route:route,clear:3,inputs:[:]) { spool,rev in
            var local = G.empty()
            var source = [pdf].makeIterator()
            let doc = try spool.upload(mime:"application/pdf",revision:rev) { source.next() }
            var images = [photo].makeIterator()
            let image = try spool.upload(mime:"image/heic",revision:rev) { images.next() }
            local["media"] = [image,doc]
            var e = BearySyncTestHelpers.makeEntry(id:"historic",createdAtMs:100,updatedAtMs:110)
            e.images = [image.id];e.pinned = 1
            local["entry"] = [try G.Row("historic",e,[image.id])]
            var trash = BearySyncTestHelpers.makeTrashItem(id:"recycled",deletedAtMs:180)
            trash.entrySnapshot = BearySyncTestHelpers.makeEntry(id:"recycled",createdAtMs:60)
            local["trash"] = [try G.Row(trash.id,trash)]
            let attachment = BearyAttachmentSyncRecord(attachmentId:"doc",entryId:"historic",contentHash:doc.id,fileName:"fixture.pdf",storedName:UUID().uuidString+".pdf",size:Int64(pdf.count),mimeType:"application/pdf",updatedAt:130,deleted:0)
            local["attachment"] = [try G.Row("doc",attachment,[doc.id])]
            local["book"] = [try G.Row("book",BearyBookSyncRecord(bookId:"book",name:"fixture",coverTheme:"paper",sortOrder:0,updatedAt:120,deleted:0))]
            local["assignment"] = [try G.Row("historic",BearyBookAssignmentRecord(entryId:"historic",bookId:"book",updatedAt:120,deleted:0))]
            local["bookmark"] = [try G.Row("historic",BearyBookmarkSyncRecord(entryId:"historic",bookmarkedAt:120,deleted:0))]
            local["purge"] = [try G.Row("gone",BearyPurgeSyncRecord(entryId:"gone",purgedAt:125,deviceId:"A"))]
            return try G.merge(local,start.rows,base:[:])
        }
        let sealed = try G.encode(pending)
        server.cutAfterCAS = true
        XCTAssertThrowsError(try a.replay(pending) { _ in })
        let reopened = try JSONDecoder().decode(G.RoundJournal.self,from:sealed)
        XCTAssertNoThrow(try reopened.requireOwner(route,3,[:]))
        XCTAssertThrowsError(try reopened.requireOwner(route,4,[:]))
        XCTAssertThrowsError(try reopened.requireOwner(UUID(),3,[:]))
        XCTAssertThrowsError(try reopened.requireOwner(route,3,["entry/historic":"changed"]))
        let committed = try server.device().replay(reopened) { _ in }
        let remote = try b.read()
        var installed = try G.merge(G.empty(),remote.rows,base:[:])
        XCTAssertEqual(installed,committed.rows)
        var bytes = [String:Data]()
        for row in installed["media",default:[]] {
            try b.verify(row,remote.revision) { bytes[row.id,default:Data()].append($0) }
        }
        XCTAssertEqual(bytes[BearyWebDAV.hash(photo)],photo)
        XCTAssertEqual(bytes[BearyWebDAV.hash(pdf)],pdf)
        let row = try XCTUnwrap(installed["entry"]?.first)
        var changed = try row.value(Entry.self)
        XCTAssertEqual(changed.pinned,1)
        changed.content = "edited B";changed.updatedAt = 222
        installed["entry"] = [try G.Row(row.id,changed,row.dependencies)]
        let plan = try b.prepare(base:remote,route:UUID(),clear:3,inputs:G.stamps(installed)) { _,_ in
            try G.merge(installed,remote.rows,base:G.stamps(remote.rows))
        }
        let stale = try a.prepare(base:remote,route:route,clear:3,inputs:[:]) { _,_ in remote.rows }
        _ = try b.replay(plan) { _ in }
        XCTAssertThrowsError(try a.replay(stale) { _ in })
        let back = try G.merge(committed.rows,a.read().rows,base:G.stamps(committed.rows))
        XCTAssertEqual(back,installed)
        var withdrawal = G.empty()
        withdrawal["withdrawal"] = [try G.Row("historic","historic")]
        let removed = try G.merge(withdrawal,back,base:G.stamps(back))
        for name in ["entry","assignment","attachment","bookmark","media"] { XCTAssertEqual(removed[name],[]) }
        changed.deviceOnly = true
        installed["entry"] = [try G.Row(row.id,changed,row.dependencies)]
        XCTAssertThrowsError(try b.validate(installed,remote.revision))
        server.authorized = false
        XCTAssertThrowsError(try b.read())
    }
}

final class DAVTerminalReceiptTests: XCTestCase {
    func testVerifiedBarrierAndReceiptFailureNeverAuthorizeCleanup() throws {
        let name = "DAVFixture-"+UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName:name))
        defer { defaults.removePersistentDomain(forName:name) }
        let id = "record",account = 510016
        let p = BearyPurgeSyncRecord(entryId:id,purgedAt:111,deviceId:"A")
        var admitted = false
        func write(_ retained:Set<String>,persist:Bool) -> Bool {
            BearyTombstoneStore.verifyDAVBarrier(p,account:account,retaining:retained,authorized:{ admitted },defaults:defaults,persist:{ _ in persist })
        }
        XCTAssertFalse(write([],persist:true))
        admitted = true
        XCTAssertFalse(write([id],persist:true))
        XCTAssertFalse(write([],persist:false))
        XCTAssertFalse(BearyTombstoneStore.hasDAVBarrier(p,account:account,defaults:defaults))
        XCTAssertTrue(write([],persist:true))
        let key = Data(repeating:77,count:32)
        var plan = BearyWebDAV.Config.InstallPlan(account:account,route:UUID(),clear:4,tip:"root",before:[:],image:[:],retaining:[],after:[:],documents:[id:[]],attachmentDeletes:[])
        XCTAssertFalse(plan.verified(p,key:key))
        plan.receipts[id] = try plan.signingKey(key).signature(for:plan.message(p))
        let replay = try JSONDecoder().decode(BearyWebDAV.Config.InstallPlan.self,from:DAVGeneration.encode(plan))
        XCTAssertTrue(replay.verified(p,key:key))
        XCTAssertFalse(replay.verified(p,key:Data(repeating:19,count:32)))
        XCTAssertFalse(replay.verified(.init(entryId:id,purgedAt:112,deviceId:"A"),key:key))
        admitted = false
        XCTAssertFalse(write([],persist:true))
    }

    // Only the disposable test-host container may run the single-bucket writer.
    func testSharedWriterRejectsStaleRowAndTrash() throws {
        try DAVDisposableFixture.prepare(account:510016,test:self)
        let account = 510016
        let dayHost = try DAVDayTestHost(account)
        let days = try dayHost.open()
        defer { withExtendedLifetime(dayHost) {} }
        guard BearyEntrySyncStore.strictSyncOwners(accountId:account)?.isEmpty == true,
              BearyTrashSyncStore.completeExportItems(accountId:account)?.isEmpty == true else {
            throw DAVDisposableFixture.Failure.initialization
        }
        let done = expectation(description:"serialized writer")
        DispatchQueue.global().async {
            defer { done.fulfill() }
            let id = UUID().uuidString
            var entry = BearySyncTestHelpers.makeEntry(id:id,createdAtMs:1700000000000,content:"fixture")
            entry.authorId = account
            func commit(_ before:Entry?,_ after:Entry?,allowed:Bool = true) -> Bool {
                BearyEntrySync.shared.runDiaryDiskWriteSync(accountId:account) {
                    BearyEntrySyncStore.compareDAVDay(days:days,account:account,id:id,prior:before,next:after,authorized:{ allowed })
                }
            }
            XCTAssertFalse(commit(nil,entry,allowed:false))
            XCTAssertTrue(commit(nil,entry))
            var edit = entry;edit.content = "concurrent";edit.updatedAt = 1700000005000
            XCTAssertTrue(commit(entry,edit))
            XCTAssertFalse(commit(entry,nil))
            XCTAssertEqual(BearyEntrySyncStore.readCommittedEntry(accountId:account,candidate:edit)?.content,"concurrent")
            var bin = BearySyncTestHelpers.makeTrashItem(id:UUID().uuidString,deletedAtMs:1700000000000)
            let first = bin
            func trash(_ before:TrashItem?,_ after:TrashItem?) -> Bool {
                BearyEntrySync.shared.runDiaryDiskWriteSync(accountId:account) {
                    BearyTrashSyncStore.compareDAVTrash(account:account,id:first.id,prior:before,next:after,authorized:{ true })
                }
            }
            XCTAssertTrue(trash(nil,first))
            let changedTitle = UUID().uuidString
            bin.title = changedTitle
            XCTAssertTrue(trash(first,bin))
            XCTAssertFalse(trash(first,nil))
            XCTAssertEqual(BearyTrashSyncStore.completeExportItems(accountId:account)?.first?.title,changedTitle)
        }
        wait(for:[done],timeout:15)
    }
}

final class DAVRestoreAuthorityTests: XCTestCase {
    typealias Store = BearyTombstoneStore
    func testPurgeAfterCaptureAndABARejectBeforePublication() throws {
        let name = "DAVRestore-"+UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName:name))
        defer { defaults.removePersistentDomain(forName:name) }
        let account = 510017,id = "fixture"
        func revision() -> Int { Store.currentPeopleExposureRevision() }
        XCTAssertTrue(Store.establishDAVDelete(account:account,id:id,revision:revision(),authorized:{true},defaults:defaults))
        let old = try XCTUnwrap(Store.captureDAVDelete(account:account,id:id,revision:revision(),defaults:defaults))
        var writes = 0
        func attempt(_ lease:Store.DAVDelete,_ allowed:Bool) -> Bool {
            Store.withDAVDelete(lease,revision:revision(),finish:false,defaults:defaults,authorized:{allowed}) { writes += 1;return true }
        }
        XCTAssertFalse(attempt(old,false))
        let newer = try XCTUnwrap(Store.captureDAVDelete(account:account,id:id,revision:revision(),defaults:defaults))
        XCTAssertFalse(attempt(old,true))
        let purge = BearyPurgeSyncRecord(entryId:id,purgedAt:12345,deviceId:"other")
        XCTAssertTrue(Store.verifyDAVBarrier(purge,account:account,retaining:[],authorized:{true},defaults:defaults))
        XCTAssertFalse(attempt(newer,true))
        XCTAssertNil(Store.captureDAVDelete(account:account,id:id,revision:revision(),defaults:defaults))
        XCTAssertTrue(Store.hasDAVBarrier(purge,account:account,defaults:defaults))
        XCTAssertEqual(writes,0)
    }
    func testRecoverAfterDayOrTrashCommitAndClearExactlyOnce() throws {
        let name = "DAVResume-"+UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName:name))
        defer { defaults.removePersistentDomain(forName:name) }
        func rev() -> Int { Store.currentPeopleExposureRevision() }
        XCTAssertTrue(Store.establishDAVDelete(account:17,id:"a",revision:rev(),authorized:{true},defaults:defaults))
        let marker = try XCTUnwrap(Store.captureDAVDelete(account:17,id:"a",revision:rev(),defaults:defaults))
        let resumed = try JSONDecoder().decode(Store.DAVDelete.self,from:DAVGeneration.encode(marker))
        XCTAssertTrue(Store.withDAVDelete(marker,revision:rev(),finish:false,defaults:defaults,authorized:{true},apply:{true}))
        XCTAssertFalse(Store.withDAVDelete(resumed,revision:rev(),finish:true,defaults:defaults,authorized:{true},apply:{false}))
        XCTAssertEqual(Store.strictBackupVoiceTombstones(accountId:17,defaults:defaults)?["a"],.delete)
        XCTAssertTrue(Store.withDAVDelete(resumed,revision:rev(),finish:true,allowCompleted:true,defaults:defaults,authorized:{true},apply:{true}))
        XCTAssertNil(Store.strictBackupVoiceTombstones(accountId:17,defaults:defaults)?["a"])
        XCTAssertTrue(Store.withDAVDelete(resumed,revision:rev(),finish:true,allowCompleted:true,defaults:defaults,authorized:{true},apply:{true}))
        XCTAssertFalse(Store.withDAVDelete(resumed,revision:rev(),finish:false,defaults:defaults,authorized:{true},apply:{true}))
    }
    func testSharedQueueRestoreInterruptionAndPermanentDelete() throws {
        try DAVDisposableFixture.prepare(account:510017,test:self)
        let account = 510017
        let dayHost = try DAVDayTestHost(account)
        let days = try dayHost.open()
        defer { withExtendedLifetime(dayHost) {} }
        guard BearyEntrySyncStore.strictSyncOwners(accountId:account)?.isEmpty == true,
              BearyTrashSyncStore.completeExportItems(accountId:account)?.isEmpty == true else {
            throw DAVDisposableFixture.Failure.initialization
        }
        let done = expectation(description:"restore on the actual diary writer")
        DispatchQueue.global().async {
            defer { done.fulfill() }
            for permanent in [true,false] {
                let id = UUID().uuidString
                var row = BearySyncTestHelpers.makeEntry(id:id,createdAtMs:1700000000000,updatedAtMs:1700000001000)
                row.authorId = account;row.isMine = true
                var removed = BearySyncTestHelpers.makeTrashItem(id:id,deletedAtMs:1700000002000)
                removed.createdAt = row.createdAt;removed.entrySnapshot = row
                let ran = BearyEntrySync.shared.runDiaryDiskWriteSync(accountId:account) {
                    guard BearyTrashSyncStore.compareDAVTrash(account:account,id:id,prior:nil,next:removed,authorized:{true}),
                          BearyTrashSyncStore.confirmDAVDelete(removed,account:account,revision:Store.currentPeopleExposureRevision(),authorized:{true}),
                          let marker = Store.captureDAVDelete(account:account,id:id,revision:Store.currentPeopleExposureRevision()),
                          let source = BearyEntrySyncStore.RowSnapshot.capture() else { return false }
                    let proof = BearyEntrySyncStore.DAVRestore(marker:marker,expected:removed,source:source,admit:{ $0() })
                    if permanent {
                        Store.record(.purge,entryId:id,accountId:account)
                        XCTAssertFalse(BearyEntrySyncStore.compareDAVDay(days:days,account:account,id:id,prior:nil,next:row,restore:proof,authorized:{true}))
                        guard let fresh = BearyEntrySyncStore.RowSnapshot.capture() else { return false }
                        let rebound = BearyEntrySyncStore.DAVRestore(marker:marker,expected:removed,source:fresh,admit:{ $0() })
                        XCTAssertFalse(BearyEntrySyncStore.compareDAVDay(days:days,account:account,id:id,prior:nil,next:row,restore:rebound,authorized:{true}))
                        XCTAssertEqual(Store.strictBackupVoiceTombstones(accountId:account)?[id],.purge)
                        return BearyEntrySyncStore.strictReceiptEntries(accountId:account,matching:[id])?.isEmpty == true
                    }
                    guard BearyEntrySyncStore.compareDAVDay(days:days,account:account,id:id,prior:nil,next:row,restore:proof,authorized:{true}) else { return false }
                    XCTAssertEqual(Store.strictBackupVoiceTombstones(accountId:account)?[id],.delete)
                    XCTAssertFalse(BearyTrashSyncStore.withDAVRestore(proof,finish:true,authorized:{false},action:{true}))
                    guard let serialized = try? DAVGeneration.encode(marker),let reopened = try? JSONDecoder().decode(Store.DAVDelete.self,from:serialized),
                          let retry = BearyEntrySyncStore.RowSnapshot.capture() else { return false }
                    let replay = BearyEntrySyncStore.DAVRestore(marker:reopened,expected:removed,source:retry,admit:{ _ in XCTFail("duplicate day write");return false })
                    guard BearyEntrySyncStore.compareDAVDay(days:days,account:account,id:id,prior:nil,next:row,restore:replay,authorized:{true}),
                          BearyTrashSyncStore.withDAVRestore(replay,finish:true,authorized:{true},action:{
                              BearyEntrySyncStore.strictReceiptEntries(accountId:account,matching:[id])?.count == 1
                          }) else { return false }
                    return Store.strictBackupVoiceTombstones(accountId:account)?[id] == nil &&
                        BearyTrashSyncStore.completeExportItems(accountId:account)?.contains(where:{ $0.id == id }) == false
                }
                XCTAssertTrue(ran)
            }
        }
        wait(for:[done],timeout:30)
    }
    #if DEBUG
    func testR18EveryPhysicalCutOnSharedWriter() throws {
        try DAVDisposableFixture.prepare(account:510018,test:self)
        let account = 510018
        let dayHost = try DAVDayTestHost(account)
        let days = try dayHost.open()
        defer { withExtendedLifetime(dayHost) {} }
        guard BearyEntrySyncStore.strictSyncOwners(accountId:account)?.isEmpty == true,
              BearyTrashSyncStore.completeExportItems(accountId:account)?.isEmpty == true else { throw DAVDisposableFixture.Failure.initialization }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false)
        let done = expectation(description:"shared writer redo")
        DispatchQueue.global().async {
            defer { done.fulfill() }
            for cut in DAVRestoreJournal.Cut.allCases {
                let id = UUID().uuidString,secret = Data(repeating:42,count:32)
                var row = BearySyncTestHelpers.makeEntry(id:id,createdAtMs:1700000000000,updatedAtMs:1700000001000)
                row.authorId = account;row.isMine = true
                var removed = BearySyncTestHelpers.makeTrashItem(id:id,deletedAtMs:1700000002000)
                removed.createdAt = row.createdAt;removed.entrySnapshot = row
                let result = BearyEntrySync.shared.runDiaryDiskWriteSync(accountId:account) {
                    guard BearyTrashSyncStore.compareDAVTrash(account:account,id:id,prior:nil,next:removed,authorized:{true}),
                          BearyTrashSyncStore.confirmDAVDelete(removed,account:account,revision:Store.currentPeopleExposureRevision(),authorized:{true}),
                          let marker = Store.captureDAVDelete(account:account,id:id,revision:Store.currentPeopleExposureRevision()),
                          let hashes = try? DAVRestoreJournal.fingerprints(removed,row) else { return false }
                    let binding = DAVRestoreJournal.Binding(marker:marker,owner:"fixture",clear:1,route:UUID(),tip:"tip",trash:hashes.0,target:hashes.1)
                    var fired = false
                    func attempt(_ stop:Bool,_ allowed:Bool) -> Bool {
                        guard let journal = try? DAVRestoreJournal(root:root,binding:binding,secret:secret),
                              let source = BearyEntrySyncStore.RowSnapshot.capture() else { return false }
                        journal.stop = { point in
                            if stop && cut == point { fired = true;return true };return false
                        }
                        let proof = BearyEntrySyncStore.DAVRestore(marker:marker,expected:removed,source:source,journal:journal,admit:{ $0() })
                        guard BearyEntrySyncStore.recoverDAVDay(days,authorized:{allowed}) else { return false }
                        return BearyEntrySyncStore.restoreDAV(row,days:days,proof:proof,authorized:{allowed})
                    }
                    guard !attempt(true,true),fired,!attempt(false,false) else { return false }
                    if cut == .intent {
                        // Force the inverse side of the split using this synthetic row only.
                        guard BearyTrashSyncStore.compareDAVTrash(account:account,id:id,prior:removed,next:nil,authorized:{true}),
                              !attempt(false,true),
                              BearyTrashSyncStore.completeExportItems(accountId:account)?.contains(where:{ $0.id == id }) == true,
                              Store.strictBackupVoiceTombstones(accountId:account)?[id] == .delete else { return false }
                    }
                    guard attempt(false,true),attempt(false,true),
                          let live = BearyEntrySyncStore.strictSyncOwners(accountId:account),live.filter({$0.id == id}).count == 1,
                          let trash = BearyTrashSyncStore.completeExportItems(accountId:account),!trash.contains(where:{$0.id == id}),
                          let table = Store.strictBackupVoiceTombstones(accountId:account),table[id] == nil else { return false }
                    return true
                }
                XCTAssertTrue(result,"cut \(cut)")
            }
        }
        wait(for:[done],timeout:120)
    }
    func testR18TornTablesRejectPurgeRevokeAndWrongKey() throws {
        for cut in [DAVRestoreJournal.Cut.primaryWrite,.primaryReceipt,.backupWrite,.backupReceipt,.tokenWrite] {
            let suite = "DAV18-"+UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName:suite))
            defer { defaults.removePersistentDomain(forName:suite) }
            let id = UUID().uuidString,secret = Data(repeating:18,count:32),root = FileManager.default.temporaryDirectory
            func rev() -> Int { Store.currentPeopleExposureRevision() }
            XCTAssertTrue(Store.establishDAVDelete(account:18,id:id,revision:rev(),authorized:{true},defaults:defaults))
            let m = try XCTUnwrap(Store.captureDAVDelete(account:18,id:id,revision:rev(),defaults:defaults))
            let binding = DAVRestoreJournal.Binding(marker:m,owner:"A",clear:1,route:UUID(),tip:"v1",trash:"trash",target:"day")
            let j = try DAVRestoreJournal(root:root,binding:binding,secret:secret)
            defer { try? FileManager.default.removeItem(at:j.url) }
            XCTAssertTrue(j.advance(.prepared,count:0,authorized:{true}))
            XCTAssertTrue(j.advance(.day,authorized:{true}))
            j.stop = { $0 == cut }
            XCTAssertFalse(Store.withDAVDelete(m,revision:rev(),finish:true,defaults:defaults,journal:j,authorized:{true},apply:{true}))
            XCTAssertThrowsError(try DAVRestoreJournal(root:root,binding:binding,secret:Data(repeating:0,count:32)))
            let replay = try DAVRestoreJournal(root:root,binding:binding,secret:secret)
            XCTAssertFalse(Store.withDAVDelete(m,revision:rev(),finish:true,allowCompleted:true,defaults:defaults,journal:replay,authorized:{false},apply:{XCTFail();return true}))
            if cut == .primaryWrite || cut == .primaryReceipt {
                // A fresh purge on just the still-present backup must stop redo.
                let domain = try XCTUnwrap(defaults.persistentDomain(forName:suite))
                let field = try XCTUnwrap(domain.first { ($0.value as? [String:String])?[id] == "delete" }?.key)
                var oneSide = try XCTUnwrap(defaults.dictionary(forKey:field) as? [String:String])
                oneSide[id] = "purge|100|new"
                defaults.set(oneSide,forKey:field)
                XCTAssertFalse(Store.withDAVDelete(m,revision:rev(),finish:true,allowCompleted:true,defaults:defaults,journal:replay,authorized:{true},apply:{XCTFail();return true}))
                XCTAssertEqual((defaults.dictionary(forKey:field) as? [String:String])?[id],"purge|100|new")
                continue
            }
            let p = BearyPurgeSyncRecord(entryId:id,purgedAt:100,deviceId:"new")
            // A split pair must be repaired before the strict permanent-delete writer can run.
            if Store.strictBackupVoiceTombstones(accountId:18,defaults:defaults) == nil {
                XCTAssertTrue(Store.withDAVDelete(m,revision:rev(),finish:true,allowCompleted:true,defaults:defaults,journal:replay,authorized:{true},apply:{true}))
            }
            XCTAssertTrue(Store.verifyDAVBarrier(p,account:18,retaining:[],authorized:{true},defaults:defaults))
            XCTAssertFalse(Store.withDAVDelete(m,revision:rev(),finish:true,allowCompleted:true,defaults:defaults,journal:replay,authorized:{true},apply:{XCTFail();return true}))
            XCTAssertTrue(Store.hasDAVBarrier(p,account:18,defaults:defaults))
        }
    }
    #endif
    #if DEBUG
    func testR23WorkerCrashMatrixAndReplay() throws {
        typealias C = BearyWebDAV.Config
        enum Interrupted:Error { case cut }
        for point in DAVStageOwner.Point.allCases {
            for replay in [false,true] {
                let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                defer { try? FileManager.default.removeItem(at:root) }
                try FileManager.default.createDirectory(at:root.appendingPathComponent("beary_entry_sync_-1"),withIntermediateDirectories:true)
                let gate = BearyRestoreAdmission(url:root.appendingPathComponent("ordinary"))
                var a = C(account:101,endpoint:"https://fixture.invalid/dav/",user:"A",password:"",key:Data(repeating:23,count:32),create:false)
                let identity = try DAVStorageIdentity.identity(root,account:a.account,route:a.route,destination:"fixture-A",create:true)
                a.storage = identity;a.sequence = UUID()
                let data = Data(repeating:65,count:4097),hash = BearyWebDAV.hash(data)
                let stage = C.Stage(operation:UUID(),binding:try identity.binding,hashes:[hash])
                let dir = DAVClearPlan.stage(root,stage.operation),final = dir.appendingPathComponent(hash)
                let reservation = try DAVStageOwner.reserve(root,config:a,identity:identity,stage:stage,valid:{true})
                a.staged = stage;a.installBinding = stage.binding;a.sequence = UUID()
                if replay { a.singleMedia = hash }
                try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.protectionKey:FileProtectionType.complete])
                var writer = try reservation.pin(root,key:a.key,valid:{true})
                var fired = false
                XCTAssertThrowsError(try writer.receive(root,key:a.key,hash:hash,size:Int64(data.count),valid:{true},checkpoint:{ step in
                    if step == point { fired = true;throw Interrupted.cut }
                }) { sink in
                    try sink(Data(data.prefix(4096)));try sink(Data(data.suffix(1)))
                })
                XCTAssertTrue(fired,"unreached cut: \(point)")
                let reopened = try XCTUnwrap(DAVStageOwner.inspect(root,config:a,identity:identity))
                var owner:Int? = 202,authorized = true,sweeps = 0
                var b = C(account:202,endpoint:a.endpoint,user:"B",password:"",key:Data(repeating:22,count:32),create:false)
                b.storage = try DAVStorageIdentity.identity(root,account:b.account,route:b.route,destination:"fixture-B",create:false)
                func clear(_ failure:Int = 0) -> Int {
                    let original = owner
                    return DAVExplicitClear(account:owner,authorized:{authorized && original == owner && owner != nil}).worker(root:root,gate:gate,enabled:true,
                        load:{ $0 == 101 ? a:b },resolve:{ try XCTUnwrap($0.storage) },save:{ c in
                            XCTAssertEqual(c.account,101);c.sequence = UUID();a = c
                        },drained:{true},retire:{},ordinary:{ sweeps += 1;return failure })
                }
                DAVStageOwner.switchingOwner(root)
                XCTAssertEqual(clear(),1);owner = nil;XCTAssertEqual(clear(),1)
                owner = 101;authorized = false;XCTAssertEqual(clear(),1);authorized = true
                XCTAssertEqual(sweeps,0);XCTAssertEqual(try DAVStageOwner.read(root,key:a.key),reopened)
                if replay {
                    var resumed = reopened
                    try resumed.receive(root,key:a.key,hash:hash,size:Int64(data.count),valid:{true}) { try $0(data) }
                    try resumed.receive(root,key:a.key,hash:hash,size:Int64(data.count),valid:{true}) { _ in XCTFail("duplicate stream") }
                    XCTAssertEqual(try Data(contentsOf:final),data)
                }
                if point == .chunk && !replay {
                    let part = dir.appendingPathComponent(try XCTUnwrap(reopened.partial).name)
                    XCTAssertEqual(try Data(contentsOf:part),Data(data.prefix(4096)))
                    let alias = root.appendingPathComponent("alias")
                    try FileManager.default.linkItem(at:part,to:alias)
                    XCTAssertEqual(clear(),1);XCTAssertEqual(sweeps,0)
                    try FileManager.default.removeItem(at:alias)
                    let original = root.appendingPathComponent("original")
                    try FileManager.default.moveItem(at:part,to:original)
                    try FileManager.default.createSymbolicLink(at:part,withDestinationURL:original)
                    XCTAssertEqual(clear(),1);XCTAssertEqual(sweeps,0)
                    try FileManager.default.removeItem(at:part)
                    try Data(data.prefix(4096)).write(to:part,options:.withoutOverwriting)
                    XCTAssertEqual(clear(),1);XCTAssertEqual(sweeps,0)
                    try FileManager.default.removeItem(at:part)
                    try FileManager.default.moveItem(at:original,to:part)
                }
                XCTAssertEqual(clear(1),1);XCTAssertNotNil(a.clearPlan)
                XCTAssertTrue(FileManager.default.fileExists(atPath:dir.path))
                XCTAssertEqual(clear(),0,"clear after \(point)")
                XCTAssertFalse(try DAVStageOwner.pending(root));XCTAssertFalse(FileManager.default.fileExists(atPath:dir.path))
            }
        }
    }
    func testR22ReservationCrashAndUnknownLegacyDirectory() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:root) }
        var c = BearyWebDAV.Config(account:11,endpoint:"https://fixture.invalid/dav/",user:"owner",password:"",key:Data(repeating:9,count:32),create:false)
        let identity = DAVStorageIdentity(account:11,route:c.route,store:UUID(),cut:UUID(),directory:31,destination:"fixture")
        c.storage = identity;c.sequence = UUID()
        let stage = BearyWebDAV.Config.Stage(operation:UUID(),binding:try identity.binding,hashes:[])
        let initial = try DAVStageOwner.reserve(root,config:c,identity:identity,stage:stage,valid:{true})
        // Reopen with the original encrypted config, which has no staged field yet.
        XCTAssertNil(c.staged)
        let reopened = try XCTUnwrap(DAVStageOwner.inspect(root,config:c,identity:identity))
        XCTAssertEqual(initial,reopened)
        XCTAssertThrowsError(try reopened.retire(root,key:c.key,valid:{false}))
        XCTAssertThrowsError(try DAVStageOwner.read(root,key:Data(repeating:10,count:32)))
        try reopened.retire(root,key:c.key,valid:{true})
        XCTAssertFalse(try DAVStageOwner.pending(root))
        let unknown = DAVClearPlan.stage(root,UUID())
        try FileManager.default.createDirectory(at:unknown,withIntermediateDirectories:false)
        XCTAssertTrue(try DAVStageOwner.pending(root))
        XCTAssertThrowsError(try DAVStageOwner.inspect(root,config:c,identity:identity))
        let isolated = BearyRestoreAdmission(url:root.appendingPathComponent("ordinary"))
        let failures = DAVExplicitClear(account:11,authorized:{true}).worker(root:root,gate:isolated,enabled:true,
            load:{ _ in c },resolve:{ _ in identity },save:{ _ in XCTFail() },drained:{true},retire:{ XCTFail() },ordinary:{ XCTFail();return 0 })
        XCTAssertEqual(failures,1)
        XCTAssertTrue(FileManager.default.fileExists(atPath:unknown.path))
    }
    func testR22InterruptedStageOwnerSwitchAndClearWorker() throws {
        typealias C = BearyWebDAV.Config
        for legacy in [false,true] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at:root) }
            try FileManager.default.createDirectory(at:root.appendingPathComponent("beary_entry_sync_-1"),withIntermediateDirectories:true)
            let gate = BearyRestoreAdmission(url:root.appendingPathComponent("ordinary"))
            var a = C(account:101,endpoint:"https://fixture.invalid/dav/",user:"A",password:"",key:Data(repeating:1,count:32),create:false)
            a.sequence = UUID()
            let identity = try DAVStorageIdentity.identity(root,account:a.account,route:a.route,destination:"test",create:true)
            a.storage = identity
            let data = Data(repeating:0x5a,count:8193),hash = BearyWebDAV.hash(data)
            let stage = C.Stage(operation:UUID(),binding:try identity.binding,hashes:[hash])
            let dir = DAVClearPlan.stage(root,stage.operation),file = dir.appendingPathComponent(hash)
            var b = C(account:202,endpoint:a.endpoint,user:"B",password:"",key:Data(repeating:2,count:32),create:false)
            b.storage = try DAVStorageIdentity.identity(root,account:b.account,route:b.route,destination:"test-B",create:false)
            var owner:Int? = a.account,ordinaryRuns = 0,retirements = 0
            func clear(_ failures:Int = 0) -> Int {
                DAVExplicitClear(account:owner,authorized:{owner != nil}).worker(root:root,gate:gate,enabled:true,
                    load:{ $0 == 101 ? a:b },resolve:{ config in
                        try DAVStorageIdentity.identity(root,account:config.account,route:config.route,destination:"test",create:false)
                    },save:{ candidate in
                        XCTAssertEqual(candidate.account,101);candidate.sequence = UUID();a = candidate
                    },drained:{true},retire:{retirements += 1},ordinary:{ ordinaryRuns += 1;return failures })
            }
            let claim:DAVStageOwner?
            if legacy { claim = nil }
            else { claim = try DAVStageOwner.reserve(root,config:a,identity:identity,stage:stage,valid:{ true }) }
            if claim != nil {
                owner = nil;XCTAssertEqual(clear(),1);owner = 101
                XCTAssertFalse(FileManager.default.fileExists(atPath:dir.path))
            }
            a.staged = stage;a.installBinding = stage.binding;a.sequence = UUID()
            try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false)
            var pinned = try claim?.pin(root,key:a.key,valid:{true})
            if legacy { try data.write(to:file,options:.withoutOverwriting) }
            else { try pinned?.receive(root,key:a.key,hash:hash,size:Int64(data.count),valid:{true}) { try $0(data) } }
            XCTAssertTrue(DAVRestoreJournal.syncFile(file))
            XCTAssertFalse(FileManager.default.fileExists(atPath:DAVPublicationCut.url(root).path))
            if legacy { XCTAssertTrue(DAVStorageIdentity.retire(root)) }
            DAVStageOwner.switchingOwner(root)
            owner = 202;XCTAssertEqual(clear(),1)
            owner = nil;XCTAssertEqual(clear(),1)
            XCTAssertEqual(ordinaryRuns,0);XCTAssertEqual(retirements,0)
            XCTAssertEqual(try Data(contentsOf:file),data)
            owner = 101
            XCTAssertEqual(try DAVStageOwner.inspect(root,config:a,identity:identity),pinned)
            let unknown = dir.appendingPathComponent("unowned")
            try data.write(to:unknown);XCTAssertEqual(clear(),1);XCTAssertEqual(ordinaryRuns,0)
            try FileManager.default.removeItem(at:unknown)
            do {
                let lease = try DAVProcessLease(root,"round")
                withExtendedLifetime(lease) { DAVStageOwner.switchingOwner(root);XCTAssertEqual(clear(),1) }
            }
            XCTAssertEqual(clear(1),1);XCTAssertNotNil(a.clearPlan)
            XCTAssertEqual(try Data(contentsOf:file),data)
            owner = 202;XCTAssertEqual(clear(),1);owner = 101
            let retained = root.appendingPathComponent("before")
            try FileManager.default.moveItem(at:file,to:retained)
            try data.write(to:file,options:.withoutOverwriting)
            XCTAssertEqual(clear(),1);XCTAssertEqual(try Data(contentsOf:file),data)
            try FileManager.default.removeItem(at:file)
            try FileManager.default.moveItem(at:retained,to:file)
            XCTAssertEqual(clear(),0);XCTAssertEqual(retirements,1)
            XCTAssertFalse(try DAVStageOwner.pending(root));XCTAssertNil(a.clearPlan)
            XCTAssertFalse(FileManager.default.fileExists(atPath:file.path))
            XCTAssertNil(a.staged);XCTAssertEqual(a.automatic,false)
        }
    }
    func testR21ColdKickManualAndRevokedOwnerDispatch() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:root) }
        let id = DAVStorageIdentity(account:21,route:UUID(),store:UUID(),cut:UUID(),directory:1,destination:"fixture")
        var c = BearyWebDAV.Config(account:21,endpoint:"https://fixture.invalid/dav/",user:"fixture",password:"",key:Data(repeating:21,count:32),create:false)
        c.storage = id;c.route = id.route;c.automatic = true;c.roundTip = "confirmed";c.installBinding = try id.binding
        let cut = DAVPublicationCut(binding:try id.binding,operation:UUID(),tip:"confirmed",digest:"fixture")
        c.publication = cut
        try cut.begin(root,key:c.key)
        var allowed = false,owner = 21,attempts = [DAVLocalDispatch.Trigger](),releases = 0
        DAVLocalDispatch.synthetic = .init(root:root,configuration:c,identity:id,authorized:{ allowed && owner == c.account },
            attempted:{ attempts.append($0) },commit:{ exact in try exact.finish(root,key:c.key);releases += 1 })
        defer { DAVLocalDispatch.synthetic = nil }
        BearyEntrySync.shared.kickForCurrentUser(reason:.launch)
        XCTAssertTrue(try cut.check(root,key:c.key))
        allowed = true;owner = 22
        BearyEntrySync.shared.syncNow()
        XCTAssertTrue(try cut.check(root,key:c.key))
        owner = 21
        DAVLocalDispatch.suspend(root)
        BearyEntrySync.shared.kickAll(userId:21,force:true)
        XCTAssertTrue(try cut.check(root,key:c.key))
        DAVLocalDispatch.intercept(.reauthorize,account:21)
        XCTAssertFalse(try cut.check(root,key:c.key))
        BearyEntrySync.shared.syncNow()
        XCTAssertEqual(attempts,[.launch,.manual,.kick,.reauthorize,.manual]);XCTAssertEqual(releases,1)
    }
    func testR21ExplicitClearRetryAndExactScope() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:root) }
        let identity = DAVStorageIdentity(account:21,route:UUID(),store:UUID(),cut:UUID(),directory:3,destination:"fixture")
        var c = BearyWebDAV.Config(account:21,endpoint:"https://fixture.invalid/dav/",user:"fixture",password:"",key:Data(repeating:42,count:32),create:false)
        c.storage = identity;c.route = identity.route;c.roundTip = "a";c.installBinding = try identity.binding
        let cut = DAVPublicationCut(binding:try identity.binding,operation:UUID(),tip:"a",digest:"fixture")
        c.publication = cut
        try cut.begin(root,key:c.key)
        let blob = Data([1,2,3]),hash = BearyWebDAV.hash(blob)
        let stage = DAVClearPlan.stage(root,cut.operation),foreign = DAVClearPlan.stage(root,UUID())
        try FileManager.default.createDirectory(at:stage,withIntermediateDirectories:false)
        try blob.write(to:stage.appendingPathComponent(hash));try blob.write(to:foreign)
        c.roundBase = ["media/"+hash:"fixture"]
        let plan = try DAVClearPlan.prepare(c,root:root,identity:identity)
        var commits = 0,valid = false
        func clear(_ failures:Int) throws -> Int {
            var claim = DAVExplicitClear(account:21,authorized:{ valid })
            claim.fixture = { ordinary in
                do { return try DAVExplicitClear.execute(root:root,plan:plan,valid:{valid},ordinary:ordinary,commit:{commits += 1}) }
                catch { return -1 }
            }
            let result = claim.perform { failures }
            guard result >= 0 else { throw DAVGeneration.Fault.competing }
            return result
        }
        XCTAssertEqual(try clear(0),1)
        valid = true
        XCTAssertEqual(try clear(1),1);XCTAssertEqual(commits,0)
        XCTAssertTrue(try cut.check(root,key:c.key))
        let unknown = stage.appendingPathComponent("unowned")
        try blob.write(to:unknown)
        XCTAssertThrowsError(try clear(0));XCTAssertTrue(FileManager.default.fileExists(atPath:unknown.path))
        try FileManager.default.removeItem(at:unknown)
        DAVLocalDispatch.suspend(root)
        XCTAssertThrowsError(try clear(0))
        let retry = try DAVClearPlan.prepare(c,root:root,identity:identity)
        XCTAssertEqual(try DAVExplicitClear.execute(root:root,plan:retry,valid:{true},ordinary:{0},commit:{commits += 1}),0)
        XCTAssertEqual(commits,1);XCTAssertFalse(try cut.check(root,key:c.key))
        XCTAssertFalse(FileManager.default.fileExists(atPath:stage.path));XCTAssertEqual(try Data(contentsOf:foreign),blob)
    }
    #endif
    func testR20DurableOwnerReopenAndClearABA() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let dir = root.appendingPathComponent(BearyEntrySyncStore.directoryPrefix+"_-1")
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        let route = UUID()
        func open(_ account:Int,_ new:Bool = false) throws -> DAVStorageIdentity {
            try DAVStorageIdentity.identity(root,account:account,route:route,destination:"synthetic",create:new)
        }
        let a = try open(101,true),encoded = try DAVGeneration.encode(a)
        let reopened = try JSONDecoder().decode(DAVStorageIdentity.self,from:encoded)
        XCTAssertEqual(try reopened.binding,try open(101).binding)
        XCTAssertEqual(try reopened.generation,try open(101).generation)
        XCTAssertNotEqual(try open(102).binding,try a.binding)
        XCTAssertNotEqual(try DAVStorageIdentity.identity(root,account:101,route:UUID(),destination:"synthetic",create:false),a)
        XCTAssertNotEqual(try DAVStorageIdentity.identity(root,account:101,route:route,destination:"foreign",create:false),a)
        try FileManager.default.moveItem(at:dir,to:root.appendingPathComponent("old"))
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false)
        let replacement = try open(101)
        XCTAssertNotEqual(replacement,a)
        XCTAssertTrue(DAVStorageIdentity.retire(root))
        XCTAssertNotEqual(try open(101),replacement)
    }
    func testR20CommittedCutAcrossReopenAndConcurrentReader() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:root) }
        let path = root.appendingPathComponent("ordinary"),gate = BearyRestoreAdmission(url:path)
        let cut = DAVPublicationCut(binding:"A",operation:UUID(),tip:"a1",digest:"image")
        let key = Data(repeating:42,count:32)
        let reader = try XCTUnwrap(gate.beginAttachmentRead())
        XCTAssertThrowsError(try gate.withDAVPublication { XCTFail() })
        gate.endAttachmentRead()
        try gate.withDAVPublication {
            try cut.begin(root,key:key)
            XCTAssertFalse(gate.blocked)
            let done = DispatchSemaphore(value:0)
            DispatchQueue.global().async {
                XCTAssertTrue(gate.blocked)
                XCTAssertNil(gate.resolve(root))
                XCTAssertNil(gate.beginAttachmentRead())
                XCTAssertFalse(gate.enter(UUID()))
                done.signal()
            }
            XCTAssertEqual(done.wait(timeout:.now()+5),.success)
        }
        XCTAssertTrue(gate.blocked)
        let reopened = BearyRestoreAdmission(url:path)
        XCTAssertNil(reopened.resolve(root))
        let foreign = DAVPublicationCut(binding:"B",operation:cut.operation,tip:cut.tip,digest:cut.digest)
        XCTAssertThrowsError(try foreign.finish(root,key:key))
        XCTAssertThrowsError(try cut.finish(root,key:Data(repeating:43,count:32)))
        XCTAssertTrue(reopened.blocked)
        try reopened.withDAVPublication {
            try cut.begin(root,key:key)
            try cut.finish(root,key:key)
            try cut.finish(root,key:key)
        }
        XCTAssertFalse(reopened.blocked)
        XCTAssertNil(gate.beginAttachmentRead(matching:reader))
        XCTAssertEqual(gate.resolve(root),root)
    }
    func testR20EncryptedInstallReopenRejectsReplacementOwner() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:dir) }
        try FileManager.default.createDirectory(at:dir.appendingPathComponent("beary_entry_sync_-1"),withIntermediateDirectories:true)
        let key = Data(repeating:20,count:32),route = UUID()
        func identity(_ account:Int) throws -> DAVStorageIdentity {
            try .identity(dir,account:account,route:route,destination:"test",create:true)
        }
        let owner = try identity(20)
        let original = BearyWebDAV.Config(account:20,endpoint:"https://fixture.invalid/storage/",user:"synthetic",password:"",key:key,create:false)
        var legacy = original
        legacy.installTip = "legacy";legacy.installBinding = "process-only"
        XCTAssertTrue(legacy.needsRecoveryChoice)
        var payload = original
        payload.key = Data();payload.route = route;payload.storage = owner
        payload.installBinding = try owner.binding;payload.installClear = try owner.generation
        payload.installTip = "A";payload.localTarget = DAVGeneration.empty()
        let cut = DAVPublicationCut(binding:try owner.binding,operation:UUID(),tip:"A",digest:BearyWebDAV.hash(try DAVGeneration.encode(payload.localTarget)))
        payload.publication = cut
        let bytes = try original.journalBytes(payload,key:key)
        try cut.begin(dir,key:key)
        let resumed = try original.decodeJournal(bytes)
        XCTAssertEqual(resumed.storage,try identity(20))
        XCTAssertEqual(resumed.installBinding,try identity(20).binding)
        XCTAssertTrue(try XCTUnwrap(resumed.publication).check(dir,key:key))
        XCTAssertNotEqual(resumed.installBinding,try identity(21).binding)
        XCTAssertTrue(DAVStorageIdentity.retire(dir))
        XCTAssertNotEqual(resumed.storage,try identity(20))
        let changed = DAVPublicationCut(binding:try identity(20).binding,operation:cut.operation,tip:cut.tip,digest:cut.digest)
        XCTAssertThrowsError(try changed.finish(dir,key:key))
        XCTAssertTrue(try cut.check(dir,key:key))
    }
    func testR19IndependentOpenersAndStaleJournal() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:root) }
        for name in ["round","commit"] {
            let first = try DAVProcessLease(root,name)
            defer { withExtendedLifetime(first) {} }
            XCTAssertThrowsError(try DAVProcessLease(root,name))
        }
        let secret = Data(repeating:19,count:32)
        let marker = Store.DAVDelete(account:19,id:"fixture",token:UUID())
        let binding = DAVRestoreJournal.Binding(marker:marker,owner:"fixture",clear:2,route:UUID(),tip:"tip",trash:"old",target:"new")
        let a = try DAVRestoreJournal(root:root,binding:binding,secret:secret)
        XCTAssertTrue(a.advance(.prepared,count:3,authorized:{true}))
        let b = try DAVRestoreJournal(root:root,binding:binding,secret:secret)
        XCTAssertTrue(a.advance(.day,authorized:{true}))
        XCTAssertFalse(b.advance(.day,authorized:{true}))
        XCTAssertFalse(a.advance(.trash,authorized:{false}))
        XCTAssertEqual(try DAVRestoreJournal(root:root,binding:binding,secret:secret).phase,.day)
    }
    func testR19MultistatusPropertyIsolation() throws {
        let base = try BearyDAVWire.directory("https://storage.invalid:5006/dav/My%20Library/")
        func response(_ code:Int,_ extra:String,_ href:String = "/dav/My%20Library/") -> Bool {
            let text = "<D:multistatus xmlns:D=\"DAV:\" xmlns:X=\"urn:fixture\"><D:response><D:href>\(href)</D:href>\(extra)<D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop><D:status>HTTP/1.1 \(code) status</D:status></D:propstat></D:response></D:multistatus>"
            return BearyDAVCollection.verify(Data(text.utf8),base:base)
        }
        let other = "<D:propstat><D:prop><X:thumbnail/></D:prop><D:status>HTTP/1.1 404 Missing</D:status></D:propstat>"
        XCTAssertTrue(response(200,other))
        XCTAssertFalse(response(403,other.replacingOccurrences(of:"404",with:"200")))
        XCTAssertFalse(response(200,other,"/wrong/"))
        XCTAssertFalse(response(200,other.replacingOccurrences(of:"X:thumbnail",with:"D:resourcetype")))
        XCTAssertThrowsError(try BearyDAVWire.directory("https://storage.invalid/dav/%2E%2E/"))
        XCTAssertThrowsError(try BearyDAVWire.directory("https://storage.invalid/dav/x%2Fy/"))
    }
    #if DEBUG
    private final class OfflineDAV:URLProtocol {
        override class func canInit(with request:URLRequest) -> Bool { true }
        override class func canonicalRequest(for request:URLRequest) -> URLRequest { request }
        override func stopLoading() {}
        override func startLoading() {
            guard let url = request.url,url.host == "fixture.invalid",request.value(forHTTPHeaderField:"Authorization") == nil else {
                client?.urlProtocol(self,didFailWithError:URLError(.badURL));return
            }
            let match = request.value(forHTTPHeaderField:"If-Match"),create = request.value(forHTTPHeaderField:"If-None-Match")
            var status = 400,headers = [String:String](),body = Data()
            switch request.httpMethod {
            case "PROPFIND" where request.value(forHTTPHeaderField:"Depth") == "0":
                status = 207
                body = Data("<multistatus xmlns=\"DAV:\"><response><href>/dav/</href><propstat><prop><resourcetype><collection/></resourcetype></prop><status>HTTP/1.1 200 OK</status></propstat></response></multistatus>".utf8)
            case "PUT" where create == "*" && match == nil:status = 201
            case "PUT" where match != nil && create == nil:status = match == "\"current\"" ? 204 : 412
            case "GET":status = 200;headers["ETag"] = "W/\"current\"";body = Data([1])
            case "DELETE" where match == "\"current\"":status = 204
            default:break
            }
            guard let response = HTTPURLResponse(url:url,statusCode:status,httpVersion:"HTTP/1.1",headerFields:headers) else {
                client?.urlProtocol(self,didFailWithError:URLError(.badServerResponse));return
            }
            client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
            if !body.isEmpty { client?.urlProtocol(self,didLoad:body) }
            client?.urlProtocolDidFinishLoading(self)
        }
    }
    func testR19OfflineRequestAndPreconditions() throws {
        func wire(_ method:String,_ tag:String? = nil) throws -> BearyDAVWire.Reply {
            try BearyDAVWire.fixture(OfflineDAV.self,method:method,body:["PROPFIND","PUT"].contains(method) ? Data([1]):nil,condition:tag)
        }
        let list = try wire("PROPFIND")
        XCTAssertEqual(list.status,207)
        XCTAssertTrue(try BearyDAVCollection.verify(list.data,base:BearyDAVWire.directory("https://fixture.invalid/dav/")))
        XCTAssertEqual(try wire("PUT","*").status,201)
        XCTAssertEqual(try wire("PUT","\"old\"").status,412)
        XCTAssertEqual(try wire("PUT","\"current\"").status,204)
        XCTAssertEqual(try wire("DELETE","\"current\"").status,204)
        XCTAssertThrowsError(try wire("PUT"))
        XCTAssertThrowsError(try wire("DELETE","*"))
        XCTAssertThrowsError(try wire("PUT","W/\"old\""))
        XCTAssertThrowsError(try wire("GET").strong())
    }
    // These synthetic responses exercise the production proof sequence without
    // URLSession, configuration, credentials, a diary archive or a real server.
    private final class WriteProofFixture {
        enum Mode: Equatable {
            case collision, slow, noDate, digest, weak, fixed, ignoreCreate, ignoreWrong, ignoreOld
            case readMismatch, cleanupFailure, timeoutAfterCreate, revokedAfterCreate, badRejection
            case noPutValidator, changedValidator, createFailure, replaceFailure
        }
        struct Call {
            let verb: String
            let condition: String?
            let bodyCount: Int?
        }
        let mode: Mode
        var calls: [Call] = []
        var data: Data?
        var version = 0
        var rejected: [String] = []
        private(set) var revoked = false

        init(_ mode: Mode) { self.mode = mode }

        private var tag: String? {
            guard let data else { return nil }
            switch mode {
            case .digest: return "\"" + BearyWebDAV.hash(data) + "\""
            case .weak: return "W/\"v1\""
            case .fixed: return "\"v1\""
            case .collision where version == 2: return "\"wrong\""
            default: return "\"v\(version)\""
            }
        }
        private var date: String? {
            if mode == .noDate { return nil }
            if mode == .slow || mode == .digest {
                return String(format:"Sat, 02 Jan 2027 05:00:%02d GMT",version)
            }
            return "Sat, 02 Jan 2027 05:00:00 GMT"
        }
        private func reply(_ status: Int, body: Data = Data(), etag: String? = nil) -> BearyDAVWire.Reply {
            BearyDAVWire.Reply(status:status,data:body,etag:etag,serverDate:date)
        }
        func request(_ verb: String, _ body: Data?, _ condition: String?) throws -> BearyDAVWire.Reply {
            guard !revoked else { throw BearyDAVWire.Failure.stale }
            calls.append(.init(verb:verb,condition:condition,bodyCount:body?.count))
            switch verb {
            case "GET":
                guard let data else { return reply(404) }
                let current = mode == .readMismatch ? Data("foreign-fixture".utf8) : data
                let etag = mode == .changedValidator ? "\"changed-on-read\"" : tag
                return reply(200,body:current,etag:etag)
            case "PUT":
                guard let body, let condition else { return reply(400) }
                let exists = data != nil
                if !exists && mode == .createFailure { return reply(200) }
                if exists && condition == tag && mode == .replaceFailure { return reply(409) }
                let allowed = exists ? condition == tag : condition == "*"
                if !allowed {
                    let ignore = (mode == .ignoreCreate && condition == "*") ||
                        (mode == .ignoreWrong && condition != "*" && condition != "\"v1\"") ||
                        (mode == .ignoreOld && condition == "\"v1\"")
                    if !ignore {
                        rejected.append(condition)
                        return reply(mode == .badRejection ? 409 : 412)
                    }
                }
                data = body; version += 1
                if !exists && mode == .timeoutAfterCreate {
                    throw BearyDAVWire.WriteCheck.inconclusive(.timeout)
                }
                if !exists && mode == .revokedAfterCreate { revoked = true }
                return reply(exists ? 204 : 201,etag:mode == .noPutValidator ? nil : tag)
            case "DELETE":
                guard condition == tag, data != nil else { return reply(412) }
                if mode == .cleanupFailure { return reply(409) }
                data = nil
                return reply(204)
            default: return reply(400)
            }
        }
        func run() throws { try BearyDAVWire.verifyWritesFixture(request) }
    }

    private func assertWriteReason(_ mode: WriteProofFixture.Mode, _ expected: BearyDAVWire.WriteCheck.Reason,
                                   file: StaticString = #filePath, line: UInt = #line) -> WriteProofFixture {
        let server = WriteProofFixture(mode)
        XCTAssertThrowsError(try server.run(),file:file,line:line) { error in
            guard let check = error as? BearyDAVWire.WriteCheck,
                  case .inconclusive(let actual) = check else {
                return XCTFail("Expected a typed inconclusive result",file:file,line:line)
            }
            XCTAssertEqual(actual,expected,file:file,line:line)
        }
        return server
    }

    func testWriteProofOpaqueTagCollisionNoFalseUnsupported() throws {
        let server = WriteProofFixture(.collision)
        try server.run()
        XCTAssertEqual(server.calls.map(\.verb),["PUT","PUT","GET","PUT","PUT","PUT","GET","DELETE"])
        XCTAssertEqual(server.calls.first?.condition,"*")
        XCTAssertEqual(server.rejected.count,3)
        guard server.calls.count == 8, server.rejected.count == 3 else { return }
        XCTAssertEqual(server.calls[1].condition,"\"v1\"")
        XCTAssertEqual(server.rejected.first,"*")
        XCTAssertNotEqual(server.rejected[1],"\"v1\"")
        XCTAssertNotEqual(server.rejected[1],"\"wrong\"")
        XCTAssertNoThrow(try BearyDAVWire.Reply(status:200,data:Data(),etag:server.rejected[1]).strong())
        XCTAssertEqual(server.rejected.last,"\"v1\"")
        XCTAssertEqual(server.calls.last?.condition,"\"wrong\"")
        XCTAssertEqual(Set(server.calls.compactMap(\.bodyCount)),Set([36]))
        XCTAssertNil(server.data)
    }

    func testWriteProofRetainsVersionEvidenceRequirement() throws {
        for mode in [WriteProofFixture.Mode.slow,.noDate] {
            let server = assertWriteReason(mode,.versionEvidence)
            XCTAssertEqual(server.calls.map(\.verb),["PUT","PUT","PUT","PUT","GET","DELETE"])
            XCTAssertTrue(server.rejected.isEmpty)
            XCTAssertNil(server.data)
        }
        let digest = WriteProofFixture(.digest)
        try digest.run()
        XCTAssertEqual(digest.rejected.count,3)
        XCTAssertNil(digest.data)
        let noPut = WriteProofFixture(.noPutValidator)
        try noPut.run()
        XCTAssertEqual(noPut.rejected.count,3)
        XCTAssertNil(noPut.data)
    }

    func testWriteProofRefusesUnsafeConditionalWrites() {
        for mode in [WriteProofFixture.Mode.weak,.fixed,.ignoreCreate,.ignoreWrong,.ignoreOld] {
            let server = WriteProofFixture(mode)
            XCTAssertThrowsError(try server.run()) { error in
                guard let check = error as? BearyDAVWire.WriteCheck, case .unsupported = check else {
                    return XCTFail("Expected unsupported proof")
                }
            }
            if mode == .weak { XCTAssertFalse(server.calls.contains { $0.verb == "DELETE" }) }
        }
        XCTAssertNotNil(assertWriteReason(.readMismatch,.readBack).data)
        XCTAssertNotNil(assertWriteReason(.cleanupFailure,.cleanupStatus).data)
        XCTAssertNil(assertWriteReason(.badRejection,.rejectionStatus).data)
        _ = assertWriteReason(.createFailure,.createStatus)
        _ = assertWriteReason(.replaceFailure,.replaceStatus)
        _ = assertWriteReason(.changedValidator,.validatorMismatch)
    }

    func testWriteProofUncertainCommitCleanupAndRevocation() {
        let timeout = assertWriteReason(.timeoutAfterCreate,.timeout)
        XCTAssertEqual(timeout.calls.map(\.verb),["PUT","GET","DELETE"])
        XCTAssertEqual(timeout.calls.last?.condition,"\"v1\"")
        XCTAssertNil(timeout.data)
        let revoked = WriteProofFixture(.revokedAfterCreate)
        XCTAssertThrowsError(try revoked.run()) { error in
            guard let failure = error as? BearyDAVWire.Failure, case .stale = failure else {
                return XCTFail("Expected revoked admission")
            }
        }
        XCTAssertEqual(revoked.calls.map(\.verb),["PUT"])
        XCTAssertNotNil(revoked.data)
    }

    private final class WriteRetryDAV: URLProtocol {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}
        override func startLoading() {
            guard let url = request.url, url.host == "fixture.invalid",
                  request.value(forHTTPHeaderField:"Authorization") == nil else {
                client?.urlProtocol(self,didFailWithError:URLError(.badURL)); return
            }
            let status: Int
            switch request.httpMethod {
            case "GET": client?.urlProtocol(self,didFailWithError:URLError(.timedOut)); return
            case "PUT": status = 429
            case "DELETE": status = 503
            default: client?.urlProtocol(self,didFailWithError:URLError(.cannotConnectToHost)); return
            }
            guard let response = HTTPURLResponse(url:url,statusCode:status,httpVersion:"HTTP/1.1",headerFields:nil) else {
                client?.urlProtocol(self,didFailWithError:URLError(.badServerResponse)); return
            }
            client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    func testWriteProofTransportReasonsWithoutChangingOtherRequests() {
        let cases: [(String, Data?, String?, BearyDAVWire.WriteCheck.Reason)] = [
            ("GET",nil,nil,.timeout),("PUT",Data([1]),"*",.rateLimited),
            ("DELETE",nil,"\"v1\"",.serverUnavailable),("PROPFIND",Data([1]),nil,.transport)
        ]
        for (method,body,condition,reason) in cases {
            XCTAssertThrowsError(try BearyDAVWire.fixture(WriteRetryDAV.self,method:method,
                                      body:body,condition:condition,writeCheck:true)) { error in
                guard let check = error as? BearyDAVWire.WriteCheck, case .inconclusive(let actual) = check else {
                    return XCTFail("Expected typed write proof retry")
                }
                XCTAssertEqual(actual,reason)
            }
            XCTAssertThrowsError(try BearyDAVWire.fixture(WriteRetryDAV.self,method:method,
                                      body:body,condition:condition)) { error in
                guard let failure = error as? BearyDAVWire.Failure, case .retry = failure else {
                    return XCTFail("Ordinary requests still return the original retry error")
                }
            }
        }
    }
    #endif
    func testNASContractWithoutNetwork() throws {
        let base = try BearyDAVWire.directory("https://storage.invalid:5006/dav/beary/")
        let xml = "<d:multistatus xmlns:d=\"DAV:\"><d:response><d:href>/dav/beary/</d:href><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response></d:multistatus>"
        XCTAssertTrue(BearyDAVCollection.verify(Data(xml.utf8),base:base))
        XCTAssertFalse(BearyDAVCollection.verify(Data(xml.replacingOccurrences(of:"200 OK",with:"403 Forbidden").utf8),base:base))
        XCTAssertThrowsError(try BearyDAVWire.Reply(status:200,data:Data(),etag:"W/\"v1\"").strong())
        XCTAssertThrowsError(try BearyDAVWire.directory("http://storage.invalid/dav/"))
    }
}
// These four tests exercise the single physical -1 bucket. Only a freshly
// created simulator identified by the dedicated CI runner may run them.
// Never clear, replace or reuse an existing archive to satisfy the fixture.
private enum DAVDisposableFixture {
    enum Failure:Error { case wrongHost,existingStore,initialization }
    static func prepare(account:Int,test:XCTestCase) throws {
        let env = ProcessInfo.processInfo.environment
        guard env["BEARY_DISPOSABLE_TEST_HOST"] == "1" else {
            throw XCTSkip("Requires a dedicated empty test-host simulator")
        }
        #if targetEnvironment(simulator) && BEARY_HOSTLESS_RECEIPTS
        guard let expected = env["BEARY_DAV_DISPOSABLE_SIMULATOR"],
              let id = UUID(uuidString:expected),
              env["SIMULATOR_UDID"]?.uppercased() == id.uuidString,
              let root = BearyPaths.appSupport,
              let library = BearyPaths.library,
              root.deletingLastPathComponent().standardizedFileURL.path == library.standardizedFileURL.path,
              library.deletingLastPathComponent().standardizedFileURL.path == URL(fileURLWithPath:NSHomeDirectory()).standardizedFileURL.path else {
            throw Failure.wrongHost
        }
        let local = SessionManager.localAccountId
        func absent(_ url:URL?) -> Bool {
            guard let url else { return false }
            var info = stat()
            return Darwin.lstat(url.path,&info) != 0 && errno == ENOENT
        }
        // Check the actual shared physical paths, not a synthetic account ID
        // or a count-only marker. Absence must be conclusive on the new host.
        guard absent(BearyEntrySyncStore.accountDir(accountId:local)),
              absent(BearyEntrySyncStore.backupDir(accountId:local)),
              absent(BearyEntrySyncStore.stagingDir(accountId:local)),
              absent(BearyEntrySyncStore.stateFileURL(accountId:local)),
              absent(BearyTrashSyncStore.accountDir(accountId:local)),
              absent(BearyTrashSyncStore.stateFileURL(accountId:local)),
              !BearyPaths.restoreAdmission.blocked,
              BearyTombstoneStore.strictBackupVoiceTombstones(accountId:local)?.isEmpty == true,
              BearyTombstoneStore.strictBackupVoiceTombstones(accountId:account)?.isEmpty == true,
              BearyTrashSyncStore.completeExportItems(accountId:account)?.isEmpty == true else {
            throw Failure.existingStore
        }
        let ready = test.expectation(description:"initialize exact empty disposable archive")
        DispatchQueue.global().async {
            defer { ready.fulfill() }
            let initialized = BearyEntrySync.shared.runDiaryDiskWriteSync(accountId:local) {
                guard let source = BearyEntrySyncStore.RowSnapshot.capture() else { return false }
                return BearyEntrySyncStore.initializeDAVEmptyArchive(accountId:local,source:source,authorized:{
                    ProcessInfo.processInfo.environment["SIMULATOR_UDID"]?.uppercased() == id.uuidString
                })
            }
            XCTAssertTrue(initialized)
        }
        test.wait(for:[ready],timeout:15)
        guard BearyEntrySyncStore.strictSyncOwners(accountId:account)?.isEmpty == true,
              BearyTrashSyncStore.completeExportItems(accountId:account)?.isEmpty == true else {
            throw Failure.initialization
        }
        #else
        throw Failure.wrongHost
        #endif
    }
}

private final class DAVDayTestHost {
    let root:URL
    var config:BearyWebDAV.Config
    let gate:BearyRestoreAdmission
    init(_ account:Int) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        root = dir;gate = BearyRestoreAdmission(url:dir.appendingPathComponent("ordinary"))
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false)
        var c = BearyWebDAV.Config(account:account,endpoint:"https://fixture.invalid/dav/",user:"A",password:"",key:Data(repeating:24,count:32),create:false)
        let identity = DAVStorageIdentity(account:account,route:c.route,store:UUID(),cut:UUID(),directory:24,destination:"test")
        c.sequence = UUID();c.storage = identity
        let stage = BearyWebDAV.Config.Stage(operation:UUID(),binding:try identity.binding,hashes:[])
        let reservation = try DAVStageOwner.reserve(dir,config:c,identity:identity,stage:stage,valid:{true})
        c.staged = stage;c.installBinding = stage.binding;c.roundBase = [:];c.roundTip = "fixture"
        try FileManager.default.createDirectory(at:DAVClearPlan.stage(dir,stage.operation),withIntermediateDirectories:false,attributes:[.protectionKey:FileProtectionType.complete])
        _ = try reservation.pin(dir,key:c.key,valid:{true})
        let cut = DAVPublicationCut(binding:stage.binding,operation:stage.operation,tip:"fixture",digest:"test")
        try cut.begin(dir,key:c.key);c.publication = cut;config = c
    }
    func open(_ valid:@escaping () -> Bool = {true}) throws -> DAVDayWriter {
        let claim = try XCTUnwrap(DAVStageOwner.read(root,key:config.key))
        return try DAVDayWriter(root:root,key:config.key,claim:claim,authorized:valid)
    }
    func clear(_ owner:Int?,allowed:Bool = true) -> Int {
        DAVExplicitClear(account:owner,authorized:{allowed}).worker(root:root,gate:gate,enabled:true,
            load:{ _ in self.config },resolve:{ try XCTUnwrap($0.storage) },save:{ self.config = $0 },
            drained:{true},retire:{},ordinary:{0})
    }
    deinit { try? FileManager.default.removeItem(at:root) }
}

final class DAVDayPublicationTests:XCTestCase {
    func testDAVPlaintextProtectionRequiresExactCompleteBridge() {
        let complete = FileProtectionType.complete
        XCTAssertTrue(DAVPlaintextProtection.isComplete(complete))
        XCTAssertTrue(DAVPlaintextProtection.isComplete(complete.rawValue))
        XCTAssertTrue(DAVPlaintextProtection.isComplete(complete.rawValue as NSString))
        for invalid in [nil,FileProtectionType.completeUntilFirstUserAuthentication,"unknown",NSNull()] as [Any?] {
            XCTAssertFalse(DAVPlaintextProtection.isComplete(invalid))
        }
        #if DEBUG && BEARY_HOSTLESS_RECEIPTS && targetEnvironment(simulator)
        XCTAssertTrue(DAVPlaintextProtection.simulatorUnobservable(nil,written:nil,assigned:nil))
        for present in [complete,FileProtectionType.completeUntilFirstUserAuthentication,NSNull()] as [Any] {
            XCTAssertFalse(DAVPlaintextProtection.simulatorUnobservable(present,written:nil,assigned:nil))
            XCTAssertFalse(DAVPlaintextProtection.simulatorUnobservable(nil,written:present,assigned:nil))
            XCTAssertFalse(DAVPlaintextProtection.simulatorUnobservable(nil,written:nil,assigned:present))
        }
        #endif
    }
    func testManualDAVPasswordSingleCommitAndRevokedGrant() throws {
        var allowed = false
        var writes = 0, reads = 0
        func attempt(_ mutate:() -> Bool) throws {
            try BearyWebDAV.Config.commitPasswordChange(current:{allowed},commit:{writes += 1; return mutate()},
                verify:{reads += 1; return true})
        }
        XCTAssertThrowsError(try attempt { true })
        XCTAssertEqual(writes,0);XCTAssertEqual(reads,0)
        allowed = true
        XCTAssertThrowsError(try attempt { false })
        XCTAssertEqual(writes,1);XCTAssertEqual(reads,0)
        XCTAssertThrowsError(try attempt { allowed = false; return true })
        XCTAssertEqual(writes,2);XCTAssertEqual(reads,0)
        allowed = true
        try attempt { true }
        XCTAssertEqual(writes,3);XCTAssertEqual(reads,1)
    }

    func testManualDAVLocalRowOwnershipDoesNotAcceptForeignAuthor() {
        let local = SessionManager.localAccountId
        XCTAssertTrue(BearyWebDAV.owns(nil, account: local))
        XCTAssertTrue(BearyWebDAV.owns(local, account: local))
        XCTAssertFalse(BearyWebDAV.owns(42, account: local))
        XCTAssertFalse(BearyWebDAV.owns(nil, account: 42))
        XCTAssertTrue(BearyWebDAV.owns(42, account: 42))
        XCTAssertFalse(BearyWebDAV.owns(local, account: 42))
        XCTAssertFalse(BearyWebDAV.owns(nil, account: 0))
    }

    func testManualDAVDatePreflightPreservesBothVersionsBeforePublication() throws {
        var old = BearySyncTestHelpers.makeEntry(id:"date-fixture",createdAtMs:1700000000000)
        old.tzName = "UTC"
        var new = old;new.createdAt = 1700000001000
        func inventory(_ entry:Entry) throws -> DAVGeneration.Inventory {
            var rows = DAVGeneration.empty()
            rows["entry"] = [try DAVGeneration.Row("date-fixture",entry)]
            return rows
        }
        let prior = try inventory(old)
        XCTAssertNoThrow(try DAVGeneration.requireInstallableTransition(from:prior,to:inventory(new)))
        new.createdAt = 1700100000000
        XCTAssertThrowsError(try DAVGeneration.requireInstallableTransition(from:prior,to:inventory(new))) { error in
            guard let fault = error as? DAVGeneration.Fault,case .unsupportedDateMove = fault else {
                return XCTFail("Expected date conflict, not an install failure")
            }
        }
        XCTAssertThrowsError(try DAVGeneration.requireInstallableTransition(from:inventory(new),to:prior))
        XCTAssertNoThrow(try DAVGeneration.requireInstallableTransition(from:DAVGeneration.empty(),to:inventory(new)))
        new.createdAt = nil
        XCTAssertThrowsError(try DAVGeneration.requireInstallableTransition(from:prior,to:inventory(new)))
        var trash = DAVGeneration.empty()
        var item = BearySyncTestHelpers.makeTrashItem(id:"date-fixture",deletedAtMs:1700000009000)
        item.entrySnapshot = old
        trash["trash"] = [try DAVGeneration.Row("date-fixture",item)]
        new = old
        XCTAssertNoThrow(try DAVGeneration.requireInstallableTransition(from:trash,to:inventory(new)))
        new.createdAt = 1700000001000
        XCTAssertThrowsError(try DAVGeneration.requireInstallableTransition(from:trash,to:inventory(new)))
        item.entrySnapshot = nil
        trash["trash"] = [try DAVGeneration.Row("date-fixture",item)]
        XCTAssertThrowsError(try DAVGeneration.requireInstallableTransition(from:prior,to:trash))
    }

    #if DEBUG
    func testR24SharedDayPurgeAfterInterruptedEdit() throws {
        try DAVDisposableFixture.prepare(account:510024,test:self)
        let account = 510024
        guard BearyEntrySyncStore.strictSyncOwners(accountId:account)?.isEmpty == true,
              BearyTrashSyncStore.completeExportItems(accountId:account)?.isEmpty == true else { throw DAVDisposableFixture.Failure.initialization }
        let host = try DAVDayTestHost(account),done = expectation(description:"serialized DAV purge")
        DispatchQueue.global().async {
            defer { done.fulfill() }
            let ok = BearyEntrySync.shared.runDiaryDiskWriteSync(accountId:account) {
                guard let writer = try? host.open() else { return false }
                var first = BearySyncTestHelpers.makeEntry(id:"remove24",createdAtMs:1700000000000,content:"old text")
                var second = BearySyncTestHelpers.makeEntry(id:"keep24",createdAtMs:1700000000001,content:"same-day sibling")
                first.authorId = account;second.authorId = account;first.isMine = true;second.isMine = true
                func commit(_ w:DAVDayWriter,_ id:String,_ before:Entry?,_ after:Entry?,_ allowed:Bool = true) -> Bool {
                    BearyEntrySyncStore.compareDAVDay(days:w,account:account,id:id,prior:before,next:after,authorized:{ allowed })
                }
                guard commit(writer,"remove24",nil,first),commit(writer,"keep24",nil,second) else { return false }
                var edit = second;edit.content = "unfinished";edit.updatedAt = 1700000005000
                var fired = false
                writer.stop = { if $0 == .partial { fired = true;return true };return false }
                guard !commit(writer,"keep24",second,edit),fired,let reopened = try? host.open(),
                      !BearyEntrySyncStore.recoverDAVDay(reopened,authorized:{false}),
                      BearyEntrySyncStore.recoverDAVDay(reopened,authorized:{true}) else { return false }
                // A changed time in the same physical day must use the same
                // durable CAS, and a cross-day change must not touch either row.
                var sameDay = second;sameDay.createdAt = 1700000001001;sameDay.updatedAt = 1700000005001
                var crossDay = second;crossDay.createdAt = 1700100000001
                guard !commit(reopened,"keep24",second,crossDay),
                      !commit(reopened,"keep24",second,sameDay,false),
                      commit(reopened,"keep24",second,sameDay),
                      commit(reopened,"keep24",second,sameDay),
                      let both = BearyEntrySyncStore.strictSyncOwners(accountId:account),both.count == 2,
                      both.first(where:{$0.id == first.id})?.createdAt == first.createdAt,
                      both.first(where:{$0.id == second.id})?.createdAt == sameDay.createdAt,
                      both.first(where:{$0.id == second.id})?.content == second.content else { return false }
                let purge = BearyPurgeSyncRecord(entryId:"remove24",purgedAt:1700000006000,deviceId:"synthetic")
                guard BearyTombstoneStore.verifyDAVBarrier(purge,account:account,retaining:[],authorized:{true}),
                      commit(reopened,"remove24",first,nil),
                      let rows = BearyEntrySyncStore.strictSyncOwners(accountId:account),rows.count == 1,
                      rows.first?.id == second.id,rows.first?.content == second.content,
                      rows.first?.createdAt == sameDay.createdAt,
                      let names = try? FileManager.default.contentsOfDirectory(atPath:reopened.dir.path) else { return false }
                return names.isEmpty && BearyTombstoneStore.hasDAVBarrier(purge,account:account)
            }
            XCTAssertTrue(ok)
        }
        wait(for:[done],timeout:45)
    }
    func testR24DeletePreservesOtherRowsUnknownFields() throws {
        let previous = Data(#"[{"id":"old","content":"removed"},{"id":"other","content":"sibling","future":{"flag":true}}]"#.utf8)
        let rows = try XCTUnwrap(BearyStoreSchema.decodeArrayForCompleteExport(Entry.self,from:previous,decoder:BearyJSON.decoder))
        let output = try XCTUnwrap(BearyEntrySyncStore.davDayBytes(previous,rows:[rows[1]],id:"old"))
        let result = try XCTUnwrap(JSONSerialization.jsonObject(with:output) as? [[String:Any]])
        XCTAssertEqual(result.count,1)
        XCTAssertEqual(result.first?["id"] as? String,"other")
        XCTAssertEqual((result.first?["future"] as? [String:Bool])?["flag"],true)
        var changed = rows[1];changed.content = "unexpected"
        XCTAssertNil(BearyEntrySyncStore.davDayBytes(previous,rows:[changed],id:"old"))
    }
    func testR24EveryCutPreservesSiblingAndRejectsForeignClear() throws {
        for point in DAVDayWriter.Point.allCases {
            for clear in [true,false] {
                let host = try DAVDayTestHost(101)
                let primary = host.root.appendingPathComponent("2026-12-31.json")
                let old = Data("[\"removed\",\"sibling\"]".utf8),next = Data("[\"sibling\"]".utf8)
                try old.write(to:primary)
                let writer = try host.open();var hit = false
                writer.stop = { if $0 == point { hit = true;return true };return false }
                do {
                    let intent = try writer.prepare(primary:primary,previous:old,bytes:next,count:2,nextCount:1)
                    let dir = Darwin.open(host.root.path,O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                    guard dir >= 0 else { XCTFail();return };defer { Darwin.close(dir) }
                    XCTAssertEqual(writer.rename(intent,to:dir,name:primary.lastPathComponent,create:false),0)
                    if writer.pass(.renamed) { try writer.recover(primary:primary) { _,_ in true } }
                } catch { XCTAssertTrue(hit,"unexpected error: \(error)") }
                XCTAssertTrue(hit)
                let committed = [DAVDayWriter.Point.renamed,.verified,.retired].contains(point)
                XCTAssertEqual(try Data(contentsOf:primary),committed ? next:old)
                let reopened = try host.open()
                if committed { XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath:reopened.dir.path).isEmpty) }
                XCTAssertEqual(host.clear(102),1);XCTAssertEqual(host.clear(nil),1);XCTAssertEqual(host.clear(101,allowed:false),1)
                if !clear {
                    var authorized = true
                    let retry = try host.open { authorized };authorized = false
                    XCTAssertThrowsError(try retry.recover(primary:primary) { _,_ in true })
                    try reopened.recover(primary:primary) { $0 == 2 && $1 == 1 }
                    try reopened.recover(primary:primary) { _,_ in XCTFail();return false }
                    XCTAssertNil(try reopened.state().day)
                }
                XCTAssertEqual(host.clear(101),0,"\(point)")
                XCTAssertFalse(try DAVStageOwner.pending(host.root))
                XCTAssertEqual(try Data(contentsOf:primary),committed ? next:old)
            }
        }
    }
    func testR24RejectsAliasReplacementAndNeverReplaysOldDay() throws {
        let host = try DAVDayTestHost(101),writer = try host.open()
        let url = host.root.appendingPathComponent("2026-12-31.json")
        let old = Data("old".utf8),replacement = Data("edited sibling".utf8)
        try old.write(to:url)
        let intent = try writer.prepare(primary:url,previous:old,bytes:Data("candidate".utf8),count:2,nextCount:1)
        let staged = writer.dir.appendingPathComponent(intent.name),alias = host.root.appendingPathComponent("alias")
        try FileManager.default.linkItem(at:staged,to:alias)
        XCTAssertEqual(host.clear(101),1)
        try FileManager.default.removeItem(at:alias)
        try FileManager.default.moveItem(at:staged,to:alias)
        try Data("candidate".utf8).write(to:staged)
        XCTAssertEqual(host.clear(101),1)
        try FileManager.default.removeItem(at:staged)
        try FileManager.default.moveItem(at:alias,to:staged)
        try replacement.write(to:url,options:.atomic)
        try writer.recover(primary:url) { _,_ in XCTFail();return false }
        XCTAssertEqual(try Data(contentsOf:url),replacement)
        XCTAssertFalse(FileManager.default.fileExists(atPath:staged.path))
    }
    #endif
}
