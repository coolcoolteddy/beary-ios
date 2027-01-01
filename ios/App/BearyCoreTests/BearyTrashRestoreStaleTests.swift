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

    /// 专家 F16-1：回收站到期通知计数走 isContentExposable，
    /// 上锁（及暗格/示例）条目不进 desired 集——通知出现与
    /// 篇数本身即泄露其存在。谓词断言 + 源码接线断言双钉。
    func testTrashExpiryDesiredExcludesLockedVaultAndSample() throws {
        func item(_ id: String, vaulted: Bool = false, locked: Bool = false) -> TrashItem {
            TrashItem(id: id, content: nil, createdAt: nil, publishAt: nil,
                      deletedAt: 1, daysLeft: nil,
                      isVaulted: vaulted, isFaceLocked: locked)
        }
        XCTAssertTrue(item("normal-1").isContentExposable)
        XCTAssertFalse(item("locked-1", locked: true).isContentExposable,
                       "locked trash item must not enter trash-expiry desired set")
        XCTAssertFalse(item("vault-1", vaulted: true).isContentExposable)
        XCTAssertFalse(item("sample-1").isContentExposable)

        let url = URL(fileURLWithPath: #file)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("App/BearyLocalNotifications.swift")
        let source = try String(contentsOf: url, encoding: .utf8)
        let expiry = try section(compact(source), from: "iflettrashItems,enabled[.trashExpiry]==true{",
                                 to: "for(fireDayKey,count)incountsByFireDay{")
        let compactExpiry = try section(expiry, from: "foritemintrashItems{",
                                        to: "countsByFireDay[fireDayKey,default:0]+=1")
        XCTAssertTrue(compactExpiry.contains("guarditem.isContentExposable,"),
                      "trash-expiry count must filter via isContentExposable")
        XCTAssertFalse(compactExpiry.contains("!item.isVaulted"),
                       "hand-written vault-only filter leaked locked items")
    }

    private func section(_ source: String, from start: String, to end: String) throws -> String {
        let startRange = try XCTUnwrap(source.range(of: start))
        let tail = source[startRange.lowerBound...]
        let endRange = try XCTUnwrap(tail.range(of: end))
        return String(tail[..<endRange.lowerBound])
    }
}


final class BearyTrashBatchExpiryTests: XCTestCase {
    private final class CenterStub {
        var generation = 0
        var authorized = true
        var cancelled = false
        var pending: Set<String> = ["unrelated"]
        var deliveries: [() -> Void] = []

        func refresh(_ ids: Set<String>) {
            generation += 1
            let ticket = generation
            let desired: Set<String> = authorized ? ids : []
            deliveries.append { [weak self] in
                guard let self else { return }
                let managed = self.pending.subtracting(["unrelated"])
                guard BearyReminderPendingDiff.removeStale(
                    pending: managed, desired: desired,
                    current: { ticket == self.generation && !self.cancelled },
                    remove: { self.pending.subtract($0) }
                ) else { return }
                self.pending.formUnion(desired)
            }
        }
    }

    private func row(_ id: String, locked: Bool = false) -> TrashItem {
        TrashItem(id: id, content: nil, createdAt: nil, publishAt: nil,
                  deletedAt: 1, daysLeft: 2, isFaceLocked: locked)
    }

    private func checkBatch(undo: Bool, partial: Bool) {
        let center = CenterStub()
        let rows = [row("one"), row("two")]
        var trash: Set<String> = undo ? [] : ["day1", "day2"]
        center.pending.formUnion(trash)
        center.refresh(["obsolete"])
        var result: Bool?
        BearyTrashExpiryBatch.run(items: rows, current: { true }, step: { item, reply in
            if partial && item.id == "two" { reply(false); return }
            let id = item.id == "one" ? "day1" : "day2"
            if undo { trash.insert(id) } else { trash.remove(id) }
            reply(true)
        }, refresh: { center.refresh(trash) }, completion: { result = $0 })
        XCTAssertEqual(result, !partial)
        XCTAssertEqual(center.generation, 2)
        center.deliveries.reversed().forEach { $0() }
        XCTAssertEqual(center.pending, trash.union(["unrelated"]))
        XCTAssertEqual(trash.count, partial ? 1 : (undo ? 2 : 0))
    }

    func testRestoreAndPurgeRemoveCommittedDays() {
        checkBatch(undo: false, partial: false)
        checkBatch(undo: false, partial: true)
    }

    func testUndoRebuildsOnlyCommittedDays() {
        checkBatch(undo: true, partial: false)
        checkBatch(undo: true, partial: true)
    }

    func testNoRefreshForPreviewLockedOrFailedWrites() {
        BearyTrashExpiryBatch.run(items: [row("dev-fake-trash-1"), row("sample-1"), row("locked", locked: true), row("failed")],
            current: { true }, step: { item, reply in reply(item.id != "failed") },
            refresh: { XCTFail() }, completion: { XCTAssertFalse($0) })
    }

    func testLateReceiptAfterScopeChangeStopsNextWriteAndRefresh() {
        var valid = true
        var reply: ((Bool) -> Void)?
        var result: Bool?
        BearyTrashExpiryBatch.run(items: [row("one"), row("two")], current: { valid },
            step: { item, callback in XCTAssertEqual(item.id, "one"); reply = callback },
            refresh: { XCTFail() }, completion: { result = $0 })
        valid = false
        reply?(true)
        XCTAssertEqual(result, false)
    }

    func testCancelledDiffAndPermissionWithdrawal() {
        let center = CenterStub()
        center.pending.insert("old")
        center.cancelled = true
        center.refresh(["new"])
        center.deliveries[0]()
        XCTAssertEqual(center.pending, ["old", "unrelated"])
        center.cancelled = false
        center.authorized = false
        center.refresh(["new"])
        center.deliveries[1]()
        XCTAssertEqual(center.pending, ["unrelated"])
    }

    func testAllThreeActionsUseSharedBatch() throws {
        let path = URL(fileURLWithPath: #file).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("App/BearyTrashBatchSelect.swift")
        let source = try String(contentsOf: path, encoding: .utf8)
        XCTAssertEqual(source.components(separatedBy: "BearyTrashExpiryBatch.run(").count - 1, 3)
        for action in ["restoreTrashItem", "deleteRestoredItem", "purgeTrashItem"] {
            XCTAssertTrue(source.contains("self." + action + "(item,"))
        }
    }
}
