import CloudKit
import XCTest

// ===== Legacy sync-encryption migration tests =====
//
// Cloud encryption was removed 2026-12-23: new writes are always
// plaintext, and records/assets sealed by older versions must
// still decrypt (dual-read) and migrate back to plaintext in
// place. Fixtures seal with the container directly, the way the
// old write path did. Key state is global (test key + legacy
// flag), so every test restores it.

final class BearySyncEncryptionTransportTests: XCTestCase {

    private let keyData = Data(repeating: 0x2A, count: 32)
    private let otherKeyData = Data(repeating: 0x7B, count: 32)
    private var savedLegacyFlag = false

    override func setUp() {
        super.setUp()
        savedLegacyFlag = BearySyncEncryption.legacyWasEnabled
        BearySyncEncryption.testKeyData = keyData
    }

    override func tearDown() {
        UserDefaults.standard.set(
            savedLegacyFlag, forKey: BearySyncEncryption.enabledDefaultsKey)
        BearySyncEncryption.testKeyData = nil
        super.tearDown()
    }

    private func seal(_ plain: Data, logicalPath: String) throws -> Data {
        try BearySyncEncryptionContainer.encrypt(
            plain, key: BearySyncMasterKey(data: keyData)!,
            logicalPath: logicalPath)
    }

    // MARK: - Container dual-read

    func testLegacyContainerDecryptsAndDualReadPassesPlaintext() throws {
        let plain = Data("diary body".utf8)
        let sealed = try seal(plain, logicalPath: "icloud/entry-e1/encPayload")
        XCTAssertTrue(BearySyncEncryption.isEncrypted(sealed))
        XCTAssertNil(sealed.range(of: plain))
        XCTAssertEqual(
            try BearySyncEncryption.decryptIfEncrypted(
                sealed, logicalPath: "icloud/entry-e1/encPayload"), plain)
        XCTAssertEqual(
            try BearySyncEncryption.decryptIfEncrypted(plain, logicalPath: "p"),
            plain)
    }

    func testLegacyContainerWrongKeyOrPathRejected() throws {
        let sealed = try seal(Data("body".utf8), logicalPath: "icloud/entry-e1/encPayload")
        XCTAssertThrowsError(try BearySyncEncryption.decrypt(
            sealed, logicalPath: "icloud/entry-e2/encPayload"))
        BearySyncEncryption.testKeyData = otherKeyData
        XCTAssertThrowsError(try BearySyncEncryption.decrypt(
            sealed, logicalPath: "icloud/entry-e1/encPayload")) { error in
            XCTAssertEqual(error as? BearySyncEncryption.Failure, .keyMismatch)
        }
    }

    func testLegacyFileDecryptsAndPlaintextPassesThrough() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("beary-enc-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let plainURL = dir.appendingPathComponent("plain.bin")
        let cipherURL = dir.appendingPathComponent("cipher.bin")
        let backURL = dir.appendingPathComponent("back.bin")
        let plain = Data(repeating: 0xAB, count: 100_000)
        try plain.write(to: plainURL)

        try BearySyncEncryptionContainer.encryptFile(
            at: plainURL, to: cipherURL,
            key: BearySyncMasterKey(data: keyData)!,
            logicalPath: "icloud/entry-e1/image0")
        XCTAssertTrue(BearySyncEncryption.isEncryptedFile(at: cipherURL))
        try BearySyncEncryption.decryptFileIfEncrypted(
            at: cipherURL, to: backURL, logicalPath: "icloud/entry-e1/image0")
        XCTAssertEqual(try Data(contentsOf: backURL), plain)

        let legacyURL = dir.appendingPathComponent("legacy.bin")
        try BearySyncEncryption.decryptFileIfEncrypted(
            at: plainURL, to: legacyURL, logicalPath: "icloud/entry-e1/image0")
        XCTAssertEqual(try Data(contentsOf: legacyURL), plain)
    }

    // MARK: - CloudKit mapping migration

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

    /// Rebuild a record the way the old encrypted write path left
    /// it: sensitive fields sealed into encPayload, identity
    /// fields plaintext.
    private func makeLegacyEncryptedEntryRecord() throws -> CKRecord {
        let record = try XCTUnwrap(BearyCloudKitRecord.record(for: makeEntry()))
        let sensitive: [String: Any] = [
            "content": "secret body", "title": "secret title",
            "tags": ["daily"], "locationName": "secret place",
            "locationLatitude": 29.86, "locationLongitude": 121.62,
            "images": ["abc123"],
        ]
        for key in sensitive.keys { record[key] = nil }
        let json = try JSONSerialization.data(withJSONObject: sensitive)
        record[BearyCloudKitRecord.encryptedPayloadField] = try seal(
            json, logicalPath: "icloud/entry-e1/encPayload") as CKRecordValue
        return record
    }

