import XCTest

/// The production lane, two synthetic SDK IDs and a suspended response.
/// No Purchases singleton, StoreKit configuration, clock or live account.
final class BearyRevenueCatLaneTests: XCTestCase {
    private let a = BearyRevenueOwner(accountId: 11, session: 1, epoch: 2)
    private let b = BearyRevenueOwner(accountId: 22, session: 2, epoch: 3)
    private let a2 = BearyRevenueOwner(accountId: 11, session: 3, epoch: 4)
    private let sdkA = BearyRevenueIdentity(appUserID: "11", anonymous: false)
    private let sdkB = BearyRevenueIdentity(appUserID: "22", anonymous: false)

    @MainActor func testExplicitExitIsScopedAndCanRetryOnlyInSameGeneration() throws {
        let local = BearyRevenueOwner(accountId: nil, session: 2, epoch: 3)
        let exit = BearyRevenueExit(previousID: 11, destination: local)
        XCTAssertTrue(exit.permits(current: local, sdk: sdkA, local: true))
        XCTAssertFalse(exit.permits(current: local, sdk: sdkB, local: true))
        XCTAssertFalse(exit.permits(current: local, sdk: sdkA, local: false))
        XCTAssertFalse(exit.permits(current: b, sdk: sdkA, local: true))
        XCTAssertFalse(exit.permits(current: .init(accountId: nil, session: 2, epoch: 4), sdk: sdkA, local: true))
        let lane = BearyRevenueCatLane()
        let first = try XCTUnwrap(lane.request(local, sdk: sdkA))
        XCTAssertFalse(lane.finish(first, current: local, success: nil))
        let retry = try XCTUnwrap(lane.request(local, sdk: sdkA))
        let anonymous = BearyRevenueIdentity(appUserID: "synthetic", anonymous: true)
        XCTAssertTrue(lane.finish(retry, current: local, success: anonymous))
        XCTAssertTrue(lane.isBound(retry, current: local, sdk: anonymous))
        XCTAssertFalse(lane.accepts(retry, current: local, sdk: anonymous))
        let next = try XCTUnwrap(lane.request(b, sdk: sdkB))
        XCTAssertFalse(lane.finish(retry, current: b, success: anonymous))
        XCTAssertTrue(lane.finish(next, current: b, success: sdkB))
    }

    @MainActor func testRestoreConfirmationPinsSDKAndSessionAcrossFIFO() {
        let local = BearyRevenueOwner(accountId: nil, session: 4, epoch: 5)
        let lane = BearyRevenueCatLane()
        let consent = BearyRestoreDisconnect(owner: local, sdk: sdkA, revision: lane.generation)
        XCTAssertTrue(consent.permits(current: local, live: sdkA, revision: lane.generation, local: true))
        XCTAssertFalse(consent.permits(current: local, live: sdkB, revision: lane.generation, local: true))
        XCTAssertFalse(consent.permits(current: local, live: sdkA, revision: lane.generation, local: false))
        XCTAssertFalse(consent.permits(current: a2, live: sdkA, revision: lane.generation, local: true))
        XCTAssertFalse(consent.permits(current: .init(accountId: nil, session: 4, epoch: 6),
                                       live: sdkA, revision: lane.generation, local: true))
        lane.invalidate()
        XCTAssertFalse(consent.permits(current: local, live: sdkA, revision: lane.generation, local: true))
    }

    func testOverlappingLifetimeAndSubscriptionProofs() {
        let lifetime = BearyLocalProofID(id: 10, product: "L", expiry: nil)
        let sub = BearyLocalProofID(id: 20, product: "M", expiry: Date(timeIntervalSince1970: 1000))
        let year = BearyLocalProofID(id: 30, product: "Y", expiry: Date(timeIntervalSince1970: 2000))
        for input in [[sub, lifetime], [lifetime, sub]] {
            XCTAssertEqual(BearyLocalProofID.ordered(input, lifetime: "L"), [lifetime, sub])
        }
        XCTAssertNil(BearyLocalProofID.ordered([sub, year], lifetime: "L"))
        XCTAssertNotEqual(BearyLocalProofID.ordered([lifetime, year], lifetime: "L"), [lifetime, sub])
        XCTAssertTrue(BearyLocalProofID.agrees(uid: "A", linked: "A", secondary: "A"))
        XCTAssertFalse(BearyLocalProofID.agrees(uid: "A", linked: "B", secondary: "A"))
        XCTAssertFalse(BearyLocalProofID.agrees(uid: "A", linked: nil, secondary: "B"))
    }

