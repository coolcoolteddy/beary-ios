import Foundation
import UniformTypeIdentifiers
import XCTest

/// 日记文件附件 store 纯逻辑测试（不碰磁盘：只测类型校验、文件名白名单、
// 编解码与容量常量；目录读写走真机／模拟器人工验）。
final class BearyDiaryAttachmentsTests: XCTestCase {

    func testAllowedExtensions() {
        XCTAssertTrue(BearyDiaryAttachmentStore.isAllowedExtension("a.pdf"))
        XCTAssertTrue(BearyDiaryAttachmentStore.isAllowedExtension("a.PDF"))
        XCTAssertTrue(BearyDiaryAttachmentStore.isAllowedExtension("a.docx"))
        XCTAssertTrue(BearyDiaryAttachmentStore.isAllowedExtension("a.xlsx"))
        XCTAssertTrue(BearyDiaryAttachmentStore.isAllowedExtension("a.pptx"))
        XCTAssertTrue(BearyDiaryAttachmentStore.isAllowedExtension("a.txt"))
        XCTAssertTrue(BearyDiaryAttachmentStore.isAllowedExtension("a.md"))
        XCTAssertTrue(BearyDiaryAttachmentStore.isAllowedExtension("a.csv"))
        // 图片走照片入口、音频走语音路，不进文件附件。
        XCTAssertFalse(BearyDiaryAttachmentStore.isAllowedExtension("a.jpg"))
        XCTAssertFalse(BearyDiaryAttachmentStore.isAllowedExtension("a.png"))
        XCTAssertFalse(BearyDiaryAttachmentStore.isAllowedExtension("a.mp3"))
        XCTAssertFalse(BearyDiaryAttachmentStore.isAllowedExtension("a.m4a"))
        XCTAssertFalse(BearyDiaryAttachmentStore.isAllowedExtension("a.exe"))
        XCTAssertFalse(BearyDiaryAttachmentStore.isAllowedExtension("a"))
        XCTAssertFalse(BearyDiaryAttachmentStore.isAllowedExtension("a."))
    }

    func testMimeType() {
        XCTAssertEqual(BearyDiaryAttachmentStore.mimeType(forFileName: "a.pdf"), "application/pdf")
        XCTAssertEqual(BearyDiaryAttachmentStore.mimeType(forFileName: "a.txt"), "text/plain")
        XCTAssertNil(BearyDiaryAttachmentStore.mimeType(forFileName: "a.unknownext"))
        XCTAssertNil(BearyDiaryAttachmentStore.mimeType(forFileName: "a"))
    }

    func testPickerContentTypes() {
        let types = BearyDiaryAttachmentStore.pickerContentTypes()
        XCTAssertFalse(types.isEmpty)
        XCTAssertTrue(types.contains(UTType.pdf))
        XCTAssertTrue(types.contains(UTType.plainText))
    }

