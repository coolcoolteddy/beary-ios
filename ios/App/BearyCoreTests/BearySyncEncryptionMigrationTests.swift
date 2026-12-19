import XCTest

// 同步端到端加密片 3/4 单测：迁移引擎全走内存 store + 假 cipher，
// 不碰真网盘、不碰钥匙串。假 cipher 只模拟片 1 容器口径
// （魔数 + keyID 头 + AAD 绑定逻辑路径 + 密文名可反解），
// 真容器向量在片 1 测。

// MARK: - 假 cipher

final class BearySyncFakeCipher: BearySyncPayloadCipher {
    let keyID: String
    private let keyByte: UInt8

    init(keyID: String, keyByte: UInt8) {
        self.keyID = keyID
        self.keyByte = keyByte
    }

    private static let magic = Data("BEARYENC".utf8)

    func encrypt(_ plaintext: Data, logicalPath: String) throws -> Data {
        var out = Self.magic
        out.append(Data(keyID.utf8))
        out.append(0) // keyID 终止符（假格式，片 1 为定长 8 字节）
        let aad = Data(logicalPath.utf8)
        for (index, byte) in plaintext.enumerated() {
            out.append(byte ^ keyByte ^ aad[index % max(aad.count, 1)])
        }
        return out
    }

    func decrypt(_ ciphertext: Data, logicalPath: String) throws -> Data {
        guard isEncrypted(ciphertext), headerKeyID(ciphertext) == keyID else {
            throw BearySyncEncryptionMigrationError.keyMismatch(
                expected: keyID, found: headerKeyID(ciphertext) ?? "none")
        }
        let headerLength = Self.magic.count + keyID.utf8.count + 1
        let aad = Data(logicalPath.utf8)
        var out = Data()
        for (index, byte) in ciphertext.dropFirst(headerLength).enumerated() {
            out.append(byte ^ keyByte ^ aad[index % max(aad.count, 1)])
        }
        return out
    }

    func isEncrypted(_ data: Data) -> Bool {
        data.starts(with: Self.magic)
    }

    func headerKeyID(_ data: Data) -> String? {
        guard isEncrypted(data) else { return nil }
        let rest = data.dropFirst(Self.magic.count)
        guard let end = rest.firstIndex(of: 0) else { return nil }
        return String(decoding: rest[..<end], as: UTF8.self)
    }

    func remotePath(forLogicalPath logicalPath: String) -> String {
        let bucket = logicalPath.split(separator: "/").first.map(String.init) ?? "meta"
        let encoded = Data("\(keyID)|\(logicalPath)".utf8)
            .base64EncodedString()
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-")
        return "\(bucket)/\(encoded)"
    }

    func logicalPath(forRemotePath remotePath: String) -> String? {
        guard let name = remotePath.split(separator: "/").last else { return nil }
        // Mirror the real cipher: legacy plaintext names pass through.
        if name.contains(".") { return remotePath }
        let base64 = String(name)
            .replacingOccurrences(of: "_", with: "/")
            .replacingOccurrences(of: "-", with: "+")
        guard let data = Data(base64Encoded: base64),
              let text = String(data: data, encoding: .utf8),
              text.hasPrefix("\(keyID)|") else { return nil }
        return String(text.dropFirst(keyID.count + 1))
    }
}

// MARK: - 内存 store（可注入失败/损坏）

final class BearySyncFakeStore: BearySyncMigrationStore {
    var files: [String: Data] = [:]
    /// 第 N 次 put 抛错（1 起），模拟迁移中断。
    var failOnPutNumber: Int?
    /// put 时把内容写坏的路径（read-back verification should block）。
    var corruptPutPaths: Set<String> = []
    private var putCount = 0

    struct InjectedFailure: Error {}

    func list(prefix: String) async throws -> [BearySyncRemoteObject] {
        files.keys
            .filter { $0.hasPrefix(prefix + "/") }
            .sorted()
            .map { BearySyncRemoteObject(path: $0, size: Int64(files[$0]?.count ?? 0)) }
    }

    func get(path: String) async throws -> Data? {
        files[path]
    }

    func put(path: String, data: Data) async throws {
        putCount += 1
        if putCount == failOnPutNumber { throw InjectedFailure() }
        files[path] = corruptPutPaths.contains(path) ? Data("corrupt".utf8) : data
    }

