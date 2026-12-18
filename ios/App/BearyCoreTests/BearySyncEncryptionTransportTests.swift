import CloudKit
import XCTest

// ===== Sync E2E encryption slice 2 tests =====
//
// Container round-trip / dual-read plaintext / AAD binding, the
// WebDAV+Dropbox encrypting file-client decorator, and CloudKit
// mapping encPayload write + dual-read. Encryption state is global
// (UserDefaults flag + test key), so every test restores it.

final class BearySyncEncryptionTransportTests: XCTestCase {

    private var savedEnabled: Bool = false
    private let keyData = Data(repeating: 0x2A, count: 32)
    private let otherKeyData = Data(repeating: 0x7B, count: 32)

    override func setUp() {
        super.setUp()
        savedEnabled = BearySyncEncryption.isEnabled
        BearySyncEncryption.isEnabled = false
        BearySyncEncryption.testKeyData = keyData
    }

    override func tearDown() {
        BearySyncEncryption.isEnabled = savedEnabled
        BearySyncEncryption.testKeyData = nil
        super.tearDown()
    }

    // MARK: - Container

    func testContainerRoundTripAndHeader() throws {
        let plain = Data("diary body".utf8)
        let sealed = try BearySyncEncryption.encrypt(
            plain, logicalPath: "/Beary/entries/2026-12/e1.json")
        XCTAssertTrue(BearySyncEncryption.isEncrypted(sealed))
        XCTAssertEqual(sealed.prefix(8), Data("BEARYENC".utf8))
        XCTAssertEqual(sealed[8], 1)
        XCTAssertEqual(
            sealed.subdata(in: 10..<18),
            BearySyncEncryption.keyID(forKeyData: keyData))
        XCTAssertNil(sealed.range(of: plain))
        let back = try BearySyncEncryption.decrypt(
            sealed, logicalPath: "/Beary/entries/2026-12/e1.json")
        XCTAssertEqual(back, plain)
    }

    func testSamePlaintextEncryptsDifferently() throws {
        let plain = Data("same".utf8)
        let first = try BearySyncEncryption.encrypt(plain, logicalPath: "p")
        let second = try BearySyncEncryption.encrypt(plain, logicalPath: "p")
        XCTAssertNotEqual(first, second)
    }

    func testAADBindingRejectsSwappedPath() throws {
        let sealed = try BearySyncEncryption.encrypt(
            Data("body".utf8), logicalPath: "/Beary/entries/e1.json")
        XCTAssertThrowsError(try BearySyncEncryption.decrypt(
            sealed, logicalPath: "/Beary/entries/e2.json"))
    }

    func testTamperAndWrongKeyRejected() throws {
        var sealed = try BearySyncEncryption.encrypt(
            Data("body".utf8), logicalPath: "p")
        sealed[sealed.count - 1] ^= 0xFF
        XCTAssertThrowsError(try BearySyncEncryption.decrypt(sealed, logicalPath: "p"))

        let good = try BearySyncEncryption.encrypt(Data("body".utf8), logicalPath: "p")
        BearySyncEncryption.testKeyData = otherKeyData
        XCTAssertThrowsError(try BearySyncEncryption.decrypt(good, logicalPath: "p")) { error in
            XCTAssertEqual(error as? BearySyncEncryption.Failure, .keyMismatch)
        }
    }

    func testDualReadPlaintextPassthrough() throws {
        let plain = Data("{\"id\":\"e1\"}".utf8)
        XCTAssertFalse(BearySyncEncryption.isEncrypted(plain))
        XCTAssertEqual(
            try BearySyncEncryption.decryptIfEncrypted(plain, logicalPath: "p"), plain)
    }

    func testEncryptForUploadDisabledPassthroughEnabledSeals() throws {
        let plain = Data("body".utf8)
        XCTAssertEqual(
            try BearySyncEncryption.encryptForUpload(plain, logicalPath: "p"), plain)
        BearySyncEncryption.isEnabled = true
        let sealed = try BearySyncEncryption.encryptForUpload(plain, logicalPath: "p")
        XCTAssertTrue(BearySyncEncryption.isEncrypted(sealed))
    }

