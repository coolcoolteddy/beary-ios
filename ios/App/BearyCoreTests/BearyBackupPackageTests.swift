import XCTest

// 真备份包纯逻辑单测（D25）：清单往返、逐文件校验
// （缺失／大小／哈希／夹带／路径穿越）、加密与版本拒绝、
// zip 写出可读回中央目录。收集与恢复的落盘合并靠真机验，
// 本文件只兜清单与校验口径。

final class BearyBackupPackageTests: XCTestCase {

    private var tempDir: URL!

    override func setUp() {
        super.setUp()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("beary-backup-tests-" + UUID().uuidString)
        try? FileManager.default.createDirectory(
            at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
        super.tearDown()
    }

    private func writeFile(_ name: String, _ text: String) -> URL {
        let url = tempDir.appendingPathComponent(name)
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: url)
        return url
    }

    private func manifest(files: [BearyBackupPackage.FileRecord]) -> BearyBackupPackage.Manifest {
        BearyBackupPackage.Manifest(
            format: BearyBackupPackage.formatName,
            formatVersion: BearyBackupPackage.formatVersion,
            exportedAt: "2026-12-20T00:00:00Z",
            encryption: "none",
            excludes: ["vault"],
            missingMedia: 0,
            counts: BearyBackupPackage.Counts(diaries: 1),
            files: files)
    }

    func testManifestRoundTrip() {
        let original = manifest(files: [
            BearyBackupPackage.FileRecord(path: "data.json", bytes: 3, sha256: "abc"),
        ])
        let data = BearyBackupPackage.encodeManifest(original)
        XCTAssertNotNil(data)
        let decoded = data.flatMap { BearyBackupPackage.decodeManifest($0) }
        XCTAssertEqual(decoded, original)
    }

    /// 旧包清单 counts 无 past_self 键：容缺解 0，不整包拒绝。
    func testOldManifestCountsWithoutPastSelfDecodes() {
        let json = """
        {"format":"beary-backup","format_version":1,"exported_at":"2026-12-20T00:00:00Z",\
        "encryption":"none","excludes":["vault"],"missing_media":0,\
        "counts":{"diaries":2,"media_files":3,"drafts":1,"trash":1},\
        "files":[]}
        """
        let decoded = BearyBackupPackage.decodeManifest(Data(json.utf8))
        XCTAssertNotNil(decoded)
        XCTAssertEqual(decoded?.counts.diaries, 2)
        XCTAssertEqual(decoded?.counts.mediaFiles, 3)
        XCTAssertEqual(decoded?.counts.pastSelf, 0)
        XCTAssertEqual(decoded?.counts.attachments, 0)
    }

    func testVerifyPasses() {
        let dataURL = writeFile("data.json", "hello")
        let mediaURL = writeFile("media/0001", "bytes")
        let files = [
            BearyBackupPackage.FileRecord(
                path: "data.json", bytes: 5,
                sha256: BearyBackupPackage.sha256(data: Data("hello".utf8))),
            BearyBackupPackage.FileRecord(
                path: "media/0001", bytes: 5,
                sha256: BearyBackupPackage.sha256(data: Data("bytes".utf8))),
        ]
        let failure = BearyBackupPackage.verify(
            manifest: manifest(files: files),
            filesOnDisk: ["data.json": dataURL, "media/0001": mediaURL])
        XCTAssertNil(failure)
    }

    func testVerifyRejectsTamperedAndMissingAndExtra() {
        let dataURL = writeFile("data.json", "hello!")
        let record = BearyBackupPackage.FileRecord(
            path: "data.json", bytes: 5,
            sha256: BearyBackupPackage.sha256(data: Data("hello".utf8)))
        XCTAssertEqual(
            BearyBackupPackage.verify(
                manifest: manifest(files: [record]),
                filesOnDisk: ["data.json": dataURL]),
            .sizeMismatch("data.json"))
        XCTAssertEqual(
            BearyBackupPackage.verify(
                manifest: manifest(files: [record]), filesOnDisk: [:]),
            .missingFile("data.json"))
        let okURL = writeFile("ok.json", "hello")
        XCTAssertEqual(
            BearyBackupPackage.verify(
                manifest: manifest(files: [
                    BearyBackupPackage.FileRecord(
                        path: "ok.json", bytes: 5,
                        sha256: BearyBackupPackage.sha256(data: Data("hello".utf8))),
                ]),
                filesOnDisk: ["ok.json": okURL, "evil.sh": okURL]),
            .unexpectedFile("evil.sh"))
    }

    func testVerifyRejectsTraversalEncryptedAndNewerVersion() {
        let traversal = manifest(files: [
            BearyBackupPackage.FileRecord(path: "../escape", bytes: 0, sha256: "x"),
        ])
        XCTAssertEqual(
            BearyBackupPackage.verify(manifest: traversal, filesOnDisk: [:]),
            .unexpectedFile("../escape"))
        var encrypted = manifest(files: [])
        encrypted.encryption = "password"
        XCTAssertEqual(
            BearyBackupPackage.verify(manifest: encrypted, filesOnDisk: [:]),
            .encryptedUnsupported)
        var newer = manifest(files: [])
        newer.formatVersion = BearyBackupPackage.formatVersion + 1
        XCTAssertEqual(
            BearyBackupPackage.verify(manifest: newer, filesOnDisk: [:]),
            .unsupportedVersion(BearyBackupPackage.formatVersion + 1))
    }

    func testWriteZipProducesReadableArchive() throws {
        let zipURL = tempDir.appendingPathComponent("backup.zip")
        let mediaURL = writeFile("media-src", "media-bytes")
        let ok = BearyBackupPackage.writeZip(files: [
            (name: "manifest.json", source: .data(Data("{}".utf8))),
            (name: "media/0001", source: .file(mediaURL)),
        ], to: zipURL)
        XCTAssertTrue(ok)
        let data = try Data(contentsOf: zipURL)
        XCTAssertTrue(data.starts(with: [0x50, 0x4B, 0x03, 0x04]))
        XCTAssertNotNil(data.range(of: Data("manifest.json".utf8)))
        XCTAssertNotNil(data.range(of: Data("media-bytes".utf8)))
    }
}
