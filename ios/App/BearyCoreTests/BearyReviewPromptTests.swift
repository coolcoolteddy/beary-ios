import XCTest

// ===== 系统评分弹窗计数（第四批第 11 条）=====
// 只测本地计数与资格判定（注入独立 UserDefaults suite 与固定日期）；
// requestReview 本身是系统弹窗，不在此测，由真机验。
// BearyReviewPrompt.swift 直接编入测试 target（与 BearyGuestPublishPolicy
// 等同款），不依赖宿主 App。

final class BearyReviewPromptTests: XCTestCase {

    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        suiteName = "beary.reviewPrompt.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    private func day(_ offset: Int) -> Date {
        let base = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 12))!
        return Calendar.current.date(byAdding: .day, value: offset, to: base)!
    }

    func testTenSameDayNotEligible() {
        for _ in 0..<10 {
            BearyReviewPrompt.recordNewEntrySaved(defaults: defaults, now: day(0))
        }
        XCTAssertFalse(BearyReviewPrompt.isEligible(defaults: defaults))
    }

    func testTenthOnSecondDayEligible() {
        for _ in 0..<9 {
            BearyReviewPrompt.recordNewEntrySaved(defaults: defaults, now: day(0))
        }
        BearyReviewPrompt.recordNewEntrySaved(defaults: defaults, now: day(1))
        // 第 10 篇落在第二天：满 10 且跨 2 天，达标。
        XCTAssertTrue(BearyReviewPrompt.isEligible(defaults: defaults))
    }

    func testTenThenNextDayEligible() {
        for _ in 0..<10 {
            BearyReviewPrompt.recordNewEntrySaved(defaults: defaults, now: day(0))
        }
        XCTAssertFalse(BearyReviewPrompt.isEligible(defaults: defaults))
        BearyReviewPrompt.recordNewEntrySaved(defaults: defaults, now: day(2))
        XCTAssertTrue(BearyReviewPrompt.isEligible(defaults: defaults))
    }

    func testClockRollbackNotSecondDay() {
        for _ in 0..<10 {
            BearyReviewPrompt.recordNewEntrySaved(defaults: defaults, now: day(1))
        }
        BearyReviewPrompt.recordNewEntrySaved(defaults: defaults, now: day(0))
        XCTAssertFalse(BearyReviewPrompt.isEligible(defaults: defaults))
    }

    func testRequestedStopsCountingAndEligibility() {
        for _ in 0..<10 {
            BearyReviewPrompt.recordNewEntrySaved(defaults: defaults, now: day(0))
        }
        BearyReviewPrompt.recordNewEntrySaved(defaults: defaults, now: day(1))
        XCTAssertTrue(BearyReviewPrompt.isEligible(defaults: defaults))
        defaults.set(true, forKey: "beary.reviewPrompt.requested")
        XCTAssertFalse(BearyReviewPrompt.isEligible(defaults: defaults))
        let countBefore = defaults.integer(forKey: "beary.reviewPrompt.newEntryCount")
        BearyReviewPrompt.recordNewEntrySaved(defaults: defaults, now: day(2))
        XCTAssertEqual(defaults.integer(forKey: "beary.reviewPrompt.newEntryCount"), countBefore)
    }
}
