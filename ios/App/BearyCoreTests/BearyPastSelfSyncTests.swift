import XCTest
import Foundation

// 留话同步 v1 单测（专家 r3 第 20 项）：纯函数合并/编解码 +
// PastSelfStore.applySyncedMessages 落盘（隔离 UserDefaults suite，
// 不碰标准域、不发网络）。
final class BearyPastSelfSyncTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suiteName = "beary.pastSelfSyncTests"

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func makeMessage(id: String = "ps_1", body: String = "see-you-next-year",
                             createdAtMs: Int = 1000, revokedAtMs: Int? = nil,
                             clientRequestId: String? = "req-1",
                             localOnly: Bool = true) -> PastSelfMessage {
        PastSelfMessage(
            id: id, originEntryId: "entry-1", chainId: "entry-1",
            authorId: 42, body: body, createdAtMs: createdAtMs,
            deliverOn: "2027-12-20", revokedAtMs: revokedAtMs,
            replyToMessageId: nil, clientRequestId: clientRequestId,
            localOnly: localOnly)
    }

    func testRecordStripsLocalFlagsAndTombstoneBody() {
        let live = BearyPastSelfSync.record(for: makeMessage())
        XCTAssertEqual(live?.deleted, 0)
        XCTAssertEqual(live?.updatedAt, 1000)
        let decodedLive = live.flatMap { BearyPastSelfSync.message(from: $0) }
        XCTAssertEqual(decodedLive?.body, "see-you-next-year")
        XCTAssertEqual(decodedLive?.localOnly, false)

        let tombstone = BearyPastSelfSync.record(
            for: makeMessage(revokedAtMs: 2000))
        XCTAssertEqual(tombstone?.deleted, 1)
        XCTAssertEqual(tombstone?.updatedAt, 2000)
        let decoded = tombstone.flatMap { BearyPastSelfSync.message(from: $0) }
        XCTAssertEqual(decoded?.body, "")
        XCTAssertEqual(decoded?.revokedAtMs, 2000)
    }

    func testMergedSetLastWriteWinsAndTombstoneWinsTie() {
        let live = BearyPastSelfSync.record(for: makeMessage())!
        let revokedSameMs = BearyPastSelfSync.record(
            for: makeMessage(createdAtMs: 1000, revokedAtMs: 1000))!
        let merged = BearyPastSelfSync.mergedSet(local: [live], remote: [revokedSameMs])
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged.first?.deleted, 1)

        let newerLive = BearyPastSelfSync.record(
            for: makeMessage(createdAtMs: 3000))!
        let mergedNewer = BearyPastSelfSync.mergedSet(
            local: [revokedSameMs], remote: [newerLive])
        XCTAssertEqual(mergedNewer.first?.deleted, 0)
        XCTAssertEqual(mergedNewer.first?.updatedAt, 3000)
    }

    func testApplyMarksEchoedDeviceSyncedKeepsServerFlags() {
        let store = PastSelfStore(userId: 42, defaults: defaults)
        let local = makeMessage()
        XCTAssertTrue(store.applySyncedMessages([local]))
        // 首次并入即回显确认，但服务器 localOnly 不清。
        var row = store.loadAll().first
        XCTAssertEqual(row?.deviceSynced, true)
        XCTAssertEqual(row?.localOnly, true)

        // 回集缺失行不删（集不是全量删除承诺）。
        XCTAssertTrue(store.applySyncedMessages([]))
        row = store.loadAll().first
        XCTAssertNotNil(row)
    }

    func testTombstoneLedgerPreventsResurrection() {
        let store = PastSelfStore(userId: 42, defaults: defaults)
        let revoked = makeMessage(revokedAtMs: 2000)
        XCTAssertTrue(store.applySyncedMessages([revoked]))
        XCTAssertEqual(store.tombstoneMessages().count, 1)

        // 离线旧活副本后到：台账墓碑恒胜，正文不复活。
        let staleLive = makeMessage()
        XCTAssertTrue(store.applySyncedMessages([staleLive]))
        let row = store.loadAll().first
        XCTAssertEqual(row?.revokedAtMs, 2000)
        XCTAssertEqual(row?.body, "")
    }

    func testClientRequestIdDedupeKeepsServerIdAndRevoke() {
        let store = PastSelfStore(userId: 42, defaults: defaults)
        let local = makeMessage(id: "ps_1", revokedAtMs: 2000)
        XCTAssertTrue(store.applySyncedMessages([local]))
        let serverCopy = makeMessage(id: "srv-9", localOnly: false)
        XCTAssertTrue(store.applySyncedMessages([serverCopy]))
        let rows = store.loadAll()
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.id, "srv-9")
        XCTAssertEqual(rows.first?.revokedAtMs, 2000)
    }

    func testCorruptStoreRejectsApply() {
        defaults.set(Data("not-json".utf8), forKey: "beary.pastSelf.v1.-1")
        let store = PastSelfStore(userId: 42, defaults: defaults)
        XCTAssertTrue(store.isStoreCorrupt)
        XCTAssertFalse(store.applySyncedMessages([makeMessage()]))
        // 原始损坏数据原样保留，不被回集覆盖。
        XCTAssertEqual(defaults.data(forKey: "beary.pastSelf.v1.-1"),
                       Data("not-json".utf8))
    }
}