    func testIntroEligibilityRejectsOwnerChangesAndOutOfOrderRefreshes() {
        let first = BearyIntroEligibility<String>(owner: a)
        var active = first
        func finish(_ batch: BearyIntroEligibility<String>, _ page: BearyRevenueOwner,
                    _ current: BearyRevenueOwner, _ eligible: Bool) -> Bool {
            active.record(eligible, for: "month", from: batch, pageOwner: page, current: current,
                          productID: "monthly", currentProductID: "monthly")
        }
        XCTAssertFalse(finish(first, a, b, true))
        XCTAssertFalse(finish(first, b, a, true))
        XCTAssertTrue(finish(first, a, a, true))
        active = BearyIntroEligibility(owner: b)
        XCTAssertNil(active["month"])
        XCTAssertFalse(finish(first, b, b, true))
        let second = active
        active = BearyIntroEligibility(owner: a2)
        XCTAssertFalse(finish(first, a2, a2, true))
        XCTAssertFalse(finish(second, a2, a2, true))
        XCTAssertNil(active["month"])
        let older = active
        active = BearyIntroEligibility(owner: a2)
        XCTAssertTrue(finish(active, a2, a2, false))
        XCTAssertFalse(finish(older, a2, a2, true))
        XCTAssertEqual(active["month"], false)
    }

    func testIntroEligibilityStaysWithQueriedPlanAndProduct() {
        let batch = BearyIntroEligibility<String>(owner: a)
        for id: String? in [nil, "replacement"] {
            XCTAssertFalse(batch.record(true, for: "month", from: batch, pageOwner: a, current: a,
                                        productID: "monthly", currentProductID: id))
        }
        XCTAssertNil(batch["month"])
        XCTAssertTrue(batch.record(false, for: "year", from: batch, pageOwner: a, current: a,
                                   productID: "yearly", currentProductID: "yearly"))
        XCTAssertTrue(batch.record(true, for: "month", from: batch, pageOwner: a, current: a,
                                   productID: "monthly", currentProductID: "monthly"))
        XCTAssertEqual(batch["year"], false)
        XCTAssertEqual(batch["month"], true)
    }

    @MainActor
    func testFailedLoginOldSDKAndDuplicateCompletionCannotBind() async throws {
        let lane = BearyRevenueCatLane()
        let old = try XCTUnwrap(lane.request(a, sdk: sdkA))
        XCTAssertTrue(lane.finish(old, current: a, success: sdkA))
        let next = try XCTUnwrap(lane.request(b, sdk: sdkA))
        XCTAssertFalse(lane.finish(next, current: b, success: nil))
        XCTAssertFalse(lane.accepts(old, current: b, sdk: sdkA))
        XCTAssertFalse(lane.accepts(next, current: b, sdk: sdkA))
        XCTAssertFalse(lane.finish(next, current: b, success: sdkB))
        let mismatch = try XCTUnwrap(lane.request(b, sdk: sdkA))
        XCTAssertFalse(lane.finish(mismatch, current: b, success: sdkA))
        let retry = try XCTUnwrap(lane.request(b, sdk: sdkA))
        XCTAssertFalse(lane.finish(next, current: b, success: nil))
        XCTAssertTrue(lane.finish(retry, current: b, success: sdkB))
        XCTAssertFalse(lane.finish(retry, current: b, success: nil))
        XCTAssertTrue(lane.accepts(retry, current: b, sdk: sdkB))
        XCTAssertFalse(lane.accepts(retry, current: b, sdk: sdkA))
    }