    func delete(path: String) async throws {
        files.removeValue(forKey: path)
    }
}

// MARK: - 测试

final class BearySyncEncryptionMigrationTests: XCTestCase {

    private var store: BearySyncFakeStore!
    private var cipher: BearySyncFakeCipher!
    private var engine: BearySyncEncryptionMigrationEngine!

    override func setUp() {
        super.setUp()
        store = BearySyncFakeStore()
        cipher = BearySyncFakeCipher(keyID: "key00001", keyByte: 0x5A)
        engine = BearySyncEncryptionMigrationEngine(store: store, cipher: cipher, now: { 1_700_000_000 })
        store.files["entries/a.json"] = Data("{\"title\":\"a\"}".utf8)
        store.files["entries/b.json"] = Data("{\"title\":\"b\"}".utf8)
        store.files["media/photo1.jpg"] = Data([0xFF, 0xD8, 0x01, 0x02])
        store.files["meta/settings.json"] = Data("{\"theme\":\"dark\"}".utf8)
    }

    func testEnableMigratesAllPlaintextAndMarksDone() async throws {
        var progressSeen: [BearySyncMigrationProgress] = []
        let result = try await engine.enable(
            minimumDeviceVersion: "0.1", thisDeviceId: "self",
            progress: { progressSeen.append($0) })

        XCTAssertEqual(result, BearySyncMigrationProgress(done: 4, total: 4))
        XCTAssertEqual(progressSeen.last, result)
        // 明文全删，只剩密文 + 加密清单。
        XCTAssertNil(store.files["entries/a.json"])
        XCTAssertNil(store.files["media/photo1.jpg"])
        let manifestData = try XCTUnwrap(store.files[BearySyncEncryptionMigrationEngine.manifestPath])
        XCTAssertTrue(cipher.isEncrypted(manifestData))
        let manifest = try await engine.loadManifest()
        XCTAssertEqual(manifest.encryption?.version, 1)
        XCTAssertEqual(manifest.encryption?.keyID, "key00001")
        XCTAssertEqual(manifest.encryption?.migrationDone, true)
        XCTAssertEqual(manifest.files.count, 4)
        XCTAssertTrue(manifest.files.values.allSatisfy { $0.state == .encrypted })
        // Mapping really updated to the encrypted names (a stale
        // logical-name mapping must turn this red, not slip by
        // on count/state alone).
        for logical in ["entries/a.json", "entries/b.json",
                        "media/photo1.jpg", "meta/settings.json"] {
            XCTAssertEqual(manifest.files[logical]?.remotePath,
                           cipher.remotePath(forLogicalPath: logical),
                           logical)
        }
        // 密文可解回原文。
        let entry = try XCTUnwrap(manifest.files["entries/a.json"])
        let ciphertext = try XCTUnwrap(store.files[entry.remotePath])
        XCTAssertEqual(try cipher.decrypt(ciphertext, logicalPath: "entries/a.json"),
                       Data("{\"title\":\"a\"}".utf8))
        let state = try await engine.state()
        XCTAssertEqual(state, .enabled(keyID: "key00001"))
    }

    func testEnableInterruptedResumesWithoutDataLoss() async throws {
        // 第 3 次 put 失败：清单标记(1) + 第一文件密文(2) + 清单(3) 处中断。
        store.failOnPutNumber = 3
        do {
            _ = try await engine.enable(minimumDeviceVersion: "0.1", thisDeviceId: "self")
            XCTFail("injected failure should throw")
        } catch is BearySyncFakeStore.InjectedFailure {}
        // 明文一份不少，且逐字未被改写（先覆盖再抛错也要红）。
        XCTAssertEqual(store.files["entries/a.json"], Data("{\"title\":\"a\"}".utf8))
        XCTAssertEqual(store.files["entries/b.json"], Data("{\"title\":\"b\"}".utf8))

        store.failOnPutNumber = nil
        let result = try await engine.migrateRemaining()
        XCTAssertEqual(result.done, result.total)
        let manifest = try await engine.loadManifest()
        XCTAssertEqual(manifest.encryption?.migrationDone, true)
        XCTAssertNil(store.files["entries/a.json"])
        XCTAssertNil(store.files["entries/b.json"])
    }

