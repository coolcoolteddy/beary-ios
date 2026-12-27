import XCTest

/// 登出队列世代隔离与选歌国别序列的纯逻辑单测：旧 token 的回包
/// 不得撤掉／误记同账号新 token 的条目；CN 目录恒空不入序列；
/// 取消类错误可识别、普通失败不误判。
final class BearyLogoutSongLogicTests: XCTestCase {
    private func entry(_ userId: Int, _ token: String, attempts: Int = 0) -> BearyPendingLogout {
        BearyPendingLogout(userId: userId, token: token, enqueuedAtMs: 1, attempts: attempts)
    }

    func testEnqueueKeepsOtherTokenOfSameAccount() {
        let list = BearyLogoutQueueLogic.enqueued([entry(7, "old")], userId: 7, token: "new", nowMs: 2)
        XCTAssertEqual(list.map(\.token), ["old", "new"])
    }

    func testEnqueueSameTokenDedupesAndResetsAttempts() {
        let list = BearyLogoutQueueLogic.enqueued(
            [entry(7, "same", attempts: 3), entry(8, "other")],
            userId: 7, token: "same", nowMs: 2)
        XCTAssertEqual(list.count, 2)
        XCTAssertEqual(list.last?.token, "same")
        XCTAssertEqual(list.last?.attempts, 0)
        XCTAssertEqual(list.last?.enqueuedAtMs, 2)
    }

    func testOldTokenSuccessDoesNotRemoveNewEntry() {
        let list = BearyLogoutQueueLogic.removing(
            [entry(7, "old"), entry(7, "new")], userId: 7, token: "old")
        XCTAssertEqual(list.map(\.token), ["new"])
    }

    func testFailureOnlyBumpsMatchingToken() {
        let result = BearyLogoutQueueLogic.recordingFailure(
            [entry(7, "old", attempts: 1), entry(7, "new")], userId: 7, token: "old")
        XCTAssertEqual(result.attemptsBefore, 1)
        XCTAssertEqual(result.list.map(\.attempts), [2, 0])
    }

    func testFailureForMissingEntryReportsNil() {
        let result = BearyLogoutQueueLogic.recordingFailure(
            [entry(7, "new")], userId: 7, token: "old")
        XCTAssertNil(result.attemptsBefore)
        XCTAssertEqual(result.list.map(\.token), ["new"])
        XCTAssertEqual(result.list.map(\.attempts), [0])
    }

    func testCountriesSkipCN() {
        XCTAssertEqual(BearySongCatalogLogic.countries(region: "CN", language: "zh"),
                       ["TW", "HK", "US"])
        XCTAssertEqual(BearySongCatalogLogic.countries(region: "CN", language: "en"),
                       ["US"])
    }

    func testCountriesKeepRegionFirstAndDedupe() {
        XCTAssertEqual(BearySongCatalogLogic.countries(region: "TW", language: "zh"),
                       ["TW", "HK", "US"])
        XCTAssertEqual(BearySongCatalogLogic.countries(region: "JP", language: "ja"),
                       ["JP", "US"])
        XCTAssertEqual(BearySongCatalogLogic.countries(region: "US", language: "en"),
                       ["US"])
        XCTAssertEqual(BearySongCatalogLogic.countries(region: nil, language: "zh"),
                       ["TW", "HK", "US"])
    }

    func testCancellationRecognition() {
        XCTAssertTrue(BearySongCatalogLogic.isCancellation(CancellationError()))
        XCTAssertTrue(BearySongCatalogLogic.isCancellation(URLError(.cancelled)))
        XCTAssertFalse(BearySongCatalogLogic.isCancellation(URLError(.badServerResponse)))
    }
}
