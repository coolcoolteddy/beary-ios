import XCTest

final class BearyMapPrivacyTests: XCTestCase {

    private func entry(faceLocked: Int? = nil, archived: Int? = nil) throws -> Entry {
        var fields = [
            "\"id\":\"e1\"",
            "\"title\":\"secret-title\"",
            "\"content\":\"secret-body\"",
            "\"images\":[\"img-key\"]",
            "\"tags\":[\"secret-tag\"]",
            "\"location_name\":\"place\"",
            "\"created_at\":1700000000000",
        ]
        if let faceLocked = faceLocked { fields.append("\"face_locked\":\(faceLocked)") }
        if let archived = archived { fields.append("\"archived\":\(archived)") }
        let json = "{" + fields.joined(separator: ",") + "}"
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(Entry.self, from: Data(json.utf8))
    }

    func testProtectedPlacesAreContentEvenWhenWritingDayCounts() throws {
        var locked = try entry(faceLocked: 1)
        locked.locationLatitude = 0.001
        locked.locationLongitude = -0.001
        locked.locationDistrict = "synthetic"
        XCTAssertTrue(locked.isCountable)
        XCTAssertFalse(locked.isMapEligible)
        XCTAssertTrue(Entry.mapEntries(in: [locked], blockedIds: []).isEmpty)
        XCTAssertFalse(try entry(archived: 1).isMapEligible)
        XCTAssertFalse(try entry(faceLocked: 1, archived: 1).isMapEligible)
        XCTAssertFalse(try entry(faceLocked: 2).isMapEligible)
        XCTAssertFalse(try entry(archived: -1).isMapEligible)
    }

    func testCurrentRowsOnlyAndSamePlaceCounts() throws {
        let ordinary = try entry()
        var other = try entry(faceLocked: 1)
        other.id = "other"
        let visible = Entry.mapEntries(in: [ordinary, other], blockedIds: [])
        XCTAssertEqual(visible.compactMap { $0.locationName }, ["place"])
        XCTAssertEqual(visible.first?.title, "secret-title")
        other.faceLocked = 0
        XCTAssertEqual(Entry.mapEntries(in: [ordinary, other], blockedIds: []).count, 2)
        other.id = ordinary.id
        other.faceLocked = 1
        XCTAssertTrue(Entry.mapEntries(in: [ordinary, other], blockedIds: []).isEmpty)
        XCTAssertTrue(Entry.mapEntries(in: [ordinary], blockedIds: ["e1"]).isEmpty)
    }

    func testLocalFlagsAreIndependentOfMapEligibility() throws {
        var row = try entry()
        row.deviceOnly = true
        XCTAssertTrue(row.isMapEligible)
        row.deviceOnly = false
        row.localOrigin = true
        XCTAssertTrue(row.isMapEligible)
        row.placeholder = true
        XCTAssertFalse(row.isMapEligible)
        row.placeholder = false
        for id in ["sample-1", "", "  ", nil] as [String?] {
            row.id = id
            XCTAssertFalse(row.isMapEligible)
        }
    }

    func testOnlyOriginalAttemptRetiresAndRestoreStillNeedsStrictEligibility() throws {
        var attempts = DiaryMapDeleteAttempts()
        let first = attempts.begin("e1")
        let second = attempts.begin("e1")
        var rebound = attempts
        XCTAssertFalse(rebound.settle("e1", ticket: first))
        XCTAssertFalse(rebound.settle("another", ticket: second))
        let local = try entry()
        XCTAssertTrue(Entry.mapEntries(in: [local], blockedIds: rebound.excluded).isEmpty)
        XCTAssertTrue(rebound.settle("e1", ticket: second))
        XCTAssertFalse(rebound.settle("e1", ticket: second))
        XCTAssertTrue(Entry.mapEntries(in: [local], blockedIds: rebound.excluded.union(["e1"])).isEmpty)
        XCTAssertTrue(Entry.mapEntries(in: [try entry(faceLocked: 1)], blockedIds: rebound.excluded).isEmpty)
        XCTAssertTrue(Entry.mapEntries(in: [try entry(archived: 1)], blockedIds: rebound.excluded).isEmpty)
        XCTAssertEqual(Entry.mapEntries(in: [local], blockedIds: rebound.excluded).count, 1)
    }

