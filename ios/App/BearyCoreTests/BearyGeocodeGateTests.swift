import XCTest

/// 坐标反解外发闸回归测（专家 C 组 L15-01，2026-12-25）：负缓存
/// 命中不重复请求、自动定位开关关不自动请求、点开详情单次放行。
/// 谓词在 BearyGeocodeGate（纯判定，测试 target 已编）。
final class BearyGeocodeGateTests: XCTestCase {

    private let now: TimeInterval = 1_700_000_000

    func testAutoRequestAllowedWhenSwitchOnAndNoNegativeCache() {
        XCTAssertTrue(BearyGeocodeGate.shouldRequest(
            autoLocationEnabled: true, userInitiated: false,
            negativeFailedAt: nil, now: now))
    }

    func testAutoRequestBlockedWhenSwitchOff() {
        XCTAssertFalse(BearyGeocodeGate.shouldRequest(
            autoLocationEnabled: false, userInitiated: false,
            negativeFailedAt: nil, now: now))
    }

    func testFreshNegativeCacheBlocksAutoRetry() {
        let failedAt = now - BearyGeocodeGate.negativeCacheTTL + 60
        XCTAssertFalse(BearyGeocodeGate.shouldRequest(
            autoLocationEnabled: true, userInitiated: false,
            negativeFailedAt: failedAt, now: now))
    }

    func testExpiredNegativeCacheAllowsAutoRetry() {
        let failedAt = now - BearyGeocodeGate.negativeCacheTTL - 60
        XCTAssertTrue(BearyGeocodeGate.shouldRequest(
            autoLocationEnabled: true, userInitiated: false,
            negativeFailedAt: failedAt, now: now))
    }

    func testUserInitiatedBypassesSwitchAndNegativeCache() {
        XCTAssertTrue(BearyGeocodeGate.shouldRequest(
            autoLocationEnabled: false, userInitiated: true,
            negativeFailedAt: now - 60, now: now))
    }

    func testPruneDropsExpiredAndFutureEntries() {
        let cache: [String: TimeInterval] = [
            "fresh": now - 60,
            "expired": now - BearyGeocodeGate.negativeCacheTTL - 60,
            "future": now + 60,
        ]
        XCTAssertEqual(BearyGeocodeGate.prunedNegativeCache(cache, now: now),
                       ["fresh": now - 60])
    }
}