    func testNewWritesArePlaintextEvenWithLegacyFlagSet() {
        UserDefaults.standard.set(
            true, forKey: BearySyncEncryption.enabledDefaultsKey)
        guard let record = BearyCloudKitRecord.record(for: makeEntry()) else {
            return XCTFail("entry should map")
        }
        XCTAssertEqual(record["content"] as? String, "secret body")
        XCTAssertNil(record[BearyCloudKitRecord.encryptedPayloadField])
        XCTAssertEqual(BearyCloudKitRecord.entry(from: record)?.content, "secret body")
    }

    func testLegacyEncryptedRecordDualReads() throws {
        let record = try makeLegacyEncryptedEntryRecord()
        XCTAssertTrue(BearyCloudKitRecord.hasEncryptedPayload(record))
        XCTAssertNil(record["content"])
        let back = BearyCloudKitRecord.entry(from: record)
        XCTAssertEqual(back?.content, "secret body")
        XCTAssertEqual(back?.title, "secret title")
        XCTAssertEqual(back?.locationName, "secret place")
        XCTAssertEqual(back?.images, ["abc123"])
    }

    func testLegacyEncryptedRecordMigratesToPlaintextInPlace() throws {
        let record = try makeLegacyEncryptedEntryRecord()
        XCTAssertTrue(BearyCloudKitRecord.decryptRecordInPlace(record))
        XCTAssertFalse(BearyCloudKitRecord.hasEncryptedPayload(record))
        XCTAssertNil(record[BearyCloudKitRecord.encryptedPayloadField])
        XCTAssertEqual(record["content"] as? String, "secret body")
        XCTAssertEqual(record["title"] as? String, "secret title")
        XCTAssertEqual(record["entryId"] as? String, "e1")
        let back = BearyCloudKitRecord.entry(from: record)
        XCTAssertEqual(back?.content, "secret body")
        XCTAssertEqual(back?.images, ["abc123"])
        // Idempotent: a plaintext record has nothing to migrate.
        XCTAssertTrue(BearyCloudKitRecord.decryptRecordInPlace(record))
    }

    func testMigrationWithoutKeyKeepsCiphertextForRetry() throws {
        let record = try makeLegacyEncryptedEntryRecord()
        BearySyncEncryption.testKeyData = Data(repeating: 1, count: 16)
        XCTAssertFalse(BearyCloudKitRecord.decryptRecordInPlace(record))
        // Ciphertext untouched: never overwritten with empty fields.
        XCTAssertTrue(BearyCloudKitRecord.hasEncryptedPayload(record))
        XCTAssertNil(record["content"])
        XCTAssertNil(BearyCloudKitRecord.entry(from: record))
    }

    func testLegacyMarkerRecognizedAndNotSyncable() {
        let marker = CKRecord(
            recordType: BearyCloudKitRecord.RecordType.setting,
            recordID: CKRecord.ID(
                recordName: BearyCloudKitRecord.settingRecordName(
                    key: BearyCloudKitRecord.encryptionMarkerKey),
                zoneID: BearyCloudKitRecord.zoneID()))
        marker["key"] = BearyCloudKitRecord.encryptionMarkerKey as CKRecordValue
        XCTAssertTrue(BearyCloudKitRecord.isEncryptionMarker(marker))
        XCTAssertFalse(BearyCloudKitRecord.hasEncryptedPayload(marker))
        XCTAssertFalse(BearySettingsSyncKeys.isSyncable(
            BearyCloudKitRecord.encryptionMarkerKey))
    }

    func testClearLegacyStateDropsFlagAndBookkeeping() {
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: BearySyncEncryption.enabledDefaultsKey)
        defaults.set("abcd", forKey: "beary.sync.e2e.cloudKeyID")
        defaults.set(3, forKey: "beary.sync.e2e.rewriteRemaining")
        defaults.set(true, forKey: "beary.sync.e2e.markerRemovalPending")
        XCTAssertTrue(BearySyncEncryption.legacyWasEnabled)
        BearySyncEncryption.clearLegacyEncryptionState()
        XCTAssertFalse(BearySyncEncryption.legacyWasEnabled)
        XCTAssertNil(defaults.object(forKey: "beary.sync.e2e.cloudKeyID"))
        XCTAssertNil(defaults.object(forKey: "beary.sync.e2e.rewriteRemaining"))
        XCTAssertNil(defaults.object(forKey: "beary.sync.e2e.markerRemovalPending"))
    }
}
