import XCTest

/// 回收站恢复的切号门：restoreTapped 捕获 authEpoch，迟到结果不 toast。
/// 回收站 VC 不在无宿主测试 target，源码断言钉接线；
/// 过期判定复用 BearyAPI.isStaleAccountLoad（与 isStaleTrashRequest 同一口径）。
final class BearyTrashRestoreStaleTests: XCTestCase {
    private func restoreSource() throws -> String {
        let url = URL(fileURLWithPath: #file)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("App/BearyTrashViewControllerRestore.swift")
        return try String(contentsOf: url, encoding: .utf8)
    }

    private func compact(_ source: String) -> String {
        source.replacingOccurrences(of: "\\s+", with: "", options: .regularExpression)
    }

    func testRestoreTapCapturesAuthEpochAndStaleCompletionSkipsToast() throws {
        let source = try restoreSource()
        let tapped = try section(source, from: "func restoreTapped(", to: "func restoreDeviceOnlyLocally(")
        let compactTap = compact(tapped)
        XCTAssertTrue(compactTap.contains("letrequestAuthEpoch=BearyAPI.shared.authEpoch"))
        XCTAssertTrue(compactTap.contains("requestAuthEpoch:requestAuthEpoch"))

        let restore = try section(source, from: "func restoreDeviceOnlyLocally(", to: "func reinsertRestoredRow(")
        let compactRestore = compact(restore)
        let stale = compactRestore.range(of: "isStaleTrashRequest(requestAccountId:requestAccountId,requestAuthEpoch:requestAuthEpoch)")
        let failedToast = compactRestore.range(of: "trash.restore.failed")
        let successToast = compactRestore.range(of: "trash.restored.generic")
        XCTAssertNotNil(stale)
        XCTAssertNotNil(failedToast)
        XCTAssertNotNil(successToast)
        XCTAssertLessThan(stale!.lowerBound, failedToast!.lowerBound)
        XCTAssertLessThan(stale!.lowerBound, successToast!.lowerBound)
        XCTAssertTrue(compactRestore.contains("guardself.isStaleTrashRequest(requestAccountId:requestAccountId,requestAuthEpoch:requestAuthEpoch)==falseelse{return}"))
    }

    func testSameAccountRestoreStillAllowsToastAndAccountSwitchDoesNot() {
        // 同账号、同一 authEpoch：恢复完成仍可反馈。
        XCTAssertFalse(BearyAPI.isStaleAccountLoad(
            requestAccountId: 1, requestEpoch: 5, currentAccountId: 1, currentEpoch: 5))
        // 切到另一账号：迟到结果过期，成功/失败 toast 都不应出现。
        XCTAssertTrue(BearyAPI.isStaleAccountLoad(
            requestAccountId: 1, requestEpoch: 5, currentAccountId: 2, currentEpoch: 6))
        // A→退出→A：账号 ID 相同但 authEpoch 已变，同样过期。
        XCTAssertTrue(BearyAPI.isStaleAccountLoad(
            requestAccountId: 1, requestEpoch: 5, currentAccountId: 1, currentEpoch: 7))
    }

    private func section(_ source: String, from start: String, to end: String) throws -> String {
        let startRange = try XCTUnwrap(source.range(of: start))
        let tail = source[startRange.lowerBound...]
        let endRange = try XCTUnwrap(tail.range(of: end))
        return String(tail[..<endRange.lowerBound])
    }
}
