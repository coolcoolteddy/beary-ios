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
