import XCTest

/// Plus 门纯判定参数化单测（专家审计 15 主要 3／6）：登录态
/// 组装在 BearyPlusGate，本组钉三态、宽限、降档、置顶与年度门
/// 的 Plus 侧——旧替身恒免费档时这些分支一条都测不到。
final class BearyPlusGateLogicTests: XCTestCase {
    private let nowMs = 1_800_000_000_000
    private var now: Double { Double(nowMs) }
    private let dayMs: Double = 24 * 3600 * 1000

    func testVideoCopyPreflightRequiresBothKnownSizeAndKnownFreeMembership() {
        let limit = Int64(BearyPlusGateLogic.freeVideoMaxBytes)
        func reject(_ bytes: Int64?, guest: Bool = false, account: Bool = false,
                    server: Bool? = nil, synced: Bool = false, plus: Bool = false) -> Bool {
            BearyPlusGateLogic.rejectOversizeVideoCopy(bytes: bytes, confirmedGuest: guest,
                confirmedAccount: account, serverPlus: server, storeSynced: synced, canUsePlus: plus)
        }
        for bytes in [nil, 0, limit - 1, limit] as [Int64?] {
            XCTAssertFalse(reject(bytes, guest: true))
            XCTAssertFalse(reject(bytes, account: true, server: false, synced: true))
        }
        XCTAssertTrue(reject(limit + 1, guest: true))
        XCTAssertTrue(reject(limit + 1, account: true, server: false, synced: true))
        XCTAssertFalse(reject(limit + 1))
        XCTAssertFalse(reject(limit + 1, account: true, server: nil, synced: true))
        XCTAssertFalse(reject(limit + 1, account: true, server: false, synced: false))
        XCTAssertFalse(reject(limit + 1, account: false, server: false, synced: true))
        XCTAssertFalse(reject(limit + 1, account: true, server: true, synced: true))
        XCTAssertFalse(reject(limit + 1, guest: true, plus: true))
        XCTAssertFalse(reject(limit + 1, account: true, server: false, synced: true, plus: true))
    }

    // MARK: 真实 Plus 三态

    func testRealPlusStateConfirmedPlus() {
        XCTAssertEqual(BearyPlusGateLogic.realPlusState(
            plus: true, plusFree: nil, plusUntil: nil, nowMs: nowMs), true)
        XCTAssertEqual(BearyPlusGateLogic.realPlusState(
            plus: false, plusFree: true, plusUntil: nil, nowMs: nowMs), true)
        XCTAssertEqual(BearyPlusGateLogic.realPlusState(
            plus: nil, plusFree: nil, plusUntil: nowMs + 1, nowMs: nowMs), true)
        XCTAssertEqual(BearyPlusGateLogic.realPlusState(
            plus: nil, plusFree: nil,
            plusUntil: BearyPlusGateLogic.permanentPlusUntilMs, nowMs: nowMs), true)
    }

    func testRealPlusStateConfirmedFreeAndUnknown() {
        XCTAssertEqual(BearyPlusGateLogic.realPlusState(
            plus: nil, plusFree: nil, plusUntil: nowMs, nowMs: nowMs), false)
        XCTAssertEqual(BearyPlusGateLogic.realPlusState(
            plus: false, plusFree: nil, plusUntil: nil, nowMs: nowMs), false)
        XCTAssertNil(BearyPlusGateLogic.realPlusState(
            plus: nil, plusFree: nil, plusUntil: nil, nowMs: nowMs))
        XCTAssertNil(BearyPlusGateLogic.realPlusState(
            plus: nil, plusFree: false, plusUntil: nil, nowMs: nowMs))
    }

