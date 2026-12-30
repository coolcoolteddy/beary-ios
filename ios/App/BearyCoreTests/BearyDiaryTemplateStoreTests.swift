import XCTest

// ===== 日记模板存储核单测 =====
//
// 覆盖 BearyDiaryTemplateStore 的磁盘行为（纯本地，不走服务端）：
//   - 存模板／改名／删模板 round-trip；
//   - 空名字／空正文拒绝；
//   - 预置 5 套齐全（名与结构非空、id 不重复）；
//   - 副行取正文前 3 个非空行。
//
// 测试桶用固定大号测试账号，setUp / tearDown 各清一次，不碰真实账号桶。

final class BearyDiaryTemplateStoreTests: XCTestCase {
    private let testAccountId = 987654321

    override func setUp() {
        super.setUp()
        purgeTemplatesFile()
    }

    override func tearDown() {
        purgeTemplatesFile()
        super.tearDown()
    }

    private func purgeTemplatesFile() {
        for accountId in [testAccountId, -1] {
            if let url = BearyDiaryTemplateStore.fileURL(accountId: accountId) {
                try? FileManager.default.removeItem(at: url)
                try? FileManager.default.removeItem(at: BearyAuxStoreGuard.lastGoodURL(for: url))
                let dir = url.deletingLastPathComponent()
                for name in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
                where name.hasPrefix(url.lastPathComponent + ".corrupt-") {
                    try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
                }
            }
        }
    }

    // MARK: - 存／改名／删

    func testRestoreUsesSyncDeletionTieBreakAndKeepsWinningVersionOnReplay() throws {
        typealias Store = BearyDiaryTemplateStore
        let account = testAccountId
        var state = Store.State()
        state.tombstones = [.init(id: "gone", deletedAt: 200), .init(id: "gone", deletedAt: 120)]
        XCTAssertTrue(Store.saveState(accountId: account, state: state))
        let url = try XCTUnwrap(Store.fileURL(accountId: account))
        let before = try Data(contentsOf: url)
        func row(_ time: Double) -> BearyDiaryTemplate {
            BearyDiaryTemplate(id: "gone", name: "fixture", body: "restored", createdAt: 100, updatedAt: time)
        }
        for time in [150.0, 200, 200.0009] {
            let result = BearyBackupPackage.restoreTemplates([row(time)], accountId: account, shouldContinue: { true })
            XCTAssertEqual(result.saved, 0)
            XCTAssertEqual(result.failed, 0)
            XCTAssertTrue(Store.loadTemplates(accountId: account).isEmpty)
            XCTAssertEqual(try Data(contentsOf: url), before)
        }
        let newer = row(201)
        let result = BearyBackupPackage.restoreTemplates([newer], accountId: account, shouldContinue: { true })
        XCTAssertEqual(result.saved, 1)
        XCTAssertEqual(result.failed, 0)
        XCTAssertEqual(Store.loadTemplates(accountId: account), [newer])
        let installed = try Data(contentsOf: url)
        let replay = BearyBackupPackage.restoreTemplates([row(150), newer], accountId: account, shouldContinue: { true })
        XCTAssertEqual(replay.saved, 0)
        XCTAssertEqual(try Data(contentsOf: url), installed)
        XCTAssertEqual(Store.loadStateStrict(accountId: account)?.tombstones, state.tombstones)
    }

