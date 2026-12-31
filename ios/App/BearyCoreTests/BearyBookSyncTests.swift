import XCTest
import Foundation

// 日记本同步 v1 单测：只测纯函数（时间换算、合并）与 applySyncedBooks 落盘；
// 不发网络（BearyAPI 不进断言）。落盘用测试专用账号 987654322，只读写测试运行器
// 自己沙箱的 Application Support，用完即删（见 BearyCoreTests.swift 节首说明）。
// 注意：建本/改名/删本/指派会经 BearyDiaryBookStore 调 BearyBookSync 记一笔
// （防抖 3 秒后才跑网络轮次，测试进程内只会静默失败，不影响断言）。
final class BearyBookSyncTests: XCTestCase {
    private let testAccountId = 987654322

    override func setUp() {
        super.setUp()
        purgeBooksFile()
        purgeSyncStateFile()
    }

    override func tearDown() {
        purgeBooksFile()
        purgeSyncStateFile()
        super.tearDown()
    }

    private func purgeBooksFile() {
        guard let url = BearyDiaryBookStore.fileURL(accountId: testAccountId) else { return }
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(at: BearyAuxStoreGuard.lastGoodURL(for: url))
        let directory = url.deletingLastPathComponent()
        let prefix = url.lastPathComponent
        if let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) {
            for name in names where name.hasPrefix(prefix + ".corrupt-") ||
                name.hasPrefix(prefix + ".lastgood.corrupt-") {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
            }
        }
        if let covers = BearyDiaryBookStore.coverImageDirectory(accountId: testAccountId) {
            try? FileManager.default.removeItem(at: covers)
        }
    }

    private func purgeSyncStateFile() {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
        let url = base.appendingPathComponent("beary_book_sync_\(testAccountId).json")
        try? FileManager.default.removeItem(at: url)
    }

    private func makeBook(id: String, name: String, theme: String = "none", createdAt: TimeInterval, updatedAt: TimeInterval, sortOrder: Int = 0) -> BearyDiaryBook {
        return BearyDiaryBook(id: id, name: name, coverTheme: theme, createdAt: createdAt, updatedAt: updatedAt, sortOrder: sortOrder)
    }

    private func makeBookRecord(id: String, name: String, theme: String = "none", order: Int = 0, updatedAt: Int64, deleted: Int = 0, coverImageKey: String? = nil, coverColorHex: String? = nil) -> BearyBookSyncRecord {
        return BearyBookSyncRecord(bookId: id, name: name, coverTheme: theme, coverImageKey: coverImageKey, coverColorHex: coverColorHex, sortOrder: order, updatedAt: updatedAt, deleted: deleted)
    }

    private func makeAssignmentRecord(entryId: String, bookId: String?, updatedAt: Int64, deleted: Int = 0) -> BearyBookAssignmentRecord {
        return BearyBookAssignmentRecord(entryId: entryId, bookId: bookId, updatedAt: updatedAt, deleted: deleted)
    }

    // MARK: - 时间换算

    func testUpdatedAtMsFallsBackToCreatedAtForLegacyBooks() {
        let legacy = BearyDiaryBook(id: "b1", name: "Work", coverTheme: "china", createdAt: 1000, updatedAt: 0, sortOrder: 0)
        XCTAssertEqual(BearyBookSync.updatedAtMs(of: legacy), 1_000_000)
        let current = makeBook(id: "b2", name: "Life", createdAt: 1000, updatedAt: 2000)
        XCTAssertEqual(BearyBookSync.updatedAtMs(of: current), 2_000_000)
    }

    func testBookFromRecordKeepsFields() {
        let book = BearyBookSync.book(from: makeBookRecord(id: "b1", name: "Work JP", theme: "japan", order: 3, updatedAt: 1_700_000_000_000))
        XCTAssertEqual(book.id, "b1")
        XCTAssertEqual(book.name, "Work JP")
        XCTAssertEqual(book.coverTheme, "japan")
        XCTAssertEqual(book.sortOrder, 3)
        XCTAssertEqual(BearyBookSync.updatedAtMs(of: book), 1_700_000_000_000)
    }

    func testBookFromRecordMapsCoverKeyAndColor() {
        let book = BearyBookSync.book(from: makeBookRecord(id: "b1", name: "Work", updatedAt: 1_700_000_000_000, coverImageKey: "7/1700000000000_abcdef12.jpg", coverColorHex: "#112233"))
        XCTAssertEqual(book.customCoverImageKey, "7/1700000000000_abcdef12.jpg")
        XCTAssertEqual(book.customCoverColorHex, "#112233")
        let plain = BearyBookSync.book(from: makeBookRecord(id: "b2", name: "Life", updatedAt: 1_700_000_000_000))
        XCTAssertNil(plain.customCoverImageKey)
        XCTAssertNil(plain.customCoverColorHex)
    }

    func testLosingBookCoverNeverReadsOrStagesBytes() throws {
        let old = Data([1, 2, 3])
        let incoming = Data([7, 8, 9])
        var local = makeBook(id: "synthetic", name: "New", createdAt: 1, updatedAt: 2)
        local.customCoverImageFileName = "synthetic.jpg"
        var remote = makeBookRecord(id: local.id, name: "Old", updatedAt: 1000)
        remote.coverHash = BearyCrypto.sha256Hex(incoming)
        let snapshot = BearyDiaryBookStore.State(books: [local])
        let set = BearyBookSyncSet(books: [remote], coverDataByHash: [BearyCrypto.sha256Hex(incoming): incoming])
        let outcome = BearyBookSync.merge(books: set.books, assignments: [], localState: snapshot)
        var reads = 0
        let plan = try XCTUnwrap(BearyBookSync.coverApplications(set: set, outcome: outcome, baseline: snapshot,
            readCover: { _ in reads += 1; return old }))
        XCTAssertTrue(plan.isEmpty)
        XCTAssertEqual(reads, 0)
        XCTAssertEqual(outcome.forcePushBookIds, [local.id])
    }

    func testWinnerCoverStagesContentAddressedBytesAndPreservesOldFile() throws {
        let old = Data([1, 2, 3]), incoming = Data([7, 8, 9])
        let id = UUID().uuidString
        let oldFile = try XCTUnwrap(BearyDiaryBookStore.saveCoverImage(accountId: testAccountId, bookId: id, data: old))
        var book = makeBook(id: id, name: "Old", createdAt: 1, updatedAt: 2)
        book.customCoverImageFileName = oldFile
        let baseline = BearyDiaryBookStore.State(books: [book])
        XCTAssertTrue(BearyDiaryBookStore.saveState(accountId: testAccountId, state: baseline))
        var record = makeBookRecord(id: id, name: "New", updatedAt: 3000)
        let hash = BearyCrypto.sha256Hex(incoming)
        record.coverHash = hash
        let set = BearyBookSyncSet(books: [record], coverDataByHash: [hash: incoming])
        let outcome = BearyBookSync.merge(books: set.books, assignments: [], localState: baseline)
        let plan = try XCTUnwrap(BearyBookSync.coverApplications(set: set, outcome: outcome, baseline: baseline,
            readCover: { BearyDiaryBookStore.loadCoverImageData(accountId: self.testAccountId, fileName: $0) }))
        XCTAssertEqual(plan.count, 1)
        XCTAssertTrue(BearyDiaryBookStore.applySyncedBooks(bookUpserts: outcome.bookUpserts,
            deletedBookIds: [], assignmentChanges: [], forAccount: testAccountId, expectedBaseline: baseline,
            verifiedCovers: plan, admission: BearyDiaryBookStore.editorAdmission(), ownerIsCurrent: { true }))
        let newFile = BearyDiaryBookStore.versionedCoverFileName(bookId: id, hash: hash)
        let actual = try XCTUnwrap(BearyDiaryBookStore.completeExportState(accountId: testAccountId)?.books.first)
        XCTAssertEqual(actual.customCoverImageFileName, newFile)
        XCTAssertEqual(BearyDiaryBookStore.loadCoverImageData(accountId: testAccountId, fileName: newFile), incoming)
        XCTAssertEqual(BearyDiaryBookStore.loadCoverImageData(accountId: testAccountId, fileName: oldFile), old)
        defer {
            BearyDiaryBookStore.deleteCoverImage(accountId: testAccountId, fileName: oldFile)
            BearyDiaryBookStore.deleteCoverImage(accountId: testAccountId, fileName: newFile)
        }
    }

    func testMismatchedMissingAndEqualVersionRemoteCoverAreNotAuthorized() throws {
        let localBytes = Data([1, 2, 3]), remoteBytes = Data([7, 8, 9])
        var local = makeBook(id: "synthetic", name: "Same", createdAt: 1, updatedAt: 2)
        local.customCoverImageFileName = "synthetic.jpg"
        let baseline = BearyDiaryBookStore.State(books: [local])
        var remote = makeBookRecord(id: local.id, name: local.name, updatedAt: 2000)
        let hash = BearyCrypto.sha256Hex(remoteBytes)
        remote.coverHash = hash
        let equal = BearyBookSyncSet(books: [remote], coverDataByHash: [hash: remoteBytes])
        let tied = BearyBookSync.merge(books: equal.books, assignments: [], localState: baseline)
        XCTAssertNil(BearyBookSync.coverApplications(set: equal, outcome: tied, baseline: baseline, readCover: { _ in localBytes }))
        remote.updatedAt = 3000
        let winner = BearyBookSync.merge(books: [remote], assignments: [], localState: baseline)
        for data in [[:], [hash: localBytes]] as [[String: Data]] {
            let invalid = BearyBookSyncSet(books: [remote], coverDataByHash: data)
            XCTAssertNil(BearyBookSync.coverApplications(set: invalid, outcome: winner, baseline: baseline, readCover: { _ in localBytes }))
        }
    }

    func testCoverCommitRejectsStalePrimaryOwnerAndClearAdmission() throws {
        let id = UUID().uuidString
        let bytes = Data([1, 2, 3])
        let baseline = BearyDiaryBookStore.State(books: [makeBook(id: id, name: "Old", createdAt: 1, updatedAt: 2)])
        XCTAssertTrue(BearyDiaryBookStore.saveState(accountId: testAccountId, state: baseline))
        var remote = makeBookRecord(id: id, name: "New", updatedAt: 3000)
        let hash = BearyCrypto.sha256Hex(bytes)
        remote.coverHash = hash
        let plan = [BearyBookSync.CoverApplication(record: remote, bytes: bytes, isRepair: false)]
        let result = [BearyBookSync.book(from: remote)]
        let admission = BearyDiaryBookStore.editorAdmission()
        let file = BearyDiaryBookStore.versionedCoverFileName(bookId: id, hash: hash)
        XCTAssertFalse(BearyDiaryBookStore.applySyncedBooks(bookUpserts: result,
            deletedBookIds: [], assignmentChanges: [], forAccount: testAccountId, expectedBaseline: baseline,
            verifiedCovers: plan, admission: admission, ownerIsCurrent: { false }))
        BearyDiaryBookStore.beginEditorClear()
        BearyDiaryBookStore.endEditorClear()
        XCTAssertFalse(BearyDiaryBookStore.applySyncedBooks(bookUpserts: result,
            deletedBookIds: [], assignmentChanges: [], forAccount: testAccountId, expectedBaseline: baseline,
            verifiedCovers: plan, admission: admission, ownerIsCurrent: { true }))
        var changed = baseline
        changed.books[0].name = "New local"
        XCTAssertTrue(BearyDiaryBookStore.saveState(accountId: testAccountId, state: changed))
        XCTAssertFalse(BearyDiaryBookStore.applySyncedBooks(bookUpserts: result,
            deletedBookIds: [], assignmentChanges: [], forAccount: testAccountId, expectedBaseline: baseline,
            verifiedCovers: plan, admission: BearyDiaryBookStore.editorAdmission(), ownerIsCurrent: { true }))
        XCTAssertNil(BearyDiaryBookStore.loadCoverImageData(accountId: testAccountId, fileName: file))
        XCTAssertEqual(BearyDiaryBookStore.completeExportState(accountId: testAccountId), changed)
    }

    func testDurableFailedClearDeniesRemoteCoverAndOldEditorButAllowsFreshLocalEditor() throws {
        let key = BearyLocalClearDurableState.inflightKey
        let original = UserDefaults.standard.object(forKey: key)
        defer {
            if let original { UserDefaults.standard.set(original, forKey: key) }
            else { UserDefaults.standard.removeObject(forKey: key) }
        }
        UserDefaults.standard.removeObject(forKey: key)
        let id = UUID().uuidString
        let baseline = BearyDiaryBookStore.State(books: [makeBook(id: id, name: "Old", createdAt: 1, updatedAt: 2)])
        XCTAssertTrue(BearyDiaryBookStore.saveState(accountId: testAccountId, state: baseline))
        let oldAdmission = try XCTUnwrap(BearyDiaryBookStore.editorAdmission())
        // The worker returned but the unresolved marker remains durable.
        BearyDiaryBookStore.beginEditorClear()
        UserDefaults.standard.set(true, forKey: key)
        BearyDiaryBookStore.endEditorClear()
        XCTAssertTrue(BearyLocalClearDurableState.hasUnresolved)
        XCTAssertNotNil(BearyDiaryBookStore.editorAdmission(), "A new local editor can save after a failed clear")
        let bytes = Data([1, 2, 3])
        var remote = makeBookRecord(id: id, name: "New", updatedAt: 3000)
        let hash = BearyCrypto.sha256Hex(bytes)
        remote.coverHash = hash
        let plan = [BearyBookSync.CoverApplication(record: remote, bytes: bytes, isRepair: false)]
        XCTAssertFalse(BearyDiaryBookStore.applySyncedBooks(bookUpserts: [BearyBookSync.book(from: remote)],
            deletedBookIds: [], assignmentChanges: [], forAccount: testAccountId, expectedBaseline: baseline,
            verifiedCovers: plan, admission: oldAdmission, ownerIsCurrent: { true }))
        let editor = BearyDiaryBookStore.EditorTransaction(book: baseline.books[0], admission: oldAdmission)
        XCTAssertNil(BearyDiaryBookStore.saveEditorBook(accountId: testAccountId, transaction: editor,
            name: "Retry", theme: "none", font: nil, cover: .image(bytes), ownerIsCurrent: { true }))
        XCTAssertEqual(BearyDiaryBookStore.completeExportState(accountId: testAccountId), baseline)
        XCTAssertNil(BearyDiaryBookStore.loadCoverImageData(accountId: testAccountId,
            fileName: BearyDiaryBookStore.versionedCoverFileName(bookId: id, hash: hash)))
        let freshAdmission = try XCTUnwrap(BearyDiaryBookStore.editorAdmission())
        XCTAssertFalse(BearyDiaryBookStore.applySyncedBooks(bookUpserts: [BearyBookSync.book(from: remote)],
            deletedBookIds: [], assignmentChanges: [], forAccount: testAccountId, expectedBaseline: baseline,
            verifiedCovers: plan, admission: freshAdmission, ownerIsCurrent: { true }))
        let freshEditor = BearyDiaryBookStore.EditorTransaction(book: baseline.books[0], admission: freshAdmission)
        let local = try XCTUnwrap(BearyDiaryBookStore.saveEditorBook(accountId: testAccountId,
            transaction: freshEditor, name: "New local book", theme: "none", font: nil,
            cover: .image(bytes), ownerIsCurrent: { true }))
        XCTAssertEqual(local.name, "New local book")
        XCTAssertEqual(BearyDiaryBookStore.completeExportState(accountId: testAccountId)?.books.first, local)
        XCTAssertTrue(BearyLocalClearDurableState.hasUnresolved)
    }


    // MARK: - 本合并

    func testMergeRemoteNewerBookWins() {
        let local = BearyDiaryBookStore.State(books: [makeBook(id: "b1", name: "Work", createdAt: 1000, updatedAt: 1000)], assignments: [:], assignmentUpdatedAt: [:])
        let outcome = BearyBookSync.merge(
            books: [makeBookRecord(id: "b1", name: "Work CN", theme: "china", order: 0, updatedAt: 2_000_000)],
            assignments: [],
            localState: local)
        XCTAssertEqual(outcome.bookUpserts.count, 1)
        XCTAssertEqual(outcome.bookUpserts.first?.name, "Work CN")
        XCTAssertTrue(outcome.forcePushBookIds.isEmpty)
    }

    func testMergeRemoteNewerBookAdoptsCoverKey() {
        let local = BearyDiaryBookStore.State(books: [makeBook(id: "b1", name: "Work", createdAt: 1000, updatedAt: 1000)], assignments: [:], assignmentUpdatedAt: [:])
        let outcome = BearyBookSync.merge(
            books: [makeBookRecord(id: "b1", name: "Work", updatedAt: 2_000_000, coverImageKey: "7/1700000000000_abcdef12.jpg", coverColorHex: "#112233")],
            assignments: [],
            localState: local)
        XCTAssertEqual(outcome.bookUpserts.count, 1)
        XCTAssertEqual(outcome.bookUpserts.first?.customCoverImageKey, "7/1700000000000_abcdef12.jpg")
        XCTAssertEqual(outcome.bookUpserts.first?.customCoverColorHex, "#112233")
    }

    func testMergeLocalNewerBookForcePushes() {
        let local = BearyDiaryBookStore.State(books: [makeBook(id: "b1", name: "Work", createdAt: 1000, updatedAt: 3000)], assignments: [:], assignmentUpdatedAt: [:])
        let outcome = BearyBookSync.merge(
            books: [makeBookRecord(id: "b1", name: "Work Remote", updatedAt: 2_000_000)],
            assignments: [],
            localState: local)
        XCTAssertTrue(outcome.bookUpserts.isEmpty)
        XCTAssertEqual(outcome.forcePushBookIds, ["b1"])
    }

    func testMergeEqualTimestampBookLexicographicWins() {
        // 同毫秒内容键字典序大者胜（四路统一 tie-break）：
        // "Work Remote" > "Work"，远端大时覆盖、本地大时 forcePush，
        // 互换视角收敛同一版，不再同毫秒不动双留分叉。
        let local = BearyDiaryBookStore.State(books: [makeBook(id: "b1", name: "Work", createdAt: 1000, updatedAt: 2000)], assignments: [:], assignmentUpdatedAt: [:])
        let remoteWins = BearyBookSync.merge(
            books: [makeBookRecord(id: "b1", name: "Work Remote", updatedAt: 2_000_000)],
            assignments: [],
            localState: local)
        XCTAssertEqual(remoteWins.bookUpserts.first?.name, "Work Remote")
        XCTAssertTrue(remoteWins.forcePushBookIds.isEmpty)
        let localLarger = BearyDiaryBookStore.State(books: [makeBook(id: "b1", name: "Work Remote", createdAt: 1000, updatedAt: 2000)], assignments: [:], assignmentUpdatedAt: [:])
        let localWins = BearyBookSync.merge(
            books: [makeBookRecord(id: "b1", name: "Work", updatedAt: 2_000_000)],
            assignments: [],
            localState: localLarger)
        XCTAssertTrue(localWins.bookUpserts.isEmpty)
        XCTAssertEqual(localWins.forcePushBookIds, ["b1"])
        // 内容键相同（同版）不动。
        let same = BearyBookSync.merge(
            books: [makeBookRecord(id: "b1", name: "Work", updatedAt: 2_000_000)],
            assignments: [],
            localState: local)
        XCTAssertTrue(same.bookUpserts.isEmpty)
        XCTAssertTrue(same.forcePushBookIds.isEmpty)
    }

    func testMergeEqualTimestampAssignmentLexicographicWins() {
        // 指派同毫秒归属不同：bookId 字典序大者胜（b2 > b1）。
        let books = [makeBook(id: "b1", name: "One", createdAt: 1000, updatedAt: 1000),
                     makeBook(id: "b2", name: "Two", createdAt: 1000, updatedAt: 1000)]
        let localB1 = BearyDiaryBookStore.State(
            books: books, assignments: ["e1": "b1"], assignmentUpdatedAt: ["e1": 2_000_000])
        let remoteWins = BearyBookSync.merge(
            books: [],
            assignments: [makeAssignmentRecord(entryId: "e1", bookId: "b2", updatedAt: 2_000_000)],
            localState: localB1)
        XCTAssertEqual(remoteWins.assignmentChanges,
                       [BearyBookAssignmentChange(entryId: "e1", bookId: "b2", updatedAt: 2_000_000)])
        let localB2 = BearyDiaryBookStore.State(
            books: books, assignments: ["e1": "b2"], assignmentUpdatedAt: ["e1": 2_000_000])
        let localWins = BearyBookSync.merge(
            books: [],
            assignments: [makeAssignmentRecord(entryId: "e1", bookId: "b1", updatedAt: 2_000_000)],
            localState: localB2)
        XCTAssertTrue(localWins.assignmentChanges.isEmpty)
        XCTAssertEqual(localWins.forcePushAssignmentIds, ["e1"])
    }

    func testMergeUnknownRemoteBookIsAdded() {
        let local = BearyDiaryBookStore.State()
        let outcome = BearyBookSync.merge(
            books: [makeBookRecord(id: "b9", name: "New Book", updatedAt: 2_000_000)],
            assignments: [],
            localState: local)
        XCTAssertEqual(outcome.bookUpserts.map { $0.id }, ["b9"])
    }

    func testMergeRemoteTombstoneDeletesLocalBook() {
        let local = BearyDiaryBookStore.State(books: [makeBook(id: "b1", name: "Work", createdAt: 1000, updatedAt: 1000)], assignments: ["e1": "b1"], assignmentUpdatedAt: ["e1": 1_000_000])
        let outcome = BearyBookSync.merge(
            books: [makeBookRecord(id: "b1", name: "", updatedAt: 2_000_000, deleted: 1)],
            assignments: [],
            localState: local)
        XCTAssertEqual(outcome.deletedBookIds, ["b1"])
        XCTAssertTrue(outcome.forcePushBookIds.isEmpty)
    }

    func testMergeLocalNewerThanTombstoneForcePushesBook() {
        let local = BearyDiaryBookStore.State(books: [makeBook(id: "b1", name: "Work", createdAt: 1000, updatedAt: 3000)], assignments: [:], assignmentUpdatedAt: [:])
        let outcome = BearyBookSync.merge(
            books: [makeBookRecord(id: "b1", name: "", updatedAt: 2_000_000, deleted: 1)],
            assignments: [],
            localState: local)
        XCTAssertTrue(outcome.deletedBookIds.isEmpty)
        XCTAssertEqual(outcome.forcePushBookIds, ["b1"])
    }

    func testMergeTombstoneForUnknownBookIsIgnored() {
        let local = BearyDiaryBookStore.State()
        let outcome = BearyBookSync.merge(
            books: [makeBookRecord(id: "b9", name: "", updatedAt: 2_000_000, deleted: 1)],
            assignments: [],
            localState: local)
        XCTAssertTrue(outcome.deletedBookIds.isEmpty)
        XCTAssertTrue(outcome.forcePushBookIds.isEmpty)
    }

    // MARK: - 映射合并

    func testMergeRemoteNewerAssignmentWins() {
        let local = BearyDiaryBookStore.State(
            books: [makeBook(id: "b1", name: "Work", createdAt: 1000, updatedAt: 1000)],
            assignments: [:],
            assignmentUpdatedAt: [:])
        let outcome = BearyBookSync.merge(
            books: [],
            assignments: [makeAssignmentRecord(entryId: "e1", bookId: "b1", updatedAt: 2_000_000)],
            localState: local)
        XCTAssertEqual(outcome.assignmentChanges, [BearyBookAssignmentChange(entryId: "e1", bookId: "b1", updatedAt: 2_000_000)])
        XCTAssertTrue(outcome.forcePushAssignmentIds.isEmpty)
    }

    func testMergeLocalNewerAssignmentForcePushes() {
        let local = BearyDiaryBookStore.State(
            books: [makeBook(id: "b1", name: "Work", createdAt: 1000, updatedAt: 1000)],
            assignments: ["e1": "b1"],
            assignmentUpdatedAt: ["e1": 3_000_000])
        let outcome = BearyBookSync.merge(
            books: [],
            assignments: [makeAssignmentRecord(entryId: "e1", bookId: nil, updatedAt: 2_000_000, deleted: 1)],
            localState: local)
        XCTAssertTrue(outcome.assignmentChanges.isEmpty)
        XCTAssertEqual(outcome.forcePushAssignmentIds, ["e1"])
    }

    func testMergeRemoteUnassignTombstoneApplies() {
        let local = BearyDiaryBookStore.State(
            books: [makeBook(id: "b1", name: "Work", createdAt: 1000, updatedAt: 1000)],
            assignments: ["e1": "b1"],
            assignmentUpdatedAt: ["e1": 1_000_000])
        let outcome = BearyBookSync.merge(
            books: [],
            assignments: [makeAssignmentRecord(entryId: "e1", bookId: nil, updatedAt: 2_000_000, deleted: 1)],
            localState: local)
        XCTAssertEqual(outcome.assignmentChanges, [BearyBookAssignmentChange(entryId: "e1", bookId: nil, updatedAt: 2_000_000)])
    }

    func testDAVRetainsAdmittedUnboundTombstoneAcrossReload() throws {
        let remote = makeAssignmentRecord(entryId: "fresh", bookId: nil, updatedAt: 200, deleted: 1)
        let hidden = makeAssignmentRecord(entryId: "hidden", bookId: nil, updatedAt: 500, deleted: 1)
        let tombstones = [remote, hidden]
        let scope: Set<String> = ["fresh"]
        let initial = try XCTUnwrap(BearyDiaryBookStore.completeExportState(accountId: testAccountId))
        let outcome = BearyBookSync.merge(books: [], assignments: tombstones,
                                          localState: initial, retainDAVUnassignments: scope)
        XCTAssertEqual(outcome.assignmentChanges, [BearyBookAssignmentChange(entryId: "fresh", bookId: nil, updatedAt: 200)])
        XCTAssertTrue(outcome.bookUpserts.isEmpty)
        XCTAssertTrue(BearyDiaryBookStore.applySyncedBooks(bookUpserts: [], deletedBookIds: [],
                                                           assignmentChanges: outcome.assignmentChanges,
                                                           forAccount: testAccountId))
        let reloaded = try XCTUnwrap(BearyDiaryBookStore.completeExportState(accountId: testAccountId))
        XCTAssertNil(reloaded.assignments["fresh"])
        XCTAssertEqual(reloaded.assignmentUpdatedAt["fresh"], 200)
        XCTAssertNil(reloaded.assignmentUpdatedAt["hidden"])
        let replay = BearyBookSync.merge(books: [], assignments: tombstones,
                                         localState: reloaded, retainDAVUnassignments: scope)
        XCTAssertTrue(replay.assignmentChanges.isEmpty)
        let old = makeAssignmentRecord(entryId: "fresh", bookId: nil, updatedAt: 100, deleted: 1)
        let stale = BearyBookSync.merge(books: [], assignments: [old],
                                         localState: reloaded, retainDAVUnassignments: scope)
        XCTAssertTrue(stale.assignmentChanges.isEmpty)
        XCTAssertEqual(stale.forcePushAssignmentIds, ["fresh"])
        let updated = makeAssignmentRecord(entryId: "fresh", bookId: nil, updatedAt: 300, deleted: 1)
        let newer = BearyBookSync.merge(books: [], assignments: [updated],
                                         localState: reloaded, retainDAVUnassignments: scope)
        XCTAssertEqual(newer.assignmentChanges, [BearyBookAssignmentChange(entryId: "fresh", bookId: nil, updatedAt: 300)])
        let live = BearyDiaryBookStore.State(books: [makeBook(id:"book",name:"Book",createdAt:1,updatedAt:1)],
                                              assignments:["fresh":"book"],assignmentUpdatedAt:["fresh":400])
        let keepLive = BearyBookSync.merge(books: [], assignments: [updated],
                                            localState: live, retainDAVUnassignments: scope)
        XCTAssertTrue(keepLive.assignmentChanges.isEmpty)
        XCTAssertEqual(keepLive.forcePushAssignmentIds, ["fresh"])
        let ordinary = BearyBookSync.merge(books: [], assignments: [remote], localState: initial)
        XCTAssertTrue(ordinary.assignmentChanges.isEmpty)
    }

    func testMergeAssignmentToUnknownBookIsSkipped() {
        let local = BearyDiaryBookStore.State()
        let outcome = BearyBookSync.merge(
            books: [],
            assignments: [makeAssignmentRecord(entryId: "e1", bookId: "missing", updatedAt: 2_000_000)],
            localState: local)
        XCTAssertTrue(outcome.assignmentChanges.isEmpty)
        XCTAssertTrue(outcome.forcePushAssignmentIds.isEmpty)
    }

    func testMergeAssignmentToBookArrivingInSameBatchApplies() {
        let local = BearyDiaryBookStore.State()
        let outcome = BearyBookSync.merge(
            books: [makeBookRecord(id: "b1", name: "Work", updatedAt: 2_000_000)],
            assignments: [makeAssignmentRecord(entryId: "e1", bookId: "b1", updatedAt: 2_000_000)],
            localState: local)
        XCTAssertEqual(outcome.assignmentChanges, [BearyBookAssignmentChange(entryId: "e1", bookId: "b1", updatedAt: 2_000_000)])
    }

    // MARK: - 落盘

    func testApplySyncedBooksRoundTrip() throws {
        let work = try XCTUnwrap(BearyDiaryBookStore.createBook(accountId: testAccountId, name: "Work", coverTheme: "china"))
        XCTAssertTrue(BearyDiaryBookStore.assign(accountId: testAccountId, entryId: "e1", bookId: work.id))
        let remote = makeBook(id: "b2", name: "Life", theme: "japan", createdAt: 2000, updatedAt: 2000, sortOrder: 0)
        let applied = BearyDiaryBookStore.applySyncedBooks(
            bookUpserts: [remote],
            deletedBookIds: [work.id],
            assignmentChanges: [BearyBookAssignmentChange(entryId: "e2", bookId: "b2", updatedAt: 2_000_000)],
            forAccount: testAccountId)
        XCTAssertTrue(applied)
        let state = BearyDiaryBookStore.loadState(accountId: testAccountId)
        XCTAssertEqual(state.books.map { $0.id }, ["b2"])
        XCTAssertEqual(state.books.first?.name, "Life")
        XCTAssertNil(state.assignments["e1"])
        XCTAssertEqual(state.assignments["e2"], "b2")
        XCTAssertEqual(state.assignmentUpdatedAt["e2"], 2_000_000)
    }

    func testApplySyncedBooksSortsBySortOrder() {
        let late = makeBook(id: "b2", name: "Later", createdAt: 3000, updatedAt: 3000, sortOrder: 0)
        let early = makeBook(id: "b1", name: "Earlier", createdAt: 1000, updatedAt: 1000, sortOrder: 1)
        XCTAssertTrue(BearyDiaryBookStore.applySyncedBooks(
            bookUpserts: [late, early],
            deletedBookIds: [],
            assignmentChanges: [],
            forAccount: testAccountId))
        let books = BearyDiaryBookStore.loadBooks(accountId: testAccountId)
        XCTAssertEqual(books.map { $0.id }, ["b2", "b1"])
    }

    func testCreateBookStampsUpdatedAtAndSortOrder() throws {
        let first = try XCTUnwrap(BearyDiaryBookStore.createBook(accountId: testAccountId, name: "Work", coverTheme: "china"))
        let second = try XCTUnwrap(BearyDiaryBookStore.createBook(accountId: testAccountId, name: "Life", coverTheme: "japan"))
        XCTAssertEqual(first.updatedAt, first.createdAt)
        XCTAssertEqual(first.sortOrder, 0)
        XCTAssertEqual(second.sortOrder, 1)
        XCTAssertTrue(BearyDiaryBookStore.renameBook(accountId: testAccountId, bookId: first.id, name: "Work2", coverTheme: "china"))
        let reloaded = BearyDiaryBookStore.loadBooks(accountId: testAccountId).first(where: { $0.id == first.id })
        XCTAssertEqual(reloaded?.name, "Work2")
        XCTAssertGreaterThanOrEqual(reloaded?.updatedAt ?? 0, first.createdAt)
    }

    func testAssignStampsAssignmentUpdatedAt() throws {
        let book = try XCTUnwrap(BearyDiaryBookStore.createBook(accountId: testAccountId, name: "Work", coverTheme: "china"))
        XCTAssertTrue(BearyDiaryBookStore.assign(accountId: testAccountId, entryId: "e1", bookId: book.id))
        let state = BearyDiaryBookStore.loadState(accountId: testAccountId)
        XCTAssertGreaterThan(state.assignmentUpdatedAt["e1"] ?? 0, 0)
        XCTAssertTrue(BearyDiaryBookStore.assign(accountId: testAccountId, entryId: "e1", bookId: nil))
        let unassigned = BearyDiaryBookStore.loadState(accountId: testAccountId)
        XCTAssertNil(unassigned.assignments["e1"])
        XCTAssertGreaterThan(unassigned.assignmentUpdatedAt["e1"] ?? 0, 0)
    }

    func testMergedSetBooksAssignmentsAndCoverUnion() {
        func book(_ id: String, _ at: Int64, _ deleted: Int, hash: String? = nil) -> BearyBookSyncRecord {
            BearyBookSyncRecord(bookId: id, name: id, coverTheme: "none", coverHash: hash,
                                sortOrder: 0, updatedAt: at, deleted: deleted)
        }
        let cover = Data([1, 2, 3])
        let hash = BearyCrypto.sha256Hex(cover)
        let merged = BearyBookSync.mergedSet(
            local: BearyBookSyncSet(
                books: [book("a", 300, 0, hash: hash), book("b", 100, 1)],
                assignments: [BearyBookAssignmentRecord(entryId: "e1", bookId: nil, updatedAt: 100, deleted: 1)],
                coverDataByHash: [hash: cover]),
            remote: BearyBookSyncSet(
                books: [book("a", 200, 0), book("b", 100, 0)],
                assignments: [BearyBookAssignmentRecord(entryId: "e1", bookId: "a", updatedAt: 100, deleted: 0)]))
        XCTAssertEqual(merged.books.map { $0.bookId }, ["a", "b"])
        XCTAssertEqual(merged.books[0].updatedAt, 300)
        XCTAssertEqual(merged.books[1].deleted, 1)
        XCTAssertEqual(merged.assignments.first?.deleted, 1)
        XCTAssertEqual(merged.coverDataByHash[hash], cover)
    }

    func testAbsentDefaultTombstonesPersistBeforeSeedingAndKeepNewerLive() throws {
        let defaults = [BearyDiaryBookStore.defaultLifeBookId, BearyDiaryBookStore.defaultWorkBookId]
        for id in defaults {
            XCTAssertTrue(BearyDiaryBookStore.saveState(accountId: testAccountId, state: .init()))
            let local = try XCTUnwrap(BearyDiaryBookStore.loadStateStrict(accountId: testAccountId))
            XCTAssertFalse(local.defaultsSeeded)
            let outcome = BearyBookSync.merge(books: BearyBookSync.deletionSet([id: 200]).books,
                                               assignments: [], localState: local)
            XCTAssertEqual(outcome.deletedBookIds, [id])
            XCTAssertTrue(BearyDiaryBookStore.applySyncedBooks(bookUpserts: outcome.bookUpserts,
                deletedBookIds: outcome.deletedBookIds, assignmentChanges: outcome.assignmentChanges,
                forAccount: testAccountId))
            let persisted = try XCTUnwrap(BearyDiaryBookStore.loadStateStrict(accountId: testAccountId))
            XCTAssertTrue(persisted.defaultsSeeded)
            XCTAssertTrue(persisted.books.isEmpty)
            XCTAssertTrue(BearyDiaryBookStore.ensureDefaultBooksSeeded(accountId: testAccountId,
                                                                       lifeName: "Life", workName: "Work"))
            XCTAssertTrue(BearyDiaryBookStore.loadBooks(accountId: testAccountId).isEmpty)

            let newer = makeBook(id: id, name: "Life", createdAt: 1, updatedAt: 2)
            let newerOutcome = BearyBookSync.merge(books: BearyBookSync.deletionSet([id: 200]).books,
                assignments: [], localState: .init(books: [newer], assignments: [:], assignmentUpdatedAt: [:]))
            XCTAssertTrue(newerOutcome.deletedBookIds.isEmpty)
            XCTAssertEqual(newerOutcome.forcePushBookIds, [id])
        }
    }

    func testAbsentInvalidDefaultTombstoneDoesNotSetSeedMarker() {
        let local = BearyDiaryBookStore.State()
        let outcome = BearyBookSync.merge(
            books: [makeBookRecord(id: BearyDiaryBookStore.defaultLifeBookId, name: "",
                                   updatedAt: 200, deleted: 2)],
            assignments: [], localState: local)
        XCTAssertTrue(outcome.deletedBookIds.isEmpty)
        XCTAssertTrue(outcome.forcePushBookIds.isEmpty)
        XCTAssertTrue(outcome.bookUpserts.isEmpty)
    }

    func testAbsentOrdinaryTombstoneDoesNotSetSeedMarker() throws {
        XCTAssertTrue(BearyDiaryBookStore.saveState(accountId: testAccountId, state: .init()))
        let local = try XCTUnwrap(BearyDiaryBookStore.loadStateStrict(accountId: testAccountId))
        let outcome = BearyBookSync.merge(books: BearyBookSync.deletionSet(["ordinary-book": 200]).books,
                                           assignments: [], localState: local)
        XCTAssertTrue(outcome.deletedBookIds.isEmpty)
        XCTAssertTrue(outcome.forcePushBookIds.isEmpty)
        XCTAssertTrue(BearyDiaryBookStore.applySyncedBooks(bookUpserts: outcome.bookUpserts,
            deletedBookIds: outcome.deletedBookIds, assignmentChanges: outcome.assignmentChanges,
            forAccount: testAccountId))
        XCTAssertFalse(try XCTUnwrap(BearyDiaryBookStore.loadStateStrict(accountId: testAccountId)).defaultsSeeded)
    }

}