    func testOnlineMCPDoesNotUseOfflineGraceOrExpiredServerFlags() {
        let now = nowMs
        XCTAssertFalse(BearyPlusGateLogic.allowsRemoteMCP(plus: nil, plusFree: nil,
            plusUntil: nil, nowMs: now, storeConfirmed: false))
        XCTAssertFalse(BearyPlusGateLogic.allowsRemoteMCP(plus: true, plusFree: true,
            plusUntil: now, nowMs: now, storeConfirmed: false))
        XCTAssertTrue(BearyPlusGateLogic.allowsRemoteMCP(plus: false, plusFree: false,
            plusUntil: now + 1, nowMs: now, storeConfirmed: false))
        XCTAssertTrue(BearyPlusGateLogic.allowsRemoteMCP(plus: true, plusFree: nil,
            plusUntil: nil, nowMs: now, storeConfirmed: false))
        XCTAssertTrue(BearyPlusGateLogic.allowsRemoteMCP(plus: nil, plusFree: nil,
            plusUntil: now - 1, nowMs: now, storeConfirmed: true))
    }

    @MainActor
    func testOnlineMCPRequiresOriginalSuccessfulSDKBindingAcrossABA() async throws {
        let lane = BearyRevenueCatLane()
        let a = BearyRevenueOwner(accountId: 11, session: 1, epoch: 4)
        let b = BearyRevenueOwner(accountId: 22, session: 2, epoch: 5)
        let a2 = BearyRevenueOwner(accountId: 11, session: 3, epoch: 6)
        let sdkA = BearyRevenueIdentity(appUserID: "11", anonymous: false)
        let sdkB = BearyRevenueIdentity(appUserID: "22", anonymous: false)
        let first = try XCTUnwrap(lane.request(a, sdk: sdkA))
        XCTAssertTrue(lane.finish(first, current: a, success: sdkA))
        let stamp = UUID()
        let origin = BearyPlusGateLogic.MCPOrigin(owner: a,
            store: .init(ticket: first, expirationDate: nil, stamp: stamp))
        func allowed(_ current: BearyRevenueOwner, _ live: BearyRevenueCatLane.Ticket?) -> Bool {
            origin.allows(current: current, live: live.map { .init(ticket: $0, expirationDate: nil, stamp: stamp) },
                          plus: nil, plusFree: nil, plusUntil: nil, nowMs: nowMs)
        }
        XCTAssertTrue(allowed(a, lane.accepts(first, current: a, sdk: sdkA) ? first : nil))
        XCTAssertFalse(allowed(a, nil))
        let next = try XCTUnwrap(lane.request(b, sdk: sdkA))
        XCTAssertFalse(lane.finish(next, current: b, success: nil))
        XCTAssertFalse(lane.finish(next, current: b, success: sdkB))
        XCTAssertFalse(allowed(b, first))
        let fresh = try XCTUnwrap(lane.request(a2, sdk: sdkA))
        XCTAssertTrue(lane.finish(fresh, current: a2, success: sdkA))
        XCTAssertFalse(allowed(a2, first))
        XCTAssertFalse(allowed(a2, fresh))
        lane.invalidate()
        let rebound = try XCTUnwrap(lane.request(a, sdk: sdkA))
        XCTAssertTrue(lane.finish(rebound, current: a, success: sdkA))
        XCTAssertFalse(allowed(a, rebound))
    }

    func testOnlineMCPServerGrantCannotCrossSessionOrAdoptLaterStoreTicket() {
        let owner = BearyRevenueOwner(accountId: 11, session: 2, epoch: 3)
        let grant = BearyPlusGateLogic.MCPOrigin(owner: owner, serverUntil: nil)
        let later = BearyPlusGateLogic.MCPStoreGrant(ticket: .init(owner: owner, generation: 8),
                                                      expirationDate: nil, stamp: UUID())
        XCTAssertTrue(grant.allows(current: owner, live: nil, plus: nil, plusFree: true,
                                   plusUntil: nil, nowMs: nowMs))
        XCTAssertFalse(grant.allows(current: owner, live: later, plus: true, plusFree: true,
                                    plusUntil: nowMs, nowMs: nowMs))
        for changed in [BearyRevenueOwner(accountId: 11, session: 3, epoch: 3),
                        BearyRevenueOwner(accountId: 11, session: 2, epoch: 4)] {
            XCTAssertFalse(grant.allows(current: changed, live: nil, plus: true, plusFree: nil,
                                        plusUntil: nil, nowMs: nowMs))
        }
    }

