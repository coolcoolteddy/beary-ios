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
        guard let url = BearyDiaryTemplateStore.fileURL(accountId: testAccountId) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: - 存／改名／删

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

    func testPresetsAreFiveWithNonEmptyNameAndBody() {
        let presets = BearyDiaryTemplateStore.presets
        XCTAssertEqual(presets.count, 5)
        XCTAssertEqual(Set(presets.map { $0.id }).count, 5)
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
}