    func testEnabledWithoutKeyFailsInsteadOfPlaintext() {
        BearySyncEncryption.isEnabled = true
        BearySyncEncryption.testKeyData = Data(repeating: 1, count: 16)
        XCTAssertThrowsError(try BearySyncEncryption.encryptForUpload(
            Data("body".utf8), logicalPath: "p")) { error in
            XCTAssertEqual(error as? BearySyncEncryption.Failure, .keyMissing)
        }
        XCTAssertFalse(BearySyncEncryption.isReadyToWrite)
    }

    func testFileChunkedRoundTripAndPlaintextPassthrough() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("beary-enc-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let plainURL = dir.appendingPathComponent("plain.bin")
        let cipherURL = dir.appendingPathComponent("cipher.bin")
        let backURL = dir.appendingPathComponent("back.bin")
        let plain = Data(repeating: 0xAB, count: 100_000)
        try plain.write(to: plainURL)

        try BearySyncEncryption.encryptFile(
            at: plainURL, to: cipherURL, logicalPath: "/Beary/media/abc")
        XCTAssertTrue(BearySyncEncryption.isEncryptedFile(at: cipherURL))
        try BearySyncEncryption.decryptFileIfEncrypted(
            at: cipherURL, to: backURL, logicalPath: "/Beary/media/abc")
        XCTAssertEqual(try Data(contentsOf: backURL), plain)

        // Legacy plaintext media file passes through unchanged.
        let legacyURL = dir.appendingPathComponent("legacy.bin")
        try BearySyncEncryption.decryptFileIfEncrypted(
            at: plainURL, to: legacyURL, logicalPath: "/Beary/media/abc")
        XCTAssertEqual(try Data(contentsOf: legacyURL), plain)
    }

    // MARK: - File-client decorator (WebDAV / Dropbox)

    private final class FakeFileClient: BearyRemoteFileClient {
        var store: [String: Data] = [:]
        func propfind(path: String, completion: @escaping (Result<[BearyWebDAVResource], APIError>) -> Void) {
            completion(.success([]))
        }
        func get(path: String, completion: @escaping (Result<Data, APIError>) -> Void) {
            if let data = store[path] { completion(.success(data)) }
            else { completion(.failure(.notFound)) }
        }
        func download(path: String, completion: @escaping (Result<URL, APIError>) -> Void) {
            guard let data = store[path] else { completion(.failure(.notFound)); return }
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("beary-fake-\(UUID().uuidString)")
            try? data.write(to: url)
            completion(.success(url))
        }
        func put(path: String, data: Data, mimeType: String,
                 progress: ((Int64, Int64) -> Void)?,
                 completion: @escaping (Result<String?, APIError>) -> Void) {
            store[path] = data
            completion(.success("etag"))
        }
        func putFile(path: String, fileURL: URL, mimeType: String,
                     progress: ((Int64, Int64) -> Void)?,
                     completion: @escaping (Result<String?, APIError>) -> Void) {
            store[path] = try? Data(contentsOf: fileURL)
            completion(.success("etag"))
        }
        func delete(path: String, completion: @escaping (Result<Void, APIError>) -> Void) {
            store.removeValue(forKey: path)
            completion(.success(()))
        }
        func mkcol(path: String, completion: @escaping (Result<Void, APIError>) -> Void) {
            completion(.success(()))
        }
    }