    func testVerificationFailureKeepsPlaintext() async throws {
        let encryptedPath = cipher.remotePath(forLogicalPath: "entries/a.json")
        store.corruptPutPaths = [encryptedPath]
        do {
            _ = try await engine.enable(minimumDeviceVersion: "0.1", thisDeviceId: "self")
            XCTFail("read-back verification should block")
        } catch let error as BearySyncEncryptionMigrationError {
            XCTAssertEqual(error, .verificationFailed(logicalPath: "entries/a.json"))
        }
        XCTAssertEqual(store.files["entries/a.json"], Data("{\"title\":\"a\"}".utf8))
    }

    func testDisableDecryptsBackAndRemovesMark() async throws {
        _ = try await engine.enable(minimumDeviceVersion: "0.1", thisDeviceId: "self")
        let result = try await engine.disable(
            authorization: BearySyncEncryptionDisableAuthorization())
        XCTAssertEqual(result, BearySyncMigrationProgress(done: 4, total: 4))
        XCTAssertEqual(store.files["entries/a.json"], Data("{\"title\":\"a\"}".utf8))
        XCTAssertEqual(store.files["media/photo1.jpg"], Data([0xFF, 0xD8, 0x01, 0x02]))
        // 清单回明文、无 encryption 标记；密文全删。
        let manifestData = try XCTUnwrap(store.files[BearySyncEncryptionMigrationEngine.manifestPath])
        XCTAssertFalse(cipher.isEncrypted(manifestData))
        let manifest = try await engine.loadManifest()
        XCTAssertNil(manifest.encryption)
        XCTAssertEqual(manifest.files["entries/a.json"]?.remotePath,
                       "entries/a.json")
        XCTAssertTrue(store.files.values.allSatisfy { !cipher.isEncrypted($0) })
    }

    func testRotateKeyReencryptsEverything() async throws {
        _ = try await engine.enable(minimumDeviceVersion: "0.1", thisDeviceId: "self")
        let newCipher = BearySyncFakeCipher(keyID: "key00002", keyByte: 0xA5)
        let result = try await engine.rotateKey(to: newCipher)
        XCTAssertEqual(result.done, result.total)

        let manifest = try await engine.loadManifest()
        XCTAssertEqual(manifest.encryption?.keyID, "key00002")
        XCTAssertEqual(manifest.encryption?.migrationDone, true)
        // 云端无旧钥匙密文残留；新钥匙可解。
        for (path, data) in store.files where path != BearySyncEncryptionMigrationEngine.manifestPath {
            XCTAssertEqual(newCipher.headerKeyID(data), "key00002", path)
        }
        XCTAssertEqual(manifest.files["entries/b.json"]?.remotePath,
                       newCipher.remotePath(forLogicalPath: "entries/b.json"))
        let entry = try XCTUnwrap(manifest.files["entries/b.json"])
        let ciphertext = try XCTUnwrap(store.files[entry.remotePath])
        XCTAssertEqual(try newCipher.decrypt(ciphertext, logicalPath: "entries/b.json"),
                       Data("{\"title\":\"b\"}".utf8))
    }

    func testRebuildManifestAfterCorruption() async throws {
        _ = try await engine.enable(minimumDeviceVersion: "0.1", thisDeviceId: "self")
        store.files[BearySyncEncryptionMigrationEngine.manifestPath] = Data("garbage".utf8)
        do {
            _ = try await engine.loadManifest()
            XCTFail("corrupt manifest should throw")
        } catch let error as BearySyncEncryptionMigrationError {
            XCTAssertEqual(error, .manifestCorrupt)
        }

        let rebuilt = try await engine.rebuildManifest()
        XCTAssertEqual(rebuilt.encryptedCount, 4)
        XCTAssertEqual(rebuilt.plainCount, 0)
        XCTAssertTrue(rebuilt.orphanPaths.isEmpty)
        XCTAssertEqual(rebuilt.manifest.encryption?.keyID, "key00001")
        XCTAssertEqual(rebuilt.manifest.encryption?.migrationDone, true)
        XCTAssertEqual(rebuilt.manifest.files.count, 4)
        // 重建后的清单可正常读，映射指回实际密文名。
        let manifest = try await engine.loadManifest()
        XCTAssertEqual(manifest.files.count, 4)
        XCTAssertEqual(manifest.files["entries/a.json"]?.remotePath,
                       cipher.remotePath(forLogicalPath: "entries/a.json"))
    }

