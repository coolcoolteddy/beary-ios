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