    func testStoredNameValidation() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("beary-attachment-test", isDirectory: true)
        let good = UUID().uuidString + ".pdf"
        XCTAssertTrue(BearyDiaryAttachmentStore.isAllowedStoredName(good, in: dir))
        // 路径穿越、非 UUID stem、非法扩展名一律拒绝。
        XCTAssertFalse(BearyDiaryAttachmentStore.isAllowedStoredName("../" + good, in: dir))
        XCTAssertFalse(BearyDiaryAttachmentStore.isAllowedStoredName("not-a-uuid.pdf", in: dir))
        XCTAssertFalse(BearyDiaryAttachmentStore.isAllowedStoredName(UUID().uuidString + ".jpg", in: dir))
        XCTAssertFalse(BearyDiaryAttachmentStore.isAllowedStoredName(UUID().uuidString, in: dir))
        XCTAssertFalse(BearyDiaryAttachmentStore.isAllowedStoredName("", in: dir))
    }

    func testAttachmentCodableRoundTrip() throws {
        let item = BearyDiaryAttachment(
            id: "id-1",
            fileName: "report.pdf",
            storedName: UUID().uuidString + ".pdf",
            size: 12345,
            mimeType: "application/pdf"
        )
        let data = try JSONEncoder().encode([item])
        let decoded = try JSONDecoder().decode([BearyDiaryAttachment].self, from: data)
        XCTAssertEqual(decoded, [item])
    }

    func testQuotaConstants() {
        XCTAssertEqual(BearyDiaryAttachmentStore.maxSingleFileBytes, 100 * 1024 * 1024)
    }

    func testQuotaGate() {
        let mb: Int64 = 1024 * 1024
        // 免费：只看单文件硬顶，无合计上限（定版只单份 10MB，
        // 编辑器门另判；合计 100MB 上限已拆除）。
        XCTAssertTrue(BearyDiaryAttachmentStore.isWithinQuota(size: 10 * mb, isPlus: false))
        XCTAssertTrue(BearyDiaryAttachmentStore.isWithinQuota(size: 100 * mb, isPlus: false))
        XCTAssertFalse(BearyDiaryAttachmentStore.isWithinQuota(size: 101 * mb, isPlus: false))
        XCTAssertFalse(BearyDiaryAttachmentStore.isWithinQuota(size: 0, isPlus: false))
        // Plus：单份不限（片5）。
        XCTAssertTrue(BearyDiaryAttachmentStore.isWithinQuota(size: 500 * mb, isPlus: true))
        XCTAssertFalse(BearyDiaryAttachmentStore.isWithinQuota(size: 0, isPlus: true))
    }

    // MARK: - meta 损坏止血（隔离＋last-good＋按目录重建）

    private func makeEntryDirWithFile(entryId: String) throws -> (dir: URL, item: BearyDiaryAttachment) {
        let dir = try XCTUnwrap(BearyDiaryAttachmentStore.entryDirectory(entryId: entryId, accountId: -1))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let storedName = UUID().uuidString + ".pdf"
        try Data("file-bytes".utf8).write(to: dir.appendingPathComponent(storedName))
        let item = BearyDiaryAttachment(
            id: UUID().uuidString, fileName: "report.pdf",
            storedName: storedName, size: 10, mimeType: "application/pdf")
        return (dir, item)
    }

    func testCorruptMetaDoubleBadRebuildsFromDirectoryKeepingBytes() throws {
        let entryId = "corrupt-meta-" + UUID().uuidString
        defer { BearyDiaryAttachmentStore.deleteEntryAttachments(entryId: entryId, accountId: -1) }
        let (dir, item) = try makeEntryDirWithFile(entryId: entryId)
        BearyDiaryAttachmentStore.saveEntryAttachments([item], entryId: entryId, accountId: -1)
        let metaURL = try XCTUnwrap(BearyDiaryAttachmentStore.entryMetaURL(entryId: entryId, accountId: -1))
        // meta 与 last-good 双坏：按目录现存文件重建，不删字节。
        try Data("{broken".utf8).write(to: metaURL)
        try Data("{also-broken".utf8).write(to: BearyAuxStoreGuard.lastGoodURL(for: metaURL))
        let rebuilt = BearyDiaryAttachmentStore.entryAttachments(entryId: entryId, accountId: -1)
        XCTAssertEqual(rebuilt.map { $0.storedName }, [item.storedName])
        XCTAssertEqual(rebuilt.first?.size, 10)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: dir.appendingPathComponent(item.storedName).path))
        // 坏 meta 已隔离保留，重建 meta 已写回可读。
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertTrue(names.contains { $0.hasPrefix("meta.json.corrupt-") })
        XCTAssertEqual(BearyDiaryAttachmentStore.entryAttachments(entryId: entryId, accountId: -1).count, 1)
    }

    func testCorruptMetaHealsFromLastGoodKeepingDisplayName() throws {
        let entryId = "heal-meta-" + UUID().uuidString
        defer { BearyDiaryAttachmentStore.deleteEntryAttachments(entryId: entryId, accountId: -1) }
        let (_, item) = try makeEntryDirWithFile(entryId: entryId)
        BearyDiaryAttachmentStore.saveEntryAttachments([item], entryId: entryId, accountId: -1)
        let metaURL = try XCTUnwrap(BearyDiaryAttachmentStore.entryMetaURL(entryId: entryId, accountId: -1))
        try Data("{broken".utf8).write(to: metaURL)
        let healed = BearyDiaryAttachmentStore.entryAttachments(entryId: entryId, accountId: -1)
        XCTAssertEqual(healed, [item])
    }

    func testEmptySaveWithCorruptMetaDoesNotDeleteDirectoryBytes() throws {
        let entryId = "empty-save-" + UUID().uuidString
        defer { BearyDiaryAttachmentStore.deleteEntryAttachments(entryId: entryId, accountId: -1) }
        let (dir, item) = try makeEntryDirWithFile(entryId: entryId)
        BearyDiaryAttachmentStore.saveEntryAttachments([item], entryId: entryId, accountId: -1)
        let metaURL = try XCTUnwrap(BearyDiaryAttachmentStore.entryMetaURL(entryId: entryId, accountId: -1))
        try Data("{broken".utf8).write(to: metaURL)
        try Data("{also-broken".utf8).write(to: BearyAuxStoreGuard.lastGoodURL(for: metaURL))
        // 旧口径：meta 损坏回空＋编辑保存空列删整目录字节。
        // 现行：空写入中止，文件与重建列原样保留。
        BearyDiaryAttachmentStore.saveEntryAttachments([], entryId: entryId, accountId: -1)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: dir.appendingPathComponent(item.storedName).path))
        XCTAssertEqual(BearyDiaryAttachmentStore.entryAttachments(entryId: entryId, accountId: -1).count, 1)
    }

    func testDeleteAllAttachmentsStillWorksWithGoodMeta() throws {
        let entryId = "delete-all-" + UUID().uuidString
        defer { BearyDiaryAttachmentStore.deleteEntryAttachments(entryId: entryId, accountId: -1) }
        let (dir, item) = try makeEntryDirWithFile(entryId: entryId)
        BearyDiaryAttachmentStore.saveEntryAttachments([item], entryId: entryId, accountId: -1)
        BearyDiaryAttachmentStore.commitEditAttachments(
            current: [], original: [item], entryId: entryId, accountId: -1)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: dir.appendingPathComponent(item.storedName).path))
        XCTAssertTrue(BearyDiaryAttachmentStore.entryAttachments(entryId: entryId, accountId: -1).isEmpty)
    }
}