    func testStaleDeviceBlocksEnable() async throws {
        try await engine.recordThisDevice(id: "old-phone", appVersion: "0.0.9",
                                          encryptionCapable: false)
        do {
            _ = try await engine.enable(minimumDeviceVersion: "0.1", thisDeviceId: "self")
            XCTFail("stale device should block enabling")
        } catch let error as BearySyncEncryptionMigrationError {
            XCTAssertEqual(error, .staleDevices(["old-phone"]))
        }
        // 明文未动（逐字）、标记未写。
        XCTAssertEqual(store.files["entries/a.json"], Data("{\"title\":\"a\"}".utf8))
        let manifest = try await engine.loadManifest()
        XCTAssertNil(manifest.encryption)

        // 用户确认后放行。
        let result = try await engine.enable(
            minimumDeviceVersion: "0.1", thisDeviceId: "self", allowStaleDevices: true)
        XCTAssertEqual(result.done, result.total)
    }

    func testEnableWithWrongKeyThrows() async throws {
        _ = try await engine.enable(minimumDeviceVersion: "0.1", thisDeviceId: "self")
        let other = BearySyncEncryptionMigrationEngine(
            store: store,
            cipher: BearySyncFakeCipher(keyID: "key99999", keyByte: 0x11),
            now: { 1_700_000_000 })
        // 清单用异钥匙解不开：报损坏走重建/恢复码流程，不覆盖云端。
        do {
            _ = try await other.loadManifest()
            XCTFail("wrong key should not open manifest")
        } catch let error as BearySyncEncryptionMigrationError {
            XCTAssertEqual(error, .manifestCorrupt)
        }
    }

    func testMigrateRenamesLegacyPlainNameEncryptedPayload() async throws {
        // Payload already encrypted, name still plaintext (stock
        // from before filename encryption): migration renames it.
        let plain = Data("{\"title\":\"legacy\"}".utf8)
        store.files = [
            "entries/2026-12/a.json": try cipher.encrypt(
                plain, logicalPath: "entries/2026-12/a.json"),
        ]
        _ = try await engine.enable(minimumDeviceVersion: "0.1", thisDeviceId: "self")
        XCTAssertNil(store.files["entries/2026-12/a.json"])
        let remote = cipher.remotePath(forLogicalPath: "entries/2026-12/a.json")
        let stored = try XCTUnwrap(store.files[remote])
        XCTAssertEqual(
            try cipher.decrypt(stored, logicalPath: "entries/2026-12/a.json"),
            plain)
        let manifest = try await engine.loadManifest()
        XCTAssertEqual(manifest.files["entries/2026-12/a.json"]?.remotePath,
                       remote)
        // Second run is a no-op once names are migrated.
        let again = try await engine.migrateRemaining()
        XCTAssertEqual(again, BearySyncMigrationProgress(done: 0, total: 0))
    }

    func testDisableMovesPlainPayloadAtEncryptedNameBack() async throws {
        let plain = Data("{\"title\":\"mixed\"}".utf8)
        let remote = cipher.remotePath(forLogicalPath: "entries/a.json")
        store.files = [remote: plain]
        var manifest = BearySyncEncryptionManifest()
        manifest.encryption = BearySyncEncryptionMark(
            keyID: cipher.keyID, migrationDone: true,
            fileNamesEncrypted: true, startedAt: 1_700_000_000)
        store.files[BearySyncEncryptionMigrationEngine.manifestPath] =
            try cipher.encrypt(
                JSONEncoder().encode(manifest),
                logicalPath: BearySyncEncryptionMigrationEngine.manifestLogicalPath)
        _ = try await engine.disable(
            authorization: BearySyncEncryptionDisableAuthorization())
        XCTAssertEqual(store.files["entries/a.json"], plain)
        XCTAssertNil(store.files[remote])
    }

    private func seedManifest(migrationDone: Bool = true) async throws {
        var manifest = BearySyncEncryptionManifest()
        manifest.encryption = BearySyncEncryptionMark(
            keyID: cipher.keyID, migrationDone: migrationDone,
            fileNamesEncrypted: migrationDone, startedAt: 1_700_000_000)
        store.files[BearySyncEncryptionMigrationEngine.manifestPath] =
            try cipher.encrypt(
                JSONEncoder().encode(manifest),
                logicalPath: BearySyncEncryptionMigrationEngine.manifestLogicalPath)
    }