    func testOnlineMCPOriginalDeadlineWinsOverRenewalAtBothWriterChecks() {
        let owner = BearyRevenueOwner(accountId: 11, session: 2, epoch: 3)
        let ticket = BearyRevenueCatLane.Ticket(owner: owner, generation: 8)
        let deadline = Date(timeIntervalSince1970: Double(nowMs) / 1000)
        let server = BearyPlusGateLogic.MCPOrigin(owner: owner, serverUntil: nowMs)
        let store = BearyPlusGateLogic.MCPOrigin(owner: owner,
            store: .init(ticket: ticket, expirationDate: deadline, stamp: UUID()))
        for origin in [server, store] {
            for offset in [-1, 0, 1] {
                let time = nowMs + offset
                XCTAssertEqual(origin.permits(at: Date(timeIntervalSince1970: Double(time) / 1000)), offset < 0)
                XCTAssertEqual(origin.allows(current: owner, live: origin.store, plus: true,
                    plusFree: true, plusUntil: nowMs + 1000, nowMs: time), offset < 0)
            }
            // The clock advances while reading the two tables. Use only
            // injected storage in this unhosted test, never the app's defaults.
            var tables: [String: Any] = [:]
            var posts = 0
            func tryWrite(first: Date, last: Date) {
                guard origin.permits(at: first), origin.permits(at: last) else { return }
                let published = BearyBookmarkSyncStore.publishVerifiedTables(
                    desired: [("live", ["fixture": 1]), ("removed", [:]),
                              ("live.bak", ["fixture": 1]), ("removed.bak", [:])],
                    read: { tables[$0] }, write: { tables[$0] = $1 })
                if published && origin.permits(at: last) { posts += 1 }
            }
            let before = deadline.addingTimeInterval(-0.001)
            tryWrite(first: deadline, last: deadline)
            tryWrite(first: before, last: deadline)
            XCTAssertTrue(tables.isEmpty)
            XCTAssertEqual(posts, 0)
            tryWrite(first: before, last: before)
            XCTAssertEqual(tables["live"] as? [String: Int], ["fixture": 1])
            XCTAssertEqual(tables.count, 4)
            XCTAssertEqual(posts, 1)
        }
        let renewed = BearyPlusGateLogic.MCPOrigin(owner: owner, serverUntil: nowMs + 1000)
        XCTAssertTrue(renewed.permits(at: deadline))
        for unlimited in [BearyPlusGateLogic.MCPOrigin(owner: owner, serverUntil: nil),
                          BearyPlusGateLogic.MCPOrigin(owner: owner, serverUntil: BearyPlusGateLogic.permanentPlusUntilMs),
                          BearyPlusGateLogic.MCPOrigin(owner: owner,
                              store: .init(ticket: ticket, expirationDate: nil, stamp: UUID()))] {
            XCTAssertTrue(unlimited.permits(at: .distantFuture))
        }
    }

