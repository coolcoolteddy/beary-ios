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


/// Synthetic disk plan tests. No user diary, backup or source is consulted.
final class BearyLegacyRetirementTests: XCTestCase {
    private let clearKey = "beary_clear_local_data_inflight"

    private func withFixture(_ body: (URL) throws -> Void) throws {
        let defaults = UserDefaults.standard
        let savedClear = defaults.object(forKey: clearKey)
        defaults.removeObject(forKey: clearKey)
        defer {
            if let savedClear { defaults.set(savedClear, forKey: clearKey) }
            else { defaults.removeObject(forKey: clearKey) }
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(root)
    }

    private func names(_ root: URL) -> Set<String>? {
        guard let listed = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return nil }
        return Set(listed.filter { $0 == "old-a" || $0 == "old-b" })
    }

    func testPartialMoveResumesOriginalPlanWithoutNewImport() throws {
        try withFixture { root in
            let oldA = root.appendingPathComponent("old-a")
            let oldB = root.appendingPathComponent("old-b")
            try Data([1]).write(to: oldA)
            try Data([2]).write(to: oldB)
            let plan = try XCTUnwrap(BearyLegacyRetirement.prepare(base: root, sourceId: 42,
                names: ["old-a", "old-b"], defaults: ["legacy": "absent"], expiryAllowed: true,
                currentNames: { self.names(root) }))
            XCTAssertFalse(BearyLegacyRetirement.finish(base: root, plan: plan,
                currentNames: { self.names(root) }, currentDefaults: { ["legacy": "absent"] }))
            let recoveredPrepared = try XCTUnwrap(BearyLegacyRetirement.load(base: root, sourceId: 42))
            XCTAssertFalse(recoveredPrepared.importStarted)
            let started = try XCTUnwrap(BearyLegacyRetirement.beginImport(base: root, plan: recoveredPrepared,
                currentNames: { self.names(root) }, currentDefaults: { ["legacy": "absent"] }))
            XCTAssertTrue(started.importStarted)
            XCTAssertNil(BearyLegacyRetirement.beginImport(base: root, plan: started,
                currentNames: { self.names(root) }, currentDefaults: { ["legacy": "absent"] }))
            XCTAssertFalse(started.admittedForRetirement)
            XCTAssertFalse(BearyLegacyRetirement.finish(base: root, plan: started,
                currentNames: { self.names(root) }, currentDefaults: { ["legacy": "absent"] }))
            let admitted = try XCTUnwrap(BearyLegacyRetirement.admitVerifiedImport(base: root, plan: started,
                currentNames: { self.names(root) }, currentDefaults: { ["legacy": "absent"] }))
            var moves = 0
            XCTAssertFalse(BearyLegacyRetirement.finish(base: root, plan: admitted,
                currentNames: { self.names(root) }, currentDefaults: { ["legacy": "absent"] }, move: { source, target in
                    moves += 1
                    return moves == 1 && BearyLegacyRetirement.exclusiveMove(source, target)
                }))
            XCTAssertEqual(moves, 2)
            XCTAssertEqual(self.names(root), Set(["old-b"]))
            let backup = root.appendingPathComponent(admitted.backupName)
            XCTAssertEqual(try Data(contentsOf: backup.appendingPathComponent("old-a")), Data([1]))
            XCTAssertEqual(try Data(contentsOf: oldB), Data([2]))
            let reopened = try XCTUnwrap(BearyLegacyRetirement.load(base: root, sourceId: 42))
            XCTAssertNil(reopened.completedAtMs)
            XCTAssertTrue(BearyLegacyRetirement.finish(base: root, plan: reopened,
                currentNames: { self.names(root) }, currentDefaults: { ["legacy": "absent"] }))
            let completed = try XCTUnwrap(BearyLegacyRetirement.load(base: root, sourceId: 42))
            XCTAssertNotNil(completed.completedAtMs)
            XCTAssertTrue(BearyLegacyRetirement.backupMatches(base: root, plan: completed))
            XCTAssertEqual(self.names(root), Set<String>())
            XCTAssertTrue(BearyLegacyRetirement.canExpire(base: root, plan: completed,
                cutoffMs: Int64(Date.nowMs) + 1000, currentNames: { self.names(root) },
                currentDefaults: { ["legacy": "absent"] }))
        }
    }

