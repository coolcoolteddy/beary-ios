import XCTest

final class BearyChristmasActivityLogicTests: XCTestCase {
    typealias Logic = BearyChristmasActivityLogic

    func testDailyCoinOnlyFirstEntryPerDay() {
        var s = Logic.State()
        XCTAssertTrue(Logic.grantDailyCoin(state: &s, dayKey: "2026-12-24", year: 2026, month: 12, day: 24))
        XCTAssertFalse(Logic.grantDailyCoin(state: &s, dayKey: "2026-12-24", year: 2026, month: 12, day: 24))
        XCTAssertEqual(s.coins, 1)
        XCTAssertTrue(Logic.grantDailyCoin(state: &s, dayKey: "2026-12-25", year: 2026, month: 12, day: 25))
        XCTAssertEqual(s.coins, 2)
    }

    func testNoCoinOutsideWindowAndCapFive() {
        var s = Logic.State()
        XCTAssertFalse(Logic.grantDailyCoin(state: &s, dayKey: "2026-12-21", year: 2026, month: 12, day: 21))
        XCTAssertFalse(Logic.grantDailyCoin(state: &s, dayKey: "2026-12-29", year: 2026, month: 12, day: 29))
        for d in 22...26 {
            XCTAssertTrue(Logic.grantDailyCoin(state: &s, dayKey: "2026-12-\(d)", year: 2026, month: 12, day: d))
        }
        // 活动期 7 天但上限 5 币：第 6、7 天不再给。
        XCTAssertFalse(Logic.grantDailyCoin(state: &s, dayKey: "2026-12-27", year: 2026, month: 12, day: 27))
        XCTAssertFalse(Logic.grantDailyCoin(state: &s, dayKey: "2026-12-28", year: 2026, month: 12, day: 28))
        XCTAssertEqual(s.coins, 5)
        XCTAssertEqual(s.grantedDays.count, 5)
    }

    func testFourBoxesCollectAllAndFifthDuplicates() {
        var s = Logic.State()
        s.coins = 5
        let identity: ([String]) -> [String] = { $0 }
        for _ in 0..<4 {
            XCTAssertNotNil(Logic.openBox(state: &s, shuffle: identity, randomIndex: { _ in 0 }))
        }
        XCTAssertTrue(s.isCollected)
        XCTAssertEqual(s.claimableDays, 7)
        XCTAssertEqual(Logic.openBox(state: &s, shuffle: identity, randomIndex: { _ in 0 }),
                       Logic.emoteKeys[0])
        XCTAssertEqual(s.claimableDays, 8)
        XCTAssertNil(Logic.openBox(state: &s, shuffle: identity, randomIndex: { _ in 0 }))
        XCTAssertEqual(s.coins, 0)
    }

    func testOpenBoxNeedsCoin() {
        var s = Logic.State()
        XCTAssertNil(Logic.openBox(state: &s))
    }

    func testClaimDayBoundaries() {
        XCTAssertFalse(Logic.isClaimDay(year: 2026, month: 12, day: 21))
        XCTAssertTrue(Logic.isClaimDay(year: 2026, month: 12, day: 22))
        XCTAssertTrue(Logic.isClaimDay(year: 2027, month: 1, day: 4))
        XCTAssertFalse(Logic.isClaimDay(year: 2027, month: 1, day: 5))
    }

    func testEntryVisibility() {
        XCTAssertTrue(Logic.shouldShowEntry(year: 2026, month: 12, day: 22, openedCount: 0, claimed: false))
        XCTAssertTrue(Logic.shouldShowEntry(year: 2026, month: 12, day: 28, openedCount: 0, claimed: false))
        XCTAssertFalse(Logic.shouldShowEntry(year: 2026, month: 12, day: 21, openedCount: 0, claimed: false))
        // 活动后：已集齐未领保留入口至 1月4日，领过或未集齐撤下。
        XCTAssertTrue(Logic.shouldShowEntry(year: 2027, month: 1, day: 4, openedCount: 4, claimed: false))
        XCTAssertFalse(Logic.shouldShowEntry(year: 2027, month: 1, day: 5, openedCount: 4, claimed: false))
        XCTAssertFalse(Logic.shouldShowEntry(year: 2026, month: 12, day: 29, openedCount: 4, claimed: true))
        XCTAssertFalse(Logic.shouldShowEntry(year: 2026, month: 12, day: 29, openedCount: 3, claimed: false))
        // 已领取撤入口，活动期内也不挂死入口。
        XCTAssertFalse(Logic.shouldShowEntry(year: 2026, month: 12, day: 25, openedCount: 5, claimed: true))
    }
}