    func testMigrateConflictingEncryptedCopiesPreserved() async throws {
        let logical = "entries/2026-12/a.json"
        let remote = cipher.remotePath(forLogicalPath: logical)
        let atPlainName = try cipher.encrypt(
            Data("{\"v\":1}".utf8), logicalPath: logical)
        let atRemoteName = try cipher.encrypt(
            Data("{\"v\":2}".utf8), logicalPath: logical)
        store.files = [logical: atPlainName, remote: atRemoteName]
        // Migration already marked in-progress: enable() must go
        // straight to migrating, so the manifest on disk before
        // the throw is exactly the seeded one.
        try await seedManifest(migrationDone: false)
        let manifestBefore = try XCTUnwrap(
            store.files[BearySyncEncryptionMigrationEngine.manifestPath])
        let keysBefore = Set(store.files.keys)
        do {
            _ = try await engine.enable(
                minimumDeviceVersion: "0.1", thisDeviceId: "self")
            XCTFail("conflicting copies must throw")
        } catch BearySyncEncryptionMigrationError.verificationFailed {
            // Both copies preserved, neither overwritten or deleted.
        }
        // Byte-for-byte: overwriting a copy and then throwing
        // (or rewriting the manifest) must turn this red, not
        // just deleting one.
        XCTAssertEqual(store.files[logical], atPlainName)
        XCTAssertEqual(store.files[remote], atRemoteName)
        XCTAssertEqual(
            store.files[BearySyncEncryptionMigrationEngine.manifestPath],
            manifestBefore)
        XCTAssertEqual(Set(store.files.keys), keysBefore)
    }

    func testDisableDoesNotOverwriteDifferentPlaintextTarget() async throws {
        let logical = "entries/a.json"
        let remote = cipher.remotePath(forLogicalPath: logical)
        let existing = Data("{\"v\":2}".utf8)
        let encrypted = try cipher.encrypt(
            Data("{\"v\":1}".utf8), logicalPath: logical)
        store.files = [logical: existing, remote: encrypted]
        try await seedManifest()
        let manifestBefore = try XCTUnwrap(
            store.files[BearySyncEncryptionMigrationEngine.manifestPath])
        let keysBefore = Set(store.files.keys)
        do {
            _ = try await engine.disable(
                authorization: BearySyncEncryptionDisableAuthorization())
            XCTFail("different target must throw")
        } catch BearySyncEncryptionMigrationError.verificationFailed {
            // Target and encrypted copy both preserved.
        }
        // Byte-for-byte on both copies and the manifest: an
        // overwrite-then-throw implementation must fail here.
        XCTAssertEqual(store.files[logical], existing)
        XCTAssertEqual(store.files[remote], encrypted)
        XCTAssertEqual(
            store.files[BearySyncEncryptionMigrationEngine.manifestPath],
            manifestBefore)
        XCTAssertEqual(Set(store.files.keys), keysBefore)
    }

    func testDisablePlainAtEncryptedNameDoesNotOverwriteTarget() async throws {
        let logical = "entries/a.json"
        let remote = cipher.remotePath(forLogicalPath: logical)
        let existing = Data("{\"v\":2}".utf8)
        let atRemoteName = Data("{\"v\":1}".utf8)
        store.files = [logical: existing, remote: atRemoteName]
        try await seedManifest()
        let manifestBefore = try XCTUnwrap(
            store.files[BearySyncEncryptionMigrationEngine.manifestPath])
        let keysBefore = Set(store.files.keys)
        do {
            _ = try await engine.disable(
                authorization: BearySyncEncryptionDisableAuthorization())
            XCTFail("different target must throw")
        } catch BearySyncEncryptionMigrationError.verificationFailed {
            // Both plaintext copies preserved.
        }
        XCTAssertEqual(store.files[logical], existing)
        XCTAssertEqual(store.files[remote], atRemoteName)
        XCTAssertEqual(
            store.files[BearySyncEncryptionMigrationEngine.manifestPath],
            manifestBefore)
        XCTAssertEqual(Set(store.files.keys), keysBefore)
    }

