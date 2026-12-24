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

    func testExportStagingCleanupNeverDeletesSamePrefixOriginals() throws {
        let originalVoice = writeFile("originals/backup-video-test.m4a", "original voice")
        let originalDraft = writeFile("drafts/backup-video-draft.m4a", "original draft")
        let staged = writeFile("export-staging/backup-video-test.m4a", "owned download")
        let late = writeFile("export-staging/backup-video-late", "late download")
        let directory = staged.deletingLastPathComponent()
        BearyBackupPackage.discardLateExportVideo(at: originalVoice, within: directory)
        BearyBackupPackage.discardLateExportVideo(at: late, within: directory)
        XCTAssertTrue(FileManager.default.fileExists(atPath: staged.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: late.path))
        BearyBackupPackage.cleanupExportStagingDirectory(at: directory)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        XCTAssertEqual(try Data(contentsOf: originalVoice), Data("original voice".utf8))
        XCTAssertEqual(try Data(contentsOf: originalDraft), Data("original draft".utf8))
    }

    private final class MediaOwner {}

    func testMediaReceiptDeliversExactlyOneResultAndReleasesOwner() {
        var owner: MediaOwner? = MediaOwner()
        weak var weakOwner = owner
        var values: [String?] = []
        let receipt = BearyBackupPackage.MediaFetchCompletion<String>(timeout: 60) { [heldOwner = owner!] value in
            withExtendedLifetime(heldOwner) { values.append(value) }
        }
        owner = nil
        XCTAssertNotNil(weakOwner)
        XCTAssertEqual(receipt.resolve("source"), .accepted)
        XCTAssertEqual(receipt.resolve("source"), .lateAfterValue)
        XCTAssertEqual(receipt.resolve(nil), .lateAfterValue)
        XCTAssertEqual(values, ["source"])
        XCTAssertNil(weakOwner)
    }

    func testMediaReceiptFailureRejectsLateValue() {
        var results: [String?] = []
        let receipt = BearyBackupPackage.MediaFetchCompletion<String>(timeout: 60) { results.append($0) }
        XCTAssertEqual(receipt.resolve(nil), .accepted)
        XCTAssertEqual(receipt.resolve("late"), .lateAfterMissing)
        XCTAssertEqual(results, [nil])
    }

    func testMediaReceiptTimeoutUnblocksGroupEvenIfProviderDropsCallback() {
        let done = expectation(description: "timed out media group completes")
        let group = DispatchGroup()
        group.enter()
        let queue = DispatchQueue(label: "backup-tests.media.timeout")
        let gate = DispatchSemaphore(value: 0)
        queue.async { gate.wait() }
        var owner: MediaOwner? = MediaOwner()
        weak var weakOwner = owner
        // No provider retains this callback or receipt after initiation.
        _ = BearyBackupPackage.MediaFetchCompletion<String>(timeout: 0.01) { value in
            XCTAssertNil(value)
            group.leave()
        }
        // Mirror the production terminal group owning the temporary builder.
        group.notify(queue: queue) { [heldOwner = owner!] in
            withExtendedLifetime(heldOwner) { done.fulfill() }
        }
        owner = nil
        XCTAssertNotNil(weakOwner)
        gate.signal()
        wait(for: [done], timeout: 2)
        queue.sync {}
        XCTAssertNil(weakOwner)
    }

    func testVoiceExportStagesOnlyExactCurrentReference() throws {
        let stale = writeFile("old.m4a", "old")
        let cached = writeFile("hash", "current")
        let expected = BearyBackupPackage.sha256(data: Data("current".utf8))
        let dest = tempDir.appendingPathComponent("staged.m4a")
        XCTAssertNil(BearyBackupPackage.verifiedExportMediaSize(at: stale, expectedHash: expected))
        XCTAssertFalse(BearyBackupPackage.stageExportMedia(
            source: stale, destination: dest, expectedHash: expected))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dest.path))
        XCTAssertTrue(BearyBackupPackage.stageExportMedia(
            source: cached, destination: dest, expectedHash: expected))
        XCTAssertEqual(try Data(contentsOf: dest), Data("current".utf8))
        XCTAssertEqual(try Data(contentsOf: stale), Data("old".utf8))
        XCTAssertEqual(try Data(contentsOf: cached), Data("current".utf8))
    }

    func testVoiceExportMissingAndLegacyWithoutHash() throws {
        let missing = tempDir.appendingPathComponent("missing")
        let empty = writeFile("empty", "")
        let legacy = writeFile("legacy.wav", "legacy")
        let dest = tempDir.appendingPathComponent("staged.wav")
        XCTAssertFalse(BearyBackupPackage.stageExportMedia(
            source: missing, destination: dest, expectedHash: nil))
        XCTAssertFalse(BearyBackupPackage.stageExportMedia(
            source: empty, destination: dest, expectedHash: nil))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dest.path))
        XCTAssertTrue(BearyBackupPackage.stageExportMedia(
            source: legacy, destination: dest, expectedHash: nil))
        XCTAssertEqual(try Data(contentsOf: dest), Data("legacy".utf8))
        XCTAssertFalse(BearyBackupPackage.stageExportMedia(
            source: empty, destination: dest, expectedHash: nil))
        XCTAssertEqual(try Data(contentsOf: dest), Data("legacy".utf8))
    }

    func testRemovedVoiceMetadataDoesNotAuthorizeOrphan() {
        XCTAssertFalse(BearyBackupPackage.expectsExportVoice(
            key: nil, duration: nil, declaredExtension: nil))
        XCTAssertFalse(BearyBackupPackage.expectsExportVoice(
            key: "", duration: 0, declaredExtension: nil))
        XCTAssertTrue(BearyBackupPackage.expectsExportVoice(
            key: nil, duration: 2, declaredExtension: nil))
        XCTAssertTrue(BearyBackupPackage.expectsExportVoice(
            key: nil, duration: nil, declaredExtension: "m4a"))
        XCTAssertTrue(BearyBackupPackage.expectsExportVoice(
            key: "declared", duration: nil, declaredExtension: nil))
    }

    func testLegacyStagingRejectsChangedOrPartialBytes() throws {
        let source = writeFile("legacy-race.wav", "original")
        let dest = tempDir.appendingPathComponent("staged-race.wav")
        XCTAssertFalse(BearyBackupPackage.stageExportMedia(
            source: source, destination: dest, expectedHash: nil,
            copy: { _, target in try Data("changed!".utf8).write(to: target) }))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dest.path))
        XCTAssertFalse(BearyBackupPackage.stageExportMedia(
            source: source, destination: dest, expectedHash: nil,
            copy: { _, target in
                try Data("part".utf8).write(to: target)
                throw CocoaError(.fileWriteUnknown)
            }))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dest.path))
        XCTAssertEqual(try Data(contentsOf: source), Data("original".utf8))
    }

    func testLegacyVoiceExactDeclaredExtensionAndUnambiguousFallback() {
        let m4a = writeFile("entry.m4a", "old")
        let wav = writeFile("entry.wav", "declared")
        _ = writeFile("entry.extra.wav", "not exact identity")
        _ = writeFile("entry.txt", "unsupported")
        let supported: Set<String> = ["m4a", "wav"]
        let found = BearyBackupPackage.exactVoiceCandidates(
            directory: tempDir, stem: "entry", supported: supported)
        XCTAssertEqual(Set(found), Set([m4a, wav]))
        XCTAssertEqual(BearyBackupPackage.exactLegacyVoiceCandidate(
            candidates: found, declaredExtension: "WAV", supported: supported), wav)
        XCTAssertNil(BearyBackupPackage.exactLegacyVoiceCandidate(
            candidates: found, declaredExtension: nil, supported: supported))
        XCTAssertNil(BearyBackupPackage.exactLegacyVoiceCandidate(
            candidates: [m4a], declaredExtension: "wav", supported: supported))
        XCTAssertEqual(BearyBackupPackage.exactLegacyVoiceCandidate(
            candidates: [wav], declaredExtension: nil, supported: supported), wav)
    }

    func testUnsupportedDeclaredVoiceExtensionNeverGuessesExistingAudio() {
        let wav = writeFile("unsupported-voice.wav", "old recording")
        let supported: Set<String> = ["m4a", "wav"]
        XCTAssertNil(BearyBackupPackage.exactLegacyVoiceCandidate(
            candidates: [wav], declaredExtension: "unsupported", supported: supported))
        XCTAssertEqual(BearyBackupPackage.exactLegacyVoiceCandidate(
            candidates: [wav], declaredExtension: "  ", supported: supported), wav)
    }

    func testUnsupportedVoiceExtensionStillCountsDeclaredAttachment() {
        XCTAssertTrue(BearyBackupPackage.expectsExportVoice(
            key: nil, duration: nil, declaredExtension: "unsupported"))
        XCTAssertTrue(BearyBackupPackage.expectsExportVoice(
            key: nil, duration: 9, declaredExtension: "unsupported"))
        XCTAssertFalse(BearyBackupPackage.expectsExportVoice(
            key: nil, duration: nil, declaredExtension: "  "))
    }

    func testLegacyVoiceReadDoesNotCreateDirectoryOrAcceptDottedPrefix() {
        let absent = tempDir.appendingPathComponent("absent", isDirectory: true)
        XCTAssertTrue(BearyBackupPackage.exactVoiceCandidates(
            directory: absent, stem: "entry", supported: ["wav"]).isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: absent.path))
        _ = writeFile("entry.extra.wav", "not exact")
        _ = writeFile("entry.wav", "")
        XCTAssertTrue(BearyBackupPackage.exactVoiceCandidates(
            directory: tempDir, stem: "entry", supported: ["wav"]).isEmpty)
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

    /// 旧包清单 counts 缺可选键、且带已删功能的 past_self 计数：
    /// 缺键容缺解 0，未知键忽略，不整包拒绝、不恢复该段。
    func testOldManifestCountsWithLegacyPastSelfDecodes() {
        let json = """
        {"format":"beary-backup","format_version":1,"exported_at":"2026-12-20T00:00:00Z",\
        "encryption":"none","excludes":["vault"],"missing_media":0,\
        "counts":{"diaries":2,"media_files":3,"drafts":1,"trash":1,"past_self":4},\
        "files":[]}
        """
        let decoded = BearyBackupPackage.decodeManifest(Data(json.utf8))
        XCTAssertNotNil(decoded)
        XCTAssertEqual(decoded?.counts.diaries, 2)
        XCTAssertEqual(decoded?.counts.mediaFiles, 3)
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

    func testClassicZipTotalLengthMayExceedUInt32SectionLimits() {
        let maximum = UInt64(UInt32.max)
        XCTAssertEqual(BearyBackupPackage.classicStoredZipArchiveBytes(localBytes: 0, centralBytes: 0), 22)
        // Each classic field fits even though the full archive does not fit a
        // single UInt32. No multi-gigabyte fixture is needed.
        XCTAssertEqual(BearyBackupPackage.classicStoredZipArchiveBytes(localBytes: maximum, centralBytes: 1), maximum + 23)
        XCTAssertEqual(BearyBackupPackage.classicStoredZipArchiveBytes(localBytes: maximum, centralBytes: maximum), maximum * 2 + 22)
        XCTAssertNil(BearyBackupPackage.classicStoredZipArchiveBytes(localBytes: maximum + 1, centralBytes: 0))
        XCTAssertNil(BearyBackupPackage.classicStoredZipArchiveBytes(localBytes: 0, centralBytes: maximum + 1))
        XCTAssertNil(BearyBackupPackage.classicStoredZipArchiveBytes(localBytes: UInt64.max, centralBytes: UInt64.max))
    }

    func testZipOutputWriteSyncAndCloseFailuresNeverPublishOrChangeSource() throws {
        let source = writeFile("zip-source", "synthetic original")
        let original = try Data(contentsOf: source)
        let destination = tempDir.appendingPathComponent("failed.zip")
        let files: [(name: String, source: BearyBackupPackage.ZipSource)] = [("media/one", .file(source))]
        let faults: [BearyBackupPackage.ZipIO] = [
            .init(write: { _, _ in throw CocoaError(.fileWriteOutOfSpace) }),
            .init(syncOutput: { _ in throw CocoaError(.fileWriteOutOfSpace) }),
            .init(closeOutput: { handle in try handle.close(); throw CocoaError(.fileWriteUnknown) }),
            .init(write: { _, _ in }),
        ]
        for io in faults {
            XCTAssertFalse(BearyBackupPackage.writeZip(files: files, to: destination, io: io))
            XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
            XCTAssertEqual(try Data(contentsOf: source), original)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: tempDir.path), [source.lastPathComponent])
        }
    }

    func testZipRejectsSameLengthCorruptOutputAndFailedReadbackClose() throws {
        let destination = tempDir.appendingPathComponent("wrong.zip")
        let files: [(name: String, source: BearyBackupPackage.ZipSource)] = [("synthetic", .data(Data([1, 2, 3])))]
        var didCorrupt = false
        let wrong = BearyBackupPackage.ZipIO(write: { handle, bytes in
            var output = bytes
            if !didCorrupt, !output.isEmpty {
                output[output.startIndex] ^= 1
                didCorrupt = true
            }
            try handle.write(contentsOf: output)
        })
        XCTAssertFalse(BearyBackupPackage.writeZip(files: files, to: destination, io: wrong))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        let close = BearyBackupPackage.ZipIO(closeInput: { handle in
            try handle.close()
            throw CocoaError(.fileReadUnknown)
        })
        XCTAssertFalse(BearyBackupPackage.writeZip(files: files, to: destination, io: close))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: tempDir.path).isEmpty)
    }

    func testZipSourceReadFailureOrSameLengthChangeCannotReportSuccess() throws {
        let source = writeFile("zip-source", "original")
        let destination = tempDir.appendingPathComponent("changed.zip")
        let files: [(name: String, source: BearyBackupPackage.ZipSource)] = [("media/one", .file(source))]
        let original = try Data(contentsOf: source)
        let readError = BearyBackupPackage.ZipIO(read: { _, _ in throw CocoaError(.fileReadNoPermission) })
        XCTAssertFalse(BearyBackupPackage.writeZip(files: files, to: destination, io: readError))
        let shortRead = BearyBackupPackage.ZipIO(read: { _, _ in nil })
        XCTAssertFalse(BearyBackupPackage.writeZip(files: files, to: destination, io: shortRead))
        XCTAssertEqual(try Data(contentsOf: source), original)
        let changed = Data("modified".utf8)
        XCTAssertEqual(changed.count, original.count)
        var inputsClosed = 0
        let mutation = BearyBackupPackage.ZipIO(closeInput: { handle in
            try handle.close()
            inputsClosed += 1
            if inputsClosed == 1 { try changed.writeAtomically(to: source) }
        })
        XCTAssertFalse(BearyBackupPackage.writeZip(files: files, to: destination, io: mutation))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertEqual(try Data(contentsOf: source), changed)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: tempDir.path), [source.lastPathComponent])
    }

    func testZipOutputCannotOverwriteExistingFileOrSymlink() throws {
        let existing = writeFile("existing.zip", "old valid export")
        let before = try Data(contentsOf: existing)
        let files: [(name: String, source: BearyBackupPackage.ZipSource)] = [("synthetic", .data(Data([1, 2])))]
        XCTAssertFalse(BearyBackupPackage.writeZip(files: files, to: existing))
        XCTAssertEqual(try Data(contentsOf: existing), before)
        let link = tempDir.appendingPathComponent("linked.zip")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: existing)
        XCTAssertFalse(BearyBackupPackage.writeZip(files: files, to: link))
        XCTAssertEqual(try Data(contentsOf: existing), before)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: link.path)[.type] as? FileAttributeType, .typeSymbolicLink)
    }

    func testZipLateDestinationRacePreservesBothExistingOutputAndSource() throws {
        let source = writeFile("zip-source", "synthetic source")
        let before = try Data(contentsOf: source)
        let destination = tempDir.appendingPathComponent("raced.zip")
        let competing = Data("competing valid output".utf8)
        let io = BearyBackupPackage.ZipIO(closeOutput: { handle in
            try handle.close()
            try competing.write(to: destination, options: .withoutOverwriting)
        })
        XCTAssertFalse(BearyBackupPackage.writeZip(files: [("media/one", .file(source))],
            to: destination, io: io))
        XCTAssertEqual(try Data(contentsOf: destination), competing)
        XCTAssertEqual(try Data(contentsOf: source), before)
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: tempDir.path)),
                       Set([source.lastPathComponent, destination.lastPathComponent]))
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

    func testNativeBackupCapacityAllowsRealLargeStoredMediaWithoutAllocatingIt() {
        let mib: Int64 = 1024 * 1024
        let hash = String(repeating: "a", count: 64)
        func media(_ path: String, _ bytes: Int64) -> BearyBackupPackage.FileRecord {
            .init(path: path, bytes: bytes, sha256: hash)
        }
        // 旧通用导入单文件/总量门槛的两边均合法，不分配大字节。
        for bytes in [256 * mib - 1, 256 * mib, 256 * mib + 1, 300 * mib] {
            let records = [media("data.json", 16), media("media/0001", bytes)]
            XCTAssertNotNil(BearyBackupPackage.nativeCapacity(
                manifest: manifest(files: records), manifestBytes: 128))
        }
        for bytes in [1024 * mib - 1, 1024 * mib, 1024 * mib + 1] {
            let records = [media("data.json", 16), media("media/0001", bytes)]
            XCTAssertNotNil(BearyBackupPackage.nativeCapacity(
                manifest: manifest(files: records), manifestBytes: 128))
        }
        // 经典 ZIP local offset 上限仍是真备份导出/恢复共用硬边界。
        XCTAssertNil(BearyBackupPackage.nativeCapacity(
            manifest: manifest(files: [media("data.json", 16),
                                       media("media/0001", Int64(UInt32.max))]),
            manifestBytes: 128))
        // 解码型 JSON 不是流式媒体，保留独立上限。
        XCTAssertNil(BearyBackupPackage.nativeCapacity(
            manifest: manifest(files: [media("data.json", 256 * mib + 1)]),
            manifestBytes: 128))
        XCTAssertNil(BearyBackupPackage.nativeCapacity(
            manifest: manifest(files: [media("data.json", 16)]),
            manifestBytes: BearyBackupPackage.maxManifestBytes + 1))
        for total in [49_999, 50_000, 50_001, 65_534, 65_535] {
            let records = [media("data.json", 16)]
                + (0..<(total - 2)).map { media("media/\($0)", 0) }
            let capacity = BearyBackupPackage.nativeCapacity(
                manifest: manifest(files: records), manifestBytes: 128)
            if total == 65_535 {
                XCTAssertNil(capacity)
            } else {
                XCTAssertEqual(capacity?.entryCount, total)
            }
        }
    }

    func testNativeStoredBackupPreflightAndProductionStreamRoundTrip() throws {
        let payloads: [(String, Data)] = [
            ("data.json", Data("{\"diaries\":[]}".utf8)),
            ("media/0001", Data([0x00, 0x20, 0xFE, 0xFF])),
            ("voice/0002", Data([0xAA, 0xBB, 0xCC])),
        ]
        let records = payloads.map { path, bytes in
            BearyBackupPackage.FileRecord(path: path, bytes: Int64(bytes.count),
                                          sha256: BearyBackupPackage.sha256(data: bytes))
        }
        let originalManifest = manifest(files: records)
        let manifestBytes = try XCTUnwrap(BearyBackupPackage.encodeManifest(originalManifest))
        let archiveURL = tempDir.appendingPathComponent("native.zip")
        let zipFiles: [(name: String, source: BearyBackupPackage.ZipSource)] =
            [("manifest.json", .data(manifestBytes))]
                + payloads.map { (name: $0.0, source: .data($0.1)) }
        XCTAssertTrue(BearyBackupPackage.writeZip(files: zipFiles, to: archiveURL))
        let archive = try Data(contentsOf: archiveURL)

        func plan(_ bytes: Data) -> BearyBackupPackage.NativeArchivePlan? {
            BearyBackupPackage.nativeArchivePlan(archiveBytes: bytes.count) {
                bytes.subdata(in: $0..<($0 + $1))
            }
        }
        let validPlan = try XCTUnwrap(plan(archive))
        XCTAssertEqual(validPlan.capacity.archiveBytes, Int64(archive.count))
        XCTAssertEqual(validPlan.capacity, BearyBackupPackage.nativeCapacity(
            manifest: originalManifest, manifestBytes: manifestBytes.count))

        let destination = tempDir.appendingPathComponent("extract")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let read: (Int, Int) -> Data? = { archive.subdata(in: $0..<($0 + $1)) }
        XCTAssertNil(BearyBackupPackage.extractNativeArchive(
            plan: validPlan, to: destination,
            availableBytes: validPlan.capacity.payloadBytes - 1, read: read))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: destination.path).isEmpty)
        let files = try XCTUnwrap(BearyBackupPackage.extractNativeArchive(
            plan: validPlan, to: destination, availableBytes: validPlan.capacity.payloadBytes, read: read))
        XCTAssertNil(BearyBackupPackage.verify(manifest: originalManifest, filesOnDisk: files))
        for (path, bytes) in payloads {
            XCTAssertEqual(try Data(contentsOf: XCTUnwrap(files[path])), bytes)
        }

        // 伪造 native manifest 不能让压缩/重叠物理区间放宽解压额度。
        let central = Int(validPlan.capacity.localBytes)
        var compressed = archive
        compressed[8] = 8 // 本地 method=DEFLATE
        compressed[central + 10] = 8 // 中央目录也造假
        XCTAssertNil(plan(compressed))
        var overlapping = archive
        let secondCentral = central + 46 + "manifest.json".utf8.count
        // 第二条本地偏移改成第一条的位置，禁止同一字节重复解出。
        for byte in (secondCentral + 42)..<(secondCentral + 46) { overlapping[byte] = 0 }
        XCTAssertNil(plan(overlapping))
        var impossible = archive
        // 在根 manifest 伪造大小，不得开出物理输入以外的容量。
        for byte in 18..<26 { impossible[byte] = 0xFF }
        XCTAssertNil(plan(impossible))
        XCTAssertNil(plan(Data(archive.dropLast())))

        // 物理布局合法但正文一字节被改，仍要通过后置 SHA 门。
        let mediaURL = try XCTUnwrap(files["media/0001"])
        try Data([0x99, 0x20, 0xFE, 0xFF]).write(to: mediaURL)
        XCTAssertEqual(BearyBackupPackage.verify(manifest: originalManifest, filesOnDisk: files),
                       .hashMismatch("media/0001"))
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
