import XCTest

// 捕捉队列单测（2026-12-22 第一批 1/3）：入队／排序／删件／
// 上限与坏件跳过。队列目录注入临时目录，不碰 App Group。

final class BearyCaptureQueueTests: XCTestCase {
    private var dir: URL!

    override func setUp() {
        super.setUp()
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("capture-queue-tests-\(UUID().uuidString)",
                                    isDirectory: true)
        BearyCaptureQueue.directoryOverride = dir
    }

    override func tearDown() {
        BearyCaptureQueue.directoryOverride = nil
        try? FileManager.default.removeItem(at: dir)
        super.tearDown()
    }

    private func target(_ item: BearyCaptureItem, stale: Bool = false) -> BearyHandoffDraftTarget {
        let account = 987654313
        let session = SessionManager.shared
        return BearyHandoffDraftTarget(
            draftId: item.id, accountId: account,
            sessionGeneration: session.currentSessionGeneration &- (stale ? 1 : 0),
            authEpoch: session.currentAuthEpoch,
            purgeGeneration: BearyEntrySync.shared.purgeGeneration(forAccountId: account),
            clearEpoch: BearyCloudKitCheckpointStore.currentClearEpoch)
    }

    private func captureFixture() throws -> (BearyCaptureItem, BearyDraft) {
        let item = try XCTUnwrap(BearyCaptureQueue.enqueueText("fixture", source: "test"))
        let draft = BearyDraft(
            draftId: item.id, content: "fixture", title: nil, images: [], clientReq: item.id,
            updatedAt: 1000, weather: nil, recipientId: nil, recipientName: nil,
            recipientAvatar: nil, quoteId: nil, quoteAuthorName: nil, quoteAuthorAvatar: nil,
            quoteCreatedAt: nil, quoteContent: nil, quoteImages: [], quoteIsPublic: nil,
            quoteDeleted: false)
        return (item, draft)
    }

    func testCapturePrefillRequiresUniqueUnchangedRowAndOriginalSession() throws {
        let (item, draft) = try captureFixture()
        let scope = target(item)
        XCTAssertNotNil(scope.capturePrefill(saved: draft, rows: [draft]))
        XCTAssertNil(scope.capturePrefill(saved: draft, rows: nil))
        XCTAssertNil(scope.capturePrefill(saved: draft, rows: [draft, draft]))
        var changed = draft
        changed.content = "other"
        XCTAssertNil(scope.capturePrefill(saved: draft, rows: [changed]))
        XCTAssertNil(target(item, stale: true).capturePrefill(saved: draft, rows: [draft]))
    }

    func testFailedDraftDestinationLeavesReadablePendingBytes() throws {
        let (item, draft) = try captureFixture()
        let url = try XCTUnwrap(FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil).first { $0.pathExtension == "json" })
        let before = try Data(contentsOf: url)
        let files = BearyDraftStore.CommitFiles(destination: { nil }, voiceDirectory: nil,
            load: { [] }, version: { 0 }, committed: { XCTFail() }, localSave: { _ in XCTFail() })
        XCTAssertFalse(BearyDraftStore.save(draft, files: files))
        BearyCaptureQueue.directoryOverride = nil
        BearyCaptureQueue.directoryOverride = dir
        XCTAssertEqual(BearyCaptureQueue.pendingItems().map { $0.id }, [item.id])
        XCTAssertEqual(try Data(contentsOf: url), before)
    }

    func testTextRoundTripAndOrder() {
        let later = BearyCaptureQueue.enqueueText(
            "second", source: "test", createdAtMs: 2000)
        let earlier = BearyCaptureQueue.enqueueText(
            "  first  ", source: "test", createdAtMs: 1000)
        XCTAssertNotNil(later)
        XCTAssertNotNil(earlier)
        let pending = BearyCaptureQueue.pendingItems()
        XCTAssertEqual(pending.map { $0.text }, ["first", "second"])
        BearyCaptureQueue.remove(pending[0])
        XCTAssertEqual(BearyCaptureQueue.pendingCount(), 1)
    }

    func testEmptyTextRejected() {
        XCTAssertNil(BearyCaptureQueue.enqueueText("   ", source: "test"))
        XCTAssertEqual(BearyCaptureQueue.pendingCount(), 0)
    }

    func testOverLimitTextIsRejectedWithoutPartialQueueItem() {
        let limit = BearyCaptureQueue.maxTextCount
        let existing = BearyCaptureQueue.enqueueText("existing", source: "test")
        let atLimit = String(repeating: "\u{754C}", count: limit)
        XCTAssertNil(BearyCaptureQueue.enqueueText(atLimit + "\u{5C3E}", source: "share"))
        XCTAssertNil(BearyCaptureQueue.enqueueText(atLimit + "\u{5C3E}", source: "intent"))
        XCTAssertEqual(BearyCaptureQueue.pendingItems(), [existing].compactMap { $0 })
        let accepted = BearyCaptureQueue.enqueueText(atLimit, source: "share")
        XCTAssertEqual(accepted?.text, atLimit)
        XCTAssertEqual(BearyCaptureQueue.pendingCount(), 2)
    }

    func testURLSchemeGuard() {
        XCTAssertNil(BearyCaptureQueue.enqueueURL(
            URL(string: "file:///etc/passwd")!, title: nil, source: "test"))
        XCTAssertNotNil(BearyCaptureQueue.enqueueURL(
            URL(string: "https://example.com/a")!, title: "title",
            source: "test"))
        XCTAssertEqual(BearyCaptureQueue.pendingItems().first?.kind, .url)
    }

    func testImageRoundTrip() {
        let data = Data([0xFF, 0xD8, 0xFF, 0xE0])
        let item = BearyCaptureQueue.enqueueImage(
            data: data, fileExtension: "jpg", caption: "caption",
            source: "test")
        XCTAssertNotNil(item)
        XCTAssertEqual(BearyCaptureQueue.imageData(for: item!), data)
        BearyCaptureQueue.remove(item!)
        XCTAssertEqual(BearyCaptureQueue.pendingCount(), 0)
        XCTAssertNil(BearyCaptureQueue.imageData(for: item!))
    }

    func testBadFileSkippedNotBlocking() throws {
        try FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        try Data("not json".utf8).write(
            to: dir.appendingPathComponent("capture-bad.json"))
        XCTAssertNotNil(BearyCaptureQueue.enqueueText("ok", source: "test"))
        XCTAssertEqual(BearyCaptureQueue.pendingCount(), 1)
    }
}