    func testRestoreRejectsUnknownDeletionAndExpiredAdmission() throws {
        typealias Store = BearyDiaryTemplateStore
        let account = testAccountId
        let row = BearyDiaryTemplate(id: "gone", name: "fixture", body: "restore", createdAt: 300)
        var state = Store.State()
        let url = try XCTUnwrap(Store.fileURL(accountId: account))
        for time in [0.0, -1, 1e18] {
            state.tombstones = [.init(id: row.id, deletedAt: time)]
            XCTAssertTrue(Store.saveState(accountId: account, state: state))
            let before = try Data(contentsOf: url)
            let result = BearyBackupPackage.restoreTemplates([row], accountId: account, shouldContinue: { true })
            XCTAssertEqual(result.failed, 1)
            XCTAssertEqual(result.saved, 0)
            XCTAssertEqual(try Data(contentsOf: url), before)
        }
        state.tombstones = []
        XCTAssertTrue(Store.saveState(accountId: account, state: state))
        let before = try Data(contentsOf: url)
        // Reject at locked load, before save, inside the writer, and immediately before install.
        for limit in 0...3 {
            var checks = 0
            let result = BearyBackupPackage.restoreTemplates([row], accountId: account) {
                checks += 1
                return checks <= limit
            }
            XCTAssertEqual(checks, limit + 1)
            XCTAssertEqual(result.saved, 0)
            XCTAssertEqual(try Data(contentsOf: url), before)
        }
    }

    func testRestoreNeverPromotesInvalidTemplateTimeOverLocalBody() throws {
        typealias Store = BearyDiaryTemplateStore
        let local = BearyDiaryTemplate(id: "same", name: "local", body: "keep", createdAt: 100, updatedAt: 200)
        var state = Store.State()
        state.templates = [local]
        XCTAssertTrue(Store.saveState(accountId: testAccountId, state: state))
        let url = try XCTUnwrap(Store.fileURL(accountId: testAccountId))
        let before = try Data(contentsOf: url)
        for created in [0.0, -1, .infinity, .nan] {
            let stale = BearyDiaryTemplate(id: local.id, name: "backup", body: "old", createdAt: created, updatedAt: 50)
            let result = BearyBackupPackage.restoreTemplates([stale], accountId: testAccountId, shouldContinue: { true })
            XCTAssertEqual(result.saved, 0)
            XCTAssertEqual(result.failed, 1)
            XCTAssertEqual(try Data(contentsOf: url), before)
        }
    }

    func testUndatedTemplateMayOnlyUseClockWithoutACompetingVersion() throws {
        typealias Store = BearyDiaryTemplateStore
        var state = Store.State()
        state.tombstones = [.init(id: "deleted", deletedAt: 100)]
        XCTAssertTrue(Store.saveState(accountId: testAccountId, state: state))
        func undated(_ id: String) -> BearyDiaryTemplate {
            BearyDiaryTemplate(id: id, name: "fixture", body: "legacy", createdAt: 0)
        }
        let rows = [undated("deleted"), undated("duplicate"), undated("duplicate"), undated("new")]
        let result = BearyBackupPackage.restoreTemplates(rows, accountId: testAccountId, shouldContinue: { true })
        XCTAssertEqual(result.failed, 2)
        XCTAssertEqual(result.saved, 1)
        let saved = try XCTUnwrap(Store.loadStateStrict(accountId: testAccountId))
        XCTAssertEqual(saved.templates.map { $0.id }, ["new"])
        XCTAssertGreaterThan(try XCTUnwrap(saved.templates.first?.createdAt), 0)
        XCTAssertEqual(saved.tombstones, state.tombstones)
    }

    func testTemplateRestoreMixedBatchAndReplay() throws {
        typealias Store = BearyDiaryTemplateStore
        var state = Store.State()
        let local = BearyDiaryTemplate(id: "same", name: "local", body: "keep", createdAt: 100, updatedAt: 200)
        state.templates = [local]
        XCTAssertTrue(Store.saveState(accountId: testAccountId, state: state))
        var stale = local
        stale.createdAt = 0
        stale.updatedAt = 0
        stale.body = "stale"
        var newer = local
        newer.updatedAt = 300
        newer.body = "new"
        let added = BearyDiaryTemplate(id: "second", name: " new ", body: " body ", createdAt: 400)
        let mixed = BearyBackupPackage.restoreTemplates([stale, added], accountId: testAccountId, shouldContinue: { true })
        XCTAssertEqual(mixed.failed, 1)
        XCTAssertEqual(mixed.saved, 1)
        let saved = try XCTUnwrap(Store.loadStateStrict(accountId: testAccountId))
        XCTAssertEqual(saved.templates.first, local)
        XCTAssertEqual(saved.templates.last?.body, "body")
        XCTAssertEqual(BearyBackupPackage.restoreTemplates([newer], accountId: testAccountId, shouldContinue: { true }).saved, 1)
        XCTAssertEqual(BearyBackupPackage.restoreTemplates([newer, added], accountId: testAccountId, shouldContinue: { true }).saved, 0)
        XCTAssertEqual(Store.loadStateStrict(accountId: testAccountId)?.templates.first, newer)
    }