    func testCollisionAndChangedSourceRetainBothWithoutCompletion() throws {
        try withFixture { root in
            let old = root.appendingPathComponent("old-a")
            try Data([1]).write(to: old)
            let plan = try XCTUnwrap(BearyLegacyRetirement.prepare(base: root, sourceId: 42,
                names: ["old-a"], defaults: [:], expiryAllowed: true, currentNames: { self.names(root) }))
            try Data([2]).write(to: old)
            XCTAssertNil(BearyLegacyRetirement.beginImport(base: root, plan: plan,
                currentNames: { self.names(root) }, currentDefaults: { [:] }))
            XCTAssertEqual(try Data(contentsOf: old), Data([2]))
            // Different batch with actual original admission, then a colliding backup.
            let next = try XCTUnwrap(BearyLegacyRetirement.prepare(base: root, sourceId: 43,
                names: ["old-a"], defaults: [:], expiryAllowed: false, currentNames: { self.names(root) }))
            let started = try XCTUnwrap(BearyLegacyRetirement.beginImport(base: root, plan: next,
                currentNames: { self.names(root) }, currentDefaults: { [:] }))
            let admitted = try XCTUnwrap(BearyLegacyRetirement.admitVerifiedImport(base: root, plan: started,
                currentNames: { self.names(root) }, currentDefaults: { [:] }))
            let backup = root.appendingPathComponent(admitted.backupName)
            try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: false)
            let collision = backup.appendingPathComponent("old-a")
            try Data([3]).write(to: collision)
            XCTAssertFalse(BearyLegacyRetirement.finish(base: root, plan: admitted,
                currentNames: { self.names(root) }, currentDefaults: { [:] }))
            XCTAssertEqual(try Data(contentsOf: old), Data([2]))
            XCTAssertEqual(try Data(contentsOf: collision), Data([3]))
            XCTAssertNil(BearyLegacyRetirement.load(base: root, sourceId: 43)?.completedAtMs)
        }
    }

    func testClearMarkerUnknownLegacyAndUnprovenSemanticsNeverExpire() throws {
        try withFixture { root in
            let old = root.appendingPathComponent("old-a")
            try Data([1]).write(to: old)
            let plan = try XCTUnwrap(BearyLegacyRetirement.prepare(base: root, sourceId: 42,
                names: ["old-a"], defaults: [:], expiryAllowed: false, currentNames: { self.names(root) }))
            let started = try XCTUnwrap(BearyLegacyRetirement.beginImport(base: root, plan: plan,
                currentNames: { self.names(root) }, currentDefaults: { [:] }))
            let admitted = try XCTUnwrap(BearyLegacyRetirement.admitVerifiedImport(base: root, plan: started,
                currentNames: { self.names(root) }, currentDefaults: { [:] }))
            UserDefaults.standard.set(true, forKey: clearKey)
            XCTAssertFalse(BearyLegacyRetirement.finish(base: root, plan: admitted,
                currentNames: { self.names(root) }, currentDefaults: { [:] }))
            XCTAssertTrue(FileManager.default.fileExists(atPath: old.path))
            UserDefaults.standard.removeObject(forKey: clearKey)
            XCTAssertTrue(BearyLegacyRetirement.finish(base: root, plan: admitted,
                currentNames: { self.names(root) }, currentDefaults: { [:] }))
            let completed = try XCTUnwrap(BearyLegacyRetirement.load(base: root, sourceId: 42))
            XCTAssertFalse(BearyLegacyRetirement.canExpire(base: root, plan: completed,
                cutoffMs: Int64(Date.nowMs) + 1000, currentNames: { self.names(root) }, currentDefaults: { [:] }))
            XCTAssertNil(BearyLegacyRetirement.load(base: root, sourceId: 999))
        }
    }

    func testCompletedReceiptRejectsReappearingSourceAndOldDefaultsChange() throws {
        try withFixture { root in
            let old = root.appendingPathComponent("old-a")
            try Data([1]).write(to: old)
            let plan = try XCTUnwrap(BearyLegacyRetirement.prepare(base: root, sourceId: 42,
                names: ["old-a"], defaults: ["old": "hash-a"], expiryAllowed: true, currentNames: { self.names(root) }))
            let started = try XCTUnwrap(BearyLegacyRetirement.beginImport(base: root, plan: plan,
                currentNames: { self.names(root) }, currentDefaults: { ["old": "hash-a"] }))
            let admitted = try XCTUnwrap(BearyLegacyRetirement.admitVerifiedImport(base: root, plan: started,
                currentNames: { self.names(root) }, currentDefaults: { ["old": "hash-a"] }))
            XCTAssertTrue(BearyLegacyRetirement.finish(base: root, plan: admitted,
                currentNames: { self.names(root) }, currentDefaults: { ["old": "hash-a"] }))
            let completed = try XCTUnwrap(BearyLegacyRetirement.load(base: root, sourceId: 42))
            XCTAssertFalse(BearyLegacyRetirement.finish(base: root, plan: completed,
                currentNames: { self.names(root) }, currentDefaults: { ["old": "hash-b"] }))
            try Data([2]).write(to: old)
            XCTAssertFalse(BearyLegacyRetirement.finish(base: root, plan: completed,
                currentNames: { self.names(root) }, currentDefaults: { ["old": "hash-a"] }))
            XCTAssertEqual(try Data(contentsOf: old), Data([2]))
        }
    }

    func testProductionDiscoveryIncludesUnknownPositiveControlLedgers() throws {
        let suiteName = "synthetic-legacy-retirement-" + UUID().uuidString
        let isolated = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { isolated.removePersistentDomain(forName: suiteName) }
        isolated.set(["synthetic": "marker"], forKey: "beary.tombstone.pending.43")
        isolated.set(["synthetic": "marker"], forKey: "beary.tombstone.pending.-1")
        isolated.set([String: Int](), forKey: "beary.v2.bookmarks.44")
        let names = ["beary_book_sync_41.json", "beary_draft_sync_42.json",
                     "beary_draft_sync_-1.json", "beary_own_media_44", "beary_entry_sync_-1"]
        let keys = Array(isolated.dictionaryRepresentation().keys)
        XCTAssertEqual(BearyEntrySyncStore.discoveredLegacyAccountIds(fileNames: names, defaultKeys: keys),
                       [41, 42, 43, 44])
        XCTAssertEqual(BearyEntrySyncStore.unresolvedLegacyControlIds(fileNames: names, defaultKeys: keys),
                       Set([41, 42, 43]))
        XCTAssertNil(BearyEntrySyncStore.discoveredLegacyAccountIds(
            fileNames: ["beary_single_bucket_legacy_backup_unknown"], defaultKeys: []))
    }

    func testMediaWithDefaultsOrExcludedSampleHasNoExpiryPermission() throws {
        try withFixture { root in
            let source = root.appendingPathComponent("beary_entry_attachments_42")
            let sampleId = try XCTUnwrap(Entry.sampleEntryIds.first)
            let sample = source.appendingPathComponent(sampleId)
            try FileManager.default.createDirectory(at: sample, withIntermediateDirectories: true)
            try Data([9]).write(to: sample.appendingPathComponent("synthetic"))
            let samplePlan = try XCTUnwrap(BearyLegacyRetirement.prepare(base: root, sourceId: 42,
                names: [source.lastPathComponent], defaults: ["legacy": "absent"], expiryAllowed: true,
                currentNames: { Set([source.lastPathComponent]) }))
            XCTAssertFalse(samplePlan.expiryAllowed)
            let ordinary = root.appendingPathComponent("beary_own_media_43")
            try Data([1]).write(to: ordinary)
            let defaultsPlan = try XCTUnwrap(BearyLegacyRetirement.prepare(base: root, sourceId: 43,
                names: [ordinary.lastPathComponent], defaults: ["bookmarks": "sha256:synthetic"],
                expiryAllowed: true, currentNames: { Set([ordinary.lastPathComponent]) }))
            XCTAssertFalse(defaultsPlan.expiryAllowed)
        }
    }

}