    @MainActor
    func testLogoutFailureAnonymousAndSameUIDReauthentication() async throws {
        let lane = BearyRevenueCatLane()
        let guest = BearyRevenueOwner(accountId: nil, session: 2, epoch: 3)
        let anon = BearyRevenueIdentity(appUserID: "anonymous", anonymous: true)
        let old = try XCTUnwrap(lane.request(a, sdk: sdkA))
        XCTAssertTrue(lane.finish(old, current: a, success: sdkA))
        XCTAssertFalse(lane.accepts(old, current: nil, sdk: sdkA))
        XCTAssertFalse(lane.accepts(old, current: .init(accountId: 11, session: 1, epoch: 3), sdk: sdkA))
        XCTAssertFalse(lane.accepts(old, current: .init(accountId: 11, session: 2, epoch: 2), sdk: sdkA))
        let logout = try XCTUnwrap(lane.request(guest, sdk: sdkA))
        XCTAssertFalse(lane.finish(logout, current: guest, success: nil))
        XCTAssertFalse(lane.accepts(old, current: a, sdk: sdkA))
        let retry = try XCTUnwrap(lane.request(guest, sdk: sdkA))
        XCTAssertTrue(lane.finish(retry, current: guest, success: anon))
        XCTAssertFalse(lane.accepts(retry, current: guest, sdk: anon))
        let login = try XCTUnwrap(lane.request(a2, sdk: anon))
        XCTAssertFalse(lane.accepts(login, current: a2, sdk: sdkA))
        XCTAssertTrue(lane.finish(login, current: a2, success: sdkA))
        XCTAssertFalse(lane.accepts(old, current: a2, sdk: sdkA))
        XCTAssertTrue(lane.accepts(login, current: a2, sdk: sdkA))
        lane.invalidate()
        XCTAssertFalse(lane.accepts(login, current: a2, sdk: sdkA))
    }

    @MainActor
    func testLatePurchaseABAAndConcurrentRestore() async throws {
        let lane = BearyRevenueCatLane()
        let first = try XCTUnwrap(lane.request(a, sdk: sdkA))
        XCTAssertTrue(lane.finish(first, current: a, success: sdkA))
        let started = AsyncStream<Bool>.makeStream()
        let response = AsyncStream<String>.makeStream()
        var current = a
        var events: [String] = []
        let submitted = lane.trade { [self] in
            guard lane.accepts(first, current: current, sdk: sdkA) else {
                started.continuation.finish()
                return
            }
            events.append("purchase.start")
            started.continuation.yield(true)
            started.continuation.finish()
            for await info in response.stream {
                if lane.accepts(first, current: current, sdk: sdkA) { events.append(info) }
            }
            events.append("purchase.end")
        }
        XCTAssertTrue(submitted)
        var start = started.stream.makeAsyncIterator()
        _ = await start.next()
        XCTAssertFalse(lane.trade { events.append("second.restore") })
        current = b
        let middle = try XCTUnwrap(lane.request(b, sdk: sdkA))
        current = a2
        let last = try XCTUnwrap(lane.request(a2, sdk: sdkA))
        lane.enqueue { [self] in
            events.append("identity")
            XCTAssertFalse(lane.finish(middle, current: current, success: sdkB))
            XCTAssertTrue(lane.finish(last, current: current, success: sdkA))
        }
        response.continuation.yield("late.plus")
        response.continuation.yield("duplicate.plus")
        response.continuation.finish()
        await drain(lane)
        XCTAssertEqual(events, ["purchase.start", "purchase.end", "identity"])
        XCTAssertFalse(lane.accepts(first, current: a2, sdk: sdkA))
        XCTAssertTrue(lane.accepts(last, current: a2, sdk: sdkA))
        XCTAssertTrue(lane.trade { events.append("retry.restore") })
        XCTAssertFalse(lane.trade { events.append("second.purchase") })
        await drain(lane)
        XCTAssertEqual(events.last, "retry.restore")
    }

    @MainActor
    func testOldRefreshAndRestoreCannotPublishAfterSwitch() async throws {
        let lane = BearyRevenueCatLane()
        let old = try XCTUnwrap(lane.request(a, sdk: sdkA))
        XCTAssertTrue(lane.finish(old, current: a, success: sdkA))
        var published: [String] = []
        let stale: @MainActor () async -> Void = { [self] in
            if lane.accepts(old, current: b, sdk: sdkB) { published.append("stale") }
        }
        lane.enqueue(stale)
        XCTAssertTrue(lane.trade(stale))
        let ticket = try XCTUnwrap(lane.request(b, sdk: sdkA))
        XCTAssertTrue(lane.finish(ticket, current: b, success: sdkB))
        await drain(lane)
        XCTAssertTrue(published.isEmpty)
        XCTAssertTrue(lane.accepts(ticket, current: b, sdk: sdkB))
    }

    func testGrantAndHistoricalPurchasesCannotProveAnActiveSale() {
        for current in [nil, "", "monthly", "annual"] as [String?] {
            for store in [true, false] {
                let purchased = BearyReceiptEvidence.purchasedID(activeID: current, knownPurchaseStore: store,
                                                                 purchasedIDs: ["monthly"])
                XCTAssertEqual(purchased, store && current == "monthly" ? "monthly" : nil)
            }
        }
    }

