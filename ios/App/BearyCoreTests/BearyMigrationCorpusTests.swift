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


/// Isolated, generated files only. Never touches real app media.
final class BearyLegacyMediaProofTests: XCTestCase {
    private func withFixture(_ body: (URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(root)
    }

    func testCopiesMissingAndAcceptsOnlyEqualExistingFile() throws {
        try withFixture { root in
            let source = root.appendingPathComponent("source")
            let target = root.appendingPathComponent("target")
            let payload = Data([10, 20, 30])
            try payload.write(to: source)
            XCTAssertTrue(BearyLegacyMediaProof.transfer(source, to: target, kind: .regular, phase: .prepare))
            XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
            XCTAssertFalse(BearyLegacyMediaProof.transfer(source, to: target, kind: .regular, phase: .receipt))
            XCTAssertTrue(BearyLegacyMediaProof.transfer(source, to: target, kind: .regular, phase: .publish))
            XCTAssertTrue(BearyLegacyMediaProof.transfer(source, to: target, kind: .regular, phase: .receipt))
            XCTAssertEqual(try Data(contentsOf: source), payload)
            XCTAssertEqual(try Data(contentsOf: target), payload)
            let other = Data([11, 20, 30])
            try other.write(to: target)
            XCTAssertFalse(BearyLegacyMediaProof.transfer(source, to: target, kind: .regular, phase: .prepare))
            XCTAssertFalse(BearyLegacyMediaProof.transfer(source, to: target, kind: .regular, phase: .publish))
            XCTAssertEqual(try Data(contentsOf: target), other)
            XCTAssertEqual(try Data(contentsOf: source), payload)
        }
    }

    func testPartialDirectoryNeverReceivesReceiptAndIsNotRemoved() throws {
        try withFixture { root in
            let source = root.appendingPathComponent("source")
            let target = root.appendingPathComponent("target")
            for directory in [source, target] {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
                try Data([1]).write(to: directory.appendingPathComponent("a"))
            }
            try Data([2]).write(to: source.appendingPathComponent("b"))
            XCTAssertFalse(BearyLegacyMediaProof.transfer(source, to: target, kind: .directory, phase: .prepare))
            XCTAssertFalse(BearyLegacyMediaProof.transfer(source, to: target, kind: .directory, phase: .publish))
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: target.path), ["a"])
            XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: source.path)), ["a", "b"])
            let newTarget = root.appendingPathComponent("different-target")
            XCTAssertTrue(BearyLegacyMediaProof.transfer(source, to: newTarget, kind: .directory, phase: .publish))
            XCTAssertTrue(BearyLegacyMediaProof.transfer(source, to: newTarget, kind: .directory, phase: .receipt))
        }
    }

    func testSymlinkAndUnwritableParentAreRejectedWithoutTouchingSource() throws {
        try withFixture { root in
            let source = root.appendingPathComponent("source")
            let target = root.appendingPathComponent("target")
            try Data([1]).write(to: source)
            try FileManager.default.createSymbolicLink(at: target, withDestinationURL: source)
            XCTAssertFalse(BearyLegacyMediaProof.transfer(source, to: target, kind: .regular, phase: .publish))
            XCTAssertFalse(BearyLegacyMediaProof.transfer(target, to: root.appendingPathComponent("new"),
                                                         kind: .regular, phase: .publish))
            let blocker = root.appendingPathComponent("not-a-directory")
            try Data([2]).write(to: blocker)
            XCTAssertFalse(BearyLegacyMediaProof.transfer(source, to: blocker.appendingPathComponent("x"),
                                                         kind: .regular, phase: .publish))
            XCTAssertEqual(try Data(contentsOf: source), Data([1]))
            XCTAssertEqual(try Data(contentsOf: blocker), Data([2]))
        }
    }

    func testSourceEvidenceDetectsRemovalAcrossMigrationPhases() throws {
        try withFixture { root in
            let source = root.appendingPathComponent("beary_own_media_42")
            try FileManager.default.createDirectory(at: source, withIntermediateDirectories: false)
            let item = source.appendingPathComponent("media")
            try Data([1]).write(to: item)
            let before = try XCTUnwrap(BearyLegacyMediaProof.sourceEvidence(base: root, sourceAccountId: 42,
                                                                           excludingEntryIds: []))
            try FileManager.default.removeItem(at: item)
            XCTAssertNotEqual(BearyLegacyMediaProof.sourceEvidence(base: root, sourceAccountId: 42,
                                                                  excludingEntryIds: []), before)
        }
    }
}
