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

    /// 包级往返（专家14 S-14-01）：data.json（含上锁/置顶/转录
    /// 字段）＋ media/voice 二进制字节一起进清单校验与 zip，
    /// 解回逐字节比对；篡改 voice 同尺寸一字节须报 hashMismatch。
    /// 真 Builder 收集与恢复合并不在测试 target，本测只卡包格式层。
    func testPackageFilesVerifyAndZipRoundTripBytes() throws {
        let dataJSON = Data(
            "{\"diaries\":[{\"id\":\"e1\",\"face_locked\":1,\"pinned\":1,\"transcript_text\":\"hello\"}]}".utf8)
        let mediaBytes = Data([0xFF, 0xD8, 0x00, 0x10, 0xFF, 0xD9])
        let voiceBytes = Data([0x00, 0x01, 0x02, 0xFF, 0xFE, 0x00])
        let payloads: [(String, Data)] = [
            ("data.json", dataJSON),
            ("media/0001", mediaBytes),
            ("voice/0001", voiceBytes),
        ]
        var filesOnDisk: [String: URL] = [:]
        var records: [BearyBackupPackage.FileRecord] = []
        for (name, bytes) in payloads {
            let url = tempDir.appendingPathComponent(name)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: url)
            filesOnDisk[name] = url
            records.append(BearyBackupPackage.FileRecord(
                path: name, bytes: Int64(bytes.count),
                sha256: BearyBackupPackage.sha256(data: bytes)))
        }
        XCTAssertNil(BearyBackupPackage.verify(
            manifest: manifest(files: records), filesOnDisk: filesOnDisk))

        // 篡改 voice 一字节（同尺寸）：哈希校验须拦下。
        var tampered = voiceBytes
        tampered[0] = 0x7F
        try tampered.write(to: filesOnDisk["voice/0001"]!)
        XCTAssertEqual(
            BearyBackupPackage.verify(
                manifest: manifest(files: records), filesOnDisk: filesOnDisk),
            .hashMismatch("voice/0001"))
        try voiceBytes.write(to: filesOnDisk["voice/0001"]!)

        // zip 写出后按本地头逐条解回，字节与原文一致。
        let zipURL = tempDir.appendingPathComponent("roundtrip.zip")
        XCTAssertTrue(BearyBackupPackage.writeZip(
            files: payloads.map { (name: $0.0, source: .data($0.1)) }, to: zipURL))
        let extracted = Self.extractStoredZip(try Data(contentsOf: zipURL))
        XCTAssertEqual(extracted.count, payloads.count)
        for (name, bytes) in payloads {
            XCTAssertEqual(extracted[name], bytes, name)
        }
        // data.json 解回后字段仍在（上锁/置顶/转录不丢）。
        let decoded = try XCTUnwrap(
            JSONSerialization.jsonObject(with: XCTUnwrap(extracted["data.json"]))
                as? [String: Any])
        let diary = try XCTUnwrap(
            (decoded["diaries"] as? [[String: Any]])?.first)
        XCTAssertEqual(diary["face_locked"] as? Int, 1)
        XCTAssertEqual(diary["pinned"] as? Int, 1)
        XCTAssertEqual(diary["transcript_text"] as? String, "hello")
    }

    /// 解析 STORED zip 本地头，取回每条目字节（测试专用，
    /// 只认本包 writeZip 的无压缩格式）。
    private static func extractStoredZip(_ data: Data) -> [String: Data] {
        var result: [String: Data] = [:]
        var offset = 0
        func u16(_ at: Int) -> Int {
            Int(data[at]) | (Int(data[at + 1]) << 8)
        }
        func u32(_ at: Int) -> Int {
            Int(data[at]) | (Int(data[at + 1]) << 8)
                | (Int(data[at + 2]) << 16) | (Int(data[at + 3]) << 24)
        }
        while offset + 30 <= data.count,
              data[offset] == 0x50, data[offset + 1] == 0x4B,
              data[offset + 2] == 0x03, data[offset + 3] == 0x04 {
            let size = u32(offset + 18)
            let nameLength = u16(offset + 26)
            let extraLength = u16(offset + 28)
            let nameStart = offset + 30
            let dataStart = nameStart + nameLength + extraLength
            guard dataStart + size <= data.count,
                  let name = String(
                    data: data[nameStart..<(nameStart + nameLength)],
                    encoding: .utf8)
            else { break }
            result[name] = data[dataStart..<(dataStart + size)]
            offset = dataStart + size
        }
        return result
    }
}
