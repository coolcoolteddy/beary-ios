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
        XCTAssertEqual(BearyDiaryAttachmentStore.maxTotalBytes, 100 * 1024 * 1024)
    }

    func testQuotaGate() {
        let mb: Int64 = 1024 * 1024
        // 免费：单文件与合计双顶。
        XCTAssertTrue(BearyDiaryAttachmentStore.isWithinQuota(size: 10 * mb, totalBytes: 0, isPlus: false))
        XCTAssertFalse(BearyDiaryAttachmentStore.isWithinQuota(size: 101 * mb, totalBytes: 0, isPlus: false))
        XCTAssertFalse(BearyDiaryAttachmentStore.isWithinQuota(size: 10 * mb, totalBytes: 95 * mb, isPlus: false))
        XCTAssertFalse(BearyDiaryAttachmentStore.isWithinQuota(size: 0, totalBytes: 0, isPlus: false))
        // Plus：单份与合计不限（片5）。
        XCTAssertTrue(BearyDiaryAttachmentStore.isWithinQuota(size: 500 * mb, totalBytes: 500 * mb, isPlus: true))
        XCTAssertFalse(BearyDiaryAttachmentStore.isWithinQuota(size: 0, totalBytes: 0, isPlus: true))
    }
}
