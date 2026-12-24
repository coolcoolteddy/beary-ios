import XCTest

/// MCP 出口／引用搜索过滤单测（专家审计 15
/// 主要 4／6）：载荷不得含暗格／上锁／只留本机原文。
final class BearyEntryVisibilityLogicTests: XCTestCase {
    private func entry(id: String, content: String, createdAt: Int,
                       archived: Int? = nil, faceLocked: Int? = nil,
                       deviceOnly: Bool? = nil, title: String? = nil,
                       tags: [String]? = nil) -> Entry {
        var e = Entry()
        e.id = id
        e.content = content
        e.title = title
        e.tags = tags
        e.createdAt = createdAt
        e.archived = archived
        e.faceLocked = faceLocked
        e.deviceOnly = deviceOnly
        return e
    }

    func testMCPVisibleEntriesFilterSecretsAndSort() {
        let entries = [
            entry(id: "open-old", content: "open old", createdAt: 100),
            entry(id: "vault", content: "vault secret", createdAt: 500, archived: 1),
            entry(id: "locked", content: "locked secret", createdAt: 400, faceLocked: 1),
            entry(id: "device", content: "device secret", createdAt: 300, deviceOnly: true),
            entry(id: "sample-1", content: "sample text", createdAt: 200),
            entry(id: "open-new", content: "open new", createdAt: 600),
        ]
        let visible = BearyMCPEntryVisibility.visibleEntries(
            from: entries, sampleEntryIds: ["sample-1", "sample-2", "sample-3"])
        XCTAssertEqual(visible.map { $0.id ?? "" }, ["open-new", "open-old"])
        let payload = visible.map { $0.content ?? "" }.joined(separator: "\n")
        for leaked in ["vault secret", "locked secret", "device secret", "sample text"] {
            XCTAssertFalse(payload.contains(leaked), "MCP payload leaked: \(leaked)")
        }
    }

    func testMCPVisibilityFlagValuesFailClosed() {
        // 只认显式 1／true：0 与缺失按未暗格／未上锁／非只留本机计。
        let e = entry(id: "a", content: "x", createdAt: 1,
                      archived: 0, faceLocked: 0, deviceOnly: false)
        XCTAssertTrue(BearyMCPEntryVisibility.isVisible(e, sampleEntryIds: []))
    }

    func testLocalQuoteFillFromEntry() {
        var source = entry(id: "src", content: "quoted body", createdAt: 42)
        source.images = ["img1"]
        source.isPublic = false
        let quote = Quote(localEntry: source)
        XCTAssertEqual(quote?.id, "src")
        XCTAssertEqual(quote?.content, "quoted body")
        XCTAssertEqual(quote?.images, ["img1"])
        XCTAssertEqual(quote?.createdAt, 42)
        // 本地桶自引：isMine 缺失按本人计，私密篇引用门才显全文。
        XCTAssertEqual(quote?.isMine, true)
        // 暗格／上锁篇不回填，不借引用露原文。
        XCTAssertNil(Quote(localEntry: entry(id: "v", content: "vault", createdAt: 1, archived: 1)))
        XCTAssertNil(Quote(localEntry: entry(id: "l", content: "locked", createdAt: 1, faceLocked: 1)))
        // 显式非本人尊重原值。
        var other = entry(id: "o", content: "other", createdAt: 1)
        other.isMine = false
        XCTAssertEqual(Quote(localEntry: other)?.isMine, false)
    }

    func testQuoteSourceProjectionTracksCurrentLockAndAllowsLocalOnly() {
        var source = entry(id: "source", content: "private body", createdAt: 1, deviceOnly: true)
        source.images = ["private-image"]
        XCTAssertTrue(BearyQuoteSearchLogic.canPreview(source))
        XCTAssertEqual(Quote(localEntry: source)?.content, "private body")
        source.faceLocked = 1
        XCTAssertFalse(BearyQuoteSearchLogic.canPreview(source))
        XCTAssertNil(Quote(localEntry: source))
        source.faceLocked = 0
        source.archived = 1
        XCTAssertNil(Quote(localEntry: source))
        source.archived = 0
        source.placeholder = true
        XCTAssertNil(Quote(localEntry: source))
        source.placeholder = false
        XCTAssertEqual(Quote(localEntry: source)?.images, ["private-image"])
    }

    func testQuoteSearchFiltersVaultLockedAndSelf() {
        let entries = [
            entry(id: "self", content: "needle self", createdAt: 5),
            entry(id: "vault", content: "needle vault", createdAt: 4, archived: 1),
            entry(id: "locked", content: "needle locked", createdAt: 3, faceLocked: 1),
            entry(id: "hit-body", content: "a Needle here", createdAt: 2),
            entry(id: "hit-title", content: "other", createdAt: 1, title: "needle title"),
            entry(id: "hit-tag", content: "other", createdAt: 0, tags: ["needle-tag"]),
            entry(id: "miss", content: "nothing", createdAt: 0),
        ]
        let candidates = BearyQuoteSearchLogic.candidates(from: entries, excludingId: "self")
        let hits = BearyQuoteSearchLogic.hits(in: candidates, query: "needle")
        // 标题命中排前（D8），其余同档新到旧：hit-title 虽旧于
        // hit-body 仍排首位。
        XCTAssertEqual(hits.map { $0.id ?? "" }, ["hit-title", "hit-body", "hit-tag"])
        // 去音符＋显式新到旧：入参旧在前，命中仍新在前。
        let accented = [
            entry(id: "old", content: "cafe\u{301} old", createdAt: 10),
            entry(id: "new", content: "CAFE\u{301} new", createdAt: 20),
        ]
        XCTAssertEqual(
            BearyQuoteSearchLogic.hits(in: accented, query: "cafe").map { $0.id ?? "" },
            ["new", "old"])
    }

}