    func testDecoratorEncryptsUploadDecryptsDownload() {
        BearySyncEncryption.isEnabled = true
        let fake = FakeFileClient()
        let client = BearyEncryptingRemoteFileClient(underlying: fake)
        let path = "/Beary/entries/2026-12/e1.json"
        let plain = Data("{\"content\":\"secret body\"}".utf8)

        let putDone = expectation(description: "put")
        client.put(path: path, data: plain, mimeType: "application/json", progress: nil) { result in
            if case .failure(let error) = result { XCTFail("put failed: \(error)") }
            putDone.fulfill()
        }
        wait(for: [putDone], timeout: 5)
        let stored = fake.store[path]
        XCTAssertNotNil(stored)
        XCTAssertTrue(BearySyncEncryption.isEncrypted(stored ?? Data()))
        XCTAssertNil(stored?.range(of: Data("secret body".utf8)))

        let getDone = expectation(description: "get")
        client.get(path: path) { result in
            XCTAssertEqual(try? result.get(), plain)
            getDone.fulfill()
        }
        wait(for: [getDone], timeout: 5)
    }

    func testDecoratorDualReadsLegacyPlaintextAndDisabledWritesPlaintext() {
        let fake = FakeFileClient()
        let client = BearyEncryptingRemoteFileClient(underlying: fake)
        let path = "/Beary/trash/2026-12/e1.json"
        let plain = Data("{\"id\":\"e1\"}".utf8)
        fake.store[path] = plain

        // Enabled device still reads legacy plaintext (migration window).
        BearySyncEncryption.isEnabled = true
        let getDone = expectation(description: "get legacy")
        client.get(path: path) { result in
            XCTAssertEqual(try? result.get(), plain)
            getDone.fulfill()
        }
        wait(for: [getDone], timeout: 5)

        // Disabled device writes byte-identical plaintext (current behavior).
        BearySyncEncryption.isEnabled = false
        let putDone = expectation(description: "put plain")
        client.put(path: path, data: plain, mimeType: "application/json", progress: nil) { _ in
            putDone.fulfill()
        }
        wait(for: [putDone], timeout: 5)
        XCTAssertEqual(fake.store[path], plain)
    }

    func testDecoratorPutFileDownloadRoundTrip() throws {
        BearySyncEncryption.isEnabled = true
        let fake = FakeFileClient()
        let client = BearyEncryptingRemoteFileClient(underlying: fake)
        let path = "/Beary/media/0123abcd"
        let plain = Data(repeating: 0xCD, count: 50_000)
        let sourceURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("beary-enc-src-\(UUID().uuidString)")
        try plain.write(to: sourceURL)
        defer { try? FileManager.default.removeItem(at: sourceURL) }

        let putDone = expectation(description: "putFile")
        client.putFile(path: path, fileURL: sourceURL, mimeType: "video/mp4", progress: nil) { result in
            if case .failure(let error) = result { XCTFail("putFile failed: \(error)") }
            putDone.fulfill()
        }
        wait(for: [putDone], timeout: 5)
        XCTAssertTrue(BearySyncEncryption.isEncrypted(fake.store[path] ?? Data()))

        let downloadDone = expectation(description: "download")
        client.download(path: path) { result in
            switch result {
            case .success(let url):
                XCTAssertEqual(try? Data(contentsOf: url), plain)
                try? FileManager.default.removeItem(at: url)
            case .failure(let error):
                XCTFail("download failed: \(error)")
            }
            downloadDone.fulfill()
        }
        wait(for: [downloadDone], timeout: 5)
    }

    // MARK: - CloudKit mapping

    private func makeEntry() -> Entry {
        let fields: [String: Any] = [
            "id": "e1", "content": "secret body", "title": "secret title",
            "tags": ["daily"], "locationName": "secret place",
            "locationLatitude": 29.86, "locationLongitude": 121.62,
            "createdAt": 1735689600000, "updatedAt": 1735693200000,
            "images": ["abc123"],
        ]
        let data = try! JSONSerialization.data(withJSONObject: fields)
        return try! JSONDecoder().decode(Entry.self, from: data)
    }