final class BearyBookDeletionReceiptTests: XCTestCase {
    func testOnlyExactActualDeleteReceiptSettlesCurrentOperation() {
        let tombstone = BearyBookSync.deletionSet(["b": 200])
        XCTAssertTrue(BearyBookSync.settledDeletionIds(current: ["b": 200], sent: ["b": 200],
            returned: tombstone, absent: ["b"]).isEmpty)
        var proved = tombstone
        proved.confirmedDeleteStamps = ["b": 200]
        XCTAssertEqual(BearyBookSync.settledDeletionIds(current: ["b": 200], sent: ["b": 200],
            returned: proved, absent: ["b"]), ["b"])
        XCTAssertTrue(BearyBookSync.settledDeletionIds(current: ["b": 201], sent: ["b": 200],
            returned: proved, absent: ["b"]).isEmpty)
        XCTAssertTrue(BearyBookSync.settledDeletionIds(current: ["b": 200], sent: ["b": 200],
            returned: proved, absent: []).isEmpty)
        proved.books.append(proved.books[0])
        XCTAssertTrue(BearyBookSync.settledDeletionIds(current: ["b": 200], sent: ["b": 200],
            returned: proved, absent: ["b"]).isEmpty)
    }

    func testRetainedDeletionRelaysToThirdPeerAndKeepsNewerLiveLWW() {
        let retained = BearyBookSync.mergeDeletionStamps(["b": 200], ["b": 100])
        XCTAssertEqual(retained, ["b": 200])
        let tombstones = BearyBookSync.deletionSet(retained)
        func live(_ id: String, _ stamp: Int64) -> BearyBookSyncRecord {
            BearyBookSyncRecord(bookId: id, name: "synthetic", coverTheme: "none",
                sortOrder: 0, updatedAt: stamp, deleted: 0)
        }
        let third = BearyBookSyncSet(books: [live("b", 200), live("new-id", 10)])
        let merged = BearyBookSync.mergedSet(local: tombstones, remote: third)
        XCTAssertEqual(merged.books.first(where: { $0.bookId == "b" })?.deleted, 1)
        XCTAssertEqual(merged.books.first(where: { $0.bookId == "new-id" })?.deleted, 0)
        let resurrected = BearyBookSync.mergedSet(local: tombstones,
            remote: BearyBookSyncSet(books: [live("b", 201)]))
        XCTAssertEqual(resurrected.books.first?.deleted, 0)
        XCTAssertEqual(tombstones.books.first?.updatedAt, 200)
        XCTAssertNil(merged.confirmedDeleteStamps)
    }

