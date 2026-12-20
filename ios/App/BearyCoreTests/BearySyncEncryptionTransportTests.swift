import CloudKit
import XCTest

// ===== Sync E2E encryption slice 2 tests =====
//
// Container round-trip / dual-read plaintext / AAD binding, and
// CloudKit mapping encPayload write + dual-read. Encryption state
// is global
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

    // MARK: - D21 marker + legacy plaintext rewrite

    func testEncryptionMarkerStaysPlaintextReadableWhileEnabled() {
        BearySyncEncryption.isEnabled = true
        let keyIDHex = BearySyncEncryption.keyID(forKeyData: keyData)
            .map { String(format: "%02x", $0) }.joined()
        let marker = BearyCloudKitRecord.encryptionMarkerRecord(
            keyIDHex: keyIDHex, updatedAtMs: 1735689600000)
        XCTAssertTrue(BearyCloudKitRecord.isEncryptionMarker(marker))
        // A fresh device without the key must still read the marker.
        XCTAssertEqual(
            BearyCloudKitRecord.encryptionMarkerKeyIDHex(from: marker), keyIDHex)
        XCTAssertNil(marker[BearyCloudKitRecord.encryptedPayloadField])
        XCTAssertFalse(BearyCloudKitRecord.needsPlaintextRewrite(marker))
        // Not a syncable setting: the settings leg filters it out.
        XCTAssertFalse(BearySettingsSyncKeys.isSyncable(
            BearyCloudKitRecord.encryptionMarkerKey))
    }

    func testLegacyPlaintextRecordRewritesToEncryptedInPlace() {
        BearySyncEncryption.isEnabled = false
        guard let record = BearyCloudKitRecord.record(for: makeEntry()) else {
            return XCTFail("entry should map")
        }
        XCTAssertTrue(BearyCloudKitRecord.needsPlaintextRewrite(record))
        BearySyncEncryption.isEnabled = true
        XCTAssertTrue(BearyCloudKitRecord.encryptPlaintextRecordInPlace(record))
        XCTAssertFalse(BearyCloudKitRecord.needsPlaintextRewrite(record))
        XCTAssertTrue(BearyCloudKitRecord.hasEncryptedPayload(record))
        XCTAssertNil(record["content"])
        XCTAssertNil(record["title"])
        XCTAssertNil(record["locationName"])
        XCTAssertEqual(record["entryId"] as? String, "e1")
        let back = BearyCloudKitRecord.entry(from: record)
        XCTAssertEqual(back?.content, "secret body")
        XCTAssertEqual(back?.title, "secret title")
        XCTAssertEqual(back?.locationName, "secret place")
        XCTAssertEqual(back?.images, ["abc123"])
        // Idempotent: a second pass has nothing left to rewrite.
        XCTAssertFalse(BearyCloudKitRecord.encryptPlaintextRecordInPlace(record))
    }

    func testRewriteRefusesWithoutKeyAndKeepsPlaintextForRetry() {
        BearySyncEncryption.isEnabled = false
        guard let record = BearyCloudKitRecord.record(for: makeEntry()) else {
            return XCTFail("entry should map")
        }
        BearySyncEncryption.isEnabled = true
        BearySyncEncryption.testKeyData = Data(repeating: 1, count: 16)
        XCTAssertFalse(BearyCloudKitRecord.encryptPlaintextRecordInPlace(record))
        XCTAssertTrue(BearyCloudKitRecord.needsPlaintextRewrite(record))
        XCTAssertEqual(record["content"] as? String, "secret body")
    }

    func testCloudDetectionAdoptsEnabledState() {
        let savedKeyID = BearySyncEncryption.cloudKeyIDHex
        defer { BearySyncEncryption.cloudKeyIDHex = savedKeyID }
        BearySyncEncryption.isEnabled = false
        BearySyncEncryption.cloudKeyIDHex = nil
        XCTAssertTrue(BearySyncEncryption.noteCloudEncryptionDetected(
            keyIDHex: "0123456789abcdef"))
        XCTAssertTrue(BearySyncEncryption.isEnabled)
        XCTAssertEqual(BearySyncEncryption.cloudKeyIDHex, "0123456789abcdef")
        XCTAssertFalse(BearySyncEncryption.noteCloudEncryptionDetected(
            keyIDHex: "0123456789abcdef"))
    }
}
