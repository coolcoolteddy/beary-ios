import CloudKit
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
    private let lifeName = NSLocalizedString("books.default.life", comment: "")
    private let workName = NSLocalizedString("books.default.work", comment: "")

    func testMCPInboxBatchRejectsMissingAssignmentAndLateDeletionBeforeAck() {
        typealias Rows = BearyEntrySyncStore
        typealias Books = BearyDiaryBookStore
        let account = testAccountId
        func resetRows() {
            BearySyncTestHelpers.purgeSyncStores(accountId: account)
            BearyTombstoneStore.clearAll(accountId: account)
        }
        resetRows()
        defer { resetRows() }
        let done = expectation(description: "physical inbox batch submission")
        DispatchQueue.global(qos: .userInitiated).async {
            defer { done.fulfill() }
            let ids = ["batch-kept", "batch-deleted"]
            var state = Books.State()
            state.books = [BearyDiaryBook(id: "book", name: "fixture", coverTheme: "sky", createdAt: 1)]
            XCTAssertTrue(Books.saveState(accountId: account, state: state))
            func proof(_ keys: [String]) -> Books.InboxAssignmentProof? {
                Books.confirmInboxAssignments(accountId: account, requests: keys.map {
                    .init(entryId: $0, bookId: "book", bookName: nil)
                }, ownerIsCurrent: { true })
            }
            for id in ids {
                var row = BearySyncTestHelpers.makeEntry(id: id, createdAtMs: 1735689600000)
                row.tzName = "UTC"
                row.authorId = account
                XCTAssertTrue(Rows.seedLocalCopyIfAbsent(accountId: account, entry: row, requirePrimaryReceipt: true))
            }
            XCTAssertTrue(Books.completeInboxAssignment(accountId: account, entryId: ids[0], bookId: "book", bookName: nil))
            XCTAssertNil(proof(ids))
            XCTAssertTrue(Books.completeInboxAssignment(accountId: account, entryId: ids[1], bookId: "book", bookName: nil))
            guard let batch = Rows.mcpInboxReceipt(accountId: account, ids: Set(ids)),
                  let books = proof(ids) else { return XCTFail("Expected complete physical batch") }
            XCTAssertTrue(batch.current())
            XCTAssertTrue(books.isCurrent)
            var starts = [[String]]()
            // Same receipt nesting as submitInboxAck. No credential or transport.
            BearyTombstoneStore.record(.delete, entryId: ids[1], accountId: account)
            XCTAssertFalse(batch.submitIfCurrent {
                books.submitIfCurrent { starts.append(ids); return true }
            })
            XCTAssertTrue(starts.isEmpty)
            XCTAssertNil(Rows.mcpInboxReceipt(accountId: account, ids: Set(ids)))
            let kept = [ids[0]]
            guard let fresh = Rows.mcpInboxReceipt(accountId: account, ids: Set(kept)),
                  let assignment = proof(kept) else { return XCTFail("Expected surviving row receipt") }
            XCTAssertTrue(fresh.submitIfCurrent {
                assignment.submitIfCurrent { starts.append(kept); return true }
            })
            XCTAssertEqual(starts, [kept])
        }
        wait(for: [done], timeout: 15)
    }

    func testMCPBookReceiptRejectsRenameReassignmentAndClearBeforeStart() throws {
        typealias Store = BearyDiaryBookStore
        typealias Proof = BearyEntrySyncStore.MCPResultProof
        var state = Store.State()
        state.books = [BearyDiaryBook(id: "a", name: "synthetic", coverTheme: "sky", createdAt: 1)]
        state.assignments["row"] = "a"
        XCTAssertTrue(Store.saveState(accountId: testAccountId, state: state))
        var sent = [String]()
        func attempt(_ command: String, change: () -> Void) throws -> Bool {
            let proof = try XCTUnwrap(Proof.capture(accountId: testAccountId, command: command))
            let snapshot = try XCTUnwrap(Store.completeExportState(accountId: testAccountId))
            let name = try XCTUnwrap(snapshot.books.first?.name)
            change()
            let dispatch: BearyAPI.MCPSubmission = { _, resume in proof.submit { resume(); return true } }
            return dispatch("fixture") { sent.append(name) }
        }
        XCTAssertFalse(try attempt("get") {
            state.books[0].name = "renamed"
            XCTAssertTrue(Store.saveState(accountId: testAccountId, state: state))
        })
        XCTAssertFalse(try attempt("search") {
            state.assignments.removeValue(forKey: "row")
            XCTAssertTrue(Store.saveState(accountId: testAccountId, state: state))
        })
        XCTAssertFalse(try attempt("stats") {
            Store.beginEditorClear()
            defer { Store.endEditorClear() }
            XCTAssertNil(Proof.capture(accountId: testAccountId, command: "list_books"))
        })
        XCTAssertTrue(try attempt("list_books") {})
        XCTAssertEqual(sent, ["renamed"])
    }

    func testPublicationRequiresDurableDeletionAndIntactCatalog() throws {
        typealias Store = BearyDiaryBookStore
        let id = 976543219
        let url = try XCTUnwrap(Store.fileURL(accountId: id))
        let ledger = try XCTUnwrap(BearyPaths.appSupport).appendingPathComponent("beary_book_sync_\(id).json")
        guard !FileManager.default.fileExists(atPath: ledger.path) else {
            return XCTFail("Expected isolated sync fixture")
        }
        defer { try? FileManager.default.removeItem(at: ledger) }
        let admission = try XCTUnwrap(Store.editorAdmission())
        func finish() -> Bool {
            Store.completePublicationBook(accountId: id, entryId: "row", bookId: "gone",
                                          admission: admission, ownerIsCurrent: { true })
        }
        let live = BearyDiaryBook(id: "gone", name: "A", coverTheme: "china", createdAt: 1)
        XCTAssertTrue(Store.saveState(accountId: id, state: Store.State(books: [live])))
        XCTAssertFalse(Store.deletedDraftBook(accountId: id, bookId: live.id, ownerIsCurrent: { true }))
        // The catalog changes after admission but before the async stamp lands.
        XCTAssertTrue(Store.saveState(accountId: id, state: Store.State(books: [])))
        let original = try Data(contentsOf: url)
        XCTAssertFalse(finish())
        for (pending, retained, accepted) in [(0, 0, false), (-1, 1, false), (1, 0, true), (0, 2, true)] {
            let object: [String: Any] = [
                "lastPullMs": 0, "lastPushMs": 0,
                "pendingDeletes": pending == 0 ? [:] : ["gone": pending],
                "retainedDeletes": retained == 0 ? [:] : ["gone": retained]
            ]
            try JSONSerialization.data(withJSONObject: object).write(to: ledger, options: .atomic)
            XCTAssertEqual(Store.deletedDraftBook(accountId: id, bookId: "gone", ownerIsCurrent: { true }), accepted)
            XCTAssertEqual(finish(), accepted)
            XCTAssertEqual(try Data(contentsOf: url), original)
        }
        try FileManager.default.removeItem(at: url)
        XCTAssertFalse(finish())
        let corrupt = Data([0xff])
        try corrupt.write(to: url)
        XCTAssertFalse(finish())
        XCTAssertEqual(try Data(contentsOf: url), corrupt)
        try original.write(to: url, options: .atomic)
        try corrupt.write(to: ledger, options: .atomic)
        XCTAssertFalse(finish())
        XCTAssertEqual(try Data(contentsOf: ledger), corrupt)
    }

    func testPublicationKeepsLaterAssignmentAndRejectsRetiredOwner() throws {
        typealias Store = BearyDiaryBookStore
        let id = testAccountId
        let admission = try XCTUnwrap(Store.editorAdmission())
        func finish(_ current: Bool = true) -> Bool {
            Store.completePublicationBook(accountId: id, entryId: "row", bookId: "original",
                                          admission: admission, ownerIsCurrent: { current })
        }
        let book = BearyDiaryBook(id: "original", name: "A", coverTheme: "china", createdAt: 1)
        let later = BearyDiaryBook(id: "later", name: "B", coverTheme: "china", createdAt: 2)
        XCTAssertTrue(Store.saveState(accountId: id, state: Store.State(books: [book, later])))
        XCTAssertFalse(finish(false))
        XCTAssertNil(Store.completeExportState(accountId: id)?.assignments["row"])
        XCTAssertTrue(finish())
        XCTAssertEqual(Store.completeExportState(accountId: id)?.assignments["row"], book.id)
        XCTAssertTrue(Store.assign(accountId: id, entryId: "row", bookId: later.id))
        XCTAssertTrue(finish())
        XCTAssertEqual(Store.completeExportState(accountId: id)?.assignments["row"], later.id)
        XCTAssertTrue(Store.assign(accountId: id, entryId: "row", bookId: nil))
        XCTAssertTrue(finish())
        XCTAssertNil(Store.completeExportState(accountId: id)?.assignments["row"])
        Store.beginEditorClear()
        Store.endEditorClear()
        XCTAssertFalse(finish())
    }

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
        try? FileManager.default.removeItem(at: BearyAuxStoreGuard.lastGoodURL(for: url))
        let dir = url.deletingLastPathComponent()
        for name in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        where name.hasPrefix(url.lastPathComponent + ".corrupt-") {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
        }
        if let dir = BearyDiaryBookStore.coverImageDirectory(accountId: testAccountId) {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    func testEditorReceiptStagesBeforeSinglePublicationAndKeepsOldImageOnFailure() throws {
        let original = BearyDiaryBook(id: "fixture", name: "old", coverTheme: "china",
                                      customCoverImageFileName: "old.jpg", createdAt: 1)
        let transaction = BearyDiaryBookStore.EditorTransaction(book: original, admission: 0)
        var state = BearyDiaryBookStore.State(books: [original])
        let old = Data([1]), new = Data([2])
        var files = ["old.jpg": old]
        var publications = 0
        var commits = 0
        let run: (Bool, Bool) -> BearyDiaryBook? = { stageSucceeds, publishSucceeds in
            transaction.commit(name: "new", theme: "china", font: nil, cover: .image(new),
                isCurrent: { true }, load: { state },
                stage: { file, bytes in
                    XCTAssertNotEqual(file, "old.jpg")
                    guard stageSucceeds else { return false }
                    files[file] = bytes
                    return true
                },
                publish: { baseline, candidate in
                    XCTAssertEqual(baseline, state)
                    publications += 1
                    guard publishSucceeds else { return .notAttempted }
                    state = candidate
                    return .confirmed
                },
                readCover: { files[$0] },
                didCommit: { _ in commits += 1 })
        }
        XCTAssertNil(run(false, false))
        XCTAssertEqual(publications, 0)
        XCTAssertNil(run(true, false))
        XCTAssertEqual(state.books, [original])
        XCTAssertEqual(files["old.jpg"], old)
        XCTAssertEqual(commits, 0)
        let committed = try XCTUnwrap(run(true, true))
        XCTAssertEqual(state.books, [committed])
        XCTAssertEqual(files[try XCTUnwrap(committed.customCoverImageFileName)], new)
        XCTAssertEqual(files.count, 2) // same staged identity reused
        XCTAssertEqual(commits, 1)
    }

    func testEditorRetryAfterUnknownReadbackReusesStableIdentityAndActualUniqueName() throws {
        let transaction = BearyDiaryBookStore.EditorTransaction(book: nil, admission: 0)
        let other = BearyDiaryBook(id: "other", name: "fixture", coverTheme: "china", createdAt: 1)
        var state = BearyDiaryBookStore.State(books: [other])
        var commits = 0
        let run: (Bool) -> BearyDiaryBook? = { confirmed in
            transaction.commit(name: "fixture", theme: "china", font: nil, cover: .theme,
                isCurrent: { true }, load: { state }, stage: { _, _ in XCTFail("unexpected stage"); return false },
                publish: { _, candidate in state = candidate; return confirmed ? .confirmed : .unknown },
                readCover: { _ in nil }, didCommit: { _ in commits += 1 })
        }
        XCTAssertNil(run(false))
        XCTAssertEqual(state.books.count, 2)
        let actual = try XCTUnwrap(run(true))
        XCTAssertEqual(actual.id, transaction.bookId)
        XCTAssertEqual(actual.name, BearyDiaryBookStore.duplicateBookName("fixture", suffix: 2))
        XCTAssertEqual(state.books.count, 2)
        XCTAssertEqual(commits, 1)
    }

    func testLatePhotoCropCannotReplaceAnotherRequestOrColor() {
        typealias Cover = BearyDiaryBookStore.EditorCover
        let first = UUID()
        let next = UUID()
        XCTAssertTrue(Cover.acceptsPhotoResult(first, active: first, ownerIsCurrent: true, hasPlus: true))
        XCTAssertFalse(Cover.acceptsPhotoResult(first, active: first, ownerIsCurrent: false, hasPlus: true))
        XCTAssertFalse(Cover.acceptsPhotoResult(first, active: first, ownerIsCurrent: true, hasPlus: false))
        XCTAssertFalse(Cover.acceptsPhotoResult(first, active: next, ownerIsCurrent: true, hasPlus: true))
        XCTAssertFalse(Cover.acceptsPhotoResult(first, active: nil, ownerIsCurrent: true, hasPlus: true))
    }

    func testPhotoCoverPreservationAndReplacement() throws {
        typealias Cover = BearyDiaryBookStore.EditorCover
        func save(_ book: BearyDiaryBook, _ cover: Cover, plus: Bool) throws -> BearyDiaryBook {
            let transaction = BearyDiaryBookStore.EditorTransaction(book: book, admission: 0)
            var state = BearyDiaryBookStore.State(books: [book])
            var files: [String: Data] = [:]
            return try XCTUnwrap(transaction.commit(name: "renamed", theme: book.coverTheme,
                font: nil, cover: cover,
                isCurrent: {
                    guard case .image = cover else { return true }
                    return Cover.permitsPhotoWrite(ownerIsCurrent: true, hasPlus: plus)
                },
                load: { state }, stage: { files[$0] = $1; return true },
                publish: { _, proposed in state = proposed; return .confirmed },
                readCover: { files[$0] }, didCommit: { _ in }))
        }
        let themes = ["halloween", "spring", "china", "usa", "japan", "germany", "canada",
                      "korea", "qixi", "christmas", "newyear", "easter", "lantern", "midautumn", "muertos"]
        XCTAssertEqual(BearyDiaryBookStore.allThemeRawValues, ["none"] + themes)
        for theme in themes {
            let old = BearyDiaryBook(id: "fixture", name: "old", coverTheme: theme, createdAt: 1)
            XCTAssertEqual(try save(old, .theme, plus: false).coverTheme, theme)
        }
        var photo = BearyDiaryBook(id: "fixture", name: "old", coverTheme: "china", createdAt: 1)
        photo.customCoverImageKey = "remote"
        XCTAssertEqual(try save(photo, .preserve, plus: false).customCoverImageKey, "remote")
        photo.customCoverImageFileName = "local.jpg"
        let retained = try save(photo, .preserve, plus: false)
        XCTAssertEqual(retained.customCoverImageFileName, "local.jpg")
        XCTAssertEqual(retained.customCoverImageKey, "remote")
        XCTAssertEqual(try save(photo, .color("#123456"), plus: false).customCoverColorHex, "#123456")
        let replacement = try save(photo, .image(Data([1])), plus: true)
        XCTAssertNotNil(replacement.customCoverImageFileName)
        XCTAssertNotEqual(replacement.customCoverImageFileName, "local.jpg")
        XCTAssertNil(replacement.customCoverImageKey)
    }

    func testEditorPhotoPermissionIsLiveThroughStaging() {
        typealias Cover = BearyDiaryBookStore.EditorCover
        let photo = Cover.image(Data([1]))
        XCTAssertFalse(Cover.permitsPhotoWrite(ownerIsCurrent: true, hasPlus: false))
        XCTAssertFalse(Cover.permitsPhotoWrite(ownerIsCurrent: false, hasPlus: true))
        for revokePlus in [true, false] {
            var plus = true
            var owner = true
            var staged = false
            let transaction = BearyDiaryBookStore.EditorTransaction(book: nil, admission: 0)
            XCTAssertNil(transaction.commit(name: "fixture", theme: "none", font: nil, cover: photo,
                isCurrent: { Cover.permitsPhotoWrite(ownerIsCurrent: owner, hasPlus: plus) },
                load: { BearyDiaryBookStore.State(books: []) },
                stage: { _, _ in
                    staged = true
                    if revokePlus { plus = false } else { owner = false }
                    return true
                },
                publish: { _, _ in XCTFail("published after revocation"); return .confirmed },
                readCover: { _ in nil }, didCommit: { _ in XCTFail("reported success") }))
            XCTAssertTrue(staged)
        }
    }

    func testEditorRejectsDeletedOrChangedBookBeforeStaging() {
        let original = BearyDiaryBook(id: "fixture", name: "old", coverTheme: "china", createdAt: 1)
        let transaction = BearyDiaryBookStore.EditorTransaction(book: original, admission: 0)
        var changed = original
        changed.name = "other"
        for books in [[], [changed]] {
            let state = BearyDiaryBookStore.State(books: books)
            XCTAssertNil(transaction.commit(name: "new", theme: "china", font: nil, cover: .image(Data([2])),
                isCurrent: { true }, load: { state },
                stage: { _, _ in XCTFail("staged stale bytes"); return true },
                publish: { _, _ in XCTFail("published stale book"); return .confirmed },
                readCover: { _ in nil }, didCommit: { _ in XCTFail("reported success") }))
        }
    }

    func testEditorClearAdmissionRejectsOldTransactionWithoutDiskAccess() {
        let admission = BearyDiaryBookStore.editorAdmission()
        let transaction = BearyDiaryBookStore.EditorTransaction(book: nil, admission: admission)
        BearyDiaryBookStore.beginEditorClear()
        XCTAssertNil(BearyDiaryBookStore.editorAdmission())
        XCTAssertNil(BearyDiaryBookStore.saveEditorBook(accountId: -1, transaction: transaction,
            name: "fixture", theme: "china", font: nil, cover: .theme, ownerIsCurrent: { true }))
        BearyDiaryBookStore.endEditorClear()
        XCTAssertNotEqual(admission, BearyDiaryBookStore.editorAdmission())
        XCTAssertNil(BearyDiaryBookStore.saveEditorBook(accountId: -1, transaction: transaction,
            name: "fixture", theme: "china", font: nil, cover: .theme, ownerIsCurrent: { true }))
    }

    func testEditorUnknownFirstPublicationCannotResurrectAbsentBook() {
        let transaction = BearyDiaryBookStore.EditorTransaction(book: nil, admission: 0)
        var state = BearyDiaryBookStore.State()
        var publications = 0
        func run() -> BearyDiaryBook? {
            transaction.commit(name: "fixture", theme: "china", font: nil, cover: .theme,
                isCurrent: { true }, load: { state }, stage: { _, _ in false },
                publish: { _, proposed in
                    publications += 1
                    state = proposed
                    return .unknown
                },
                readCover: { _ in nil }, didCommit: { _ in XCTFail("unknown confirmed") })
        }
        XCTAssertNil(run())
        XCTAssertEqual(state.books.count, 1)
        state.books.removeAll() // A later legitimate deletion.
        XCTAssertNil(run())
        XCTAssertEqual(publications, 1)
        XCTAssertTrue(state.books.isEmpty)
    }

    func testEditorCoverIntentDoesNotLosePendingImageOnReopen() {
        typealias Intent = BearyDiaryBookStore.EditorCoverIntent
        let newImage = Intent.original.acceptingCustom(hasImage: true, imageChanged: true, previousWasCustom: true)
        XCTAssertEqual(newImage, .image)
        XCTAssertEqual(newImage.acceptingCustom(hasImage: true, imageChanged: false, previousWasCustom: true), .image)
        XCTAssertEqual(Intent.original.acceptingCustom(hasImage: true, imageChanged: false, previousWasCustom: true), .original)
        let newColor = newImage.acceptingCustom(hasImage: false, imageChanged: false, previousWasCustom: true)
        XCTAssertEqual(newColor, .color)
        XCTAssertEqual(newColor.acceptingCustom(hasImage: true, imageChanged: true, previousWasCustom: true), .image)
        XCTAssertEqual(Intent.theme.acceptingCustom(hasImage: true, imageChanged: false, previousWasCustom: false), .image)
    }

    func testEditorOwnerChangeDuringStageOrPublishCannotReportSuccess() {
        for changesDuringStage in [true, false] {
            let transaction = BearyDiaryBookStore.EditorTransaction(book: nil, admission: 0)
            var current = true
            var state = BearyDiaryBookStore.State()
            var files: [String: Data] = [:]
            var publishCount = 0
            XCTAssertNil(transaction.commit(name: "fixture", theme: "china", font: nil, cover: .image(Data([1])),
                isCurrent: { current }, load: { state },
                stage: { file, bytes in
                    files[file] = bytes
                    if changesDuringStage { current = false }
                    return true
                },
                publish: { _, proposed in
                    publishCount += 1
                    state = proposed
                    current = false
                    return .confirmed
                },
                readCover: { files[$0] }, didCommit: { _ in XCTFail("stale owner confirmed") }))
            XCTAssertEqual(publishCount, changesDuringStage ? 0 : 1)
            XCTAssertEqual(state.books.count, changesDuringStage ? 0 : 1)
            XCTAssertEqual(files.count, 1) // No blind rollback of uncertain bytes.
        }
    }

    func testEditorPrimaryProofRejectsMissingPrimaryWithRecoveryRemnants() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("synthetic-books.json")
        let empty = BearyDiaryBookStore.State()
        func load() -> BearyDiaryBookStore.State? {
            BearyAuxStoreGuard.completeExportFile(BearyDiaryBookStore.State.self, at: file, empty: empty)
        }
        XCTAssertEqual(load(), empty)
        let backup = BearyAuxStoreGuard.lastGoodURL(for: file)
        try JSONEncoder().encode(empty).write(to: backup)
        XCTAssertNil(load())
        try FileManager.default.removeItem(at: backup)
        let quarantine = URL(fileURLWithPath: file.path + ".corrupt-fixture")
        try Data([1]).write(to: quarantine)
        XCTAssertNil(load())
        let primary = BearyDiaryBookStore.State(books: [
            BearyDiaryBook(id: "fixture", name: "Fixture", coverTheme: "china", createdAt: 1)])
        try JSONEncoder().encode(primary).write(to: file)
        XCTAssertEqual(load(), primary)
    }

    func testInboxAssignmentRetriesAndPreservesLaterManualChoice() throws {
        let book = try XCTUnwrap(BearyDiaryBookStore.createBook(accountId: testAccountId, name: "Inbox", coverTheme: "china"))
        let id = UUID().uuidString
        let file = try XCTUnwrap(BearyDiaryBookStore.fileURL(accountId: testAccountId))
        let original = try Data(contentsOf: file)
        let lastGood = BearyAuxStoreGuard.lastGoodURL(for: file)
        XCTAssertTrue(FileManager.default.fileExists(atPath: lastGood.path))
        try FileManager.default.removeItem(at: file)
        XCTAssertFalse(BearyDiaryBookStore.completeInboxAssignment(accountId: testAccountId, entryId: id, bookId: book.id, bookName: nil))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        try original.write(to: file)
        let corrupt = URL(fileURLWithPath: file.path + ".corrupt-inbox-fixture")
        try Data([0]).write(to: corrupt)
        XCTAssertFalse(BearyDiaryBookStore.completeInboxAssignment(accountId: testAccountId, entryId: id, bookId: book.id, bookName: nil))
        try FileManager.default.removeItem(at: corrupt)
        try Data("{\"schemaVersion\":999}".utf8).write(to: file)
        XCTAssertFalse(BearyDiaryBookStore.completeInboxAssignment(accountId: testAccountId, entryId: id, bookId: book.id, bookName: nil))
        try original.write(to: file)
        XCTAssertTrue(BearyDiaryBookStore.completeInboxAssignment(accountId: testAccountId, entryId: id, bookId: book.id, bookName: nil))
        XCTAssertEqual(BearyDiaryBookStore.bookId(forEntryId: id, accountId: testAccountId), book.id)
        let requests: [BearyDiaryBookStore.InboxAssignmentRequest] = [.init(entryId: id, bookId: book.id, bookName: nil)]
        let proof = try XCTUnwrap(BearyDiaryBookStore.confirmInboxAssignments(accountId: testAccountId,
            requests: requests, ownerIsCurrent: { true }))
        XCTAssertTrue(proof.isCurrent)
        var starts = 0
        XCTAssertTrue(proof.submitIfCurrent { starts += 1; return true })
        XCTAssertTrue(BearyDiaryBookStore.assign(accountId: testAccountId, entryId: id, bookId: nil))
        XCTAssertFalse(proof.isCurrent)
        XCTAssertFalse(proof.submitIfCurrent { starts += 1; return true })
        XCTAssertEqual(starts, 1)
        XCTAssertTrue(BearyDiaryBookStore.completeInboxAssignment(accountId: testAccountId, entryId: id, bookId: book.id, bookName: nil))
        XCTAssertNil(BearyDiaryBookStore.bookId(forEntryId: id, accountId: testAccountId))
        XCTAssertTrue(BearyDiaryBookStore.completeInboxAssignment(accountId: testAccountId, entryId: "missing", bookId: "missing", bookName: nil))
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

    func testCreateAndRenameSameNameGetsSuffix() throws {
        _ = try XCTUnwrap(BearyDiaryBookStore.createBook(accountId: testAccountId, name: "Work", coverTheme: "china"))
        let second = try XCTUnwrap(BearyDiaryBookStore.createBook(accountId: testAccountId, name: "Work", coverTheme: "japan"))
        XCTAssertEqual(second.name, "Work（2）")
        let third = try XCTUnwrap(BearyDiaryBookStore.createBook(accountId: testAccountId, name: "Work", coverTheme: "korea"))
        XCTAssertEqual(third.name, "Work（3）")
        // 改名撞同名自动后缀；改回自己原名不后缀。
        XCTAssertTrue(BearyDiaryBookStore.renameBook(accountId: testAccountId, bookId: third.id, name: "Work", coverTheme: "korea"))
        XCTAssertEqual(BearyDiaryBookStore.loadBooks(accountId: testAccountId).first(where: { $0.id == third.id })?.name, "Work（3）")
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

    // MARK: - JSON 导出合并（本地化批4支13）

    private func exportEntry(id: String?, content: String, createdAt: Int) throws -> Entry {
        let idField = id.map { "\"id\":\"\($0)\"," } ?? ""
        let json = "{\(idField)\"content\":\"\(content)\",\"created_at\":\(createdAt)}"
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(Entry.self, from: Data(json.utf8))
    }

    func testMergedExportEntriesLocalWinsAndDedupes() throws {
        let server = [try exportEntry(id: "a", content: "server-a", createdAt: 200),
                      try exportEntry(id: "b", content: "server-b", createdAt: 100)]
        let local = [try exportEntry(id: "a", content: "local-a", createdAt: 200),
                     try exportEntry(id: "c", content: "local-c", createdAt: 300)]
        let merged = BearyDiaryBookStore.mergedExportEntries(serverEntries: server, localEntries: local)
        XCTAssertEqual(merged.map { $0.id }, ["c", "a", "b"])
        XCTAssertEqual(merged.first { $0.id == "a" }?.content, "local-a")
    }

    func testMergedExportEntriesKeepsNoIdEntriesFromBothSides() throws {
        let server = [try exportEntry(id: nil, content: "server", createdAt: 100)]
        let local = [try exportEntry(id: nil, content: "local", createdAt: 200)]
        let merged = BearyDiaryBookStore.mergedExportEntries(serverEntries: server, localEntries: local)
        XCTAssertEqual(merged.map { $0.content }, ["local", "server"])
    }

    func testCompleteBookExportDoesNotHealStalePrimary() throws {
        let url = try XCTUnwrap(BearyDiaryBookStore.fileURL(accountId: testAccountId))
        XCTAssertNotNil(BearyDiaryBookStore.createBook(accountId: testAccountId, name: "Old", coverTheme: "none"))
        let backup = BearyAuxStoreGuard.lastGoodURL(for: url)
        let oldBytes = try Data(contentsOf: backup)
        let corrupt = Data("broken primary".utf8)
        try corrupt.writeAtomically(to: url)
        XCTAssertNil(BearyDiaryBookStore.completeExportState(accountId: testAccountId))
        XCTAssertEqual(try Data(contentsOf: url), corrupt)
        XCTAssertEqual(try Data(contentsOf: backup), oldBytes)
        try FileManager.default.removeItem(at: url)
        XCTAssertNil(BearyDiaryBookStore.completeExportState(accountId: testAccountId))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(try Data(contentsOf: backup), oldBytes)
    }

    func testCompleteCollectionExportRefusesCorruptBookState() throws {
        let url = try XCTUnwrap(BearyDiaryBookStore.fileURL(accountId: testAccountId))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("invalid book state".utf8).writeAtomically(to: url)
        XCTAssertNil(BearyExportCollections.collectExport(accountId: testAccountId, requireComplete: true))
    }

    func testSampleExportProjectionUsesReservedIDsNotContentOrCompleteness() throws {
        BearySyncTestHelpers.purgeSyncStores(accountId: testAccountId)
        defer { BearySyncTestHelpers.purgeSyncStores(accountId: testAccountId) }
        let sample = BearySyncTestHelpers.makeEntry(id: "sample-1", createdAtMs: 1735689600000, content: "fictional same text")
        let genuine = BearySyncTestHelpers.makeEntry(id: "fixture-real-entry", createdAtMs: 1735689600000, content: sample.content)
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: "2025-01-01", entries: [sample, genuine]))
        XCTAssertTrue(BearyEntrySyncStore.writeCompletion(accountId: testAccountId, entryCount: 2))
        let complete = BearyDiaryBookStore.localExportEntries(accountId: testAccountId)
        XCTAssertTrue(complete.complete)
        XCTAssertEqual(complete.entries.compactMap { $0.id }, [genuine.id].compactMap { $0 })
        XCTAssertEqual(BearyDiaryBookStore.completeExportEntries(accountId: testAccountId)?.count, 2)
        BearyEntrySyncStore.removeCompletion(accountId: testAccountId)
        let partial = BearyDiaryBookStore.localExportEntries(accountId: testAccountId)
        XCTAssertFalse(partial.complete)
        XCTAssertEqual(partial.entries.compactMap { $0.id }, [genuine.id].compactMap { $0 })
        let merged = BearyDiaryBookStore.mergedExportEntries(serverEntries: [sample, genuine], localEntries: [sample])
        XCTAssertEqual(merged.compactMap { $0.id }, [genuine.id].compactMap { $0 })
        XCTAssertEqual(BearyDiaryBookStore.jsonShareEntries([sample, genuine]).compactMap { $0.id }, [genuine.id].compactMap { $0 })
    }

    func testOrdinaryExportRejectsProtectedAndAmbiguousRows() {
        var normal = BearySyncTestHelpers.makeEntry(id: "ordinary", createdAtMs: 1735689600000)
        normal.localOrigin = true
        var locked = normal
        locked.faceLocked = 1
        var vault = normal
        vault.archived = 1
        var device = normal
        device.deviceOnly = true
        var invalid = normal
        invalid.faceLocked = 2
        var ambiguous = normal
        ambiguous.faceLockedAt = 123
        var missing = normal
        missing.id = nil
        var stale = normal
        stale.updatedAt = 0
        let excluded = [locked, vault, device, invalid, ambiguous, missing, stale]
        XCTAssertTrue(BearyDiaryBookStore.jsonShareEntries(excluded).isEmpty)
        XCTAssertEqual(BearyDiaryBookStore.jsonShareEntries([normal]).first?.id, normal.id)
    }

    func testOrdinaryExportSeparatesLocalArchiveAndServerOwnership() throws {
        var original = BearySyncTestHelpers.makeEntry(id: "ordinary-owner", createdAtMs: 1735689600000)
        original.authorId = 42
        original.faceLocked = 0
        original.archived = 0
        original.images = [String(repeating: "a", count: 64)]
        let record = try XCTUnwrap(BearyCloudKitRecord.record(for: original))
        let local = try XCTUnwrap(BearyCloudKitRecord.entry(from: record))
        XCTAssertNil(local.authorId)
        XCTAssertEqual(local.images, original.images)
        XCTAssertTrue(BearyDiaryBookStore.ordinaryExportAllows(local))
        XCTAssertFalse(BearyDiaryBookStore.ordinaryExportServerAllows(local, accountId: 42))

        var former = original
        former.authorId = 77
        var guest = original
        guest.authorId = -1
        for row in [former, guest] {
            let decoded = try JSONDecoder().decode(Entry.self, from: JSONEncoder().encode(row))
            XCTAssertTrue(BearyDiaryBookStore.ordinaryExportAllows(decoded))
            XCTAssertFalse(BearyDiaryBookStore.ordinaryExportServerAllows(decoded, accountId: 42))
        }
        XCTAssertTrue(BearyDiaryBookStore.ordinaryExportServerAllows(original, accountId: 42))
        var otherViewer = original
        otherViewer.isMine = false
        XCTAssertFalse(BearyDiaryBookStore.ordinaryExportServerAllows(otherViewer, accountId: 42))

        let trash = TrashItem(id: "ordinary-owner", content: original.content,
                              createdAt: original.createdAt, publishAt: nil, deletedAt: 1735689600001,
                              daysLeft: nil, entrySnapshot: original)
        let trashRecord = try XCTUnwrap(BearyCloudKitRecord.record(forTrash: trash))
        let snapshot = try XCTUnwrap(BearyCloudKitRecord.trashItem(from: trashRecord)?.entrySnapshot)
        XCTAssertNil(snapshot.authorId)
        XCTAssertTrue(BearyDiaryBookStore.ordinaryExportAllows(snapshot))

        var locked = local
        locked.faceLocked = 1
        var vaulted = local
        vaulted.archived = 1
        var deviceOnly = local
        deviceOnly.deviceOnly = true
        for row in [locked, vaulted, deviceOnly] {
            XCTAssertFalse(BearyDiaryBookStore.ordinaryExportAllows(row))
            XCTAssertFalse(BearyDiaryBookStore.ordinaryExportServerAllows(row, accountId: 42))
        }
        XCTAssertTrue(BearyDiaryBookStore.ordinaryExportLocalProofAllows(primary: [local], complete: [local]) { true })
        XCTAssertFalse(BearyDiaryBookStore.ordinaryExportLocalProofAllows(primary: [local], complete: nil) { true })
        XCTAssertFalse(BearyDiaryBookStore.ordinaryExportLocalProofAllows(primary: [local], complete: []) { true })
        XCTAssertFalse(BearyDiaryBookStore.ordinaryExportLocalProofAllows(primary: [local, local], complete: [local, local]) { true })
        XCTAssertFalse(BearyDiaryBookStore.ordinaryExportLocalProofAllows(primary: [local], complete: [local]) { false })
        var newer = local
        newer.updatedAt = (local.updatedAt ?? 1735689600000) + 1
        XCTAssertFalse(BearyDiaryBookStore.ordinaryExportLocalProofAllows(primary: [local], complete: [newer]) { true })
        XCTAssertFalse(BearyDiaryBookStore.ordinaryExportLocalProofAllows(primary: [local], complete: [locked]) { true })
        var checks = 0
        XCTAssertFalse(BearyDiaryBookStore.ordinaryExportLocalProofAllows(primary: [local], complete: [local]) {
            checks += 1
            return checks == 1
        })
    }

    func testCommentExportChecksActualBytesWithoutRepairingSource() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let good = root.appendingPathComponent("ordinary")
        let corrupt = root.appendingPathComponent("swapped")
        let visible = Data("visible-comment".utf8)
        let secret = Data("excluded-image".utf8)
        try visible.write(to: good)
        try secret.write(to: corrupt)
        let hash = BearyBackupPackage.sha256(data: visible)
        let row = BearyCommentSyncRecord(uuid: "fixture", entryId: "normal", content: "note",
                                         imageHash: hash, createdAt: 1, deleted: false)
        var legacy = row
        legacy.imageHash = "unverified"
        var deleted = row
        deleted.deleted = true
        XCTAssertTrue(BearyExportCollections.verifiedCommentImages([legacy, deleted]) { _ in
            XCTFail("Untrusted references must not request bytes")
            return [good]
        }.isEmpty)
        XCTAssertTrue(BearyExportCollections.verifiedCommentImages([row]) { _ in [corrupt] }.isEmpty)
        let images = BearyExportCollections.verifiedCommentImages([row, row]) { _ in [corrupt, good] }
        XCTAssertEqual(images, [hash: visible.base64EncodedString()])
        XCTAssertEqual(try Data(contentsOf: corrupt), secret)
        XCTAssertEqual(try Data(contentsOf: good), visible)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).count, 2)
    }

    func testOrdinaryArchiveRejectsSwappedPhotoAndKeepsSharedBytes() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("source")
        let dest = dir.appendingPathComponent("staged")
        let shared = Data("ordinary-shared".utf8)
        let hidden = Data("private-only".utf8)
        try shared.write(to: src)
        let hash = try XCTUnwrap(BearyBackupPackage.sha256(fileURL: src)?.hex)
        var attempted = false
        XCTAssertFalse(BearyBackupPackage.stageExportMedia(source: src, destination: dest, expectedHash: hash) {
            _, output in
            attempted = true
            try hidden.write(to: output)
            XCTAssertEqual(try Data(contentsOf: output), hidden)
        })
        XCTAssertTrue(attempted)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dest.path))
        XCTAssertEqual(try Data(contentsOf: src), shared)
        // Retry with the very same URL, after a rejected file of a different length.
        XCTAssertTrue(BearyBackupPackage.stageExportMedia(source: src, destination: dest, expectedHash: hash))
        XCTAssertEqual(try Data(contentsOf: dest), shared)
        XCTAssertEqual(try Data(contentsOf: src), shared)
        XCTAssertEqual(BearyBackupPackage.sha256(fileURL: dest)?.hex, hash)
        let zip = dir.appendingPathComponent("out.zip")
        XCTAssertTrue(BearyBackupPackage.writeZip(files: [("media/1", .file(dest))], to: zip))
        let result = try Data(contentsOf: zip)
        XCTAssertNotNil(result.range(of: shared))
        XCTAssertNil(result.range(of: hidden))
    }

    func testOrdinaryMediaVerificationReadsCurrentFileAtReusedURL() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: dir) }
        let url = dir.appendingPathComponent("reused")
        let bytes = Data("ordinary-shared".utf8)
        let hash = BearyBackupPackage.sha256(data: bytes)
        try Data("private-only".utf8).write(to: url)
        let old = try url.resourceValues(forKeys: [.fileSizeKey])
        XCTAssertEqual(old.fileSize, 12)
        try bytes.write(to: url, options: .atomic)
        XCTAssertEqual(BearyBackupPackage.verifiedExportMediaSize(at: url, expectedHash: hash), Int64(bytes.count))
        try Data(repeating: 0x78, count: bytes.count).write(to: url, options: .atomic)
        XCTAssertNil(BearyBackupPackage.verifiedExportMediaSize(at: url, expectedHash: hash))
        let link = dir.appendingPathComponent("link")
        try fm.createSymbolicLink(at: link, withDestinationURL: url)
        XCTAssertNil(BearyBackupPackage.verifiedExportMediaSize(at: link, expectedHash: nil))
    }

    func testLocalExportEntriesEmptyBucketIsComplete() {
        BearySyncTestHelpers.purgeSyncStores(accountId: testAccountId)
        defer { BearySyncTestHelpers.purgeSyncStores(accountId: testAccountId) }
        let result = BearyDiaryBookStore.localExportEntries(accountId: 987650013)
        XCTAssertTrue(result.entries.isEmpty)
        XCTAssertTrue(result.complete)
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

    func testCustomCoverImageKeyRoundTrip() throws {
        let book = try XCTUnwrap(BearyDiaryBookStore.createBook(accountId: testAccountId, name: "Work", coverTheme: "china", customCoverImageKey: "7/1700000000000_abcdef12.jpg"))
        XCTAssertEqual(book.customCoverImageKey, "7/1700000000000_abcdef12.jpg")
        XCTAssertEqual(BearyDiaryBookStore.loadBooks(accountId: testAccountId).first?.customCoverImageKey, "7/1700000000000_abcdef12.jpg")
        // 改回主题清掉 key
        XCTAssertTrue(BearyDiaryBookStore.renameBook(accountId: testAccountId, bookId: book.id, name: "Work", coverTheme: "japan"))
        XCTAssertNil(BearyDiaryBookStore.loadBooks(accountId: testAccountId).first?.customCoverImageKey)
    }

    func testSetCoverImageFileNameOnlyTouchesFileName() throws {
        let book = try XCTUnwrap(BearyDiaryBookStore.createBook(accountId: testAccountId, name: "Work", coverTheme: "china", customCoverImageKey: "7/1700000000000_abcdef12.jpg"))
        let before = BearyDiaryBookStore.loadBooks(accountId: testAccountId).first
        XCTAssertTrue(BearyDiaryBookStore.setCoverImageFileName(accountId: testAccountId, bookId: book.id, fileName: book.id + ".jpg"))
        let after = try XCTUnwrap(BearyDiaryBookStore.loadBooks(accountId: testAccountId).first)
        XCTAssertEqual(after.customCoverImageFileName, book.id + ".jpg")
        // 只补记文件名：updatedAt 不动、key 不动（不是内容改动，不触发同步）。
        XCTAssertEqual(after.updatedAt, before?.updatedAt)
        XCTAssertEqual(after.customCoverImageKey, "7/1700000000000_abcdef12.jpg")
        XCTAssertFalse(BearyDiaryBookStore.setCoverImageFileName(accountId: testAccountId, bookId: "missing", fileName: "x.jpg"))
    }

    /// 远端赢时 key 与纯色以远端为准；key 变了旧指针清掉，保留旧图字节。
    func testApplySyncedBooksAdoptsRemoteCoverKeyAndColor() throws {
        let book = try XCTUnwrap(BearyDiaryBookStore.createBook(accountId: testAccountId, name: "Work", coverTheme: "china", customCoverColorHex: "#112233"))
        let data = Data([0xFF, 0xD8, 0xFF, 0xE0])
        let fileName = try XCTUnwrap(BearyDiaryBookStore.saveCoverImage(accountId: testAccountId, bookId: book.id, data: data))
        XCTAssertTrue(BearyDiaryBookStore.renameBook(accountId: testAccountId, bookId: book.id, name: "Work", coverTheme: "china", customCoverImageFileName: fileName, customCoverImageKey: "7/1700000000000_abcdef12.jpg", customCoverColorHex: "#112233"))
        var remote = BearyDiaryBook(id: book.id, name: "Work2", coverTheme: "japan", createdAt: book.createdAt)
        remote.customCoverImageKey = "7/1700000003000_12345678.png"
        remote.customCoverColorHex = "#445566"
        XCTAssertTrue(BearyDiaryBookStore.applySyncedBooks(bookUpserts: [remote], deletedBookIds: [], assignmentChanges: [], forAccount: testAccountId))
        let loaded = try XCTUnwrap(BearyDiaryBookStore.loadBooks(accountId: testAccountId).first)
        XCTAssertEqual(loaded.customCoverImageKey, "7/1700000003000_12345678.png")
        XCTAssertEqual(loaded.customCoverColorHex, "#445566")
        XCTAssertNil(loaded.customCoverImageFileName)
        XCTAssertEqual(BearyDiaryBookStore.loadCoverImageData(accountId: testAccountId, fileName: fileName), data)
    }

    /// 远端 key 与本地已存 key 相同（只改名）：本地图文件保留，不重下。
    func testApplySyncedBooksKeepsLocalFileWhenKeyMatches() throws {
        let book = try XCTUnwrap(BearyDiaryBookStore.createBook(accountId: testAccountId, name: "Work", coverTheme: "china"))
        let data = Data([0xFF, 0xD8, 0xFF, 0xE0])
        let fileName = try XCTUnwrap(BearyDiaryBookStore.saveCoverImage(accountId: testAccountId, bookId: book.id, data: data))
        XCTAssertTrue(BearyDiaryBookStore.renameBook(accountId: testAccountId, bookId: book.id, name: "Work", coverTheme: "china", customCoverImageFileName: fileName, customCoverImageKey: "7/1700000000000_abcdef12.jpg"))
        var remote = BearyDiaryBook(id: book.id, name: "Work2", coverTheme: "japan", createdAt: book.createdAt)
        remote.customCoverImageKey = "7/1700000000000_abcdef12.jpg"
        XCTAssertTrue(BearyDiaryBookStore.applySyncedBooks(bookUpserts: [remote], deletedBookIds: [], assignmentChanges: [], forAccount: testAccountId))
        let loaded = try XCTUnwrap(BearyDiaryBookStore.loadBooks(accountId: testAccountId).first)
        XCTAssertEqual(loaded.customCoverImageFileName, fileName)
        XCTAssertEqual(BearyDiaryBookStore.loadCoverImageData(accountId: testAccountId, fileName: fileName), data)
    }

    /// 远端无 key、无色（对端清掉了自定义封面）：本地已同步过的封面指针清掉，旧字节保留待统一回收。
    func testApplySyncedBooksRemoteWithoutCoverClearsLocalCover() throws {
        let book = try XCTUnwrap(BearyDiaryBookStore.createBook(accountId: testAccountId, name: "Work", coverTheme: "china", customCoverColorHex: "#112233"))
        let data = Data([0xFF, 0xD8, 0xFF, 0xE0])
        let fileName = try XCTUnwrap(BearyDiaryBookStore.saveCoverImage(accountId: testAccountId, bookId: book.id, data: data))
        XCTAssertTrue(BearyDiaryBookStore.renameBook(accountId: testAccountId, bookId: book.id, name: "Work", coverTheme: "china", customCoverImageFileName: fileName, customCoverImageKey: "7/1700000000000_abcdef12.jpg", customCoverColorHex: "#112233"))
        let remote = BearyDiaryBook(id: book.id, name: "Work2", coverTheme: "japan", createdAt: book.createdAt)
        XCTAssertTrue(BearyDiaryBookStore.applySyncedBooks(bookUpserts: [remote], deletedBookIds: [], assignmentChanges: [], forAccount: testAccountId))
        let loaded = try XCTUnwrap(BearyDiaryBookStore.loadBooks(accountId: testAccountId).first)
        XCTAssertNil(loaded.customCoverImageKey)
        XCTAssertNil(loaded.customCoverColorHex)
        XCTAssertNil(loaded.customCoverImageFileName)
        XCTAssertEqual(BearyDiaryBookStore.loadCoverImageData(accountId: testAccountId, fileName: fileName), data)
    }

    /// 旧版只存本地的封面（有文件、无 key）：远端同名改动（也无 key）不洗掉它，
    /// 推本时自愈上传；纯色同理保留。
    func testApplySyncedBooksKeepsUnsyncedLegacyCover() throws {
        let book = try XCTUnwrap(BearyDiaryBookStore.createBook(accountId: testAccountId, name: "Work", coverTheme: "china", customCoverColorHex: "#112233"))
        let data = Data([0xFF, 0xD8, 0xFF, 0xE0])
        let fileName = try XCTUnwrap(BearyDiaryBookStore.saveCoverImage(accountId: testAccountId, bookId: book.id, data: data))
        XCTAssertTrue(BearyDiaryBookStore.renameBook(accountId: testAccountId, bookId: book.id, name: "Work", coverTheme: "china", customCoverImageFileName: fileName, customCoverColorHex: "#112233"))
        let remote = BearyDiaryBook(id: book.id, name: "Work2", coverTheme: "japan", createdAt: book.createdAt)
        XCTAssertTrue(BearyDiaryBookStore.applySyncedBooks(bookUpserts: [remote], deletedBookIds: [], assignmentChanges: [], forAccount: testAccountId))
        let loaded = try XCTUnwrap(BearyDiaryBookStore.loadBooks(accountId: testAccountId).first)
        XCTAssertEqual(loaded.name, "Work2")
        XCTAssertNil(loaded.customCoverImageKey)
        XCTAssertEqual(loaded.customCoverColorHex, "#112233")
        XCTAssertEqual(loaded.customCoverImageFileName, fileName)
        XCTAssertEqual(BearyDiaryBookStore.loadCoverImageData(accountId: testAccountId, fileName: fileName), data)
    }

    // MARK: - 默认两本身份与存量重复清理（2026-12-13 八本事故）

    /// 免费额度计数：默认两本不占额，默认本外 1 本即到上限。
    func testExtraBookCountExcludesDefaultBooks() {
        func book(_ id: String, _ name: String) -> BearyDiaryBook {
            return BearyDiaryBook(id: id, name: name, coverTheme: "none", createdAt: 0)
        }
        let defaults = [book(BearyDiaryBookStore.defaultLifeBookId, lifeName),
                        book(BearyDiaryBookStore.defaultWorkBookId, workName)]
        // 默认两本不占额：免费还能再建 1 本。
        XCTAssertEqual(BearyDiaryBookStore.extraBookCount(in: defaults, lifeName: lifeName, workName: workName), 0)
        // 默认本外 1 本即到免费上限。
        XCTAssertEqual(BearyDiaryBookStore.extraBookCount(in: defaults + [book("custom-1", "Trip")],
                                                          lifeName: lifeName, workName: workName), 1)
        // 存量随机 id 的默认本按默认名认，同样不占额。
        XCTAssertEqual(BearyDiaryBookStore.extraBookCount(in: [book("legacy-1", lifeName), book("legacy-2", workName)],
                                                          lifeName: lifeName, workName: workName), 0)
        // 改过名的默认本靠固定 id 认，不占额。
        XCTAssertEqual(BearyDiaryBookStore.extraBookCount(in: [book(BearyDiaryBookStore.defaultLifeBookId, "Daily")],
                                                          lifeName: lifeName, workName: workName), 0)
        // 同名重复本只免一本：第二本同名照常占额，不绕额度。
        XCTAssertEqual(BearyDiaryBookStore.extraBookCount(in: [book("legacy-1", lifeName), book("legacy-2", lifeName)],
                                                          lifeName: lifeName, workName: workName), 1)
        // 固定 id 默认本改名后，同名自定义本照常占额。
        XCTAssertEqual(BearyDiaryBookStore.extraBookCount(in: [book(BearyDiaryBookStore.defaultLifeBookId, "Daily"),
                                                               book("custom-1", lifeName)],
                                                          lifeName: lifeName, workName: workName), 1)
    }

    /// 播种用固定 id 且幂等：重复调不添本；标记清掉重播也不添（固定 id 在位）。
    func testEnsureDefaultBooksSeededUsesFixedIdsAndIsIdempotent() {
        XCTAssertTrue(BearyDiaryBookStore.ensureDefaultBooksSeeded(accountId: testAccountId, lifeName: lifeName, workName: workName))
        var books = BearyDiaryBookStore.loadBooks(accountId: testAccountId)
        XCTAssertEqual(books.count, 2)
        XCTAssertTrue(books.allSatisfy { $0.coverTheme == "none" })
        XCTAssertEqual(Set(books.compactMap { $0.customCoverColorHex }), ["#F3E7D7", "#A8C3BC"])
        XCTAssertEqual(Set(books.map { $0.id }),
                       [BearyDiaryBookStore.defaultLifeBookId, BearyDiaryBookStore.defaultWorkBookId])
        XCTAssertTrue(BearyDiaryBookStore.ensureDefaultBooksSeeded(accountId: testAccountId, lifeName: lifeName, workName: workName))
        XCTAssertEqual(BearyDiaryBookStore.loadBooks(accountId: testAccountId).count, 2)
        // 模拟新桶标记丢失（重装／跨桶）：固定 id 已在位仍不重复播种。
        var state = BearyDiaryBookStore.loadState(accountId: testAccountId)
        state.defaultsSeeded = false
        XCTAssertTrue(BearyDiaryBookStore.saveState(accountId: testAccountId, state: state))
        XCTAssertTrue(BearyDiaryBookStore.ensureDefaultBooksSeeded(accountId: testAccountId, lifeName: lifeName, workName: workName))
        books = BearyDiaryBookStore.loadBooks(accountId: testAccountId)
        XCTAssertEqual(books.count, 2)
    }

    /// 存量随机 id 同名重复本合并：只留一本，指派改指保留本不丢；
    /// 已播种桶（defaultsSeeded=true）同样清理。
    func testDeduplicateDefaultBooksMergesAssignments() throws {
        // 存量同名重复本是旧版本留下的：手动建本现在会自动加后缀，
        // 故直接写状态造存量数据，不走 createBook。
        let first = BearyDiaryBook(id: UUID().uuidString, name: lifeName, coverTheme: "china", createdAt: 1000)
        let second = BearyDiaryBook(id: UUID().uuidString, name: lifeName, coverTheme: "japan", createdAt: 2000)
        let third = BearyDiaryBook(id: UUID().uuidString, name: lifeName, coverTheme: "korea", createdAt: 3000)
        let work = BearyDiaryBook(id: UUID().uuidString, name: workName, coverTheme: "usa", createdAt: 4000)
        var legacy = BearyDiaryBookStore.State()
        legacy.books = [first, second, third, work]
        XCTAssertTrue(BearyDiaryBookStore.saveState(accountId: testAccountId, state: legacy))
        XCTAssertTrue(BearyDiaryBookStore.assign(accountId: testAccountId, entryId: "e1", bookId: second.id))
        XCTAssertTrue(BearyDiaryBookStore.assign(accountId: testAccountId, entryId: "e2", bookId: third.id))
        XCTAssertTrue(BearyDiaryBookStore.assign(accountId: testAccountId, entryId: "e3", bookId: third.id))
        var state = BearyDiaryBookStore.loadState(accountId: testAccountId)
        state.defaultsSeeded = true
        XCTAssertTrue(BearyDiaryBookStore.saveState(accountId: testAccountId, state: state))

        XCTAssertTrue(BearyDiaryBookStore.ensureDefaultBooksSeeded(accountId: testAccountId, lifeName: lifeName, workName: workName))
        let books = BearyDiaryBookStore.loadBooks(accountId: testAccountId)
        XCTAssertEqual(books.filter { $0.name == lifeName }.count, 1)
        XCTAssertEqual(books.filter { $0.name == workName }.count, 1)
        // 指派篇数最多的 third 为保留本，三篇归属全在它名下。
        XCTAssertEqual(books.first(where: { $0.name == lifeName })?.id, third.id)
        XCTAssertEqual(BearyDiaryBookStore.bookId(forEntryId: "e1", accountId: testAccountId), third.id)
        XCTAssertEqual(BearyDiaryBookStore.bookId(forEntryId: "e2", accountId: testAccountId), third.id)
        XCTAssertEqual(BearyDiaryBookStore.bookId(forEntryId: "e3", accountId: testAccountId), third.id)
        XCTAssertFalse(books.contains(where: { $0.id == first.id || $0.id == second.id }))
        // 再跑一次幂等，不再删本。
        XCTAssertTrue(BearyDiaryBookStore.ensureDefaultBooksSeeded(accountId: testAccountId, lifeName: lifeName, workName: workName))
        XCTAssertEqual(BearyDiaryBookStore.loadBooks(accountId: testAccountId).count, 2)
    }

    /// 同步拉到固定 id 默认本即置播种标记，本机不再补播另一本同名。
    func testApplySyncedDefaultBookMarksSeeded() {
        let remote = BearyDiaryBook(id: BearyDiaryBookStore.defaultLifeBookId, name: lifeName, coverTheme: "china", createdAt: 1000)
        XCTAssertTrue(BearyDiaryBookStore.applySyncedBooks(bookUpserts: [remote], deletedBookIds: [], assignmentChanges: [], forAccount: testAccountId))
        XCTAssertTrue(BearyDiaryBookStore.loadState(accountId: testAccountId).defaultsSeeded)
    }

    // MARK: - 损坏止血（隔离＋last-good 自愈＋中止写入）

    func testCorruptBooksFileAbortsCreateAndQuarantinesOriginal() throws {
        let url = try XCTUnwrap(BearyDiaryBookStore.fileURL(accountId: testAccountId))
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let corrupt = Data("{not-json".utf8)
        try corrupt.write(to: url)
        // 无 last-good：建本中止，不拿空集整表覆盖坏文件。
        XCTAssertNil(BearyDiaryBookStore.createBook(
            accountId: testAccountId, name: "Work", coverTheme: "china"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        let dir = url.deletingLastPathComponent()
        let quarantined = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
            .filter { $0.hasPrefix(url.lastPathComponent + ".corrupt-") }
        XCTAssertEqual(quarantined.count, 1)
        let kept = try Data(contentsOf: dir.appendingPathComponent(quarantined[0]))
        XCTAssertEqual(kept, corrupt)
        // 隔离后下一次操作面对真空，可重新开始，旧文件仍保留。
        XCTAssertNotNil(BearyDiaryBookStore.createBook(
            accountId: testAccountId, name: "Work", coverTheme: "china"))
        XCTAssertEqual(BearyDiaryBookStore.loadBooks(accountId: testAccountId).count, 1)
    }

    func testCorruptBooksFileHealsFromLastGood() throws {
        let book = try XCTUnwrap(BearyDiaryBookStore.createBook(
            accountId: testAccountId, name: "Work", coverTheme: "china"))
        let url = try XCTUnwrap(BearyDiaryBookStore.fileURL(accountId: testAccountId))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: BearyAuxStoreGuard.lastGoodURL(for: url).path))
        try Data("{broken".utf8).write(to: url)
        // 读即自愈：回到上一次成功保存的样子，本与指派不丢。
        XCTAssertEqual(BearyDiaryBookStore.loadBooks(accountId: testAccountId).map { $0.id }, [book.id])
        XCTAssertNotNil(BearyDiaryBookStore.createBook(
            accountId: testAccountId, name: "Life", coverTheme: "japan"))
        XCTAssertEqual(BearyDiaryBookStore.loadBooks(accountId: testAccountId).count, 2)
    }
}


