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

    func testOldEncryptedPhotoDoesNotMaskVerifiedAlternative() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let plaintext = Data("synthetic-photo-payload".utf8)
        let hash = BearyCrypto.sha256Hex(plaintext)
        let path = "icloud/entry-synthetic/image0"
        let encrypted = try seal(plaintext, logicalPath: path)
        let bad = root.appendingPathComponent("legacy-ciphertext")
        let good = root.appendingPathComponent("rescue-plaintext")
        try encrypted.write(to: bad)
        try plaintext.write(to: good)
        XCTAssertEqual(BearyCloudKitSync.firstVerifiedMediaData(candidates: [bad, good], expectedHash: hash), plaintext)
        XCTAssertNil(BearyCloudKitSync.firstVerifiedMediaData(candidates: [bad], expectedHash: hash))
        XCTAssertEqual(try Data(contentsOf: bad), encrypted)
    }

    func testPrivateCanonicalHashRejectsLegacySharedNamesAndURLAliasesWithoutResolvingPaths() throws {
        let synthetic = Data("canonical-private-media-fixture".utf8)
        let rawHash = BearyCrypto.sha256Hex(synthetic)
        XCTAssertTrue(BearyCloudKitSync.isCanonicalPrivateMediaHash(rawHash))
        // Same mutable name in two hypothetical owners is never byte proof.
        for legacyName in ["same.jpg", "same.jpg", "beary/alias/" + rawHash,
                           rawHash + "_t", "https://fixture.invalid/" + rawHash,
                           rawHash.uppercased(), String(repeating: "ａ", count: 64)] {
            XCTAssertFalse(BearyCloudKitSync.isCanonicalPrivateMediaHash(legacyName))
            XCTAssertNil(BearyCloudKitSync.readCanonicalPrivateMedia(rawHash: legacyName, candidates: {
                XCTFail("invalid raw key must not resolve registry, cache or payload paths"); return []
            }, admit: { true }))
        }
    }

    func testPrivateCanonicalReadDoesNotCreateMissingDirsAndVerifiesExactBytes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let support = root.appendingPathComponent("missing-support")
        let caches = root.appendingPathComponent("missing-caches")
        let data = Data("synthetic-only-exact-bytes".utf8)
        let hash = BearyCrypto.sha256Hex(data)
        func paths() -> [URL] { BearyCloudKitSync.readOnlyMediaCandidates(forKey: hash, support: support, caches: caches) }
        XCTAssertEqual(paths().count, 5)
        XCTAssertNil(BearyCloudKitSync.readCanonicalPrivateMedia(rawHash: hash, candidates: paths, admit: { true }))
        XCTAssertFalse(FileManager.default.fileExists(atPath: support.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: caches.path))
        let first = try XCTUnwrap(paths().first)
        try FileManager.default.createDirectory(at: first.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("unrelated-bytes".utf8).write(to: first)
        XCTAssertNil(BearyCloudKitSync.readCanonicalPrivateMedia(rawHash: hash, candidates: paths, admit: { true }))
        try data.write(to: first)
        XCTAssertEqual(BearyCloudKitSync.readCanonicalPrivateMedia(rawHash: hash, candidates: paths, admit: { true }), data)
        XCTAssertNil(BearyCloudKitSync.readCanonicalPrivateMedia(rawHash: hash, candidates: {
            XCTFail("revoked permit cannot even resolve paths"); return paths()
        }, admit: { false }))
        XCTAssertFalse(FileManager.default.fileExists(atPath: caches.path))
    }

    func testVerifiedLocalMediaStopsBeforeReadAndBeforeNextCandidate() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let good = tmp.appendingPathComponent("good")
        let bad = tmp.appendingPathComponent("bad")
        let payload = Data("synthetic-private-media".utf8)
        try payload.write(to: good)
        try Data("different".utf8).write(to: bad)
        let digest = BearyCrypto.sha256Hex(payload)
        var calls = 0
        XCTAssertNil(BearyCloudKitSync.firstVerifiedMediaData(candidates: [good], expectedHash: digest, admit: {
            calls += 1; return false
        }))
        XCTAssertEqual(calls, 1)
        calls = 0
        XCTAssertNil(BearyCloudKitSync.firstVerifiedMediaData(candidates: [bad, good], expectedHash: digest, admit: {
            calls += 1; return calls == 1
        }))
        XCTAssertEqual(calls, 3) // before bad, after bytes, then deny good
        calls = 0
        XCTAssertNil(BearyCloudKitSync.firstVerifiedMediaData(candidates: [good], expectedHash: digest, admit: {
            calls += 1; return calls < 3
        }))
        XCTAssertEqual(calls, 3) // valid bytes/hash cannot escape retired permit
        XCTAssertEqual(BearyCloudKitSync.firstVerifiedMediaData(candidates: [good], expectedHash: digest), payload)
    }

    func testEncryptedPhotoRecoveryUsesExactRecordPathAndPreservesFailedSource() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let plaintext = Data("synthetic-legacy-photo".utf8)
        let hash = BearyCrypto.sha256Hex(plaintext)
        let path = "icloud/entry-synthetic/image0"
        let encrypted = try seal(plaintext, logicalPath: path)
        let old = root.appendingPathComponent("legacy-ciphertext")
        let dest = root.appendingPathComponent("persistent-media")
        let installed = dest.appendingPathComponent(hash)
        try encrypted.write(to: old)
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        try encrypted.write(to: installed)
        XCTAssertFalse(BearyCloudKitSync.recoverMediaAsset(key: hash, logicalPath: "icloud/other/image0", remoteURL: nil,
            candidates: [installed, old], destination: dest, authorized: { true }))
        XCTAssertEqual(try Data(contentsOf: old), encrypted)
        XCTAssertEqual(try Data(contentsOf: installed), encrypted)
        XCTAssertFalse(BearyCloudKitSync.recoverMediaAsset(key: hash, logicalPath: path, remoteURL: nil,
            candidates: [installed, old], destination: dest, authorized: { false }))
        XCTAssertEqual(try Data(contentsOf: installed), encrypted)
        XCTAssertTrue(BearyCloudKitSync.recoverMediaAsset(key: hash, logicalPath: path, remoteURL: nil,
            candidates: [installed, old], destination: dest, authorized: { true }))
        XCTAssertEqual(try Data(contentsOf: installed), plaintext)
        XCTAssertEqual(try Data(contentsOf: dest.appendingPathComponent("rescue").appendingPathComponent(hash)), encrypted)
        XCTAssertEqual(try Data(contentsOf: old), encrypted)
    }

    func testExpiredAssetCanRecoverFromFreshVerifiedBytesButNotWrongVersion() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let plaintext = Data("synthetic-expired-image".utf8)
        let hash = BearyCrypto.sha256Hex(plaintext)
        let path = "icloud/entry-synthetic/image0"
        let local = root.appendingPathComponent("unreadable-legacy")
        let expired = root.appendingPathComponent("expired-asset")
        let fresh = root.appendingPathComponent("fresh-asset")
        let dest = root.appendingPathComponent("persistent-media")
        try Data("damaged".utf8).write(to: local)
        let freshBytes = try seal(plaintext, logicalPath: path)
        try freshBytes.write(to: fresh)
        XCTAssertFalse(BearyCloudKitSync.recoverMediaAsset(key: hash, logicalPath: path, remoteURL: expired,
            candidates: [local], destination: dest, authorized: { true }))
        XCTAssertFalse(BearyCloudKitSync.permitsPhotoRecovery(expectedRecord: "entry-synthetic", expectedTag: "old",
            actualRecord: "entry-synthetic", actualTag: "new", authorized: true))
        XCTAssertFalse(BearyCloudKitSync.permitsPhotoRecovery(expectedRecord: "entry-synthetic", expectedTag: "old",
            actualRecord: "entry-other", actualTag: "old", authorized: true))
        XCTAssertFalse(BearyCloudKitSync.permitsPhotoRecovery(expectedRecord: "entry-synthetic", expectedTag: "old",
            actualRecord: "entry-synthetic", actualTag: "old", authorized: false))
        XCTAssertTrue(BearyCloudKitSync.permitsPhotoRecovery(expectedRecord: "entry-synthetic", expectedTag: "old",
            actualRecord: "entry-synthetic", actualTag: "old", authorized: true))
        XCTAssertTrue(BearyCloudKitSync.recoverMediaAsset(key: hash, logicalPath: path, remoteURL: fresh,
            candidates: [local], destination: dest, authorized: { true }))
        XCTAssertEqual(try Data(contentsOf: dest.appendingPathComponent(hash)), plaintext)
        XCTAssertEqual(try Data(contentsOf: local), Data("damaged".utf8))
        XCTAssertEqual(try Data(contentsOf: fresh), freshBytes)
    }

    func testPhotoRecoveryBudgetBacksOffExactVersion() {
        var budget = BearyCloudKitSync.PhotoRecoveryBudget()
        let now = Date(timeIntervalSince1970: 1000)
        XCTAssertTrue(budget.reserve(recordName: "entry-synthetic", tag: "t1", now: now))
        XCTAssertFalse(budget.reserve(recordName: "entry-synthetic", tag: "t1", now: now.addingTimeInterval(59)))
        XCTAssertTrue(budget.reserve(recordName: "entry-synthetic", tag: "t2", now: now))
        XCTAssertTrue(budget.reserve(recordName: "entry-synthetic", tag: "t1", now: now.addingTimeInterval(60)))
    }

    func testPhotoRecoveryBudgetRotatesPastFailedFirstFourAfterBackoff() {
        var budget = BearyCloudKitSync.PhotoRecoveryBudget()
        let names = ["entry-a", "entry-b", "entry-c", "entry-d", "entry-e"]
        let now = Date(timeIntervalSince1970: 1000)
        XCTAssertEqual(budget.orderedRecordNames(names), names)
        for name in names.prefix(4) {
            XCTAssertTrue(budget.reserve(recordName: name, tag: "one", now: now))
        }
        // The first four all failed and are eligible again after sixty
        // seconds. The untouched fifth must still have the next turn.
        let next = budget.orderedRecordNames(names)
        XCTAssertEqual(next.first, "entry-e")
        XCTAssertTrue(budget.reserve(recordName: next[0], tag: "one", now: now.addingTimeInterval(61)))
        XCTAssertEqual(budget.orderedRecordNames(names).first, "entry-a")
    }

    func testPhotoRecoveryRejectsRevokedTerminalCommitAndOccupiedRescueSlot() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let plaintext = Data("synthetic-authorized-photo".utf8)
        let hash = BearyCrypto.sha256Hex(plaintext)
        let path = "icloud/entry-synthetic/image0"
        let encrypted = try seal(plaintext, logicalPath: path)
        let dest = root.appendingPathComponent("persistent")
        let rescue = root.appendingPathComponent("rescue")
        let target = dest.appendingPathComponent(hash)
        let rescueFile = rescue.appendingPathComponent(hash)
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: rescue, withIntermediateDirectories: true)
        try encrypted.write(to: target)
        XCTAssertFalse(BearyCloudKitSync.recoverMediaAsset(key: hash, logicalPath: path, remoteURL: nil,
            candidates: [target], destination: dest, rescueDirectory: rescue,
            authorized: { true }, commitAuthorized: { _ in false }))
        XCTAssertEqual(try Data(contentsOf: target), encrypted)
        XCTAssertFalse(FileManager.default.fileExists(atPath: rescueFile.path))
        let differentHistoricalBytes = Data("other-candidate".utf8)
        try differentHistoricalBytes.write(to: rescueFile)
        XCTAssertFalse(BearyCloudKitSync.recoverMediaAsset(key: hash, logicalPath: path, remoteURL: nil,
            candidates: [target], destination: dest, rescueDirectory: rescue, authorized: { true }))
        XCTAssertEqual(try Data(contentsOf: target), encrypted)
        XCTAssertEqual(try Data(contentsOf: rescueFile), differentHistoricalBytes)
    }

    func testPhotoMissIndexOnlyInvalidatesExactKnownSlotsAndRetainsFailures() {
        var hints = BearyCloudKitSync.PhotoScanHints()
        hints.replace(entryId: "a", hashes: ["photo-a", "shared"])
        hints.replace(entryId: "b", hashes: ["photo-b", "shared"])
        hints.replace(entryId: "c", hashes: ["unrelated"])
        hints.markMiss(hash: "shared")
        hints.markMiss(hash: "shared")
        XCTAssertEqual(hints.takeDirty(entryId: "a"), ["shared"])
        XCTAssertEqual(hints.takeDirty(entryId: "b"), ["shared"])
        XCTAssertTrue(hints.takeDirty(entryId: "c").isEmpty)
        hints.retainFailed(entryId: "a", hashes: ["shared"])
        XCTAssertEqual(hints.takeDirty(entryId: "a"), ["shared"])
        hints.markMiss(hash: "shared")
        hints.replace(entryId: "a", hashes: ["photo-a"])
        hints.remove(entryId: "b")
        XCTAssertTrue(hints.takeDirty(entryId: "a").isEmpty)
        XCTAssertTrue(hints.takeDirty(entryId: "b").isEmpty)
    }

    func testConsumedPhotoMissSurvivesSameTagRecordReplay() {
        var hints = BearyCloudKitSync.PhotoScanHints()
        hints.replace(entryId: "same-id", hashes: ["photo", "other"])
        hints.markMiss(hash: "photo")
        let claimed = hints.takeDirty(entryId: "same-id")
        // The in-memory CKRecord is replaced while its server tag and
        // image hashes stay identical. The stale scanner requeues its claim.
        hints.replace(entryId: "same-id", hashes: ["photo", "other"])
        hints.retainFailed(entryId: "same-id", hashes: claimed)
        XCTAssertEqual(hints.takeDirty(entryId: "same-id"), ["photo"])
        XCTAssertTrue(hints.takeDirty(entryId: "same-id").isEmpty)
    }

    func testPhotoReadySignalOnlyAfterActualAuthorizedInstall() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let plaintext = Data("synthetic-recovered-ready-signal".utf8)
        let hash = BearyCrypto.sha256Hex(plaintext)
        let path = "icloud/entry-synthetic/image0"
        let encrypted = root.appendingPathComponent("old-ciphertext")
        let dest = root.appendingPathComponent("persistent")
        try seal(plaintext, logicalPath: path).write(to: encrypted)
        var notices = 0
        XCTAssertFalse(BearyCloudKitSync.recoverMediaAsset(key: hash, logicalPath: path, remoteURL: nil,
            candidates: [encrypted], destination: dest, authorized: { true }, commitAuthorized: { _ in false },
            onInstalled: { notices += 1 }))
        XCTAssertEqual(notices, 0)
        XCTAssertTrue(BearyCloudKitSync.recoverMediaAsset(key: hash, logicalPath: path, remoteURL: nil,
            candidates: [encrypted], destination: dest, authorized: { true }, onInstalled: { notices += 1 }))
        XCTAssertEqual(notices, 1)
        XCTAssertTrue(BearyCloudKitSync.recoverMediaAsset(key: hash, logicalPath: path, remoteURL: nil,
            candidates: [encrypted], destination: dest, authorized: { true }, onInstalled: { notices += 1 }))
        XCTAssertEqual(notices, 1)
    }

    func testPhotoRetryRetainsTemporarilyInvisibleButDiscardsRevokedOrReusedSlot() {
        XCTAssertEqual(BearyCloudKitSync.photoRetryDisposition(sameRequest: true, tokenCurrent: true,
            ownerCurrent: true, eligible: false), .deferUntilVisible)
        XCTAssertEqual(BearyCloudKitSync.photoRetryDisposition(sameRequest: true, tokenCurrent: true,
            ownerCurrent: true, eligible: true), .deliver)
        // Same URL configured again after nil has a new generation.
        XCTAssertEqual(BearyCloudKitSync.photoRetryDisposition(sameRequest: false, tokenCurrent: true,
            ownerCurrent: true, eligible: true), .discard)
        XCTAssertEqual(BearyCloudKitSync.photoRetryDisposition(sameRequest: true, tokenCurrent: false,
            ownerCurrent: true, eligible: false), .discard)
        XCTAssertEqual(BearyCloudKitSync.photoRetryDisposition(sameRequest: true, tokenCurrent: true,
            ownerCurrent: false, eligible: false), .discard)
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