    func testOnlyActuallyExportedDeleteVersionCanSettle() {
        let set = BearyBookSync.deletionSet(["a": 20, "b": 5])
        XCTAssertEqual(BearyBookSync.sentDeletionStamps(pending: ["a": 20, "b": 6, "c": 2],
            exported: set), ["a": 20])
        let live = BearyBookSyncRecord(bookId: "a", name: "live", coverTheme: "none",
            sortOrder: 0, updatedAt: 30, deleted: 0)
        XCTAssertTrue(BearyBookSync.sentDeletionStamps(pending: ["a": 20],
            exported: BearyBookSyncSet(books: [live])).isEmpty)
    }

    func testNewerLiveRequiresActualRemoteAndExactPersistedVersion() {
        let record = BearyBookSyncRecord(bookId: "b", name: "newer", coverTheme: "none",
            sortOrder: 0, updatedAt: 300, deleted: 0)
        let book = BearyBookSync.book(from: record)
        var set = BearyBookSyncSet(books: [record])
        XCTAssertTrue(BearyBookSync.supersededDeletionIds(current: ["b": 200],
            pendingAtStart: ["b": 200], returned: set, live: [book]).isEmpty)
        set.confirmedLiveStamps = ["b": 300]
        XCTAssertEqual(BearyBookSync.supersededDeletionIds(current: ["b": 200],
            pendingAtStart: ["b": 200], returned: set, live: [book]), ["b"])
        XCTAssertTrue(BearyBookSync.supersededDeletionIds(current: ["b": 201],
            pendingAtStart: ["b": 200], returned: set, live: [book]).isEmpty)
        var different = book
        different.name = "different at same stamp"
        XCTAssertTrue(BearyBookSync.supersededDeletionIds(current: ["b": 200],
            pendingAtStart: ["b": 200], returned: set, live: [different]).isEmpty)
    }

    func testAbsentDefaultTombstoneIsStillApplied() {
        let id = BearyDiaryBookStore.defaultLifeBookId
        let set = BearyBookSync.deletionSet([id: 200])
        let outcome = BearyBookSync.merge(books: set.books, assignments: [],
            localState: BearyDiaryBookStore.State())
        XCTAssertEqual(outcome.deletedBookIds, [id])
    }
}
