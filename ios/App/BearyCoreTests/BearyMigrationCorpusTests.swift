import XCTest

/// 迁移语料测（专家审计 15 一般 11）：脱敏合成的旧版落盘形状
/// 存 Fixtures/，每大版本追加一份；断言「语料 → 当前版打开 →
/// 篇数／媒体引用不变」。新语料只加文件不改旧文件。
final class BearyMigrationCorpusTests: XCTestCase {
    private let testAccountId = 987654322

    override func setUp() {
        super.setUp()
        BearySyncTestHelpers.purgeSyncStores(accountId: testAccountId)
    }

    override func tearDown() {
        BearySyncTestHelpers.purgeSyncStores(accountId: testAccountId)
        super.tearDown()
    }

    func testLegacyEntriesCorpusOpensWithCurrentVersion() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(
            forResource: "legacy-entries-2025", withExtension: "json"))
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let entries = try decoder.decode([Entry].self, from: data)
        XCTAssertEqual(entries.map { $0.id ?? "" }, ["legacy-1", "legacy-2", "legacy-3"])
        XCTAssertEqual(entries[0].images, ["img-key-1", "img-key-2"])
        XCTAssertTrue(entries[2].isArchived)
        XCTAssertTrue(entries[2].isDeviceOnly)
        XCTAssertFalse(entries[2].isFaceLocked)

        // 当前版落盘再打开：篇数与媒体引用不变。
        XCTAssertTrue(BearyEntrySyncStore.saveDay(
            accountId: testAccountId, dayKey: "2025-01-01", entries: entries))
        let loaded = try XCTUnwrap(BearyEntrySyncStore.loadDay(
            accountId: testAccountId, dayKey: "2025-01-01"))
        XCTAssertEqual(loaded.count, 3)
        XCTAssertEqual(loaded.first { $0.id == "legacy-1" }?.images,
                       ["img-key-1", "img-key-2"])
    }
}

/// 性能基线（专家审计 15 一般 10）：只报数不卡门，写路径与
/// 引用搜索过滤各一条 measure；基线漂移靠 CI 日志对照，不设阈值。
final class BearyPerformanceBaselineTests: XCTestCase {
    private let testAccountId = 987654323

    override func tearDown() {
        BearySyncTestHelpers.purgeSyncStores(accountId: testAccountId)
        super.tearDown()
    }

    func testSaveDayBaseline() {
        let entries = (0..<200).map {
            BearySyncTestHelpers.makeEntry(
                id: "perf-\($0)", createdAtMs: 1735689600000 + $0 * 60000)
        }
        let options = XCTMeasureOptions()
        options.iterationCount = 3
        measure(options: options) {
            XCTAssertTrue(BearyEntrySyncStore.saveDay(
                accountId: testAccountId, dayKey: "2025-01-01", entries: entries))
        }
    }

    func testSearchSnippetBaseline() {
        let text = String(repeating: "diary body text with a needle inside. ", count: 200)
        let options = XCTMeasureOptions()
        options.iterationCount = 3
        measure(options: options) {
            for _ in 0..<100 {
                XCTAssertFalse(BearySearchSnippet.snippet(for: text, query: "needle").isEmpty)
            }
        }
    }
}
