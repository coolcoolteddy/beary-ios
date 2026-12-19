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
        var dirs: Set<String> = []
        var mtimes: [String: Date] = [:]
        func propfind(path: String, completion: @escaping (Result<[BearyWebDAVResource], APIError>) -> Void) {
            if let data = store[path] {
                _ = data
                completion(.success([BearyWebDAVResource(
                    href: path, etag: "etag",
                    lastModified: mtimes[path]
                        ?? Date(timeIntervalSince1970: 1_700_000_000),
                    isCollection: false)]))
                return
            }
            let prefix = path + "/"
            var resources: [BearyWebDAVResource] = []
            var seenDirs: Set<String> = []
            for key in store.keys.sorted() where key.hasPrefix(prefix) {
                let rest = String(key.dropFirst(prefix.count))
                if let slash = rest.firstIndex(of: "/") {
                    let dir = path + "/" + String(rest[..<slash])
                    if seenDirs.insert(dir).inserted {
                        resources.append(BearyWebDAVResource(
                            href: dir, etag: nil, lastModified: nil,
                            isCollection: true))
                    }
                } else {
                    resources.append(BearyWebDAVResource(
                        href: key, etag: "etag",
                        lastModified: mtimes[key]
                            ?? Date(timeIntervalSince1970: 1_700_000_000),
                        isCollection: false))
                }
            }
            for dir in dirs.sorted() where dir.hasPrefix(prefix) {
                let rest = String(dir.dropFirst(prefix.count))
                if !rest.contains("/"), seenDirs.insert(dir).inserted {
                    resources.append(BearyWebDAVResource(
                        href: dir, etag: nil, lastModified: nil,
                        isCollection: true))
                }
            }
            if resources.isEmpty, !dirs.contains(path) {
                completion(.failure(.notFound))
            } else {
                completion(.success(resources))
            }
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
            dirs.insert(path)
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
        // Filename is encrypted too: no entry id or month shard
        // in the remote name, bucket + hash subdir only.
        XCTAssertNil(fake.store[path])
        XCTAssertEqual(fake.store.count, 1)
        let remotePath = try! XCTUnwrap(fake.store.keys.first)
        XCTAssertTrue(remotePath.hasPrefix("/Beary/entries/"))
        XCTAssertFalse(remotePath.contains("e1"))
        XCTAssertFalse(remotePath.contains("2026-12"))
        let stored = fake.store[remotePath]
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
        XCTAssertNil(fake.store[path])
        let remotePath = try! XCTUnwrap(fake.store.keys.first)
        XCTAssertTrue(remotePath.hasPrefix("/Beary/media/"))
        XCTAssertFalse(remotePath.contains("0123abcd"))
        XCTAssertTrue(BearySyncEncryption.isEncrypted(fake.store[remotePath] ?? Data()))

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

    func testDecoratorListingSynthesizesShardAndMixedDeleteBoth() {
        BearySyncEncryption.isEnabled = true
        let fake = FakeFileClient()
        let client = BearyEncryptingRemoteFileClient(underlying: fake)
        let path = "/Beary/entries/2026-12/e1.json"
        // Legacy plaintext-name copy from an older device.
        fake.store[path] = Data("{\"id\":\"e1\",\"v\":1}".utf8)

        let putDone = expectation(description: "put")
        client.put(path: path, data: Data("{\"id\":\"e1\",\"v\":2}".utf8),
                   mimeType: "application/json", progress: nil) { _ in
            putDone.fulfill()
        }
        wait(for: [putDone], timeout: 5)
        XCTAssertEqual(fake.store.count, 2)

        let rootDone = expectation(description: "root listing")
        client.propfind(path: "/Beary/entries") { result in
            let resources = (try? result.get()) ?? []
            XCTAssertTrue(resources.contains {
                $0.isCollection && $0.href == "/Beary/entries/2026-12"
            })
            XCTAssertFalse(resources.contains { $0.href.contains("e1.json") && !$0.isCollection && $0.href != path })
            rootDone.fulfill()
        }
        wait(for: [rootDone], timeout: 5)

        let shardDone = expectation(description: "shard listing")
        client.propfind(path: "/Beary/entries/2026-12") { result in
            let resources = (try? result.get()) ?? []
            // Both copies surface under the logical name; the
            // engine dedups by id + mtime.
            XCTAssertEqual(resources.filter { $0.href == path }.count, 2)
            shardDone.fulfill()
        }
        wait(for: [shardDone], timeout: 5)

        let deleteDone = expectation(description: "delete both")
        client.delete(path: path) { result in
            if case .failure(let error) = result { XCTFail("delete failed: \(error)") }
            deleteDone.fulfill()
        }
        wait(for: [deleteDone], timeout: 5)
        XCTAssertTrue(fake.store.isEmpty)
    }

    func testDecoratorEnabledWithoutKeyListingFailsClosed() {
        BearySyncEncryption.isEnabled = true
        BearySyncEncryption.testKeyData = Data(repeating: 1, count: 16)
        let fake = FakeFileClient()
        fake.dirs.insert("/Beary/entries/A")
        let client = BearyEncryptingRemoteFileClient(underlying: fake)
        let done = expectation(description: "listing fails")
        client.propfind(path: "/Beary/entries") { result in
            if case .success = result { XCTFail("must fail closed") }
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
    }

    func testDecoratorEnabledWithoutKeyShardAndFileFailClosed() {
        BearySyncEncryption.isEnabled = true
        BearySyncEncryption.testKeyData = Data(repeating: 1, count: 16)
        let fake = FakeFileClient()
        fake.dirs.insert("/Beary/entries/A")
        fake.store["/Beary/entries/2026-12/e1.json"] = Data("{}".utf8)
        let client = BearyEncryptingRemoteFileClient(underlying: fake)
        for path in ["/Beary/entries/2026-12", "/Beary/entries/2026-12/e1.json"] {
            let done = expectation(description: "fail closed \(path)")
            client.propfind(path: path) { result in
                if case .success = result { XCTFail("must fail closed: \(path)") }
                done.fulfill()
            }
            wait(for: [done], timeout: 5)
        }
    }

    func testDecoratorGetAndDownloadPreferNewerCopyBothWays() {
        BearySyncEncryption.isEnabled = true
        let fake = FakeFileClient()
        let client = BearyEncryptingRemoteFileClient(underlying: fake)
        let path = "/Beary/entries/2026-12/e1.json"
        let encryptedPlain = Data("{\"content\":\"encrypted-copy-body\"}".utf8)
        let putDone = expectation(description: "put encrypted")
        client.put(path: path, data: encryptedPlain,
                   mimeType: "application/json", progress: nil) { result in
            if case .failure(let error) = result {
                XCTFail("put failed: \(error)")
            }
            putDone.fulfill()
        }
        wait(for: [putDone], timeout: 5)
        // The put really landed, at an independent encrypted
        // path: not the logical path, no id/shard in the name,
        // ciphertext payload with no plaintext fragment. (A
        // failed or plaintext-passthrough put must fail here,
        // not slip through to the newer-copy reads below.)
        XCTAssertNil(fake.store[path])
        XCTAssertEqual(fake.store.count, 1)
        let remotePath = try! XCTUnwrap(fake.store.keys.first)
        XCTAssertNotEqual(remotePath, path)
        XCTAssertTrue(remotePath.hasPrefix("/Beary/entries/"), remotePath)
        XCTAssertFalse(remotePath.contains("e1.json"), remotePath)
        XCTAssertFalse(remotePath.contains("2026-12"), remotePath)
        let stored = try! XCTUnwrap(fake.store[remotePath])
        XCTAssertTrue(BearySyncEncryption.isEncrypted(stored))
        XCTAssertNil(stored.range(of: Data("encrypted-copy-body".utf8)))
        // Older device re-pushes a newer plaintext-name copy:
        // both get and download must take the legacy copy.
        // Each read is seeded in isolation: both copies are
        // restored (with their mtimes) and asserted coexisting
        // immediately before the read, so a cleanup side
        // effect of the previous read can never make the next
        // read pass vacuously with only one copy left.
        let legacy = Data("{\"content\":\"legacy-copy-body\"}".utf8)
        func seedCoexistingCopies(legacyTime: TimeInterval,
                                  remoteTime: TimeInterval) {
            fake.store[path] = legacy
            fake.store[remotePath] = stored
            fake.mtimes[path] = Date(timeIntervalSince1970: legacyTime)
            fake.mtimes[remotePath] = Date(timeIntervalSince1970: remoteTime)
            XCTAssertEqual(fake.store[path], legacy)
            XCTAssertEqual(fake.store[remotePath], stored)
        }
        seedCoexistingCopies(legacyTime: 1_800_000_000,
                             remoteTime: 1_700_000_000)
        let getLegacyDone = expectation(description: "get newer legacy")
        client.get(path: path) { result in
            XCTAssertEqual(try? result.get(), legacy)
            getLegacyDone.fulfill()
        }
        wait(for: [getLegacyDone], timeout: 5)
        // A read cleans up neither copy: the legacy name is
        // left to migration/dedup convergence, and the
        // encrypted copy must survive a legacy-branch read.
        XCTAssertEqual(fake.store[path], legacy)
        XCTAssertEqual(fake.store[remotePath], stored)
        seedCoexistingCopies(legacyTime: 1_800_000_000,
                             remoteTime: 1_700_000_000)
        let downloadLegacyDone = expectation(description: "download newer legacy")
        client.download(path: path) { result in
            switch result {
            case .success(let url):
                XCTAssertEqual(try? Data(contentsOf: url), legacy)
                try? FileManager.default.removeItem(at: url)
            case .failure(let error):
                XCTFail("download failed: \(error)")
            }
            downloadLegacyDone.fulfill()
        }
        wait(for: [downloadLegacyDone], timeout: 5)
        XCTAssertEqual(fake.store[path], legacy)
        XCTAssertEqual(fake.store[remotePath], stored)

        // Encrypted copy becomes the newer one: both get and
        // download must flip to it (an always-legacy or
        // always-encrypted implementation fails one direction).
        // Re-seeded before each read for the same isolation
        // reason as above: download must face a coexisting
        // legacy copy, not whatever get left behind.
        seedCoexistingCopies(legacyTime: 1_800_000_000,
                             remoteTime: 1_900_000_000)
        let getEncryptedDone = expectation(description: "get newer encrypted")
        client.get(path: path) { result in
            XCTAssertEqual(try? result.get(), encryptedPlain)
            getEncryptedDone.fulfill()
        }
        wait(for: [getEncryptedDone], timeout: 5)
        // Ciphertext-branch read does not delete the legacy
        // plaintext copy (cleanup is migration/dedup's job,
        // per the decorator's put contract); pinning this
        // keeps a future read-side cleanup from silently
        // invalidating the download scenario below.
        XCTAssertEqual(fake.store[path], legacy)
        XCTAssertEqual(fake.store[remotePath], stored)
        seedCoexistingCopies(legacyTime: 1_800_000_000,
                             remoteTime: 1_900_000_000)
        let downloadEncryptedDone = expectation(description: "download newer encrypted")
        client.download(path: path) { result in
            switch result {
            case .success(let url):
                XCTAssertEqual(try? Data(contentsOf: url), encryptedPlain)
                try? FileManager.default.removeItem(at: url)
            case .failure(let error):
                XCTFail("download failed: \(error)")
            }
            downloadEncryptedDone.fulfill()
        }
        wait(for: [downloadEncryptedDone], timeout: 5)
        XCTAssertEqual(fake.store[path], legacy)
        XCTAssertEqual(fake.store[remotePath], stored)
    }

    func testFileNameMappingRoundTripLegacyAndForeign() throws {
        let key = try XCTUnwrap(BearySyncMasterKey(data: keyData))
        let other = try XCTUnwrap(BearySyncMasterKey(data: otherKeyData))
        // Each logical path with the sensitive fragments that
        // are actually in it (id, month shard, media hash,
        // profile-assets name) and the bucket prefix the
        // encrypted name must keep. Asserting fragments from
        // other rows would be vacuously true and let a
        // plaintext-passthrough mapping pass.
        let cases: [(logical: String, bucket: String, sensitive: [String])] = [
            ("entries/2026-12/e1.json", "entries/",
             ["2026-12", "e1.json", ".json"]),
            ("trash/e2.json", "trash/",
             ["e2.json", ".json"]),
            ("media/0123abcd", "media/",
             ["0123abcd"]),
            ("profile-assets.json", "meta/",
             ["profile-assets", ".json"]),
        ]
        for (logical, bucket, sensitive) in cases {
            let remote = BearySyncEncryptionContainer.remotePath(
                forLogicalPath: logical, key: key)
            XCTAssertEqual(
                BearySyncEncryptionContainer.logicalPath(
                    forRemotePath: remote, key: key),
                logical, logical)
            XCTAssertNotEqual(remote, logical, logical)
            XCTAssertTrue(remote.hasPrefix(bucket), remote)
            for fragment in sensitive {
                XCTAssertFalse(
                    remote.contains(fragment),
                    "\(logical) leaks \(fragment) in \(remote)")
            }
        }
        // The manifest name is the one deliberate exception
        // (bootstrap file, payload still encrypted): it maps
        // to itself and round-trips.
        let manifestRemote = BearySyncEncryptionContainer.remotePath(
            forLogicalPath: "meta/manifest.json", key: key)
        XCTAssertEqual(manifestRemote, "meta/manifest.json")
        XCTAssertEqual(
            BearySyncEncryptionContainer.logicalPath(
                forRemotePath: manifestRemote, key: key),
            "meta/manifest.json")
        // Deterministic: same name, same ciphertext name.
        XCTAssertEqual(
            BearySyncEncryptionContainer.remotePath(
                forLogicalPath: "entries/2026-12/e1.json", key: key),
            BearySyncEncryptionContainer.remotePath(
                forLogicalPath: "entries/2026-12/e1.json", key: key))
        // Legacy plaintext names pass through; foreign-key
        // ciphertext names are rejected, never treated as legacy.
        XCTAssertEqual(
            BearySyncEncryptionContainer.logicalPath(
                forRemotePath: "entries/2026-12/e1.json", key: key),
            "entries/2026-12/e1.json")
        let foreign = BearySyncEncryptionContainer.remotePath(
            forLogicalPath: "entries/2026-12/e1.json", key: other)
        XCTAssertNil(BearySyncEncryptionContainer.logicalPath(
            forRemotePath: foreign, key: key))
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