    func testOnlineMCPSameTicketShorteningExtensionAndABA() {
        typealias Grant = BearyPlusGateLogic.MCPStoreGrant
        typealias Origin = BearyPlusGateLogic.MCPOrigin
        let owner = BearyRevenueOwner(accountId: 11, session: 2, epoch: 3)
        let ticket = BearyRevenueCatLane.Ticket(owner: owner, generation: 8)
        func time(_ seconds: Int) -> Date { Date(timeIntervalSince1970: Double(seconds)) }
        func grant(_ end: Int?, stamp: UUID = UUID()) -> Grant {
            Grant(ticket: ticket, expirationDate: end.map(time), stamp: stamp)
        }
        let original = grant(100)
        let old = Origin(owner: owner, store: original)
        let shorter = grant(10)
        let unchanged = grant(100, stamp: original.stamp)
        XCTAssertTrue(old.matchesStore(unchanged, at: time(9)))
        // Prove independent rejection of a mismatched deadline or stamp.
        let replaced: [Grant?] = [shorter, grant(10, stamp: original.stamp), grant(100), grant(200), grant(nil), nil]
        for live in replaced {
            for t in [1, 9, 10, 100] {
                XCTAssertFalse(old.matchesStore(live, at: time(t)))
                XCTAssertFalse(old.allows(current: owner, live: live, plus: true, plusFree: true,
                                          plusUntil: nil, nowMs: t * 1000))
            }
        }
        let fresh = Origin(owner: owner, store: shorter)
        XCTAssertTrue(fresh.matchesStore(shorter, at: time(9)))
        XCTAssertFalse(fresh.matchesStore(shorter, at: time(10)))
        XCTAssertFalse(fresh.matchesStore(shorter, at: time(11)))
        let lifetime = grant(nil)
        let permanent = Origin(owner: owner, store: lifetime)
        XCTAssertTrue(permanent.matchesStore(lifetime, at: .distantFuture))
        XCTAssertFalse(permanent.matchesStore(shorter, at: time(1)))
        XCTAssertFalse(permanent.matchesStore(nil, at: time(1)))
        let extended = grant(200)
        XCTAssertTrue(Origin(owner: owner, store: extended).matchesStore(extended, at: time(100)))
    }

    func testOnlineMCPRecheckBeforeTablePublication() {
        let owner = BearyRevenueOwner(accountId: 11, session: 2, epoch: 3)
        let ticket = BearyRevenueCatLane.Ticket(owner: owner, generation: 8)
        let grant = BearyPlusGateLogic.MCPStoreGrant(ticket: ticket,
            expirationDate: Date(timeIntervalSince1970: 100), stamp: UUID())
        let origin = BearyPlusGateLogic.MCPOrigin(owner: owner, store: grant)
        let shorter = BearyPlusGateLogic.MCPStoreGrant(ticket: ticket,
            expirationDate: Date(timeIntervalSince1970: 10), stamp: UUID())
        var tables: [String: Any] = [:]
        func commit(_ live: BearyPlusGateLogic.MCPStoreGrant?, at now: Date) -> Bool {
            guard origin.matchesStore(grant, at: Date(timeIntervalSince1970: 9)),
                  origin.matchesStore(live, at: now) else { return false }
            return BearyBookmarkSyncStore.publishVerifiedTables(
                desired: [("live", ["fixture": 1]), ("removed", [:]),
                          ("live.bak", ["fixture": 1]), ("removed.bak", [:])],
                read: { tables[$0] }, write: { tables[$0] = $1 })
        }
        XCTAssertFalse(commit(shorter, at: Date(timeIntervalSince1970: 9)))
        XCTAssertFalse(commit(shorter, at: Date(timeIntervalSince1970: 10)))
        XCTAssertFalse(commit(nil, at: Date(timeIntervalSince1970: 9)))
        XCTAssertTrue(tables.isEmpty)
        XCTAssertTrue(commit(grant, at: Date(timeIntervalSince1970: 10)))
        XCTAssertEqual(tables.count, 4)
    }

