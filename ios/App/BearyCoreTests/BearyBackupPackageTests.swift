import Darwin
import XCTest

// 真备份包纯逻辑单测（D25）：清单往返、逐文件校验
// （缺失／大小／哈希／夹带／路径穿越）、加密与版本拒绝、
// zip 写出可读回中央目录。收集与恢复的落盘合并靠真机验，
// 本文件只兜清单与校验口径。

final class BearyBackupPackageTests: XCTestCase {
    func testConflictTextOptInWireRoundTripAndStrictShape() throws {
        typealias Package = BearyBackupPackage
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let old = try encoder.encode(Package.Payload())
        XCTAssertNil(try decoder.decode(Package.RestorePayload.self, from: old).value.conflictSnapshots)
        XCTAssertNil((try JSONSerialization.jsonObject(with: old) as? [String: Any])?["conflict_snapshots"])
        var payload = Package.Payload()
        let text = Package.ConflictText(entryId: "fixture", title: "prior title", content: "prior body",
                                        createdAt: 1_735_689_600_000)
        payload.conflictSnapshots = [text]
        let destination = tempDir.appendingPathComponent("opt-in-metadata.json")
        // Production unlinks the temporary name; the verified lease owns the bytes.
        let metadata = try Package.writeMetadataFile(payload, to: destination)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        let archive = destination.appendingPathExtension("zip")
        XCTAssertTrue(Package.writeZip(files: [
            (name: metadata.record.path, source: .verifiedMetadata(metadata))
        ], to: archive))
        let bytes = try XCTUnwrap(Self.extractStoredZip(try Data(contentsOf: archive))[Package.dataFileName])
        XCTAssertEqual(metadata.record.bytes, Int64(bytes.count))
        XCTAssertEqual(metadata.record.sha256, Package.sha256(data: bytes))
        let decoded = try decoder.decode(Package.RestorePayload.self, from: bytes).value
        XCTAssertEqual(decoded.conflictSnapshots, [text])
        XCTAssertTrue(decoded.collections.snapshots.isEmpty)
        XCTAssertTrue(decoded.media.isEmpty)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        var rows = try XCTUnwrap(object["conflict_snapshots"] as? [[String: Any]])
        rows[0]["images"] = ["forbidden-media"]
        object["conflict_snapshots"] = rows
        XCTAssertThrowsError(try decoder.decode(Package.RestorePayload.self,
            from: JSONSerialization.data(withJSONObject: object)))
        rows[0].removeValue(forKey: "images")
        rows[0]["entryId"] = "ambiguous"
        object["conflict_snapshots"] = rows
        XCTAssertThrowsError(try decoder.decode(Package.RestorePayload.self,
            from: JSONSerialization.data(withJSONObject: object)))
        object["conflictSnapshots"] = []
        XCTAssertThrowsError(try decoder.decode(Package.RestorePayload.self,
            from: JSONSerialization.data(withJSONObject: object)))
    }

    func testConflictRestoreAddsOnlyNewTextUnderSameParentWithoutEviction() throws {
        typealias Package = BearyBackupPackage
        func row(_ entry: String = "fixture", _ n: Int) -> Package.ConflictText {
            .init(entryId: entry, title: nil, content: "text-\(n)", createdAt: n + 1)
        }
        let existing = (0..<9).map { row("fixture", $0) }
        let merge = try XCTUnwrap(Package.mergeConflictTexts([row("fixture", 10), row("fixture", 0),
            row("fixture", 11)], existing: existing, entryId: "fixture"))
        XCTAssertEqual(merge.added, [row("fixture", 11)])
        XCTAssertEqual(merge.duplicates, 1)
        let retried = try XCTUnwrap(Package.mergeConflictTexts(merge.added, existing: existing + merge.added, entryId: "fixture"))
        XCTAssertTrue(retried.added.isEmpty)
        XCTAssertEqual(retried.duplicates, 1)
        XCTAssertNil(Package.mergeConflictTexts([row("other", 1)], existing: existing, entryId: "fixture"))
        XCTAssertFalse(Package.validConflictTexts((0..<11).map { row("fixture", $0) }))
        XCTAssertFalse(Package.validConflictTexts([.init(entryId: "fixture", title: nil,
            content: String(repeating: "x", count: Package.maxConflictRecordBytes + 1), createdAt: 1)]))
    }

