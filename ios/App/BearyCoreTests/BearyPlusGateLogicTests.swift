import XCTest

/// Plus 门纯判定参数化单测（专家审计 15 主要 3／6）：登录态
/// 组装在 BearyPlusGate，本组钉三态、宽限、降档、置顶与年度门
/// 的 Plus 侧——旧替身恒免费档时这些分支一条都测不到。
final class BearyPlusGateLogicTests: XCTestCase {
    private let nowMs = 1_800_000_000_000
    private var now: Double { Double(nowMs) }
    private let dayMs: Double = 24 * 3600 * 1000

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