    @MainActor
    func testRestoreSuspendedAcrossSameAccountReauthentication() async throws {
        let lane = BearyRevenueCatLane()
        let first = try XCTUnwrap(lane.request(a, sdk: sdkA))
        XCTAssertTrue(lane.finish(first, current: a, success: sdkA))
        let response = AsyncStream<String>.makeStream()
        let started = AsyncStream<Bool>.makeStream()
        var current = a
        var confirmed: [String] = []
        XCTAssertTrue(lane.trade { [self] in
            started.continuation.yield(true)
            started.continuation.finish()
            for await id in response.stream {
                if lane.accepts(first, current: current, sdk: sdkA) { confirmed.append(id) }
            }
        })
        var it = started.stream.makeAsyncIterator()
        _ = await it.next()
        XCTAssertFalse(lane.trade { confirmed.append("second.purchase") })
        current = a2
        let next = try XCTUnwrap(lane.request(a2, sdk: sdkA))
        response.continuation.yield("old.restore")
        response.continuation.finish()
        await drain(lane)
        XCTAssertTrue(confirmed.isEmpty)
        XCTAssertTrue(lane.finish(next, current: a2, success: sdkA))
        XCTAssertTrue(lane.accepts(next, current: a2, sdk: sdkA))
    }

    func testRestoreRequiresPurchaseProofAndAnEmptyResultNeedsBothReads() {
        for grant in [true, false, nil] as [Bool?] {
            XCTAssertEqual(BearyRestoreOutcome.resolve(confirmed: true, serverPlus: grant,
                                                        purchaseEvidence: true), .restored)
            XCTAssertEqual(BearyRestoreOutcome.resolve(confirmed: false, serverPlus: grant,
                                                        purchaseEvidence: true), .unconfirmed)
            XCTAssertEqual(BearyRestoreOutcome.resolve(confirmed: false, serverPlus: grant,
                                                        purchaseEvidence: false),
                           grant == false ? .empty : .unconfirmed)
        }
    }

    @MainActor
    func testFreeGestureQueuedBehindLoginNeverBecomesUpgrade() async throws {
        for selected in ["monthly", "yearly", "lifetime"] {
            for loginResult in ["free", "grant", "monthly", "yearly", "lifetime"] {
                let lane = BearyRevenueCatLane()
                let origin = try XCTUnwrap(lane.request(a, sdk: sdkB))
                let gesture = BearyChargeIntent.join(productID: selected)
                var publication: String?
                var charges = 0
                lane.enqueue { [self] in
                    XCTAssertTrue(lane.finish(origin, current: a, success: sdkA))
                    publication = loginResult
                }
                XCTAssertTrue(lane.trade { [self] in
                    guard lane.accepts(origin, current: a, sdk: sdkA), let publication else { return }
                    let sub = ["monthly", "yearly"].contains(publication) ? publication : nil
                    if gesture.permits(origin: origin, productID: selected, lifetimeID: "lifetime",
                                       member: publication != "free", permanent: publication == "lifetime",
                                       subscriptionID: sub) {
                        charges += 1
                    }
                })
                await drain(lane)
                XCTAssertEqual(charges, loginResult == "free" ? 1 : 0)
            }
        }
    }

    @MainActor
    func testOnlyExplicitUpgradeFromSameLiveSubscriptionCanBuyLifetime() async throws {
        let lane = BearyRevenueCatLane()
        let original = try XCTUnwrap(lane.request(a, sdk: sdkA))
        lane.invalidate()
        let repeatLogin = try XCTUnwrap(lane.request(a, sdk: sdkA))
        for source in ["monthly", "yearly"] {
            let gesture = BearyChargeIntent.upgrade(ticket: original, from: source)
            for target in ["monthly", "yearly", "lifetime"] {
                for sub in [nil, "monthly", "yearly"] as [String?] {
                    for ticket in [original, repeatLogin] {
                        for permanent in [true, false] {
                            let expected = ticket == original && target == "lifetime" && sub == source && !permanent
                            XCTAssertEqual(gesture.permits(origin: ticket, productID: target, lifetimeID: "lifetime",
                                                           member: true, permanent: permanent, subscriptionID: sub),
                                           expected)
                        }
                    }
                }
            }
            XCTAssertFalse(gesture.permits(origin: original, productID: "lifetime", lifetimeID: "lifetime",
                                            member: false, permanent: false, subscriptionID: source))
        }
    }