    #if DEBUG
    func testOptInStrictConflictFileProofNeverReadsExcludedBodiesAndExpiresOnChange() throws {
        let dir = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(
            "tmp/beary-conflict-backup-fixture-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let visible = dir.appendingPathComponent("visible.json")
        let excluded = dir.appendingPathComponent("hidden.json")
        let missing = dir.appendingPathComponent("missing.json")
        let snapshot = BearyEntrySnapshot(id: nil, entryId: "visible", content: "safe",
            title: "earlier", createdAt: 1_735_689_600_000, starred: 0)
        let bytes = try XCTUnwrap(BearyStoreSchema.encodeArray([snapshot], encoder: BearyJSON.encoder))
        try bytes.write(to: visible)
        try Data("not valid, must never decode excluded body".utf8).write(to: excluded)
        let proof = try XCTUnwrap(BearySyncConflictSnapshotStore.syntheticBackupConflictProjection(
            in: dir, parents: ["visible", "missing"]))
        XCTAssertEqual(proof.texts.map(\.entryId), ["visible"])
        let stampOnly = proof.currentCheck()
        XCTAssertTrue(stampOnly())
        try Data("invalid eligible file".utf8).write(to: visible, options: .atomic)
        XCTAssertFalse(stampOnly())
        XCTAssertNil(BearySyncConflictSnapshotStore.syntheticBackupConflictProjection(in: dir, parents: ["visible"]))
        try FileManager.default.removeItem(at: visible)
        let absent = try XCTUnwrap(BearySyncConflictSnapshotStore.syntheticBackupConflictProjection(in: dir, parents: ["missing"]))
        XCTAssertTrue(absent.texts.isEmpty)
        XCTAssertTrue(absent.currentCheck()())
        try Data("changed formerly absent file".utf8).write(to: missing)
        XCTAssertFalse(absent.currentCheck()())
    }
    #endif

    func testConflictRestoreRechecksParentIdentityAndOrdinaryPermission() {
        typealias Package = BearyBackupPackage
        var source = Entry()
        source.id = "fixture"
        source.authorId = 42
        source.createdAt = 1234567
        source.updatedAt = 1234567
        source.faceLocked = 0
        source.archived = 0
        var target = source
        target.content = "newer local text"
        target.updatedAt = 1234568
        let allow: (Entry) -> Bool = { ($0.faceLocked ?? 0) == 0 && ($0.archived ?? 0) == 0 && !$0.isDeviceOnly }
        XCTAssertTrue(Package.conflictParentMatches(id: "fixture", source: source, target: target,
            restored: false, ordinaryAllows: allow))
        target.faceLocked = 1
        XCTAssertFalse(Package.conflictParentMatches(id: "fixture", source: source, target: target,
            restored: true, ordinaryAllows: allow))
        target = source
        target.id = "other"
        XCTAssertFalse(Package.conflictParentMatches(id: "fixture", source: source, target: target,
            restored: true, ordinaryAllows: allow))
        target = source
        target.createdAt = 999999
        XCTAssertFalse(Package.conflictParentMatches(id: "fixture", source: source, target: target,
            restored: true, ordinaryAllows: allow))
        target = source
        target.authorId = 99
        XCTAssertFalse(Package.conflictParentMatches(id: "fixture", source: source, target: target,
            restored: false, ordinaryAllows: allow))
    }


    private var tempDir: URL!

    override func setUp() {
        super.setUp()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("beary-backup-tests-" + UUID().uuidString)
        try? FileManager.default.createDirectory(
            at: tempDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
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

    func testRestoreCollectionLimitsAreCheckedBeforeAdmission() throws {
        typealias Collections = BearyExportCollections
        let recordLimit = 20_000
        let bookLimit = 1_000
        let comment = BearyCommentSyncRecord(uuid: "fixture-comment", entryId: "fixture-entry",
            content: "x", imageHash: nil, createdAt: 1, deleted: false)
        let bookmark = BearyBookmarkSyncRecord(entryId: "fixture-entry", bookmarkedAt: 1, deleted: 0)
        let assignment = Collections.BookAssignment(entryId: "fixture-entry", bookId: nil, updatedAt: 1)
        let book = BearyDiaryBook(id: "fixture-book", name: "fixture", coverTheme: "plain",
            customCoverImageFileName: nil, customCoverImageKey: nil,
            customCoverColorHex: nil, coverFont: nil, createdAt: 1, updatedAt: 1, sortOrder: 0)
        let snapshot = BearyEntrySnapshot()
        let group = Collections.SnapshotGroup(entryId: "fixture-entry", snapshots: [],
            pendingStarred: nil, pendingClear: nil)
        var collection = Collections.Payload()
        collection.comments = Array(repeating: comment, count: recordLimit)
        XCTAssertTrue(collection.fitsImportLimits)
        collection.comments.append(comment)
        XCTAssertFalse(collection.fitsImportLimits)
        XCTAssertEqual(collection.collectionLimitIssue,
                       .init(section: .comments, count: recordLimit + 1, limit: recordLimit))

        // The real native metadata decoder must reject an otherwise well-formed
        // archive's collection before it can create a RestorePackage or write a diary.
        var payload = BearyBackupPackage.Payload()
        payload.collections = collection
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        XCTAssertThrowsError(try decoder.decode(BearyBackupPackage.RestorePayload.self, from: encoder.encode(payload))) {
            XCTAssertEqual($0 as? BearyBackupPackage.VerifyFailure,
                           .collectionLimitExceeded(.init(section: .comments, count: recordLimit + 1, limit: recordLimit)))
        }
        payload.collections.comments.removeLast()
        XCTAssertEqual(try decoder.decode(BearyBackupPackage.RestorePayload.self,
            from: encoder.encode(payload)).value.collections.comments.count, recordLimit)
        // An old collections segment omitted these fields; empty stays valid.
        XCTAssertTrue(try JSONDecoder().decode(Collections.Payload.self, from: Data("{}".utf8)).fitsImportLimits)
        collection = Collections.Payload()

        collection.snapshots = Array(repeating: group, count: recordLimit)
        XCTAssertTrue(collection.fitsImportLimits)
        collection.snapshots.append(group)
        XCTAssertFalse(collection.fitsImportLimits)
        collection.snapshots = [
            .init(entryId: "fixture-a", snapshots: Array(repeating: snapshot, count: recordLimit - 1),
                  pendingStarred: nil, pendingClear: nil),
            .init(entryId: "fixture-b", snapshots: [snapshot], pendingStarred: nil, pendingClear: nil)
        ]
        XCTAssertTrue(collection.fitsImportLimits)
        collection.snapshots[1].snapshots.append(snapshot)
        XCTAssertFalse(collection.fitsImportLimits)
        XCTAssertEqual(collection.collectionLimitIssue,
                       .init(section: .snapshots, count: recordLimit + 1, limit: recordLimit))
        collection = Collections.Payload()
        collection.books = Array(repeating: book, count: bookLimit)
        XCTAssertTrue(collection.fitsImportLimits)
        collection.books.append(book)
        XCTAssertFalse(collection.fitsImportLimits)
        collection = Collections.Payload()
        collection.bookAssignments = Array(repeating: assignment, count: recordLimit)
        XCTAssertTrue(collection.fitsImportLimits)
        collection.bookAssignments.append(assignment)
        XCTAssertFalse(collection.fitsImportLimits)
        collection = Collections.Payload()
        collection.bookmarks = Array(repeating: bookmark, count: recordLimit)
        XCTAssertTrue(collection.fitsImportLimits)
        collection.bookmarks.append(bookmark)
        XCTAssertFalse(collection.fitsImportLimits)

        // Rejection by the shared installer happens before accessing any store.
        let result = Collections.apply(collection, accountId: -1, entryIdMap: [:])
        XCTAssertTrue(result.capacityExceeded)
        XCTAssertEqual(result.total, 0)
    }

    func testBackupVoiceOwnerUsesSameDomainAndCurrentVersion() {
        typealias Package = BearyBackupPackage
        func decide(_ owners: Int = 1, _ live: Int = 0, _ trash: Int = 0,
                    _ bucket: Package.VoiceOwnerBucket = .diary, _ incoming: Int? = 30,
                    _ current: Int? = 20, _ allowed: Bool = true) -> Package.VoiceOwnerDecision {
            Package.voiceOwnerDecision(packageOwnerCount: owners, liveCount: live, trashCount: trash,
                incoming: bucket, incomingVersion: incoming, localVersion: current, tombstoneAllowsOwner: allowed)
        }
        XCTAssertEqual(decide(1, 1, 0, .trash, 10, 30), .unavailable) // old trash vs restored diary
        XCTAssertEqual(decide(1, 0, 1, .diary, 30, 20), .unavailable) // no cross-domain timestamp inference
        XCTAssertEqual(decide(2), .unavailable)
        XCTAssertEqual(decide(1, 1, 1), .unavailable)
        XCTAssertEqual(decide(1, 2, 0), .unavailable)
        XCTAssertEqual(decide(1, 0, 0, .trash, 30, nil, false), .unavailable) // purge
        XCTAssertEqual(decide(1, 1, 0, .diary, nil, 20), .unavailable)
        XCTAssertEqual(decide(1, 1, 0, .diary, 10, 20), .keepCurrent)
        XCTAssertEqual(decide(1, 0, 1, .trash, 10, 20), .keepCurrent)
        XCTAssertEqual(decide(1, 1, 0, .diary, 30, 20), .candidate)
        XCTAssertEqual(decide(1, 1, 0, .diary, 20, 20), .candidate) // may repair identical hash only
        XCTAssertEqual(decide(1, 0, 0, .trash, 30, nil), .candidate)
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

    func testNewBackupWritesIncrementedFormatVersion() throws {
        XCTAssertEqual(BearyBackupPackage.formatVersion, 2)
        let original = manifest(files: [
            BearyBackupPackage.FileRecord(path: "data.json", bytes: 3, sha256: "abc"),
        ])
        XCTAssertEqual(original.formatVersion, 2)
        let data = try XCTUnwrap(BearyBackupPackage.encodeManifest(original))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["format_version"] as? Int, 2)
        XCTAssertEqual(BearyBackupPackage.decodeManifest(data)?.formatVersion, 2)
    }

    func testVerifyAcceptsLegacyAndCurrentFormatVersions() {
        let dataURL = writeFile("data.json", "hello")
        let files = [
            BearyBackupPackage.FileRecord(
                path: "data.json", bytes: 5,
                sha256: BearyBackupPackage.sha256(data: Data("hello".utf8))),
        ]
        var legacy = manifest(files: files)
        legacy.formatVersion = 1
        XCTAssertNil(
            BearyBackupPackage.verify(
                manifest: legacy, filesOnDisk: ["data.json": dataURL]))
        XCTAssertNotNil(
            BearyBackupPackage.nativeCapacity(manifest: legacy, manifestBytes: 128))

        var current = manifest(files: files)
        current.formatVersion = BearyBackupPackage.formatVersion
        XCTAssertNil(
            BearyBackupPackage.verify(
                manifest: current, filesOnDisk: ["data.json": dataURL]))
        XCTAssertNotNil(
            BearyBackupPackage.nativeCapacity(manifest: current, manifestBytes: 128))
    }

    func testOnlyPermanentDiaryMarkersNeedV3() {
        var payload = BearyBackupPackage.Payload()
        XCTAssertEqual(payload.writeVersion(), 2)
        XCTAssertTrue(payload.permitsVersion(1))
        XCTAssertTrue(payload.permitsVersion(2))
        XCTAssertFalse(payload.permitsVersion(3))
        let marker = BearyBackupPackage.diaryDigest("synthetic-entry")
        payload.diaryBackupRetiredHashes = [marker]
        XCTAssertEqual(payload.writeVersion(), 3)
        XCTAssertTrue(payload.permitsVersion(3))
        XCTAssertFalse(payload.permitsVersion(2))
        XCTAssertFalse(payload.permitsVersion(1))
        payload.diaryBackupRetiredHashes = []
        XCTAssertFalse(payload.permitsVersion(3))
        payload.diaryBackupRetiredHashes = [marker, marker]
        XCTAssertFalse(payload.permitsVersion(3))
        payload.diaryBackupRetiredHashes = ["not-a-digest"]
        XCTAssertFalse(payload.permitsVersion(3))
    }

    func testVerifyRejectsUnknownFormatVersions() {
        var unknown = manifest(files: [])
        unknown.formatVersion = 0
        XCTAssertEqual(
            BearyBackupPackage.verify(manifest: unknown, filesOnDisk: [:]),
            .unsupportedVersion(0))
        XCTAssertNil(
            BearyBackupPackage.nativeCapacity(manifest: unknown, manifestBytes: 128))

        var newer = manifest(files: [])
        newer.formatVersion = BearyBackupPackage.markedVersion + 1
        XCTAssertEqual(
            BearyBackupPackage.verify(manifest: newer, filesOnDisk: [:]),
            .unsupportedVersion(BearyBackupPackage.markedVersion + 1))
        XCTAssertNil(
            BearyBackupPackage.nativeCapacity(manifest: newer, manifestBytes: 128))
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
        newer.formatVersion = BearyBackupPackage.markedVersion + 1
        XCTAssertEqual(
            BearyBackupPackage.verify(manifest: newer, filesOnDisk: [:]),
            .unsupportedVersion(BearyBackupPackage.markedVersion + 1))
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

    private func fullMetadataFixture(diaryCount: Int = 2) -> BearyBackupPackage.Payload {
        var payload = BearyBackupPackage.Payload()
        let unicode = "fixture \u{85CF}\u{5B57} 👩🏽‍💻 e\u{0301} / \"quoted\" \\ newline\n"
        payload.diaries = (0..<diaryCount).map { index in
            var entry = BearySyncTestHelpers.makeEntry(id: "fixture-\(index)", createdAtMs: 1735689600000 + index)
            // 心情回应与 GIF 记号原文进正文（专家14 N14-1 止血）：
            // 此前 fixture 两者皆为 0，包层往返也断言不到。
            entry.content = String(repeating: unicode, count: 128 + (index % 7))
                + " [mood:happy] [gif:fixturegif1]"
            entry.title = unicode
            entry.tags = [unicode, "fixture-tag"]
            entry.images = ["fixture-image-\(index)", "fixture-image-live-\(index)"]
            entry.liveVideos = ["fixture-image-live-\(index)": "fixture-image-live-\(index)_live"]
            entry.imgDims = ["fixture-image-\(index)": [4032, 3024]]
            entry.videoKey = "fixture-video-\(index)"
            entry.videoPosterKey = "fixture-video-poster-\(index)"
            entry.videoDuration = 42
            entry.voiceKey = "fixture-voice-\(index)"
            entry.voiceDuration = 17
            entry.voiceFileExtension = "m4a"
            entry.transcriptText = unicode
            entry.emotes = [EmoteCount(emote: "happy", count: 2, mine: true),
                            EmoteCount(emote: "hug", count: 1, mine: false)]
            if index == 0 {
                // 上锁／暗格（archived）／置顶／仅本机同篇：包层只验
                // 字段往返；暗格＋仅本机的导出排除在收集层
                // （BearyBackup／导出 VC，不在单测编译面），包层
                // Payload 无排除计数字段，此处不断言排除计数。
                entry.faceLocked = 1
                entry.faceLockedAt = 1735689600100
                entry.archived = 1
                entry.archivedAt = 1735689600200
                entry.pinned = 1
                entry.pinnedAt = 1735689600300
                entry.deviceOnly = true
            }
            if index == 1 {
                entry.localOrigin = true
            }
            return entry
        }
        let attachment = BearyDiaryAttachment(id: "file", fileName: unicode, storedName: "item.bin",
            size: 4, mimeType: "application/octet-stream", contentHash: "fixture-hash", updatedAt: 123)
        var draft = BearyDraft(draftId: "draft", content: unicode, images: [], clientReq: "req",
            updatedAt: 123, weather: nil, recipientId: nil, recipientName: nil, recipientAvatar: nil,
            quoteId: nil, quoteAuthorName: nil, quoteAuthorAvatar: nil,
            quoteCreatedAt: nil, quoteContent: nil, quoteImages: [],
            quoteIsPublic: nil, quoteDeleted: false)
        draft.attachments = [attachment]
        payload.drafts = [draft]
        var trash = BearySyncTestHelpers.makeTrashItem(id: "trash", deletedAtMs: 1735689600001)
        trash.entrySnapshot = payload.diaries.first
        payload.trash = [trash]
        payload.templates = [BearyDiaryTemplate(id: "t", name: unicode, body: unicode, createdAt: 12, updatedAt: 34)]
        payload.settings = [.init(key: "literal_key", value: unicode)]
        payload.media = [.init(key: "hash", path: "media/01"),
                         .init(key: "fixture-image-0", path: "media/02"),
                         .init(key: "fixture-video-0", path: "media/03"),
                         .init(key: "fixturegif1", path: "media/04")]
        payload.attachments = [.init(entryId: "fixture-0", item: attachment, path: "attachments/01")]
        payload.voice = [.init(entryId: "fixture-0", fileExtension: "m4a", path: "voice/01")]
        payload.draftFiles = [.init(kind: "draft-attachment", name: "item.bin", path: "draft-files/01")]
        payload.attachmentTombstones = [.init(entryId: "fixture-1", item: attachment)]
        payload.avatar = BearyAvatarSyncRecord(hash: "hash", updatedAt: 42, deviceId: "device")
        payload.transcriptSidecars = [.init(key: "fixture-0", path: "transcript/01")]
        var snapshot = BearyEntrySnapshot()
        snapshot.id = -123
        snapshot.entryId = "fixture-0"
        snapshot.title = unicode
        snapshot.content = unicode + " [mood:hug] [gif:fixturegif1]"
        snapshot.createdAt = 1735689600000
        payload.collections.comments = [BearyCommentSyncRecord(uuid: "c", entryId: "fixture-0",
            content: unicode + " [mood:happy]", imageHash: "aCamelKey", createdAt: 123, deleted: false)]
        let data = Data((0..<65536).map { UInt8($0 % 251) }).base64EncodedString()
        payload.collections.commentImageData = ["aCamelKey": data, "a_camel_key": "AAE=",
                                                "Unicode\u{9375}/\"": "AAAA"]
        payload.collections.snapshots = [.init(entryId: "fixture-0", snapshots: [snapshot],
            pendingStarred: ["aCamelKey": true], pendingClear: false)]
        payload.collections.books = [BearyDiaryBook(id: "bookCamel", name: unicode,
            coverTheme: "china", createdAt: 123)]
        payload.collections.bookCoverImageData = ["bookCamel": data]
        payload.collections.bookAssignments = [.init(entryId: "fixture-0", bookId: "bookCamel", updatedAt: 99)]
        payload.collections.defaultsSeeded = true
        payload.collections.bookmarks = [BearyBookmarkSyncRecord(entryId: "fixture-0", bookmarkedAt: 42, deleted: 0)]
        payload.collections.entryFiles = [.init(entryId: "fixture-0", fileName: "unicode.md")]
        return payload
    }

    /// 逐字段比对解回的 Payload（专家14 N14-1 止血）：整包
    /// NSDictionary 相等之外再逐个点名字段，fixture 日后被
    /// 缩水或某字段被编解码静默丢掉时，失败信息能指到字段。
    private func assertRoundTrippedFields(_ expected: BearyBackupPackage.Payload,
                                          _ actual: BearyBackupPackage.Payload) {
        XCTAssertEqual(actual.diaries.count, expected.diaries.count, "diaries")
        XCTAssertEqual(actual.drafts.count, expected.drafts.count, "drafts")
        XCTAssertEqual(actual.trash.count, expected.trash.count, "trash")
        XCTAssertEqual(actual.templates.count, expected.templates.count, "templates")
        XCTAssertEqual(actual.settings.count, expected.settings.count, "settings")
        XCTAssertEqual(actual.media.count, expected.media.count, "media")
        XCTAssertEqual(actual.attachments.count, expected.attachments.count, "attachments")
        XCTAssertEqual(actual.voice.count, expected.voice.count, "voice")
        XCTAssertEqual(actual.draftFiles.count, expected.draftFiles.count, "draftFiles")
        XCTAssertEqual(actual.attachmentTombstones.count,
                       expected.attachmentTombstones.count, "attachmentTombstones")
        XCTAssertEqual(actual.transcriptSidecars?.count,
                       expected.transcriptSidecars?.count, "transcriptSidecars")
        XCTAssertEqual(actual.avatar?.hash, expected.avatar?.hash, "avatar.hash")
        XCTAssertEqual(actual.avatar?.updatedAt, expected.avatar?.updatedAt, "avatar.updatedAt")
        XCTAssertEqual(actual.collections.comments.count,
                       expected.collections.comments.count, "comments")
        XCTAssertEqual(actual.collections.commentImageData.count,
                       expected.collections.commentImageData.count, "commentImageData")
        XCTAssertEqual(actual.collections.snapshots.flatMap(\.snapshots).count,
                       expected.collections.snapshots.flatMap(\.snapshots).count, "snapshots")
        XCTAssertEqual(actual.collections.books.count,
                       expected.collections.books.count, "books")
        XCTAssertEqual(actual.collections.bookCoverImageData.count,
                       expected.collections.bookCoverImageData.count, "bookCoverImageData")
        XCTAssertEqual(actual.collections.bookAssignments.count,
                       expected.collections.bookAssignments.count, "bookAssignments")
        XCTAssertEqual(actual.collections.bookmarks.count,
                       expected.collections.bookmarks.count, "bookmarks")
        XCTAssertEqual(actual.collections.entryFiles.count,
                       expected.collections.entryFiles.count, "entryFiles")
        XCTAssertEqual(actual.collections.defaultsSeeded,
                       expected.collections.defaultsSeeded, "defaultsSeeded")
        for (want, got) in zip(expected.diaries, actual.diaries) {
            let id = want.id ?? "?"
            XCTAssertEqual(got.id, want.id, "id \(id)")
            XCTAssertEqual(got.content, want.content, "content \(id)")
            XCTAssertEqual(got.title, want.title, "title \(id)")
            XCTAssertEqual(got.tags, want.tags, "tags \(id)")
            XCTAssertEqual(got.images, want.images, "images \(id)")
            XCTAssertEqual(got.liveVideos, want.liveVideos, "liveVideos \(id)")
            XCTAssertEqual(got.imgDims, want.imgDims, "imgDims \(id)")
            XCTAssertEqual(got.videoKey, want.videoKey, "videoKey \(id)")
            XCTAssertEqual(got.videoPosterKey, want.videoPosterKey, "videoPosterKey \(id)")
            XCTAssertEqual(got.videoDuration, want.videoDuration, "videoDuration \(id)")
            XCTAssertEqual(got.voiceKey, want.voiceKey, "voiceKey \(id)")
            XCTAssertEqual(got.voiceDuration, want.voiceDuration, "voiceDuration \(id)")
            XCTAssertEqual(got.voiceFileExtension, want.voiceFileExtension,
                           "voiceFileExtension \(id)")
            XCTAssertEqual(got.transcriptText, want.transcriptText, "transcriptText \(id)")
            XCTAssertEqual(got.faceLocked, want.faceLocked, "faceLocked \(id)")
            XCTAssertEqual(got.faceLockedAt, want.faceLockedAt, "faceLockedAt \(id)")
            XCTAssertEqual(got.archived, want.archived, "archived(vault) \(id)")
            XCTAssertEqual(got.archivedAt, want.archivedAt, "archivedAt \(id)")
            XCTAssertEqual(got.pinned, want.pinned, "pinned \(id)")
            XCTAssertEqual(got.pinnedAt, want.pinnedAt, "pinnedAt \(id)")
            XCTAssertEqual(got.deviceOnly, want.deviceOnly, "deviceOnly \(id)")
            XCTAssertEqual(got.localOrigin, want.localOrigin, "localOrigin \(id)")
            XCTAssertEqual(got.emotes?.count, want.emotes?.count, "emotes.count \(id)")
            for (wantEmote, gotEmote) in zip(want.emotes ?? [], got.emotes ?? []) {
                XCTAssertEqual(gotEmote.emote, wantEmote.emote, "emote \(id)")
                XCTAssertEqual(gotEmote.count, wantEmote.count, "emote.count \(id)")
                XCTAssertEqual(gotEmote.mine, wantEmote.mine, "emote.mine \(id)")
            }
        }
        for (want, got) in zip(expected.collections.comments,
                               actual.collections.comments) {
            XCTAssertEqual(got.uuid, want.uuid, "comment.uuid")
            XCTAssertEqual(got.content, want.content, "comment.content")
            XCTAssertEqual(got.imageHash, want.imageHash, "comment.imageHash")
        }
        for (want, got) in zip(expected.collections.snapshots.flatMap(\.snapshots),
                               actual.collections.snapshots.flatMap(\.snapshots)) {
            XCTAssertEqual(got.entryId, want.entryId, "snapshot.entryId")
            XCTAssertEqual(got.content, want.content, "snapshot.content")
            XCTAssertEqual(got.title, want.title, "snapshot.title")
        }
    }

    @discardableResult
    private func assertSameV1Metadata(_ payload: BearyBackupPackage.Payload,
                                      file: URL, byteLimit: Int = BearyBackupPackage.maxDataBytes) throws
        -> BearyBackupPackage.Payload {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.sortedKeys]
        let old = try encoder.encode(payload)
        let metadata = try BearyBackupPackage.writeMetadataFile(payload, to: file, byteLimit: byteLimit)
        let record = metadata.record
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        let zip = file.appendingPathExtension("zip")
        XCTAssertTrue(BearyBackupPackage.writeZip(files: [
            (name: record.path, source: .verifiedMetadata(metadata))
        ], to: zip))
        let streamed = try XCTUnwrap(Self.extractStoredZip(try Data(contentsOf: zip))[record.path])
        XCTAssertEqual(record.path, BearyBackupPackage.dataFileName)
        XCTAssertEqual(record.bytes, Int64(streamed.count))
        XCTAssertEqual(record.sha256, BearyBackupPackage.sha256(data: streamed))
        let oldObject = try XCTUnwrap(JSONSerialization.jsonObject(with: old) as? NSDictionary)
        let newObject = try XCTUnwrap(JSONSerialization.jsonObject(with: streamed) as? NSDictionary)
        XCTAssertEqual(oldObject, newObject)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let decodedOld = try decoder.decode(BearyBackupPackage.Payload.self, from: old)
        let decodedNew = try decoder.decode(BearyBackupPackage.Payload.self, from: streamed)
        let roundtripOld = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(decodedOld)) as? NSDictionary)
        let roundtripNew = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(decodedNew)) as? NSDictionary)
        XCTAssertEqual(roundtripOld, roundtripNew)
        assertRoundTrippedFields(payload, decodedNew)
        return decodedNew
    }

    func testMetadataStreamSameActualV1PayloadIncludingAllFieldsAndOptionalOmission() throws {
        let full = fullMetadataFixture()
        try assertSameV1Metadata(full, file: tempDir.appendingPathComponent("full.json"))
        try assertSameV1Metadata(.init(), file: tempDir.appendingPathComponent("empty.json"))
        var explicitEmpty = full
        explicitEmpty.avatar = nil
        explicitEmpty.transcriptSidecars = []
        try assertSameV1Metadata(explicitEmpty, file: tempDir.appendingPathComponent("optional.json"))
    }

    /// 专家14 N14-1 止血：fixture 覆盖面本身先断言非零
    /// （上锁／暗格／置顶／转录／视频／语音／图片／快照／
    /// 评论／心情回应／GIF 记号），再验包层往返后计数与
    /// 记号原文都在。导出→导入、Markdown 导回、备份恢复
    /// 的收集与合并两端不在单测编译面，根治抽取待 Li 定，
    /// 本测只卡包格式层，不冒充全链往返。暗格＋仅本机
    /// 排除计数同理在收集层，包层无此字段，跳过并明说。
    func testFullMetadataFixtureCoversSensitiveFieldsAndMarkersRoundTrip() throws {
        let payload = fullMetadataFixture()
        func count(_ pick: (Entry) -> Bool) -> Int { payload.diaries.filter(pick).count }
        XCTAssertGreaterThan(count { $0.isFaceLocked }, 0, "locked")
        XCTAssertGreaterThan(count { $0.isArchived }, 0, "vault")
        XCTAssertGreaterThan(count { $0.isPinned }, 0, "pinned")
        XCTAssertGreaterThan(count { $0.transcriptText?.isEmpty == false }, 0, "transcript")
        XCTAssertGreaterThan(count { $0.videoKey != nil }, 0, "video")
        XCTAssertGreaterThan(count { $0.voiceKey != nil }, 0, "voice")
        XCTAssertGreaterThan(count { $0.images?.isEmpty == false }, 0, "image")
        XCTAssertGreaterThan(count { $0.emotes?.isEmpty == false }, 0, "emote")
        XCTAssertGreaterThan(count { $0.content?.contains("[mood:happy]") == true }, 0, "mood marker")
        XCTAssertGreaterThan(count { $0.content?.contains("[gif:fixturegif1]") == true }, 0, "gif marker")
        XCTAssertGreaterThan(payload.collections.snapshots.flatMap(\.snapshots).count, 0, "snapshot")
        XCTAssertGreaterThan(payload.collections.comments.count, 0, "comment")
        XCTAssertGreaterThan(payload.voice.count, 0, "voice refs")
        XCTAssertGreaterThan(payload.transcriptSidecars?.count ?? 0, 0, "transcript sidecars")

        let decoded = try assertSameV1Metadata(
            payload, file: tempDir.appendingPathComponent("coverage.json"))
        func decodedCount(_ pick: (Entry) -> Bool) -> Int { decoded.diaries.filter(pick).count }
        XCTAssertEqual(decodedCount { $0.isFaceLocked }, count { $0.isFaceLocked }, "locked")
        XCTAssertEqual(decodedCount { $0.isArchived }, count { $0.isArchived }, "vault")
        XCTAssertEqual(decodedCount { $0.isPinned }, count { $0.isPinned }, "pinned")
        XCTAssertEqual(decodedCount { $0.isDeviceOnly }, count { $0.isDeviceOnly }, "deviceOnly")
        func emoteTotal(_ entries: [Entry]) -> Int {
            var total = 0
            for entry in entries {
                for emote in entry.emotes ?? [] {
                    total += emote.count ?? 0
                }
            }
            return total
        }
        XCTAssertEqual(emoteTotal(decoded.diaries), emoteTotal(payload.diaries), "emote total")
        for entry in decoded.diaries {
            XCTAssertTrue(entry.content?.contains("[mood:happy]") == true,
                          "mood marker verbatim \(entry.id ?? "?")")
            XCTAssertTrue(entry.content?.contains("[gif:fixturegif1]") == true,
                          "gif marker verbatim \(entry.id ?? "?")")
        }
        XCTAssertTrue(decoded.collections.snapshots.flatMap(\.snapshots)
            .allSatisfy { $0.content?.contains("[gif:fixturegif1]") == true }, "snapshot gif marker")
        XCTAssertTrue(decoded.collections.comments
            .allSatisfy { $0.content.contains("[mood:happy]") }, "comment mood marker")
    }

    func testLargeMetadataWritesBoundedPiecesAndZipRoundTripsVerifiedBytes() throws {
        let payload = fullMetadataFixture(diaryCount: 900)
        let metadata = tempDir.appendingPathComponent("large.json")
        var largestChunk = 0
        var io = BearyBackupPackage.ZipIO()
        io.write = { handle, data in
            largestChunk = max(largestChunk, data.count)
            try handle.write(contentsOf: data)
        }
        let verified = try BearyBackupPackage.writeMetadataFile(payload, to: metadata, io: io)
        let record = verified.record
        XCTAssertGreaterThan(record.bytes, 1024 * 1024)
        XCTAssertLessThan(Int64(largestChunk) * 5, record.bytes, "stream must not encode the entire payload")
        let manifest = manifest(files: [record])
        let manifestData = try XCTUnwrap(BearyBackupPackage.encodeManifest(manifest))
        XCTAssertNotNil(BearyBackupPackage.nativeCapacity(manifest: manifest, manifestBytes: manifestData.count))
        let zip = tempDir.appendingPathComponent("streamed.zip")
        XCTAssertTrue(BearyBackupPackage.writeZip(files: [
            (name: BearyBackupPackage.manifestFileName, source: .data(manifestData)),
            (name: BearyBackupPackage.dataFileName, source: .verifiedMetadata(verified))
        ], to: zip))
        let extracted = Self.extractStoredZip(try Data(contentsOf: zip))
        let metadataBytes = try XCTUnwrap(extracted[BearyBackupPackage.dataFileName])
        XCTAssertEqual(Int64(metadataBytes.count), record.bytes)
        XCTAssertEqual(BearyBackupPackage.sha256(data: metadataBytes), record.sha256)
        XCTAssertFalse(FileManager.default.fileExists(atPath: metadata.path))
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.sortedKeys]
        XCTAssertEqual(try JSONSerialization.jsonObject(with: encoder.encode(payload)) as? NSDictionary,
                       try JSONSerialization.jsonObject(with: metadataBytes) as? NSDictionary)
    }

    func testMetadataStreamCapacityCancellationAndIOFailureOnlyCleanOwnAttempt() throws {
        let payload = fullMetadataFixture()
        let good = tempDir.appendingPathComponent("good.json")
        let record = try BearyBackupPackage.writeMetadataFile(payload, to: good).record
        let original = Data("unrelated fixture".utf8)
        try original.write(to: good)
        let capped = tempDir.appendingPathComponent("capped.json")
        XCTAssertThrowsError(try BearyBackupPackage.writeMetadataFile(payload, to: capped,
            byteLimit: Int(record.bytes) - 1)) { error in
            guard let streamError = error as? BearyBackupPackage.MetadataStreamError,
                  case .capacityExceeded = streamError else {
                return XCTFail("expected capacity rejection")
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: capped.path))
        XCTAssertThrowsError(try BearyBackupPackage.writeMetadataFile(payload, to: good))
        XCTAssertEqual(try Data(contentsOf: good), original)

        var writes = 0
        var cancelIO = BearyBackupPackage.ZipIO()
        cancelIO.write = { handle, data in
            try handle.write(contentsOf: data)
            writes += 1
        }
        let cancelled = tempDir.appendingPathComponent("cancelled.json")
        XCTAssertThrowsError(try BearyBackupPackage.writeMetadataFile(payload, to: cancelled,
            io: cancelIO, isCancelled: { writes >= 1 }))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cancelled.path))

        var reads = 0
        var readCancelIO = BearyBackupPackage.ZipIO()
        readCancelIO.read = { handle, length in
            let bytes = try handle.read(upToCount: length)
            reads += 1
            return bytes
        }
        let cancelledRead = tempDir.appendingPathComponent("cancelled-read.json")
        XCTAssertThrowsError(try BearyBackupPackage.writeMetadataFile(payload, to: cancelledRead,
            io: readCancelIO, isCancelled: { reads >= 1 }))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cancelledRead.path))
        let exactLimit = tempDir.appendingPathComponent("exact-limit.json")
        XCTAssertEqual(try BearyBackupPackage.writeMetadataFile(payload, to: exactLimit,
            byteLimit: Int(record.bytes)).record, record)

        // The former pathname is already unlinked before a writer callback.
        // A new file at that name is unrelated and must never become the
        // ZIP source, acquire metadata protection, or be deleted.
        let raced = tempDir.appendingPathComponent("race.json")
        let replacement = Data("replacement fixture".utf8)
        var replaced = false
        var raceIO = BearyBackupPackage.ZipIO()
        raceIO.write = { handle, data in
            if !replaced {
                replaced = true
                XCTAssertFalse(FileManager.default.fileExists(atPath: raced.path))
                try replacement.write(to: raced)
            }
            try handle.write(contentsOf: data)
        }
        let lease = try BearyBackupPackage.writeMetadataFile(payload, to: raced, io: raceIO)
        let raceZip = tempDir.appendingPathComponent("race.zip")
        XCTAssertTrue(BearyBackupPackage.writeZip(files: [
            (name: lease.record.path, source: .verifiedMetadata(lease))
        ], to: raceZip))
        let actual = try XCTUnwrap(Self.extractStoredZip(try Data(contentsOf: raceZip))[lease.record.path])
        XCTAssertEqual(BearyBackupPackage.sha256(data: actual), lease.record.sha256)
        XCTAssertEqual(try Data(contentsOf: raced), replacement)

        for fault in 0..<6 {
            var broken = BearyBackupPackage.ZipIO()
            switch fault {
            case 0: broken.write = { _, _ in throw CocoaError(.fileWriteOutOfSpace) }
            case 1: broken.write = { _, _ in } // fake success, read-back must reject
            case 2: broken.syncOutput = { _ in throw CocoaError(.fileWriteUnknown) }
            case 3: broken.closeOutput = { _ in throw CocoaError(.fileWriteUnknown) }
            case 4: broken.read = { _, _ in throw CocoaError(.fileReadUnknown) }
            default: broken.closeInput = { _ in throw CocoaError(.fileReadUnknown) }
            }
            let output = tempDir.appendingPathComponent("failed-\(fault).json")
            XCTAssertThrowsError(try BearyBackupPackage.writeMetadataFile(payload, to: output, io: broken))
            XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
            XCTAssertEqual(try Data(contentsOf: good), original)
        }
    }

    func testVerifiedMetadataRejectsSameLengthMutationBeforeOrBetweenZipScans() throws {
        for beforeScan in [true, false] {
            var fixtureHandle: FileHandle?
            var metadataIO = BearyBackupPackage.ZipIO()
            metadataIO.write = { handle, bytes in
                if fixtureHandle == nil {
                    let fd = Darwin.dup(handle.fileDescriptor)
                    guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
                    fixtureHandle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                }
                try handle.write(contentsOf: bytes)
            }
            let lease = try BearyBackupPackage.writeMetadataFile(fullMetadataFixture(),
                to: tempDir.appendingPathComponent("pinned-\(beforeScan).json"), io: metadataIO)
            let writer = try XCTUnwrap(fixtureHandle)
            defer { try? writer.close() }
            func mutate() throws {
                try writer.seek(toOffset: 0)
                // First byte was an opening brace; change only one byte.
                try writer.write(contentsOf: Data([0x5B]))
            }
            var zipIO = BearyBackupPackage.ZipIO()
            var mutated = false
            if beforeScan {
                try mutate()
            } else {
                zipIO.write = { handle, bytes in
                    if !mutated {
                        mutated = true
                        try mutate() // after first source scan, before payload copy
                    }
                    try handle.write(contentsOf: bytes)
                }
            }
            let zip = tempDir.appendingPathComponent("bad-\(beforeScan).zip")
            XCTAssertFalse(BearyBackupPackage.writeZip(files: [
                (name: lease.record.path, source: .verifiedMetadata(lease))
            ], to: zip, io: zipIO))
            XCTAssertFalse(FileManager.default.fileExists(atPath: zip.path))
        }
    }

    func testMetadataRejectsNonPrivateDirectoryWithoutCreatingFile() throws {
        let directory = tempDir.appendingPathComponent("not-private")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o755])
        let destination = directory.appendingPathComponent("private.json")
        XCTAssertThrowsError(try BearyBackupPackage.writeMetadataFile(.init(), to: destination))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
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

    func testClassicStoredZipPreflightExactSectionBoundaries() {
        let maximum = UInt64(UInt32.max)
        XCTAssertTrue(BearyBackupPackage.classicStoredZipCanFitEntries(65534))
        XCTAssertFalse(BearyBackupPackage.classicStoredZipCanFitEntries(65535))
        var boundary = BearyBackupPackage.ClassicStoredZipPreflight()
        XCTAssertTrue(boundary.include(nameBytes: 1, payloadBytes: maximum - 31))
        XCTAssertEqual(boundary.localBytes, maximum)
        XCTAssertFalse(boundary.include(nameBytes: 1, payloadBytes: 0))
        XCTAssertEqual(boundary.localBytes, maximum)
        var oversized = BearyBackupPackage.ClassicStoredZipPreflight()
        XCTAssertFalse(oversized.include(nameBytes: 1, payloadBytes: maximum + 1))
        XCTAssertFalse(oversized.include(nameBytes: Int(UInt16.max) + 1, payloadBytes: 0))
    }

    func testZipPreflightRejectsLaterMissingSourceBeforeAnyReadOrWrite() throws {
        let source = writeFile("preflight-source", "synthetic")
        let missing = tempDir.appendingPathComponent("missing")
        let destination = tempDir.appendingPathComponent("preflight.zip")
        var reads = 0
        var writes = 0
        let io = BearyBackupPackage.ZipIO(read: { _, _ in reads += 1; return nil },
                                          write: { _, _ in writes += 1 })
        XCTAssertFalse(BearyBackupPackage.writeZip(files: [
            ("first", .file(source)), ("second", .file(missing))
        ], to: destination, io: io))
        XCTAssertEqual(reads, 0)
        XCTAssertEqual(writes, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: tempDir.path), [source.lastPathComponent])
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

    func testRestoreRequiresExtractionAndInstallationBeforeStarting() {
        let reserve: Int64 = 16 * 1024 * 1024
        let bytes: Int64 = 800_000_000
        XCTAssertEqual(BearyBackupPackage.restoreSpaceIssue(available: bytes + reserve,
            extraction: bytes, installation: bytes), .shortage(bytes))
        XCTAssertNil(BearyBackupPackage.restoreSpaceIssue(available: 2 * bytes + reserve,
            extraction: bytes, installation: bytes))
        // The extracted directory is already reflected in the available space.
        XCTAssertNil(BearyBackupPackage.restoreSpaceIssue(available: bytes + reserve, installation: bytes))
        XCTAssertEqual(BearyBackupPackage.restoreSpaceIssue(available: bytes + reserve - 1,
            installation: bytes), .shortage(1))
    }

    func testRestoreCannotProceedWithUnknownOrOverflowingCapacity() {
        XCTAssertEqual(BearyBackupPackage.restoreSpaceIssue(available: nil, installation: 0), .unavailable)
        XCTAssertEqual(BearyBackupPackage.restoreSpaceIssue(available: -1, installation: 1), .unavailable)
        XCTAssertEqual(BearyBackupPackage.restoreSpaceIssue(available: .max,
            extraction: .max, installation: 1), .unavailable)
        XCTAssertEqual(BearyBackupPackage.restoreSpaceIssue(available: .max, installation: .max), .unavailable)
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

/// 歌曲 sidecar 进真备份包（专家 F 组 19-1）＋设置段时间戳
/// （19-3）格式往返与恢复合并判定。
final class BearyBackupSongSegmentTests: XCTestCase {
    private let song = BearySong(
        id: "42", title: "Title", artist: "Artist",
        artworkURL: "https://example.com/a.jpg",
        previewURL: "https://example.com/p.m4a",
        appleMusicURL: "https://music.apple.com/song/42")

    private func snakeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private func snakeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }

    func testOptionalLibraryLeavesV1PlacedPDFReadable() throws {
        struct OldReader: Decodable { let attachments: [BearyBackupPackage.AttachmentRef] }
        var payload = BearyBackupPackage.Payload()
        let pdf = BearyDiaryAttachment(id: "placed", fileName: "cutout.pdf", storedName: "placed.pdf",
            size: 4, mimeType: "application/pdf", contentHash: "fixture", updatedAt: 123)
        payload.attachments = [.init(entryId: "entry", item: pdf, path: "attachments/01")]
        let old = try snakeEncoder().encode(payload)
        XCTAssertNil(try snakeDecoder().decode(BearyBackupPackage.Payload.self, from: old).stickerLibrary)
        payload.stickerLibrary = .init()
        let hash = String(repeating: "a", count: 64)
        let stamp = DiaryStamp(x: 0.5, y: 1, width: 0.3, angle: 0, z: 1)
        let member = BearyDiaryAttachment(id: BearyDiaryAttachmentStore.shelfID("entry", 41, hash),
            fileName: stamp.name, storedName: "stlib1.41.0.pdf", size: 4,
            mimeType: "application/pdf", contentHash: hash, updatedAt: 123)
        var ref = BearyBackupPackage.AttachmentRef(entryId: "entry", item: member, path: "sticker-library/02")
        XCTAssertTrue(ref.permitsLibraryRestore(account: 41, enabled: true))
        XCTAssertFalse(ref.permitsLibraryRestore(account: 42, enabled: true))
        XCTAssertFalse(ref.permitsLibraryRestore(account: 41, enabled: false))
        payload.stickerLibrary?.refs = [ref]
        ref.entryId = "other"
        XCTAssertFalse(ref.permitsLibraryRestore(account: 41, enabled: true))
        let data = try snakeEncoder().encode(payload)
        XCTAssertEqual(try snakeDecoder().decode(OldReader.self, from: data).attachments, payload.attachments)
        XCTAssertEqual(try snakeDecoder().decode(BearyBackupPackage.Payload.self, from: data)
            .stickerLibrary?.refs, payload.stickerLibrary?.refs)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json["sticker_library"] = ["unexpected": true]
        let damaged = try snakeDecoder().decode(BearyBackupPackage.Payload.self,
            from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(damaged.attachments, payload.attachments)
        XCTAssertNotNil(damaged.stickerLibrary)
        XCTAssertNil(damaged.stickerLibrary?.refs)
    }

    func testPayloadSongSegmentRoundTripsIncludingTombstone() throws {
        var payload = BearyBackupPackage.Payload()
        payload.songs = [
            BearySongBackupRecord(entryId: "e1", song: song,
                                  epoch: "epoch-a", revision: 3),
            BearySongBackupRecord(entryId: "e2", song: nil,
                                  epoch: "epoch-a", revision: 5),
        ]
        payload.draftSongs = [BearyDraftSongBackupRecord(draftId: "d1", song: song)]
        payload.settings = [
            BearyBackupPackage.SettingEntry(
                key: "beary_app_language", value: "zh-Hans", updatedAtMs: 123),
            BearyBackupPackage.SettingEntry(key: "beary_sound_enabled", value: "true"),
        ]
        let data = try snakeEncoder().encode(payload)
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(text.contains("\"draft_songs\""))
        XCTAssertTrue(text.contains("\"updated_at_ms\":123"))
        let decoded = try snakeDecoder().decode(
            BearyBackupPackage.Payload.self, from: data)
        XCTAssertEqual(decoded.songs, payload.songs)
        XCTAssertEqual(decoded.draftSongs, payload.draftSongs)
        XCTAssertEqual(decoded.settings, payload.settings)
    }

    func testOldPayloadWithoutSongSegmentAndSettingStampsDecodes() throws {
        // 旧包：无 songs／draft_songs 段、settings 无 updated_at_ms。
        let json = """
        {"diaries":[],"collections":{},"drafts":[],"trash":[],"templates":[],\
        "settings":[{"key":"beary_sound_enabled","value":"true"}],\
        "media":[],"attachments":[],"voice":[],"draft_files":[],\
        "attachment_tombstones":[]}
        """
        let decoded = try snakeDecoder().decode(
            BearyBackupPackage.Payload.self, from: Data(json.utf8))
        XCTAssertNil(decoded.songs)
        XCTAssertNil(decoded.draftSongs)
        XCTAssertEqual(decoded.settings.first?.updatedAtMs, nil)
    }

    func testCountsSongsTolerantDecode() {
        let json = """
        {"format":"beary-backup","format_version":2,\
        "exported_at":"2026-12-20T00:00:00Z","encryption":"none",\
        "excludes":["vault"],"missing_media":0,\
        "counts":{"diaries":1,"songs":2},"files":[]}
        """
        let decoded = BearyBackupPackage.decodeManifest(Data(json.utf8))
        XCTAssertEqual(decoded?.counts.songs, 2)
    }

    func testSongMergeFreshDeviceFillsAndTombstoneBlocksResurrection() throws {
        let suite = "beary-song-backup-tests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        // 换机首恢复：活歌与墓碑都补入。
        let records = [
            BearySongBackupRecord(entryId: "e1", song: song,
                                  epoch: "epoch-a", revision: 3),
            BearySongBackupRecord(entryId: "e2", song: nil,
                                  epoch: "epoch-a", revision: 5),
        ]
        XCTAssertEqual(BearyPublishedSongStore.mergeBackupRecords(
            records, defaults: defaults), 1)
        XCTAssertEqual(BearyPublishedSongStore.read(
            entryID: "e1", defaults: defaults)?.song, song)
        // 更旧的包想把 e2 的歌带回来：本机已有墓碑记录，异
        // epoch 不盖，复活不了。
        let older = [BearySongBackupRecord(entryId: "e2", song: song,
                                           epoch: "epoch-a", revision: 2)]
        XCTAssertEqual(BearyPublishedSongStore.mergeBackupRecords(
            older, defaults: defaults), 0)
        XCTAssertNil(BearyPublishedSongStore.read(
            entryID: "e2", defaults: defaults)?.song)
        // 导入认回同样只补缺：e1 已有歌不盖，e3 无记录补入。
        var other = song
        other.title = song.title + "-alternate"
        XCTAssertFalse(BearyPublishedSongStore.fillIfAbsent(
            other, entryID: "e1", defaults: defaults))
        XCTAssertTrue(BearyPublishedSongStore.fillIfAbsent(
            other, entryID: "e3", defaults: defaults))
        XCTAssertEqual(BearyPublishedSongStore.read(
            entryID: "e3", defaults: defaults)?.song, other)
    }

    func testSongMergeSameEpochRevisionWins() {
        let incoming = BearySongBackupRecord(entryId: "e1", song: song,
                                             epoch: "epoch-a", revision: 5)
        XCTAssertTrue(BearyPublishedSongStore.backupRecordWins(
            localEpoch: "epoch-a", localRevision: 3, localHasRecord: true,
            incoming: incoming))
        XCTAssertFalse(BearyPublishedSongStore.backupRecordWins(
            localEpoch: "epoch-a", localRevision: 5, localHasRecord: true,
            incoming: incoming))
        XCTAssertFalse(BearyPublishedSongStore.backupRecordWins(
            localEpoch: "epoch-b", localRevision: 1, localHasRecord: true,
            incoming: incoming))
        XCTAssertTrue(BearyPublishedSongStore.backupRecordWins(
            localEpoch: "epoch-b", localRevision: 0, localHasRecord: false,
            incoming: incoming))
    }

    func testDraftSongBackupRoundTripFillsOnlyMissing() throws {
        let suite = "beary-draft-song-backup-tests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertTrue(BearyDraftSongStore.set(song, draftId: "d1", defaults: defaults))
        let records = BearyDraftSongStore.backupRecords(
            draftIDs: ["d1", "d2"], defaults: defaults)
        XCTAssertEqual(records, [BearyDraftSongBackupRecord(draftId: "d1", song: song)])
        var other = song
        other.title = song.title + "-alternate"
        // 本机已有草稿歌不盖，缺的补入。
        XCTAssertEqual(BearyDraftSongStore.mergeBackupRecords(
            [BearyDraftSongBackupRecord(draftId: "d1", song: other),
             BearyDraftSongBackupRecord(draftId: "d2", song: other)],
            defaults: defaults), 1)
        XCTAssertEqual(BearyDraftSongStore.song(draftId: "d1", defaults: defaults), song)
        XCTAssertEqual(BearyDraftSongStore.song(draftId: "d2", defaults: defaults), other)
    }

    func testLocalSongCodableAndBackupWireKeysStayDistinct() throws {
        let local = try JSONEncoder().encode(song)
        XCTAssertEqual(try JSONDecoder().decode(BearySong.self, from: local), song)
        let localFields = try XCTUnwrap(JSONSerialization.jsonObject(with: local) as? [String: String])
        let record = BearySongBackupRecord(entryId: "e", song: song, epoch: "epoch", revision: 2)
        let data = try snakeEncoder().encode(record)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let fields = try XCTUnwrap(object["song"] as? [String: String])
        for (key, wire, expected) in [("artworkURL", "artwork_url", song.artworkURL),
                                      ("previewURL", "preview_url", song.previewURL),
                                      ("appleMusicURL", "apple_music_url", song.appleMusicURL)] {
            XCTAssertEqual(localFields[key], expected)
            XCTAssertNil(localFields[wire])
            XCTAssertEqual(fields[wire], expected)
            XCTAssertNil(fields[key])
        }
        let tombstone = BearySongBackupRecord(entryId: "e", song: nil, epoch: "epoch", revision: 3)
        let deleted = try JSONSerialization.jsonObject(with: snakeEncoder().encode(tombstone)) as? [String: Any]
        XCTAssertTrue(deleted?["song"] is NSNull)
    }

    private func decodeBoth(_ fields: [String: Any]) throws -> [BearySong] {
        let data = try JSONSerialization.data(withJSONObject: [
            "entry_id": "e", "draft_id": "d", "epoch": "epoch", "revision": 2, "song": fields,
        ])
        let live = try snakeDecoder().decode(BearySongBackupRecord.self, from: data)
        let draft = try snakeDecoder().decode(BearyDraftSongBackupRecord.self, from: data)
        return [try XCTUnwrap(live.song), draft.song]
    }

    func testBackupSongCamelKeysAbsentAndNullLinks() throws {
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(song)) as? [String: Any])
        XCTAssertEqual(try decodeBoth(fields), [song, song])
        fields["future_field"] = ["opaque": ["ok"]]
        fields["artwork_url"] = song.artworkURL
        XCTAssertEqual(try decodeBoth(fields), [song, song])
        let normalized: [String: Any] = [
            "id": song.id, "title": song.title, "artist": song.artist,
            "artworkUrl": try XCTUnwrap(song.artworkURL), "previewUrl": try XCTUnwrap(song.previewURL),
            "appleMusicUrl": try XCTUnwrap(song.appleMusicURL),
        ]
        XCTAssertEqual(try decodeBoth(normalized), [song, song])
        let empty = BearySong(id: song.id, title: song.title, artist: song.artist)
        var sparse: [String: Any] = ["id": song.id, "title": song.title, "artist": song.artist]
        XCTAssertEqual(try decodeBoth(sparse), [empty, empty])
        sparse["artwork_url"] = NSNull()
        sparse["previewURL"] = NSNull()
        sparse["apple_music_url"] = NSNull()
        XCTAssertEqual(try decodeBoth(sparse), [empty, empty])
        for item: [String: Any] in [[:], ["song": NSNull()]] {
            var record: [String: Any] = ["entry_id": "e", "epoch": "epoch", "revision": 3, "draft_id": "d"]
            record.merge(item) { _, new in new }
            let data = try JSONSerialization.data(withJSONObject: record)
            XCTAssertNil(try snakeDecoder().decode(BearySongBackupRecord.self, from: data).song)
            XCTAssertThrowsError(try snakeDecoder().decode(BearyDraftSongBackupRecord.self, from: data))
        }
    }

    func testBackupSongConflictingOrMalformedAliasesFailBothPaths() throws {
        for (wire, local) in [("artwork_url", "artworkURL"), ("preview_url", "previewURL"),
                              ("apple_music_url", "appleMusicURL")] {
            for conflict: Any in ["https://example.org/other" as Any, NSNull(), 7] {
                let fields: [String: Any] = ["id": "42", "artist": "Artist", "title": "Title",
                                             wire: conflict, local: "https://example.org/original"]
                let data = try JSONSerialization.data(withJSONObject: [
                    "entry_id": "e", "draft_id": "d", "epoch": "epoch", "revision": 2, "song": fields,
                ])
                XCTAssertThrowsError(try snakeDecoder().decode(BearySongBackupRecord.self, from: data))
                XCTAssertThrowsError(try snakeDecoder().decode(BearyDraftSongBackupRecord.self, from: data))
            }
        }
    }

    func testBackupLinkCollisionsBeforeKeyConversion() throws {
        for (wire, camel, malformed) in [("artwork_url", "artworkUrl", "artwork__url"),
                                          ("preview_url", "previewUrl", "preview__url"),
                                          ("apple_music_url", "appleMusicUrl", "apple__music_url")] {
            let base = #""id":"42","title":"Title","artist":"Artist""#
            let first = #""\#(wire)":"https://example.org/a""#
            let second = #""\#(camel)":null"#
            let alias = #""\#(malformed)":"https://example.org/b""#
            for pair in [first + "," + second, second + "," + first, alias,
                         alias + "," + first, first + "," + alias] {
                let raw = #"{"entry_id":"e","draft_id":"d","epoch":"x","revision":1,"song":{\#(base),\#(pair)}}"#
                let escaped = raw.replacingOccurrences(of: "Url", with: #"\u0055rl"#)
                for data in [Data(raw.utf8), Data(escaped.utf8), try XCTUnwrap(raw.data(using: .utf16))] {
                    XCTAssertThrowsError(try snakeDecoder().decode(BearySongBackupRecord.self, from: data))
                    XCTAssertThrowsError(try snakeDecoder().decode(BearyDraftSongBackupRecord.self, from: data))
                }
            }
        }
    }

    func testRestoreRejectsAmbiguousDraftSectionsButAcceptsEitherAlone() throws {
        var payload = BearyBackupPackage.Payload()
        payload.draftSongs = [.init(draftId: "d", song: song)]
        let raw = try XCTUnwrap(String(data: snakeEncoder().encode(payload), encoding: .utf8))
        func restored(_ json: String) throws -> BearyBackupPackage.Payload {
            try snakeDecoder().decode(BearyBackupPackage.RestorePayload.self, from: Data(json.utf8)).value
        }
        let old = try XCTUnwrap(String(data: snakeEncoder().encode(BearyBackupPackage.Payload()), encoding: .utf8))
        XCTAssertNil(try restored(old).draftSongs)
        let nulls = try restored(#"{"draft_songs":null,"songs":null,"# + old.dropFirst())
        XCTAssertNil(nulls.songs)
        XCTAssertNil(nulls.draftSongs)
        let camel = raw.replacingOccurrences(of: "draft_songs", with: "draftSongs")
        XCTAssertEqual(try restored(raw).draftSongs, payload.draftSongs)
        XCTAssertEqual(try restored(camel).draftSongs, payload.draftSongs)
        XCTAssertThrowsError(try restored(raw.replacingOccurrences(of: "draft_songs", with: "draft__songs")))
        XCTAssertThrowsError(try restored(#"{"draftSongs":[],"# + raw.dropFirst()))
        XCTAssertThrowsError(try restored(raw.dropLast() + #","draftSongs":null}"#))
        XCTAssertThrowsError(try restored(#"{"draft_songs":[],"# + camel.dropFirst()))
        XCTAssertThrowsError(try restored(#"{"draft\u0053ongs":[],"# + raw.dropFirst()))
        let extra = #"{"unrelated":{"draftSongs":"Url","draft_songs":"\u0055rl"},"#
        XCTAssertEqual(try restored(extra + raw.dropFirst()).draftSongs, payload.draftSongs)
    }

    func testDecodedInvalidLinksCannotEnterEitherSongStore() throws {
        let suite = "beary-song-link-tests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for key in ["artwork_url", "preview_url", "apple_music_url", "artworkURL", "previewURL", "appleMusicURL"] {
            let pair = try decodeBoth(["id": "42", "artist": "Artist", "title": "Title", key: "file:///invalid"])
            XCTAssertFalse(pair[0].isWellFormedForImport)
            XCTAssertFalse(pair[1].isWellFormedForImport)
            let live = BearySongBackupRecord(entryId: key, song: pair[0], epoch: "epoch", revision: 1)
            let draft = BearyDraftSongBackupRecord(draftId: key, song: pair[1])
            XCTAssertEqual(BearyPublishedSongStore.mergeBackupRecords([live], defaults: defaults), 0)
            XCTAssertEqual(BearyDraftSongStore.mergeBackupRecords([draft], defaults: defaults), 0)
            XCTAssertNil(BearyPublishedSongStore.read(entryID: key, defaults: defaults)?.song)
            XCTAssertNil(BearyDraftSongStore.song(draftId: key, defaults: defaults))
        }
    }
}

extension BearyBackupPackageTests {
    func testStreamedSongLinksAndTombstoneSurviveZip() throws {
        let song = BearySong(id: "42", title: "Title", artist: "Artist",
                             artworkURL: "https://example.org/art", previewURL: "https://example.org/preview",
                             appleMusicURL: "https://example.org/song")
        var payload = BearyBackupPackage.Payload()
        payload.songs = [.init(entryId: "e1", song: song, epoch: "a", revision: 1),
                         .init(entryId: "e2", song: nil, epoch: "a", revision: 2)]
        payload.draftSongs = [.init(draftId: "d", song: song)]
        let decoded = try assertSameV1Metadata(payload, file: tempDir.appendingPathComponent("songs.json"))
        XCTAssertEqual(decoded.songs, payload.songs)
        XCTAssertEqual(decoded.draftSongs, payload.draftSongs)
    }
}

final class BearyBackupDraftConflictTests: XCTestCase {
    private func draft(_ time: TimeInterval, id: String = "d", deviceOnly: Bool = false) -> BearyDraft {
        BearyDraft(draftId: id, content: "fixture", images: [], clientReq: "req",
                   updatedAt: time, weather: nil, recipientId: nil, recipientName: nil,
                   recipientAvatar: nil, quoteId: nil, quoteAuthorName: nil, quoteAuthorAvatar: nil,
                   quoteCreatedAt: nil, quoteContent: nil, quoteImages: [], quoteIsPublic: nil,
                   quoteDeleted: false, deviceOnly: deviceOnly)
    }

    func testOriginalRangeDoesNotDependOnRestoreClock() {
        let now = Date().timeIntervalSince1970
        for time in [1, now.nextUp, now + 1, 4_102_444_800] {
            XCTAssertTrue(BearyBackupPackage.validDraftVersion(time))
            XCTAssertTrue(BearyBackupPackage.draftConflicts([draft(time)], local: ["d": draft(now)]).isEmpty)
        }
    }

    func testUnversionedConflictInEitherDirectionRequiresAnExistingRow() {
        for invalid in [0.0, -1, .nan, .infinity, -.infinity, 4_102_444_801] {
            XCTAssertEqual(BearyBackupPackage.draftConflicts([draft(invalid)], local: ["d": draft(1)]), ["d"])
            XCTAssertEqual(BearyBackupPackage.draftConflicts([draft(1)], local: ["d": draft(invalid)]), ["d"])
            XCTAssertTrue(BearyBackupPackage.draftConflicts([draft(invalid)], local: [:]).isEmpty)
        }
    }

    func testAmbiguousDuplicateOrDeviceOnlyDowngrade() {
        let rows = [draft(2), draft(0), draft(-1), draft(2, id: "ok")]
        for batch in [rows, Array(rows.reversed())] {
            XCTAssertEqual(BearyBackupPackage.draftConflicts(
                batch, local: ["d": draft(1), "ok": draft(1, id: "ok")]), ["d"])
        }
        let local = ["d": draft(2, deviceOnly: true)]
        XCTAssertEqual(BearyBackupPackage.draftConflicts([draft(3)], local: local), ["d"])
        XCTAssertTrue(BearyBackupPackage.draftConflicts([draft(3, deviceOnly: true)], local: local).isEmpty)
        XCTAssertTrue(BearyBackupPackage.draftConflicts([draft(1)], local: local).isEmpty)
    }
}