    func testMappingEntryEncryptedNoPlaintextFields() {
        BearySyncEncryption.isEnabled = true
        guard let record = BearyCloudKitRecord.record(for: makeEntry()) else {
            return XCTFail("entry should map")
        }
        XCTAssertNotNil(record[BearyCloudKitRecord.encryptedPayloadField] as? Data)
        XCTAssertNil(record["content"])
        XCTAssertNil(record["title"])
        XCTAssertNil(record["tags"])
        XCTAssertNil(record["locationName"])
        XCTAssertNil(record["images"])
        // Identity / ordering fields stay readable for merge decisions.
        XCTAssertEqual(record["entryId"] as? String, "e1")
        XCTAssertEqual((record["updatedAt"] as? NSNumber)?.int64Value, 1735693200000)
        let back = BearyCloudKitRecord.entry(from: record)
        XCTAssertEqual(back?.content, "secret body")
        XCTAssertEqual(back?.title, "secret title")
        XCTAssertEqual(back?.locationName, "secret place")
        XCTAssertEqual(back?.images, ["abc123"])
    }

    func testMappingDualReadsLegacyPlaintextRecordWhileEnabled() {
        BearySyncEncryption.isEnabled = false
        guard let record = BearyCloudKitRecord.record(for: makeEntry()) else {
            return XCTFail("entry should map")
        }
        XCTAssertEqual(record["content"] as? String, "secret body")
        XCTAssertNil(record[BearyCloudKitRecord.encryptedPayloadField])
        BearySyncEncryption.isEnabled = true
        XCTAssertEqual(BearyCloudKitRecord.entry(from: record)?.content, "secret body")
    }

    func testMappingSettingBookmarkBookAssignmentEncrypted() {
        BearySyncEncryption.isEnabled = true
        let setting = BearySettingsSyncEntry(
            key: "beary_sound_enabled", value: "true", updatedAtMs: 1735689600000)
        let settingRecord = BearyCloudKitRecord.record(for: setting)
        XCTAssertNil(settingRecord["value"])
        XCTAssertEqual(BearyCloudKitRecord.setting(from: settingRecord), setting)

        let bookmark = BearyBookmarkSyncRecord(
            entryId: "e1", bookmarkedAt: 1735689600000, deleted: 1)
        guard let bookmarkRecord = BearyCloudKitRecord.record(forBookmark: bookmark) else {
            return XCTFail("bookmark should map")
        }
        XCTAssertNil(bookmarkRecord["bookmarkedAt"])
        XCTAssertNil(bookmarkRecord["deleted"])
        XCTAssertEqual(BearyCloudKitRecord.bookmark(from: bookmarkRecord), bookmark)

        var book = BearyDiaryBook(id: "book-1", name: "Work", coverTheme: "china",
                                  createdAt: 1735689600)
        book.updatedAt = 1735693200
        book.sortOrder = 2
        let bookRecord = BearyCloudKitRecord.record(for: book)
        XCTAssertNil(bookRecord["name"])
        XCTAssertEqual(BearyCloudKitRecord.book(from: bookRecord)?.name, "Work")
        XCTAssertEqual(BearyCloudKitRecord.book(from: bookRecord)?.sortOrder, 2)

        let assignment = BearyBookAssignmentChange(
            entryId: "e1", bookId: "book-1", updatedAt: 1735689600000)
        let assignmentRecord = BearyCloudKitRecord.record(forAssignment: assignment)
        XCTAssertNil(assignmentRecord["bookId"])
        XCTAssertEqual(
            BearyCloudKitRecord.assignmentChange(from: assignmentRecord), assignment)
    }

    func testMappingEnabledWithoutKeyWritesNoPlaintext() {
        BearySyncEncryption.isEnabled = true
        BearySyncEncryption.testKeyData = Data(repeating: 1, count: 16)
        guard let record = BearyCloudKitRecord.record(for: makeEntry()) else {
            return XCTFail("entry should map")
        }
        XCTAssertNil(record["content"])
        XCTAssertNil(record["title"])
        // Empty placeholder payload: undecodable, never plaintext.
        XCTAssertEqual(
            (record[BearyCloudKitRecord.encryptedPayloadField] as? Data)?.count, 0)
        XCTAssertNil(BearyCloudKitRecord.entry(from: record))
    }
}