final class BearyRestoreSwapTests: XCTestCase {
    func testPendingRestoreExplicitClearFailureAndRetry() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("beary_entry_attachments_-1.restore-intent")
        let draft = root.appendingPathComponent("beary_draft_v3_-1.json")
        try Data("fixture".utf8).write(to: draft)
        try Data("pending".utf8).write(to: url)
        let admission = BearyRestoreAdmission(url: url)
        let original = try XCTUnwrap(BearyEditorPreparedFile.stamp(url))
        XCTAssertNil(admission.resolve(root))
        XCTAssertFalse(BearyRestoreJournal.retireAfterClear(url, prior: original, failures: 1) {
            XCTFail("A partial clear cannot retire the recovery evidence")
            return true
        })
        XCTAssertFalse(admission.reconcile())
        XCTAssertEqual(try Data(contentsOf: url), Data("pending".utf8))
        try FileManager.default.removeItem(at: draft)
        XCTAssertFalse(BearyRestoreJournal.retireAfterClear(url, prior: original, failures: 0) { false })
        XCTAssertTrue(admission.blocked)
        XCTAssertTrue(BearyRestoreJournal.retireAfterClear(url, prior: original, failures: 0) {
            do { try FileManager.default.removeItem(at: url); return true } catch { return false }
        })
        XCTAssertTrue(admission.blocked)
        XCTAssertTrue(admission.reconcile())
        XCTAssertEqual(admission.resolve(root), root)
    }

    func testUnsignedBackupDeletionCannotAcquireFreshTimestamp() throws {
        let local = BearyDiaryAttachment(id: "same", fileName: "live", storedName: "a.txt",
                                         size: 5, mimeType: nil, updatedAt: 400)
        var stale = local
        stale.updatedAt = 100
        var legacy = stale
        legacy.updatedAt = nil
        var package = BearyBackupPackage.Payload()
        package.attachmentTombstones = [stale, legacy].map { .init(entryId: "fixture", item: $0) }
        let decoded = try JSONDecoder().decode(BearyBackupPackage.Payload.self,
                                               from: JSONEncoder().encode(package))
        XCTAssertEqual(decoded.deferredAttachmentDeletes(installed: []), 2)
        XCTAssertEqual(decoded.deferredAttachmentDeletes(installed: [local.id]), 0)
        XCTAssertEqual(decoded.attachmentTombstones.map { $0.item.updatedAt }, [100, nil])
    }

    func testOnlyNewIDsCanUseCreationAsRevision() {
        XCTAssertNil(BearyEntrySyncStore.restoreRevision(updated: nil, created: 99, existing: true, latest: 100))
        XCTAssertNil(BearyEntrySyncStore.restoreRevision(updated: 101, created: 99, existing: true, latest: 100))
        XCTAssertNil(BearyEntrySyncStore.restoreRevision(updated: 0, created: 99, existing: true, latest: 100))
        XCTAssertEqual(BearyEntrySyncStore.restoreRevision(updated: nil, created: 99, existing: false, latest: 100), 99)
        XCTAssertEqual(BearyEntrySyncStore.restoreRevision(updated: 70, created: 50, existing: true, latest: 100), 70)
    }

    func testOptionalLibraryTargetRejectsDamagedAndConflictingIndexes() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let meta = root.appendingPathComponent("meta.json")
        let hash = String(repeating: "a", count: 64)
        let stamp = DiaryStamp(x: 0.5, y: 1, width: 0.3, angle: 0, z: 1)
        let item = BearyDiaryAttachment(id: BearyDiaryAttachmentStore.shelfID("fixture", 41, hash),
            fileName: stamp.name, storedName: "stlib1.41.0.pdf", size: 4,
            mimeType: "application/pdf", contentHash: hash, updatedAt: 123)
        func admitted(_ incoming: BearyDiaryAttachment, account: Int = 41) -> Bool {
            BearyDiaryAttachmentStore.withRestoreLocks {
                BearyDiaryAttachmentStore.libraryTarget(meta, entry: "fixture", account: account,
                    incoming: [incoming]) != nil
            }
        }
        XCTAssertTrue(admitted(item))
        try fm.createDirectory(at: meta, withIntermediateDirectories: false)
        XCTAssertFalse(admitted(item))
        try fm.removeItem(at: meta)
        try Data("{".utf8).write(to: meta)
        XCTAssertFalse(admitted(item))
        XCTAssertEqual(try Data(contentsOf: meta), Data("{".utf8))
        let original = try XCTUnwrap(BearyStoreSchema.encodeArray([item], encoder: JSONEncoder()))
        try original.write(to: meta)
        XCTAssertTrue(admitted(item))
        XCTAssertFalse(admitted(item, account: 42))
        var conflict = item
        conflict.storedName = "stlib1.41.1.pdf"
        XCTAssertFalse(admitted(conflict))
        conflict.updatedAt = 122
        XCTAssertFalse(admitted(conflict))
        conflict.updatedAt = 124
        XCTAssertTrue(admitted(conflict))
        XCTAssertEqual(try Data(contentsOf: meta), original)
    }

    func testLibraryRestoreRevocationBeforeAndDuringPublication() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("source")
        try Data("incoming".utf8).write(to: source)
        for kind in [BearyRestoreJournal.Kind.day, .trash] {
            let tx = BearyRestoreJournal(url: root.appendingPathComponent("intent"),
                owner: 41, epoch: 2, kind: kind, ids: ["fixture"])
            func plan(_ name: String) throws -> BearyEditorPreparedFile {
                let target = root.appendingPathComponent(name)
                try Data("original".utf8).write(to: target)
                return try XCTUnwrap(BearyEditorPreparedFile.prepareRestore(
                    source: source, target: target, isCurrent: { true }))
            }
            let row = try plan("row"), photo = try plan("photo"), pdf = try plan("placed.pdf")
            tx.media = [photo, pdf, try plan("meta.json")]
            var current = false
            XCTAssertFalse(tx.begin(row, current: { current }))
            current = true
            XCTAssertFalse(tx.begin(row, current: { current }, checkpoint: { step in
                if step == 1 { current = false }
                return true
            }))
            tx.finish(false)
            for file in [row, photo, pdf] {
                XCTAssertEqual(try Data(contentsOf: file.target), Data("original".utf8))
            }
        }
    }

    func testRestoreIntentDiskFullAndRollbackConflict() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let intent = root.appendingPathComponent("intent")
        let tx = BearyRestoreJournal(url: intent, owner: 1, epoch: 2, kind: .day, ids: ["fixture"])
        func plan(_ name: String) throws -> BearyEditorPreparedFile {
            let source = root.appendingPathComponent("src-" + name)
            let dest = root.appendingPathComponent(name)
            try Data("old".utf8).write(to: dest)
            try Data("new".utf8).write(to: source)
            return try XCTUnwrap(BearyEditorPreparedFile.prepareRestore(
                source: source, target: dest, isCurrent: { true }))
        }
        let file = try plan("file"), row = try plan("row")
        tx.media = [file]
        XCTAssertFalse(tx.begin(row, current: { true }, beforeIntentSync: {
            throw CocoaError(.fileWriteOutOfSpace)
        }))
        XCTAssertFalse(FileManager.default.fileExists(atPath: intent.path))
        XCTAssertEqual(try Data(contentsOf: file.target), Data("old".utf8))
        XCTAssertFalse(tx.admission.blocked)
        XCTAssertTrue(tx.begin(row, current: { true }, checkpoint: { _ in
            XCTAssertNil(tx.admission.resolve(root))
            XCTAssertFalse(tx.admission.permitsPublication(nil))
            XCTAssertFalse(tx.admission.permitsPublication(UUID()))
            XCTAssertTrue(tx.admission.permitsPublication(tx.publicationToken))
            XCTAssertFalse(tx.admission.reconcile())
            return true
        }))
        XCTAssertTrue(tx.admission.blocked)
        try Data("concurrent".utf8).write(to: file.target, options: .atomic)
        tx.finish(false)
        XCTAssertFalse(BearyRestoreJournal.replay(url: intent, owner: 1, epoch: 2,
                                                   current: { true }, authorize: { _ in true }))
        XCTAssertTrue(FileManager.default.fileExists(atPath: intent.path))
        XCTAssertEqual(try Data(contentsOf: file.target), Data("concurrent".utf8))
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(file.temporary)), Data("old".utf8))
        XCTAssertEqual(try Data(contentsOf: row.target), Data("old".utf8))
    }

    func testTransportPrimaryRejectsRepairEvidenceWithoutMutatingFiles() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let meta = dir.appendingPathComponent("meta.json")
        let backup = BearyAuxStoreGuard.lastGoodURL(for: meta)
        let name = UUID().uuidString + ".pdf"
        let bytes = Data("only-primary".utf8)
        let file = dir.appendingPathComponent(name)
        let row = BearyDiaryAttachment(id: UUID().uuidString, fileName: "ordinary.pdf",
            storedName: name, size: bytes.count, mimeType: nil, updatedAt: 123)
        let raw = try JSONEncoder().encode([row])
        func read(_ current: () -> Bool = { true }) -> [BearyAttachmentSyncRecord]? {
            BearyDiaryAttachmentStore.primaryTransportRows(directory: dir, entryId: "owner", current: current)
        }
        XCTAssertEqual(read(), [])
        try bytes.write(to: file)
        XCTAssertNil(read())
        var incoming = BearyAttachmentSyncRecord(attachmentId: row.id, entryId: "owner",
            contentHash: BearyCrypto.sha256Hex(bytes), fileName: row.fileName,
            storedName: name, size: Int64(bytes.count), mimeType: nil, updatedAt: 123, deleted: 0)
        XCTAssertEqual(BearyDiaryAttachmentStore.primaryTransportRows(
            directory: dir, entryId: "owner", incoming: [incoming], current: { true }), [])
        incoming.contentHash = String(repeating: "0", count: 64)
        XCTAssertNil(BearyDiaryAttachmentStore.primaryTransportRows(
            directory: dir, entryId: "owner", incoming: [incoming], current: { true }))
        try raw.write(to: backup)
        XCTAssertNil(read())
        XCTAssertFalse(fm.fileExists(atPath: meta.path))
        try raw.write(to: meta)
        let first = try XCTUnwrap(read()?.first)
        XCTAssertEqual(first.updatedAt, 123)
        XCTAssertEqual(first.contentHash, BearyCrypto.sha256Hex(bytes))
        XCTAssertEqual(try Data(contentsOf: meta), raw)
        XCTAssertNil(read { false })
        for invalid in ["{", "[{}]", #"{"schemaVersion":99999,"items":[]}"#] {
            let bad = Data(invalid.utf8)
            try bad.write(to: meta, options: .atomic)
            XCTAssertNil(read())
            XCTAssertEqual(try Data(contentsOf: meta), bad)
        }
        try raw.write(to: meta, options: .atomic)
        var checks = 0
        XCTAssertNil(read {
            checks += 1
            if checks == 3 { try? raw.write(to: meta, options: .atomic) }
            return true
        })
        XCTAssertGreaterThanOrEqual(checks, 3)
        XCTAssertEqual(try Data(contentsOf: backup), raw)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dir.path).count, 3)
    }

    func testAttachmentTransportPinsBytesAndRejectsExpiredInventory() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let gate = BearyRestoreAdmission(url: root.appendingPathComponent("intent"))
        let source = root.appendingPathComponent("old")
        let old = Data("oldA".utf8)
        let swapped = Data("swap".utf8)
        try old.write(to: source)
        let digest = try XCTUnwrap(BearyEditorPreparedFile.hashFile(source, isCurrent: { true }))
        var revision = try XCTUnwrap(gate.withAttachmentRead { $0 })
        var opens = 0
        func stage(_ hash: String, _ check: () -> Bool = { true }) -> BearyEditorPreparedFile? {
            BearyDiaryAttachmentStore.stageTransportFile(admission: gate, revision: revision,
                hash: hash, size: 4, resolve: { opens += 1; return source }, current: check)
        }
        let token = UUID()
        XCTAssertTrue(gate.enter(token))
        XCTAssertNil(stage(digest))
        XCTAssertNil(gate.withAttachmentRead { _ in [String]() })
        gate.leave(token)
        XCTAssertNil(stage(digest))
        XCTAssertEqual(opens, 0)
        XCTAssertEqual(gate.withAttachmentRead { _ in [String]() }, [])
        revision = try XCTUnwrap(gate.withAttachmentRead { $0 })
        XCTAssertNil(stage(""))
        var checks = 0
        XCTAssertNil(stage(digest) { checks += 1; return checks < 3 })
        try swapped.write(to: source, options: .atomic)
        XCTAssertNil(stage(digest))
        try old.write(to: source, options: .atomic)
        var prepared = stage(digest)
        let url = try XCTUnwrap(prepared?.temporary)
        XCTAssertNotEqual(url, source)
        let asset = CKAsset(fileURL: url)
        let handle = try FileHandle(forReadingFrom: url)
        XCTAssertTrue(prepared?.isUnchanged() == true)
        try swapped.write(to: source, options: .atomic)
        XCTAssertFalse(prepared?.isUnchanged() == true)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(asset.fileURL)), old)
        XCTAssertEqual(try handle.read(upToCount: 4), old)
        try handle.close()
        prepared = nil
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(try Data(contentsOf: source), swapped)
    }

    func testAttachmentReaderFenceAndCorruptIntent() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let intent = root.appendingPathComponent("intent")
        let gate = BearyRestoreAdmission(url: intent)
        let revision = try XCTUnwrap(gate.beginAttachmentRead())
        let token = UUID()
        XCTAssertFalse(gate.enter(token))
        gate.endAttachmentRead()
        XCTAssertTrue(gate.enter(token))
        XCTAssertNil(gate.beginAttachmentRead(matching: revision))
        gate.leave(token)
        XCTAssertNil(gate.beginAttachmentRead(matching: revision))
        XCTAssertNotNil(gate.beginAttachmentRead())
        gate.endAttachmentRead()
        let corrupt = Data("{bad".utf8)
        try corrupt.write(to: intent)
        let launch = BearyRestoreAdmission(url: intent)
        XCTAssertTrue(launch.needsRecovery)
        XCTAssertFalse(BearyRestoreJournal.replay(url: intent, owner: 7, epoch: 3,
                                                  current: { true }, authorize: { _ in true }))
        XCTAssertFalse(launch.reconcile())
        XCTAssertNil(launch.beginAttachmentRead())
        XCTAssertEqual(try Data(contentsOf: intent), corrupt)
    }

    func testInterruptedRestoreReplaysExactPairsOnly() throws {
        typealias J = BearyRestoreJournal
        for kind in [J.Kind.day, .draft, .trash, .retry] {
            for cut in 0...4 {
                let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: root) }
                let intent = root.appendingPathComponent("intent")
                let tx = J(url: intent, owner: 7, epoch: 3, kind: kind, ids: ["fixture"])
                let plans = try (0..<3).map { i -> BearyEditorPreparedFile in
                    let src = root.appendingPathComponent("src-\(i)")
                    let dst = root.appendingPathComponent("dst-\(i)")
                    try Data("new-\(i)".utf8).write(to: src)
                    if i != 0 { try Data("old-\(i)".utf8).write(to: dst) }
                    return try XCTUnwrap(BearyEditorPreparedFile.prepareRestore(
                        source: src, target: dst, isCurrent: { true }))
                }
                tx.media = Array(plans.prefix(2))
                let gate = tx.admission
                let captured = try XCTUnwrap(gate.resolve(root)).appendingPathComponent("dst-1")
                let revision = try XCTUnwrap(gate.beginAttachmentRead())
                XCTAssertFalse(tx.begin(plans[2], current: { true }))
                XCTAssertEqual(try Data(contentsOf: captured), Data("old-1".utf8))
                XCTAssertFalse(FileManager.default.fileExists(atPath: intent.path))
                gate.endAttachmentRead()
                XCTAssertEqual(tx.begin(plans[2], current: { true }, checkpoint: { stage in
                    DispatchQueue.concurrentPerform(iterations: 8) { _ in
                        XCTAssertNil(tx.admission.resolve(root))
                        XCTAssertNil(gate.beginAttachmentRead())
                        XCTAssertNil(gate.beginAttachmentRead(matching: revision))
                        XCTAssertNil(gate.withAttachmentRead { _ -> Data in
                            XCTFail("Repair reached a pre-resolved path during swap")
                            return (try? Data(contentsOf: captured)) ?? Data()
                        })
                        XCTAssertNil(gate.withAttachmentRead { _ in "cached sync records" })
                        XCTAssertNil(gate.withAttachmentRead(matching: revision) { _ in "detail rows" })
                        XCTAssertFalse(tx.admission.permitsPublication(nil))
                    }
                    return stage != cut
                }), cut > 2)
                if cut == 3 { XCTAssertTrue(plans[2].installRestore { true }) }
                func recover(_ owner: Int = 7, _ epoch: Int = 3, _ active: Bool = true,
                             _ allowed: Bool = true) -> Bool {
                    J.replay(url: intent, owner: owner, epoch: epoch, current: { active }, authorize: { _ in allowed })
                }
                let launch = BearyRestoreAdmission(url: intent)
                XCTAssertTrue(launch.blocked)
                XCTAssertFalse(recover(8))
                XCTAssertFalse(recover(7, 4))
                XCTAssertFalse(recover(7, 3, false))
                XCTAssertFalse(recover(7, 3, true, false))
                XCTAssertFalse(launch.reconcile())
                DispatchQueue.concurrentPerform(iterations: 32) { _ in
                    XCTAssertTrue(launch.blocked)
                    let peer = launch.resolve(root)?.appendingPathComponent("dst-1")
                    XCTAssertNil(peer)
                    if let peer {
                        XCTFail("Pending media became visible to a repair writer")
                        try? Data("peer repair".utf8).write(to: peer, options: .atomic)
                    }
                }
                if cut == 4 {
                    try Data("later".utf8).write(to: plans[2].target, options: .atomic)
                    XCTAssertFalse(recover())
                    XCTAssertEqual(try Data(contentsOf: plans[2].target), Data("later".utf8))
                    XCTAssertTrue(FileManager.default.fileExists(atPath: intent.path))
                    continue
                }
                XCTAssertTrue(recover())
                XCTAssertTrue(launch.reconcile())
                XCTAssertFalse(launch.blocked)
                XCTAssertEqual(launch.resolve(root), root)
                XCTAssertFalse(BearyRestoreAdmission(url: intent).blocked)
                XCTAssertTrue(recover())
                for (i, plan) in plans.enumerated() {
                    if cut != 3 && i == 0 {
                        XCTAssertFalse(FileManager.default.fileExists(atPath: plan.target.path))
                    } else {
                        let value = cut == 3 ? "new-\(i)" : "old-\(i)"
                        XCTAssertEqual(try Data(contentsOf: plan.target), Data(value.utf8))
                    }
                }
            }
        }
    }

    func testRollbackAndRetry() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("package")
        let target = dir.appendingPathComponent("media")
        let old = Data("original".utf8), new = Data("replacement".utf8)
        try new.write(to: source)
        try old.write(to: target)
        var injected = false
        XCTAssertNil(BearyEditorPreparedFile.prepareRestore(source: source, target: target,
            beforeSync: { _ in
                injected = true
                throw CocoaError(.fileWriteOutOfSpace)
            }, isCurrent: { true }))
        XCTAssertTrue(injected)
        XCTAssertEqual(try Data(contentsOf: target), old)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).count, 2)
        for commit in [false, true] {
            let file = try XCTUnwrap(BearyEditorPreparedFile.prepareRestore(
                source: source, target: target, isCurrent: { true }))
            XCTAssertFalse(file.installRestore { false })
            XCTAssertEqual(try Data(contentsOf: target), old)
            XCTAssertTrue(file.installRestore { true })
            XCTAssertEqual(try Data(contentsOf: target), new)
            XCTAssertTrue(file.finishRestore(commit: commit))
            XCTAssertEqual(try Data(contentsOf: target), commit ? new : old)
            XCTAssertEqual(try Data(contentsOf: source), new)
        }
        let addition = dir.appendingPathComponent("new")
        let fresh = try XCTUnwrap(BearyEditorPreparedFile.prepareRestore(
            source: source, target: addition, isCurrent: { true }))
        XCTAssertTrue(fresh.installRestore { true })
        XCTAssertTrue(fresh.finishRestore(commit: false))
        XCTAssertFalse(FileManager.default.fileExists(atPath: addition.path))
        let stale = try XCTUnwrap(BearyEditorPreparedFile.prepareRestore(
            source: source, target: addition, isCurrent: { true }))
        try old.write(to: addition)
        XCTAssertFalse(stale.installRestore { true })
        XCTAssertEqual(try Data(contentsOf: addition), old)
    }
}