    func testOnlineMCPReadRetryAndLateCallbackRequireTheOriginalSession() {
        let api = BearyAPI(session: URLSession(configuration: .ephemeral))
        let a = BearyRevenueOwner(accountId: 11, session: 1, epoch: 4)
        let grant = BearyPlusGateLogic.MCPOrigin(owner: a, serverUntil: nil)
        for switched in [true, false] {
            var current = a
            var attempts = 0
            var completions = 0
            let proof = BearyAPI.MCPRequestAuthorization(epoch: 4) {
                grant.allows(current: current, live: nil, plus: true, plusFree: nil,
                             plusUntil: nil, nowMs: self.nowMs) ? "fixture-A" : nil
            }
            api.mcpRead(authorization: proof, send: { token, reply in
                attempts += 1
                XCTAssertEqual(token, "fixture-A")
                if attempts == 1 {
                    if switched {
                        current = BearyRevenueOwner(accountId: 22, session: 2, epoch: 5)
                        XCTAssertNil(proof.token())
                        current = BearyRevenueOwner(accountId: 11, session: 3, epoch: 6)
                    }
                    reply(.failure(.network(URLError(.timedOut))))
                } else {
                    reply(.success(7))
                }
            }) { (result: Result<Int, APIError>) in
                completions += 1
                switch (switched, result) {
                case (true, .failure(.cancelled)), (false, .success(7)): break
                default: XCTFail("Unexpected MCP read result")
                }
            }
            XCTAssertEqual(attempts, switched ? 1 : 2)
            XCTAssertEqual(completions, 1)
        }
    }

    func testOnlineMCPActualEndpointsRejectMissingProofBeforeSending() {
        let saved = BearyDevPreviewState.networkSimulation
        BearyDevPreviewState.networkSimulation = .offline
        defer { BearyDevPreviewState.networkSimulation = saved }
        let api = BearyAPI(session: URLSession(configuration: .ephemeral))
        let denied = BearyAPI.MCPRequestAuthorization(epoch: 4) { nil }
        var completions = 0
        func cancelled<T>(_ result: Result<T, APIError>) {
            completions += 1
            guard case .failure(.cancelled) = result else { return XCTFail("Missing proof was accepted") }
        }
        api.mcpCommandsClaim(authorization: denied, completion: cancelled)
        api.mcpCommandResult(id: "fixture", status: "done", result: [:], authorization: denied, completion: cancelled)
        api.mcpInboxList(limit: 1, authorization: denied, completion: cancelled)
        api.mcpInboxAck(ids: ["fixture"], authorization: denied, submit: { _, _ in
            XCTFail("Denied token reached request submission")
            return false
        }, completion: cancelled)
        api.mcpLegacyPage(before: nil, beforeId: nil, authorization: denied, completion: cancelled)
        XCTAssertEqual(completions, 5)

        // A synthetic token must not authorize this destructive endpoint on
        // its own. The second case builds a suspended task but never resumes
        // it, and must deliver one cancellation even with simulation normal.
        let fixture = BearyAPI.MCPRequestAuthorization(epoch: 4) { "synthetic-test-only" }
        api.mcpInboxAck(ids: ["fixture"], authorization: fixture, completion: cancelled)
        XCTAssertEqual(completions, 6)
        BearyDevPreviewState.networkSimulation = .normal
        var submissions = 0
        api.mcpInboxAck(ids: ["fixture"], authorization: fixture, submit: { token, _ in
            XCTAssertEqual(token, "synthetic-test-only")
            submissions += 1
            return false // NEVER call resume; no actual request is sent.
        }, completion: cancelled)
        XCTAssertEqual(submissions, 1)
        XCTAssertEqual(completions, 7)
    }

    // MARK: 离线宽限

    func testGraceWithinSevenDays() {
        XCTAssertTrue(BearyPlusGateLogic.snapshotWithinGrace(
            plus: true, plusUntil: nil, plusFree: nil,
            plusSavedAtMs: now - 7 * dayMs, nowMs: now))
        XCTAssertFalse(BearyPlusGateLogic.snapshotWithinGrace(
            plus: true, plusUntil: nil, plusFree: nil,
            plusSavedAtMs: now - 7 * dayMs - 1, nowMs: now))
    }

    func testGraceRejectsFreeFutureAndMissingSnapshot() {
        XCTAssertFalse(BearyPlusGateLogic.snapshotWithinGrace(
            plus: false, plusUntil: nil, plusFree: false,
            plusSavedAtMs: now, nowMs: now))
        XCTAssertFalse(BearyPlusGateLogic.snapshotWithinGrace(
            plus: true, plusUntil: nil, plusFree: nil,
            plusSavedAtMs: now + dayMs, nowMs: now))
        XCTAssertFalse(BearyPlusGateLogic.snapshotWithinGrace(
            plus: true, plusUntil: nil, plusFree: nil,
            plusSavedAtMs: nil, nowMs: now))
    }