    func testSaveTemplateRoundTrip() throws {
        let template = try XCTUnwrap(BearyDiaryTemplateStore.saveTemplate(accountId: testAccountId, name: "Morning", body: "Today\n\nMood"))
        XCTAssertEqual(template.name, "Morning")
        XCTAssertEqual(template.body, "Today\n\nMood")
        let loaded = BearyDiaryTemplateStore.loadTemplates(accountId: testAccountId)
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded.first?.id, template.id)
    }

    func testSaveTemplateRejectsBlankNameOrBody() {
        XCTAssertNil(BearyDiaryTemplateStore.saveTemplate(accountId: testAccountId, name: "   ", body: "Today"))
        XCTAssertNil(BearyDiaryTemplateStore.saveTemplate(accountId: testAccountId, name: "Morning", body: "   "))
        XCTAssertEqual(BearyDiaryTemplateStore.loadTemplates(accountId: testAccountId).count, 0)
    }

    func testRenameTemplateUpdatesName() throws {
        let template = try XCTUnwrap(BearyDiaryTemplateStore.saveTemplate(accountId: testAccountId, name: "Morning", body: "Today"))
        XCTAssertTrue(BearyDiaryTemplateStore.renameTemplate(accountId: testAccountId, templateId: template.id, name: "Evening"))
        XCTAssertEqual(BearyDiaryTemplateStore.loadTemplates(accountId: testAccountId).first?.name, "Evening")
    }

    func testRenameTemplateRejectsBlankNameAndUnknownTemplate() throws {
        let template = try XCTUnwrap(BearyDiaryTemplateStore.saveTemplate(accountId: testAccountId, name: "Morning", body: "Today"))
        XCTAssertFalse(BearyDiaryTemplateStore.renameTemplate(accountId: testAccountId, templateId: template.id, name: "  "))
        XCTAssertFalse(BearyDiaryTemplateStore.renameTemplate(accountId: testAccountId, templateId: "missing", name: "Evening"))
        XCTAssertEqual(BearyDiaryTemplateStore.loadTemplates(accountId: testAccountId).first?.name, "Morning")
    }

    func testDeleteTemplateRemovesOnlyThatTemplate() throws {
        let first = try XCTUnwrap(BearyDiaryTemplateStore.saveTemplate(accountId: testAccountId, name: "Morning", body: "Today"))
        let second = try XCTUnwrap(BearyDiaryTemplateStore.saveTemplate(accountId: testAccountId, name: "Evening", body: "Tonight"))
        XCTAssertFalse(BearyDiaryTemplateStore.deleteTemplate(accountId: testAccountId, templateId: "missing"))
        XCTAssertTrue(BearyDiaryTemplateStore.deleteTemplate(accountId: testAccountId, templateId: first.id))
        let loaded = BearyDiaryTemplateStore.loadTemplates(accountId: testAccountId)
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded.first?.id, second.id)
    }

    // MARK: - 预置与副行

    func testPresetsAreSixWithNonEmptyNameAndBody() {
        let presets = BearyDiaryTemplateStore.presets
        XCTAssertEqual(presets.count, 6)
        XCTAssertEqual(Set(presets.map { $0.id }).count, 6)
        for preset in presets {
            XCTAssertFalse(preset.name.isEmpty)
            XCTAssertFalse(preset.body.isEmpty)
        }
    }

    func testPreviewSubtitleJoinsFirstThreeNonEmptyLines() {
        let template = BearyDiaryTemplate(id: "t", name: "N", body: "One\n\nTwo\nThree\nFour", createdAt: 0)
        XCTAssertEqual(BearyDiaryTemplateStore.previewSubtitle(for: template), "One · Two · Three")
        let single = BearyDiaryTemplate(id: "t", name: "N", body: "Only", createdAt: 0)
        XCTAssertEqual(BearyDiaryTemplateStore.previewSubtitle(for: single), "Only")
    }

    // MARK: - 游客模板并入

    func testMergeLegacyTemplatesUnionAndConflictCopy() throws {
        let shared = BearyDiaryTemplate(
            id: "shared", name: "Shared", body: "local body",
            createdAt: 1000, updatedAt: 1000)
        XCTAssertTrue(BearyDiaryTemplateStore.saveState(
            accountId: -1, state: .init(templates: [shared])))
        var legacyShared = shared
        legacyShared.body = "legacy newer body"
        legacyShared.updatedAt = 2000
        let legacyOnly = BearyDiaryTemplate(
            id: "legacy-only", name: "Legacy", body: "legacy body",
            createdAt: 1500, updatedAt: 1500)
        let legacyURL = try XCTUnwrap(BearyDiaryTemplateStore.legacyFileURL(accountId: testAccountId))
        defer { try? FileManager.default.removeItem(at: legacyURL) }
        let data = try JSONEncoder().encode(
            BearyDiaryTemplateStore.State(templates: [legacyShared, legacyOnly]))
        try data.write(to: legacyURL, options: .atomic)

        XCTAssertTrue(BearyDiaryTemplateStore.mergeLegacyTemplates(from: testAccountId))
        let loaded = BearyDiaryTemplateStore.loadTemplates(accountId: -1)
        XCTAssertEqual(loaded.count, 3)
        XCTAssertEqual(loaded.first(where: { $0.id == "shared" })?.body, "legacy newer body")
        XCTAssertTrue(loaded.contains(where: { $0.body == "local body" && $0.id != "shared" }))
        XCTAssertTrue(loaded.contains(where: { $0.id == "legacy-only" }))
        // 源不删（留存由迁移引擎改名）；整桶重试重复并入幂等，
        // 输家副本已在目标里不再增生。
        XCTAssertTrue(BearyDiaryTemplateStore.mergeLegacyTemplates(from: testAccountId))
        XCTAssertEqual(BearyDiaryTemplateStore.loadTemplates(accountId: -1).count, 3)
        XCTAssertTrue(FileManager.default.fileExists(atPath: legacyURL.path))
    }


    // MARK: - 损坏止血

    func testCorruptTemplatesFileAbortsSaveAndQuarantinesOriginal() throws {
        let url = try XCTUnwrap(BearyDiaryTemplateStore.fileURL(accountId: testAccountId))
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let corrupt = Data("{not-json".utf8)
        try corrupt.write(to: url)
        XCTAssertNil(BearyDiaryTemplateStore.saveTemplate(
            accountId: testAccountId, name: "Morning", body: "Today"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        let dir = url.deletingLastPathComponent()
        let quarantined = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
            .filter { $0.hasPrefix(url.lastPathComponent + ".corrupt-") }
        XCTAssertEqual(quarantined.count, 1)
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent(quarantined[0])), corrupt)
    }

    // 摆设审计第 9 条：删除记墓碑、合并集墓碑胜同毫秒活
    // 记录、回集落盘后模板消失墓碑保留。
    func testTemplateTombstoneSyncMerge() throws {
        let template = try XCTUnwrap(BearyDiaryTemplateStore.saveTemplate(
            accountId: testAccountId, name: "Morning", body: "Today"))
        XCTAssertTrue(BearyDiaryTemplateStore.deleteTemplate(
            accountId: testAccountId, templateId: template.id))
        let state = BearyDiaryTemplateStore.loadState(accountId: testAccountId)
        XCTAssertTrue(state.templates.isEmpty)
        XCTAssertEqual(state.tombstones.map { $0.id }, [template.id])

        let live = try XCTUnwrap(BearyTemplateSync.record(for: template))
        let tombstone = try XCTUnwrap(BearyTemplateSync.record(forTombstone:
            .init(id: template.id, deletedAt: template.updatedAt)))
        let merged = BearyTemplateSync.mergedSet(
            local: [live], remote: [tombstone])
        XCTAssertEqual(merged.first?.deleted, 1)
    }

    func testMalformedHigherTemplateCannotEraseDurableGoodVersion() throws {
        let template = try XCTUnwrap(BearyDiaryTemplateStore.saveTemplate(
            accountId: testAccountId, name: "Morning", body: "Today"))
        let live = try XCTUnwrap(BearyTemplateSync.record(for: template))
        var bad = live
        bad.updatedAt += 100
        bad.payload = "{broken"
        var forgedDeletion = live
        forgedDeletion.deleted = 1
        var mismatchedStamp = live
        mismatchedStamp.updatedAt += 100
        var invalidFlag = live
        invalidFlag.deleted = 2
        for malformed in [bad, forgedDeletion, mismatchedStamp, invalidFlag] {
            XCTAssertEqual(BearyTemplateSync.mergedSet(local: [live], remote: [malformed]), [live])
            XCTAssertFalse(BearyTemplateSync.shared.applyExchangeResult([malformed],
                accountId: testAccountId, isCurrent: { true }))
            XCTAssertEqual(BearyDiaryTemplateStore.loadTemplates(accountId: testAccountId), [template])
        }
        var changed = template
        changed.name = "Evening"
        changed.updatedAt += 1
        let valid = try XCTUnwrap(BearyTemplateSync.record(for: changed))
        // Apply valid data, but do not acknowledge the malformed exchange.
        XCTAssertFalse(BearyTemplateSync.shared.applyExchangeResult([bad, valid],
            accountId: testAccountId, isCurrent: { true }))
        XCTAssertEqual(BearyDiaryTemplateStore.loadTemplates(accountId: testAccountId), [changed])
    }

    func testTemplateTombstoneVersionAndOwnerFences() throws {
        let template = try XCTUnwrap(BearyDiaryTemplateStore.saveTemplate(
            accountId: testAccountId, name: "Morning", body: "Today"))
        let marker = try XCTUnwrap(BearyTemplateSync.record(forTombstone:
            .init(id: template.id, deletedAt: template.updatedAt + 1)))
        XCTAssertFalse(BearyTemplateSync.shared.applyExchangeResult([marker],
            accountId: testAccountId, isCurrent: { false }))
        XCTAssertEqual(BearyDiaryTemplateStore.loadTemplates(accountId: testAccountId), [template])
        XCTAssertTrue(BearyTemplateSync.shared.applyExchangeResult([marker],
            accountId: testAccountId, isCurrent: { true }))
        XCTAssertTrue(BearyDiaryTemplateStore.loadTemplates(accountId: testAccountId).isEmpty)
        let live = try XCTUnwrap(BearyTemplateSync.record(for: template))
        XCTAssertTrue(BearyTemplateSync.shared.applyExchangeResult([live],
            accountId: testAccountId, isCurrent: { true }))
        XCTAssertEqual(BearyTemplateSync.shared.localSnapshot(accountId: testAccountId), [marker])
    }

    func testMigratedDualTemplateAndTombstoneAreNormalizedOnDisk() throws {
        let live = BearyDiaryTemplate(id: "synthetic", name: "Morning", body: "Today",
                                      createdAt: 1, updatedAt: 2)
        let marker = BearyDiaryTemplateStore.Tombstone(id: live.id, deletedAt: 2)
        let dual = BearyDiaryTemplateStore.State(templates: [live], tombstones: [marker])
        XCTAssertTrue(BearyDiaryTemplateStore.saveState(accountId: testAccountId, state: dual))
        XCTAssertTrue(BearyTemplateSync.shared.applyExchangeResult([], accountId: testAccountId, isCurrent: { true }))
        XCTAssertEqual(BearyDiaryTemplateStore.loadState(accountId: testAccountId),
                       .init(templates: [], tombstones: [marker]))

        var newer = live
        newer.updatedAt = 3
        let newerDual = BearyDiaryTemplateStore.State(templates: [newer], tombstones: [marker])
        XCTAssertTrue(BearyDiaryTemplateStore.saveState(accountId: testAccountId, state: newerDual))
        let oldLive = try XCTUnwrap(BearyTemplateSync.record(for: live))
        XCTAssertTrue(BearyTemplateSync.shared.applyExchangeResult([oldLive], accountId: testAccountId, isCurrent: { true }))
        XCTAssertEqual(BearyDiaryTemplateStore.loadState(accountId: testAccountId), newerDual)
    }

    func testTemplateExchangeCoverageRequiresActualReturnedVersion() throws {
        let template = BearyDiaryTemplate(id: "synthetic", name: "Morning", body: "Today",
                                           createdAt: 1, updatedAt: 2)
        let sent = try XCTUnwrap(BearyTemplateSync.record(for: template))
        XCTAssertFalse(BearyTemplateSync.hasVerifiedCoverage(sent: [sent], received: []))
        var old = template
        old.updatedAt = 1
        let stale = try XCTUnwrap(BearyTemplateSync.record(for: old))
        XCTAssertFalse(BearyTemplateSync.hasVerifiedCoverage(sent: [sent], received: [stale]))
        var invalid = sent
        invalid.updatedAt += 100
        XCTAssertFalse(BearyTemplateSync.hasVerifiedCoverage(sent: [sent], received: [invalid]))
        let marker = try XCTUnwrap(BearyTemplateSync.record(forTombstone: .init(id: sent.templateId, deletedAt: 2)))
        XCTAssertTrue(BearyTemplateSync.hasVerifiedCoverage(sent: [sent], received: [marker]))
        XCTAssertTrue(BearyTemplateSync.hasVerifiedCoverage(sent: [sent], received: [sent]))
    }

    func testTemplateTimestampOverflowRejectedWithoutTrapping() {
        var bad = BearyDiaryTemplate(id: "bad", name: "Morning", body: "Today",
                                     createdAt: 1, updatedAt: Double.greatestFiniteMagnitude)
        XCTAssertNil(BearyTemplateSync.record(for: bad))
        bad.updatedAt = .nan
        XCTAssertNil(BearyTemplateSync.record(for: bad))
        XCTAssertNil(BearyTemplateSync.record(forTombstone: .init(id: "bad", deletedAt: .infinity)))
    }

    func testCorruptTemplatesFileHealsFromLastGood() throws {
        let template = try XCTUnwrap(BearyDiaryTemplateStore.saveTemplate(
            accountId: testAccountId, name: "Morning", body: "Today"))
        let url = try XCTUnwrap(BearyDiaryTemplateStore.fileURL(accountId: testAccountId))
        try Data("{broken".utf8).write(to: url)
        XCTAssertEqual(BearyDiaryTemplateStore.loadTemplates(accountId: testAccountId).map { $0.id },
                       [template.id])
        XCTAssertNotNil(BearyDiaryTemplateStore.saveTemplate(
            accountId: testAccountId, name: "Evening", body: "Tonight"))
        XCTAssertEqual(BearyDiaryTemplateStore.loadTemplates(accountId: testAccountId).count, 2)
    }
}