    func testLockUnlockWithoutIntermediateScanAndSameOwnerRebind() throws {
        var locked = try entry(faceLocked: 1)
        locked.faceLockedAt = 41
        locked.updatedAt = 41
        var hold = DiaryMapDenial(locked, accountId: -1, publication: 7)
        var rebound = hold
        var local = try entry(faceLocked: 0)
        local.deviceOnly = true
        local.updatedAt = 42
        XCTAssertFalse(hold.superseded(by: local, accountId: -1, publication: 7))
        XCTAssertFalse(hold.superseded(by: local, accountId: 2, publication: 8))
        XCTAssertTrue(rebound.superseded(by: local, accountId: -1, publication: 8))
        XCTAssertTrue(rebound.matches(locked))
        XCTAssertFalse(rebound.matches(local))
        let aba = DiaryMapDenial(locked, accountId: -1, publication: 7, previous: rebound)
        XCTAssertNotEqual(hold, aba)
        locked.faceLockedAt = 43
        locked.updatedAt = 43
        var relock = DiaryMapDenial(locked, accountId: -1, publication: 9, previous: rebound)
        XCTAssertFalse(hold.matches(locked))
        XCTAssertFalse(relock.superseded(by: local, accountId: -1, publication: 10))
        local.updatedAt = 44
        XCTAssertTrue(relock.superseded(by: local, accountId: -1, publication: 10))
        XCTAssertFalse(relock.superseded(by: locked, accountId: -1, publication: 11))
    }

    func testStrictDenialRetirementRejectsAmbiguityAndPartialClears() throws {
        var both = try entry(faceLocked: 1, archived: 1)
        both.updatedAt = 10
        both.faceLockedAt = 9
        both.archivedAt = 10
        var hold = DiaryMapDenial(both, accountId: 3, publication: 1)
        var restored = try entry(faceLocked: 0, archived: 0)
        restored.localOrigin = true
        restored.updatedAt = 11
        XCTAssertTrue(hold.superseded(by: restored, accountId: 3, publication: 2))
        func rejected(_ change: (inout Entry) -> Void) {
            var copy = restored
            change(&copy)
            XCTAssertFalse(hold.superseded(by: copy, accountId: 3, publication: 2))
        }
        rejected { $0.id = "other" }
        rejected { $0.createdAt = 1 }
        rejected { $0.updatedAt = 10 }
        rejected { $0.updatedAt = nil }
        rejected { $0.faceLocked = nil }
        rejected { $0.faceLockedAt = 9 }
        rejected { $0.archived = nil }
        rejected { $0.archivedAt = 10 }
        rejected { $0.archived = 1 }
        rejected { $0.faceLocked = 1 }
        var unknown = DiaryMapDenial(both, accountId: 3, publication: nil)
        XCTAssertFalse(unknown.superseded(by: restored, accountId: 3, publication: 2))
        both.updatedAt = nil
        var incomplete = DiaryMapDenial(both, accountId: 3, publication: 1, previous: hold)
        XCTAssertFalse(incomplete.superseded(by: restored, accountId: 3, publication: 2))
    }

    func testMixedDenialsNeedBothExplicitClearsInEitherOrder() throws {
        for lockFirst in [true, false] {
            var first = try entry(faceLocked: lockFirst ? 1 : nil, archived: lockFirst ? nil : 1)
            first.updatedAt = 10
            var second = try entry(faceLocked: lockFirst ? nil : 1, archived: lockFirst ? 1 : nil)
            second.updatedAt = 11
            let initial = DiaryMapDenial(first, accountId: 3, publication: 1)
            let mixed = DiaryMapDenial(second, accountId: 3, publication: 2, previous: initial)
            var pending = mixed
            var partial = try entry(faceLocked: lockFirst ? nil : 0, archived: lockFirst ? 0 : nil)
            partial.updatedAt = 12
            XCTAssertFalse(pending.superseded(by: partial, accountId: 3, publication: 3))
            XCTAssertTrue(pending.matches(second))
            XCTAssertFalse(pending.matches(first))
            var other = try entry(faceLocked: lockFirst ? 0 : nil, archived: lockFirst ? nil : 0)
            other.updatedAt = 12
            var replay = pending
            XCTAssertFalse(replay.superseded(by: other, accountId: 3, publication: 4))
            other.updatedAt = 13
            XCTAssertFalse(replay.superseded(by: other, accountId: 3, publication: 3))
            var absent = try entry()
            absent.updatedAt = 13
            XCTAssertFalse(replay.superseded(by: absent, accountId: 3, publication: 4))
            XCTAssertTrue(pending.superseded(by: other, accountId: 3, publication: 4))
            XCTAssertTrue(pending.superseded(by: other, accountId: 3, publication: 4))
            var both = try entry(faceLocked: 0, archived: 0)
            both.updatedAt = 12
            var direct = mixed
            XCTAssertTrue(direct.superseded(by: both, accountId: 3, publication: 3))
            var again = DiaryMapDenial(second, accountId: 3, publication: 4, previous: pending)
            XCTAssertFalse(again.superseded(by: other, accountId: 3, publication: 5))
            both.updatedAt = 14
            XCTAssertTrue(again.superseded(by: both, accountId: 3, publication: 5))
            var delayed = DiaryMapDenial(first, accountId: 3, publication: 3, previous: mixed)
            XCTAssertFalse(delayed.superseded(by: partial, accountId: 3, publication: 4))
            if lockFirst { second.faceLocked = 0 } else { second.archived = 0 }
            var optimistic = DiaryMapDenial(second, accountId: 3, publication: 2, previous: initial)
            XCTAssertFalse(optimistic.superseded(by: partial, accountId: 3, publication: 3))
        }
    }