    func testGraceUnexpiredUntilIgnoresSnapshotAge() {
        XCTAssertTrue(BearyPlusGateLogic.snapshotWithinGrace(
            plus: nil, plusUntil: nowMs + 30 * 24 * 3600 * 1000, plusFree: nil,
            plusSavedAtMs: now - 90 * dayMs, nowMs: now))
        // plusUntil 已过期但限免快照在宽限内：不得短路成非 Plus。
        XCTAssertTrue(BearyPlusGateLogic.snapshotWithinGrace(
            plus: nil, plusUntil: nowMs - 1, plusFree: true,
            plusSavedAtMs: now - dayMs, nowMs: now))
    }

    // MARK: 功能门组合与降档

    func testCanUsePlusFeatureMatrix() {
        XCTAssertTrue(BearyPlusGateLogic.canUsePlusFeature(
            openAll: true, isRealPlus: false, withinOfflineGrace: false))
        XCTAssertTrue(BearyPlusGateLogic.canUsePlusFeature(
            openAll: false, isRealPlus: true, withinOfflineGrace: false))
        XCTAssertTrue(BearyPlusGateLogic.canUsePlusFeature(
            openAll: false, isRealPlus: false, withinOfflineGrace: true))
        XCTAssertFalse(BearyPlusGateLogic.canUsePlusFeature(
            openAll: false, isRealPlus: false, withinOfflineGrace: false))
    }

    func testTrashRetentionDays() {
        XCTAssertEqual(BearyPlusGateLogic.trashRetentionDays(
            canUsePlus: true, isLoggedIn: true, realStateUnknown: false,
            plusForcedOff: false), 90)
        XCTAssertEqual(BearyPlusGateLogic.trashRetentionDays(
            canUsePlus: false, isLoggedIn: true, realStateUnknown: true,
            plusForcedOff: false), 90)
        XCTAssertEqual(BearyPlusGateLogic.trashRetentionDays(
            canUsePlus: false, isLoggedIn: true, realStateUnknown: false,
            plusForcedOff: false), 30)
        XCTAssertEqual(BearyPlusGateLogic.trashRetentionDays(
            canUsePlus: false, isLoggedIn: false, realStateUnknown: true,
            plusForcedOff: false), 30)
        XCTAssertEqual(BearyPlusGateLogic.trashRetentionDays(
            canUsePlus: false, isLoggedIn: false, realStateUnknown: false,
            plusForcedOff: true), 90)
    }

    func testHasExpiredPlus() {
        XCTAssertTrue(BearyPlusGateLogic.hasExpiredPlus(
            plusUntil: nowMs - 1, nowMs: nowMs, canUsePlus: false))
        XCTAssertFalse(BearyPlusGateLogic.hasExpiredPlus(
            plusUntil: nowMs - 1, nowMs: nowMs, canUsePlus: true))
        XCTAssertFalse(BearyPlusGateLogic.hasExpiredPlus(
            plusUntil: BearyPlusGateLogic.permanentPlusUntilMs,
            nowMs: nowMs, canUsePlus: false))
        XCTAssertFalse(BearyPlusGateLogic.hasExpiredPlus(
            plusUntil: nil, nowMs: nowMs, canUsePlus: false))
    }

    // MARK: 置顶与年度门（Plus 侧）

    func testPinLimitPlusUnlimitedFreeCapped() {
        XCTAssertFalse(BearyPlusGateLogic.isAtPinLimit(
            pinnedCountExcludingTarget: 99, maxPinnedCount: 3, canUsePlus: true))
        XCTAssertTrue(BearyPlusGateLogic.isAtPinLimit(
            pinnedCountExcludingTarget: 3, maxPinnedCount: 3, canUsePlus: false))
        XCTAssertFalse(BearyPlusGateLogic.isAtPinLimit(
            pinnedCountExcludingTarget: 2, maxPinnedCount: 3, canUsePlus: false))
    }