    // MARK: 同内容多副本收敛（与上面的冲突用例成对：见重复就抛
    // 的实现过得了冲突用例，过不了这组）

    func testMigrateSameContentEncryptedCopiesConverge() async throws {
        // Same plaintext encrypted at both the legacy plain name
        // and the encrypted name: migration converges to the
        // encrypted name instead of throwing on the duplicate.
        let logical = "entries/2026-12/a.json"
        let remote = cipher.remotePath(forLogicalPath: logical)
        let plain = Data("{\"v\":1}".utf8)
        store.files = [
            logical: try cipher.encrypt(plain, logicalPath: logical),
            remote: try cipher.encrypt(plain, logicalPath: logical),
        ]
        let result = try await engine.enable(
            minimumDeviceVersion: "0.1", thisDeviceId: "self")
        XCTAssertEqual(result.done, result.total)
        XCTAssertNil(store.files[logical])
        let stored = try XCTUnwrap(store.files[remote])
        XCTAssertEqual(try cipher.decrypt(stored, logicalPath: logical), plain)
        let manifest = try await engine.loadManifest()
        XCTAssertEqual(manifest.encryption?.migrationDone, true)
        XCTAssertEqual(manifest.files[logical]?.remotePath, remote)
    }

    func testMigrateSameContentPlainAndEncryptedCopiesConverge() async throws {
        // Plaintext copy plus an encrypted copy of the very same
        // content (interrupted migration): converges, plain name
        // deleted, encrypted copy kept and readable.
        let logical = "entries/2026-12/a.json"
        let remote = cipher.remotePath(forLogicalPath: logical)
        let plain = Data("{\"v\":1}".utf8)
        store.files = [
            logical: plain,
            remote: try cipher.encrypt(plain, logicalPath: logical),
        ]
        let result = try await engine.enable(
            minimumDeviceVersion: "0.1", thisDeviceId: "self")
        XCTAssertEqual(result.done, result.total)
        XCTAssertNil(store.files[logical])
        let stored = try XCTUnwrap(store.files[remote])
        XCTAssertTrue(cipher.isEncrypted(stored))
        XCTAssertEqual(try cipher.decrypt(stored, logicalPath: logical), plain)
        let manifest = try await engine.loadManifest()
        XCTAssertEqual(manifest.encryption?.migrationDone, true)
        XCTAssertEqual(manifest.files[logical]?.remotePath, remote)
    }

    func testDisableSameContentPlainAndEncryptedCopiesConverge() async throws {
        // Plaintext target already holds exactly what the
        // encrypted copy decrypts to: disable finishes the
        // rollback (encrypted copy removed, mark cleared)
        // instead of throwing on the duplicate.
        let logical = "entries/a.json"
        let remote = cipher.remotePath(forLogicalPath: logical)
        let plain = Data("{\"v\":1}".utf8)
        store.files = [
            logical: plain,
            remote: try cipher.encrypt(plain, logicalPath: logical),
        ]
        try await seedManifest()
        let result = try await engine.disable(
            authorization: BearySyncEncryptionDisableAuthorization())
        XCTAssertEqual(result.done, result.total)
        XCTAssertEqual(store.files[logical], plain)
        XCTAssertNil(store.files[remote])
        let manifest = try await engine.loadManifest()
        XCTAssertNil(manifest.encryption)
        XCTAssertEqual(manifest.files[logical]?.remotePath, logical)
    }

    func testDisableSameContentPlainCopiesAtBothNamesConverge() async throws {
        // Identical plaintext at the plain name and at the
        // encrypted name: disable keeps the plain name
        // byte-for-byte and removes the encrypted-name copy.
        let logical = "entries/a.json"
        let remote = cipher.remotePath(forLogicalPath: logical)
        let plain = Data("{\"v\":1}".utf8)
        store.files = [logical: plain, remote: plain]
        try await seedManifest()
        let result = try await engine.disable(
            authorization: BearySyncEncryptionDisableAuthorization())
        XCTAssertEqual(result.done, result.total)
        XCTAssertEqual(store.files[logical], plain)
        XCTAssertNil(store.files[remote])
        let manifest = try await engine.loadManifest()
        XCTAssertNil(manifest.encryption)
        XCTAssertEqual(manifest.files[logical]?.remotePath, logical)
    }
}
