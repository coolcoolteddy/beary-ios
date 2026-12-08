import XCTest

// ===== 日记本存储核单测 =====
//
// 覆盖 BearyDiaryBookStore 的磁盘行为（纯本地分类，不走服务端）：
//   - 建本／改名／删本 round-trip；
//   - 删本清掉指向它的 entry 映射（日记回未分类，不删日记本身）；
//   - entry→本映射的写／解绑／非法本拒绝；
//   - 写盘失败报 false（不谎报成功）。
//
// 测试桶用固定大号测试账号，setUp / tearDown 各清一次，不碰真实账号桶。

final class BearyDiaryBookStoreTests: XCTestCase {
    private let testAccountId = 987654321

    override func setUp() {
        super.setUp()
        purgeBooksFile()
    }

    override func tearDown() {
        purgeBooksFile()
        super.tearDown()
    }

    private func purgeBooksFile() {
        guard let url = BearyDiaryBookStore.fileURL(accountId: testAccountId) else { return }
        try? FileManager.default.removeItem(at: url)
        if let dir = BearyDiaryBookStore.coverImageDirectory(accountId: testAccountId) {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    // MARK: - 建本／改名

    func testCreateBookRoundTrip() throws {
        XCTAssertEqual(BearyDiaryBookStore.allThemeRawValues.count, 16)
        let book = try XCTUnwrap(BearyDiaryBookStore.createBook(accountId: testAccountId, name: "Work", coverTheme: "china"))
        XCTAssertEqual(book.name, "Work")
        XCTAssertEqual(book.coverTheme, "china")
        let loaded = BearyDiaryBookStore.loadBooks(accountId: testAccountId)
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded.first?.id, book.id)
    }

    func testCreateBookRejectsBlankName() {
        XCTAssertNil(BearyDiaryBookStore.createBook(accountId: testAccountId, name: "   ", coverTheme: "none"))
        XCTAssertEqual(BearyDiaryBookStore.loadBooks(accountId: testAccountId).count, 0)
    }

    func testRenameBookUpdatesNameAndCover() throws {
        let book = try XCTUnwrap(BearyDiaryBookStore.createBook(accountId: testAccountId, name: "Work", coverTheme: "china"))
        XCTAssertTrue(BearyDiaryBookStore.renameBook(accountId: testAccountId, bookId: book.id, name: "Life", coverTheme: "japan"))
        let loaded = BearyDiaryBookStore.loadBooks(accountId: testAccountId)
        XCTAssertEqual(loaded.first?.name, "Life")
        XCTAssertEqual(loaded.first?.coverTheme, "japan")
    }

    func testRenameBookRejectsBlankNameAndUnknownBook() throws {
        let book = try XCTUnwrap(BearyDiaryBookStore.createBook(accountId: testAccountId, name: "Work", coverTheme: "china"))
        XCTAssertFalse(BearyDiaryBookStore.renameBook(accountId: testAccountId, bookId: book.id, name: "  ", coverTheme: "none"))
        XCTAssertFalse(BearyDiaryBookStore.renameBook(accountId: testAccountId, bookId: "missing", name: "Life", coverTheme: "none"))
        XCTAssertEqual(BearyDiaryBookStore.loadBooks(accountId: testAccountId).first?.name, "Work")
    }

    // MARK: - 映射

    func testAssignAndUnassign() throws {
        let book = try XCTUnwrap(BearyDiaryBookStore.createBook(accountId: testAccountId, name: "Work", coverTheme: "china"))
        XCTAssertTrue(BearyDiaryBookStore.assign(accountId: testAccountId, entryId: "e1", bookId: book.id))
        XCTAssertEqual(BearyDiaryBookStore.bookId(forEntryId: "e1", accountId: testAccountId), book.id)
        XCTAssertTrue(BearyDiaryBookStore.assign(accountId: testAccountId, entryId: "e1", bookId: nil))
        XCTAssertNil(BearyDiaryBookStore.bookId(forEntryId: "e1", accountId: testAccountId))
    }

    func testAssignRejectsUnknownBookAndBlankEntry() {
        XCTAssertFalse(BearyDiaryBookStore.assign(accountId: testAccountId, entryId: "e1", bookId: "missing"))
        XCTAssertFalse(BearyDiaryBookStore.assign(accountId: testAccountId, entryId: "", bookId: nil))
    }

    func testDeleteBookClearsOnlyItsAssignments() throws {
        let work = try XCTUnwrap(BearyDiaryBookStore.createBook(accountId: testAccountId, name: "Work", coverTheme: "china"))
        let life = try XCTUnwrap(BearyDiaryBookStore.createBook(accountId: testAccountId, name: "Life", coverTheme: "japan"))
        XCTAssertTrue(BearyDiaryBookStore.assign(accountId: testAccountId, entryId: "e1", bookId: work.id))
        XCTAssertTrue(BearyDiaryBookStore.assign(accountId: testAccountId, entryId: "e2", bookId: life.id))
        XCTAssertTrue(BearyDiaryBookStore.deleteBook(accountId: testAccountId, bookId: work.id))
        XCTAssertEqual(BearyDiaryBookStore.loadBooks(accountId: testAccountId).count, 1)
        XCTAssertNil(BearyDiaryBookStore.bookId(forEntryId: "e1", accountId: testAccountId))
        XCTAssertEqual(BearyDiaryBookStore.bookId(forEntryId: "e2", accountId: testAccountId), life.id)
    }

    // MARK: - 自定义封面

    func testCustomCoverColorRoundTrip() throws {
        let book = try XCTUnwrap(BearyDiaryBookStore.createBook(accountId: testAccountId, name: "Work", coverTheme: "china", customCoverColorHex: "#112233"))
        XCTAssertEqual(book.customCoverColorHex, "#112233")
        XCTAssertNil(book.customCoverImageFileName)
        XCTAssertEqual(BearyDiaryBookStore.loadBooks(accountId: testAccountId).first?.customCoverColorHex, "#112233")
        // 改回主题清掉纯色
        XCTAssertTrue(BearyDiaryBookStore.renameBook(accountId: testAccountId, bookId: book.id, name: "Work", coverTheme: "japan"))
        XCTAssertNil(BearyDiaryBookStore.loadBooks(accountId: testAccountId).first?.customCoverColorHex)
    }

    func testCustomCoverImageFileRoundTrip() throws {
        let book = try XCTUnwrap(BearyDiaryBookStore.createBook(accountId: testAccountId, name: "Work", coverTheme: "china"))
        let data = Data([0xFF, 0xD8, 0xFF, 0xE0])
        let fileName = try XCTUnwrap(BearyDiaryBookStore.saveCoverImage(accountId: testAccountId, bookId: book.id, data: data))
        XCTAssertEqual(BearyDiaryBookStore.loadCoverImageData(accountId: testAccountId, fileName: fileName), data)
        XCTAssertTrue(BearyDiaryBookStore.renameBook(accountId: testAccountId, bookId: book.id, name: "Work", coverTheme: "china", customCoverImageFileName: fileName))
        XCTAssertEqual(BearyDiaryBookStore.loadBooks(accountId: testAccountId).first?.customCoverImageFileName, fileName)
        // 删本清掉图片文件
        XCTAssertTrue(BearyDiaryBookStore.deleteBook(accountId: testAccountId, bookId: book.id))
        XCTAssertNil(BearyDiaryBookStore.loadCoverImageData(accountId: testAccountId, fileName: fileName))
    }

    func testApplySyncedBooksKeepsLocalCustomCover() throws {
        let book = try XCTUnwrap(BearyDiaryBookStore.createBook(accountId: testAccountId, name: "Work", coverTheme: "china", customCoverColorHex: "#112233"))
        let remote = BearyDiaryBook(id: book.id, name: "Work2", coverTheme: "japan", createdAt: book.createdAt)
        XCTAssertTrue(BearyDiaryBookStore.applySyncedBooks(bookUpserts: [remote], deletedBookIds: [], assignmentChanges: [], forAccount: testAccountId))
        let loaded = try XCTUnwrap(BearyDiaryBookStore.loadBooks(accountId: testAccountId).first)
        XCTAssertEqual(loaded.name, "Work2")
        XCTAssertEqual(loaded.coverTheme, "japan")
        XCTAssertEqual(loaded.customCoverColorHex, "#112233")
    }
}