    func testExactStoreTransactionAndEnvironmentRequiredEvenForSameSKU() throws {
        for sku in ["monthly", "yearly", "lifetime"] {
            let result = try XCTUnwrap(BearySale(productID: sku, transactionID: "new", sandbox: true))
            XCTAssertTrue(result.isNew(for: sku, knownIDs: ["old"]))
            XCTAssertFalse(result.isNew(for: sku, knownIDs: ["new"]))
            XCTAssertFalse(result.isNew(for: "other", knownIDs: []))
            XCTAssertNil(BearySale(productID: sku, transactionID: nil, sandbox: true))
            XCTAssertNil(BearySale(productID: sku, transactionID: "", sandbox: true))
            XCTAssertNotEqual(result, BearySale(productID: sku, transactionID: "old", sandbox: true))
            XCTAssertNotEqual(result, BearySale(productID: sku, transactionID: "new", sandbox: false))
            XCTAssertNotEqual(result, BearySale(productID: "other", transactionID: "new", sandbox: true))
            XCTAssertEqual(result, BearySale(productID: sku, transactionID: "new", sandbox: true))
        }
    }

    @MainActor
    func testDelayedLifetimeKeepsOriginalSubscriptionOnlyOnSameBinding() throws {
        let lane = BearyRevenueCatLane()
        let ticket = try XCTUnwrap(lane.request(a, sdk: sdkA))
        XCTAssertTrue(lane.finish(ticket, current: a, success: sdkA))
        for source in ["monthly", "yearly"] {
            let intent = BearyChargeIntent.upgrade(ticket: ticket, from: source)
            let reminder = try XCTUnwrap(BearyUpgradeReminder(intent: intent, origin: ticket, lifetime: true,
                                                               monthlyID: "monthly", yearlyID: "yearly"))
            let sale = try XCTUnwrap(BearySale(productID: "life", transactionID: "new", sandbox: true))
            var confirmed: BearyUpgradeReminder?
            for activeID in [nil, "old", "new"] as [String?] {
                let active = BearySale(productID: "life", transactionID: activeID, sandbox: true)
                if active == sale { confirmed = reminder }
                XCTAssertEqual(confirmed != nil, activeID == "new")
                XCTAssertEqual((confirmed ?? reminder).sourceID, source)
                XCTAssertTrue(lane.accepts(reminder.origin, current: a, sdk: sdkA))
                XCTAssertFalse(lane.accepts(reminder.origin, current: b, sdk: sdkB))
                XCTAssertFalse(lane.accepts(reminder.origin, current: a2, sdk: sdkA))
                XCTAssertFalse(lane.accepts(reminder.origin, current: a, sdk: sdkB))
            }
        }
        let old = BearyChargeIntent.upgrade(ticket: ticket, from: "monthly")
        lane.invalidate()
        let next = try XCTUnwrap(lane.request(a, sdk: sdkA))
        XCTAssertTrue(lane.finish(next, current: a, success: sdkA))
        XCTAssertFalse(lane.accepts(ticket, current: a, sdk: sdkA))
        XCTAssertNil(BearyUpgradeReminder(intent: old, origin: next, lifetime: true,
                                          monthlyID: "monthly", yearlyID: "yearly"))
    }

    @MainActor
    func testJoinGiftAndOtherTargetsDoNotCreateUpgradeReminder() throws {
        let lane = BearyRevenueCatLane()
        let ticket = try XCTUnwrap(lane.request(a, sdk: sdkA))
        let intents: [BearyChargeIntent] = [.join(productID: "life"), .upgrade(ticket: ticket, from: "gift"),
                                            .upgrade(ticket: ticket, from: "life")]
        for intent in intents {
            XCTAssertNil(BearyUpgradeReminder(intent: intent, origin: ticket, lifetime: true,
                                              monthlyID: "monthly", yearlyID: "yearly"))
        }
        XCTAssertNil(BearyUpgradeReminder(intent: .upgrade(ticket: ticket, from: "yearly"),
                                          origin: ticket, lifetime: false, monthlyID: "monthly", yearlyID: "yearly"))
    }

    @MainActor private func drain(_ lane: BearyRevenueCatLane) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            lane.enqueue { done.resume() }
        }
    }
}