    func testPlusSourceMessageKey() {
        XCTAssertEqual(BearyPlusGateLogic.plusSourceMessageKey(source: "testflight"),
                       "plus.source.testflight")
        XCTAssertEqual(BearyPlusGateLogic.plusSourceMessageKey(source: "redeem_code"),
                       "plus.source.redeem_code")
        XCTAssertEqual(BearyPlusGateLogic.plusSourceMessageKey(source: "purchase"),
                       "plus.source.purchase")
        XCTAssertEqual(BearyPlusGateLogic.plusSourceMessageKey(source: "gift"),
                       "plus.source.gift")
        XCTAssertNil(BearyPlusGateLogic.plusSourceMessageKey(source: nil))
        XCTAssertNil(BearyPlusGateLogic.plusSourceMessageKey(source: "admin"))
        XCTAssertNil(BearyPlusGateLogic.plusSourceMessageKey(source: ""))
    }

    func testFreeForeverBenefitIDsFiltered() {
        for id in ["lock", "diary_lock", "Diary-Lock", " vault ",
                   "diary_vault", "app_lock", "faceid_lock"] {
            XCTAssertTrue(BearyPlusGateLogic.isFreeForeverBenefitID(id), id)
        }
        // privacy_shield 是后台遮罩（Plus 权益），不得误滤；
        // 未知 id 不误删。
        for id in ["privacy_shield", "app_icon", "widget", "unknown_x"] {
            XCTAssertFalse(BearyPlusGateLogic.isFreeForeverBenefitID(id), id)
        }
    }

    func testAnnualReportGate() {
        XCTAssertTrue(BearyPlusGateLogic.isAnnualReportLocked(
            pageCount: 10, freePageCount: 4, canUsePlus: false))
        XCTAssertFalse(BearyPlusGateLogic.isAnnualReportLocked(
            pageCount: 10, freePageCount: 4, canUsePlus: true))
        XCTAssertFalse(BearyPlusGateLogic.isAnnualReportLocked(
            pageCount: 4, freePageCount: 4, canUsePlus: false))
        XCTAssertFalse(BearyPlusGateLogic.isAnnualReportLocked(
            pageCount: 3, freePageCount: 4, canUsePlus: false))
    }
}

final class BearyVideoAdmissionTests: XCTestCase {
    func testInclusiveLimitsAndFractionalOverage() {
        let check = BearyPlusGateLogic.videoAdmission
        XCTAssertEqual(check(60, 104_857_600, false), .allowed)
        XCTAssertEqual(check(60.nextUp, 104_857_600, false), .overLimit(duration: true, size: false))
        XCTAssertEqual(check(60, 104_857_601, false), .overLimit(duration: false, size: true))
        XCTAssertEqual(check(60.01, 104_857_601, false), .overLimit(duration: true, size: true))
        XCTAssertEqual(check(60.01, 104_857_601, true), .allowed)
        XCTAssertEqual(check(0.01, 1, false), .allowed)
        XCTAssertEqual(BearyPlusGateLogic.freeAttachmentMaxBytes, 10_485_760)
    }

    func testUnknownMeasurementsNeverGrantAdmission() {
        for plus in [true, false] {
            for seconds in [Double.nan, .infinity, -.infinity, -1, 0] {
                XCTAssertEqual(BearyPlusGateLogic.videoAdmission(
                    seconds: seconds, bytes: 1, plus: plus), .unverifiable)
            }
            for bytes: Int64 in [0, -1] {
                XCTAssertEqual(BearyPlusGateLogic.videoAdmission(
                    seconds: 1, bytes: bytes, plus: plus), .unverifiable)
            }
        }
    }
}