    func testHiddenProtectionIngestionAndCacheReplay() throws {
        for lockFirst in [true, false] {
            for primary in [true, false] {
                var first = try entry(faceLocked: lockFirst ? 1 : nil, archived: lockFirst ? nil : 1)
                first.updatedAt = 10
                var next = try entry(faceLocked: lockFirst ? nil : 1, archived: lockFirst ? 1 : nil)
                next.updatedAt = 11
                var ledger = ["e1": DiaryMapDenial(first, accountId: 3, publication: 1)]
                XCTAssertTrue(DiaryMapDenial.ingest([next, next], accountId: 3, publication: 2,
                                                    primary: primary, into: &ledger))
                let hidden = ledger
                XCTAssertFalse(DiaryMapDenial.ingest([first, next], accountId: 3, publication: 3,
                                                     primary: primary, into: &ledger))
                XCTAssertEqual(ledger, hidden)
                var partial = try entry(faceLocked: lockFirst ? 0 : nil, archived: lockFirst ? nil : 0)
                partial.updatedAt = 12
                var held = try XCTUnwrap(ledger["e1"])
                XCTAssertFalse(held.superseded(by: partial, accountId: 3, publication: 3))
                ledger["e1"] = held
                XCTAssertFalse(DiaryMapDenial.ingest([next, first, partial], accountId: 3, publication: 4,
                                                     primary: false, into: &ledger))
                XCTAssertEqual(ledger["e1"], held)
                var clear = try entry(faceLocked: lockFirst ? nil : 0, archived: lockFirst ? 0 : nil)
                clear.updatedAt = 13
                XCTAssertTrue(held.superseded(by: clear, accountId: 3, publication: 4))
                ledger["e1"] = held
                XCTAssertFalse(DiaryMapDenial.ingest([first, next, first], accountId: 3, publication: 5,
                                                     primary: false, into: &ledger))
                XCTAssertEqual(ledger["e1"], held)
                XCTAssertTrue(held.recognizes(first))
                XCTAssertTrue(held.recognizes(next))
                XCTAssertTrue(DiaryMapDenial.ingest([first], accountId: 3, publication: 5,
                                                    primary: true, into: &ledger))
                XCTAssertNotEqual(ledger["e1"], held)
                XCTAssertFalse(DiaryMapDenial.ingest([first], accountId: 3, publication: 5,
                                                     primary: true, into: &ledger))
                var again = try XCTUnwrap(ledger["e1"])
                clear.updatedAt = 14
                XCTAssertFalse(again.superseded(by: clear, accountId: 3, publication: 6))
            }
        }
    }

    func testAmbiguousBatchStaysHiddenWithoutHoldingOrdinaryLocal() throws {
        var local = try entry()
        local.localOrigin = true
        var ledger: [String: DiaryMapDenial] = [:]
        XCTAssertFalse(DiaryMapDenial.ingest([local], accountId: -1, publication: 1,
                                             primary: true, into: &ledger))
        XCTAssertTrue(ledger.isEmpty)
        XCTAssertTrue(local.isMapEligible)
        var lock = try entry(faceLocked: 1)
        lock.updatedAt = 10
        var archive = try entry(archived: 1)
        archive.updatedAt = 11
        var conflict = archive
        conflict.updatedAt = 10
        var unknown = lock
        unknown.updatedAt = nil
        var clear = try entry(faceLocked: 0, archived: 0)
        clear.updatedAt = 12
        let malformed = try entry(archived: 2)
        for batch in [[lock, archive, conflict], [unknown], [malformed]] {
            ledger = [:]
            XCTAssertTrue(DiaryMapDenial.ingest(batch, accountId: -1, publication: 1,
                                                primary: false, into: &ledger))
            let prior = ledger
            XCTAssertFalse(DiaryMapDenial.ingest(batch, accountId: -1, publication: 2,
                                                 primary: true, into: &ledger))
            XCTAssertEqual(prior, ledger)
            var held = try XCTUnwrap(ledger["e1"])
            XCTAssertFalse(held.superseded(by: clear, accountId: -1, publication: 3))
        }
    }
}
