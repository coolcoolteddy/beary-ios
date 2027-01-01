import Foundation
import UniformTypeIdentifiers
import XCTest

/// 日记文件附件存储与编辑检查点测试。
final class BearyDiaryAttachmentsTests: XCTestCase {
    func testMissingOrdinaryDraftAttachmentSurvivesTextEditUntilExplicitRemoval() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let missing = BearyDiaryAttachment(id: UUID().uuidString, fileName: "missing.pdf",
            storedName: UUID().uuidString + ".pdf", size: 3, mimeType: "application/pdf")
        let available = BearyDiaryAttachment(id: UUID().uuidString, fileName: "local.txt",
            storedName: UUID().uuidString + ".txt", size: 3, mimeType: "text/plain")
        var malformed = missing
        malformed.id = UUID().uuidString
        malformed.storedName = "../invalid.pdf"
        try Data([1, 2, 3]).write(to: root.appendingPathComponent(available.storedName))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(missing.storedName).path))
        var draft = BearyDraft(draftId: "fixture", content: "before", images: [],
            attachments: [missing, available, missing, malformed], clientReq: "fixture", updatedAt: 1,
            quoteImages: [], quoteDeleted: false)
        draft = try JSONDecoder().decode(BearyDraft.self, from: JSONEncoder().encode(draft))
        var editorReferences = BearyDiaryAttachmentStore.draftReferencesForEditor(draft.attachments ?? [])
        XCTAssertEqual(editorReferences, [missing, available])
        draft.content = "after"
        draft.attachments = editorReferences
        let reopened = try JSONDecoder().decode(BearyDraft.self, from: JSONEncoder().encode(draft))
        XCTAssertEqual(reopened.content, "after")
        XCTAssertEqual(reopened.attachments, [missing, available])
        // Explicit removal is the only reason to drop the missing reference.
        editorReferences.removeAll { $0.id == missing.id }
        draft.attachments = editorReferences
        let removed = try JSONDecoder().decode(BearyDraft.self, from: JSONEncoder().encode(draft))
        XCTAssertEqual(removed.attachments, [available])
    }


    // The composer is app-only. The source contract checks its cleanup call site.
    // Exercise the real checkpoint, media inventory and edit preparation on isolated files.
    func testCheckpointOnlyDocumentCanStillBePreparedAfterImageCleanup() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let documents = root.appendingPathComponent(BearyDiaryAttachmentStore.draftDirectoryName + "_-1")
        let images = root.appendingPathComponent(BearyDraftImageStore.directoryName + "_-1")
        XCTAssertNotEqual(documents, images)
        try fm.createDirectory(at: documents, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: images, withIntermediateDirectories: true)
        let old = Date(timeIntervalSinceNow: -3600)
        func put(_ name: String, in directory: URL, bytes: Data) throws {
            let url = directory.appendingPathComponent(name)
            try bytes.write(to: url)
            try fm.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
        }
        func document(_ label: String) throws -> BearyDiaryAttachment {
            let name = UUID().uuidString + "." + (label as NSString).pathExtension
            XCTAssertTrue(BearyDiaryAttachmentStore.isAllowedStoredName(name, in: documents))
            let bytes = Data(label.utf8)
            try put(name, in: documents, bytes: bytes)
            return BearyDiaryAttachment(id: UUID().uuidString, fileName: label,
                storedName: name, size: bytes.count, mimeType: nil)
        }
        let added = try document("A.pdf")
        let ordinary = try document("B.txt")
        let orphan = try document("C.txt")
        let original = try document("original.pdf")
        let draft = BearyDraft(draftId: "draft", content: "B", images: [], attachments: [ordinary],
            clientReq: "request", updatedAt: 1, quoteImages: [], quoteDeleted: false)
        var checkpoint = BearyDraftStore.BearyEditCheckpoint(
            entryId: "edit", accountId: 42, content: "A", title: nil, weather: nil,
            temperature: nil, locationName: nil, locationDistrict: nil, locationLatitude: nil,
            locationLongitude: nil, images: [], updatedAt: 1)
        checkpoint.attachments = [added]
        checkpoint.attachmentOriginals = [original]
        let url = root.appendingPathComponent("beary_edit_checkpoint_-1_edit.json")
        XCTAssertTrue(BearyDraftStore.writeEditCheckpoint(checkpoint, to: url))
        let pending = try document("pending.pdf")
        let unusedImage = UUID().uuidString + ".jpg"
        try put(unusedImage, in: images, bytes: Data([1]))
        let refs = try XCTUnwrap(BearyDraftStore.strictPhysicalReferences(
            in: root, drafts: [draft], forLogicalAccountId: 77))
        let candidates = BearyDraftImageStore.sweepCandidates(in: images, keeping: refs)
        XCTAssertEqual(candidates, [unusedImage])
        for name in candidates { try fm.removeItem(at: images.appendingPathComponent(name)) }

        let admission = BearyDraftStore.currentCheckpointClearAdmission()
        let result = BearyDraftStore.readEditCheckpointAtURL(url, entryId: "edit",
            accountId: 42, admission: admission)
        guard case .loaded(let snapshot) = result else { return XCTFail("Checkpoint missing") }
        XCTAssertEqual(snapshot.checkpoint.attachments, [added])
        XCTAssertEqual(snapshot.checkpoint.attachmentOriginals, [original])
        let item = try XCTUnwrap(snapshot.checkpoint.attachments?.first)
        let source = documents.appendingPathComponent(item.storedName)
        let target = root.appendingPathComponent("entry").appendingPathComponent(item.storedName)
        let plan = try XCTUnwrap(BearyEditorPreparedFile.prepare(
            source: source, target: target, allowReplacement: false, isCurrent: { true }))
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([9]).write(to: target)
        XCTAssertFalse(plan.install()) // Destination changed after preparation.
        XCTAssertEqual(try Data(contentsOf: target), Data([9]))
        for file in [added, ordinary, original, pending, orphan] {
            XCTAssertEqual(try Data(contentsOf: documents.appendingPathComponent(file.storedName)),
                           Data(file.fileName.utf8))
        }
        try fm.removeItem(at: target)
        let retry = try XCTUnwrap(BearyEditorPreparedFile.prepare(
            source: source, target: target, allowReplacement: false, isCurrent: { true }))
        XCTAssertTrue(retry.install())
        XCTAssertEqual(try Data(contentsOf: target), Data(added.fileName.utf8))
    }

    func testConflictCopyAttachmentsAreIndependentInBothPurgeOrdersAndRetries() throws {
        let store = BearyDiaryAttachmentStore.self
        let account = 987654321
        let fm = FileManager.default
        let key = "beary.attachment.tombstones.-1"
        let defaults = UserDefaults.standard
        func relatedKeys() -> [String] {
            defaults.dictionaryRepresentation().keys.filter { $0 == key || $0.hasPrefix(key + ".") }
        }
        let original = defaults.dictionaryRepresentation().filter { $0.key == key || $0.key.hasPrefix(key + ".") }
        for entry in relatedKeys() { defaults.removeObject(forKey: entry) }
        defer {
            for entry in relatedKeys() { defaults.removeObject(forKey: entry) }
            for (name, value) in original { defaults.set(value, forKey: name) }
        }
        for originalFirst in [true, false] {
            let id = "attachment-original-" + UUID().uuidString
            let copyID = "attachment-copy-" + UUID().uuidString
            let oldCopyID = "attachment-old-copy-" + UUID().uuidString
            let sourceDir = try XCTUnwrap(store.entryDirectory(entryId: id, accountId: account))
            let copyDir = try XCTUnwrap(store.entryDirectory(entryId: copyID, accountId: account))
            let oldCopyDir = try XCTUnwrap(store.entryDirectory(entryId: oldCopyID, accountId: account))
            defer {
                for dir in [sourceDir, copyDir, oldCopyDir] { try? fm.removeItem(at: dir) }
            }
            let bytes = Data("synthetic attachment".utf8)
            let placement = DiaryStamp(x: 0.4, y: 0.8, width: 0.3, angle: 0.2, z: 9)
            let item = BearyDiaryAttachment(id: UUID().uuidString, fileName: placement.name,
                storedName: UUID().uuidString + ".pdf", size: bytes.count,
                mimeType: "application/pdf", contentHash: BearyCrypto.sha256Hex(bytes), updatedAt: 99)
            let manifest = try XCTUnwrap(BearyStoreSchema.encodeArray([item], encoder: JSONEncoder()))
            try fm.createDirectory(at: sourceDir, withIntermediateDirectories: true)
            let sourceFile = sourceDir.appendingPathComponent(item.storedName)
            try bytes.write(to: sourceFile)
            try manifest.write(to: sourceDir.appendingPathComponent("meta.json"))
            var noHash = item
            noHash.contentHash = nil
            XCTAssertFalse(store.copyConflictAttachments([noHash], from: id, to: copyID,
                accountId: account, readOnly: false, authorized: { true }))
            XCTAssertTrue(store.copyConflictAttachments([item], from: id, to: copyID,
                accountId: account, readOnly: false, authorized: { true }))
            let copied = try XCTUnwrap(store.completeExportAttachments(entryId: copyID, accountId: account)?.first)
            XCTAssertEqual(copied, store.conflictAttachment(item, copyID: copyID))
            XCTAssertNotEqual(copied.id, item.id)
            XCTAssertNotEqual(copied.storedName, item.storedName)
            XCTAssertEqual((copied.storedName as NSString).deletingPathExtension, copied.id)
            XCTAssertNotNil(UUID(uuidString: copied.id))
            XCTAssertEqual(copied.diaryStamp, item.diaryStamp)
            XCTAssertEqual(copied.contentHash, item.contentHash)
            let copyFile = copyDir.appendingPathComponent(copied.storedName)
            XCTAssertEqual(try Data(contentsOf: copyFile), bytes)
            XCTAssertEqual(try Data(contentsOf: sourceFile), bytes)
            XCTAssertTrue(store.copyConflictAttachments([item], from: id, to: copyID,
                accountId: account, readOnly: true, authorized: { true }))
            XCTAssertTrue(store.copyConflictAttachments([item], from: id, to: copyID,
                accountId: account, readOnly: false, authorized: { true }))
            // A preexisting copy with old IDs is never rewritten or adopted.
            try fm.createDirectory(at: oldCopyDir, withIntermediateDirectories: true)
            let oldCopyMeta = oldCopyDir.appendingPathComponent("meta.json")
            try manifest.write(to: oldCopyMeta)
            try bytes.write(to: oldCopyDir.appendingPathComponent(item.storedName))
            XCTAssertFalse(store.copyConflictAttachments([item], from: id, to: oldCopyID,
                accountId: account, readOnly: false, authorized: { true }))
            XCTAssertEqual(try Data(contentsOf: oldCopyMeta), manifest)
            XCTAssertFalse(fm.fileExists(atPath: oldCopyDir.appendingPathComponent(
                try XCTUnwrap(store.conflictAttachment(item, copyID: oldCopyID)).storedName).path))
            let first = originalFirst ? id : copyID
            let second = originalFirst ? copyID : id
            let remainingFile = originalFirst ? copyFile : sourceFile
            XCTAssertTrue(store.deleteEntryAttachmentsForVerifiedPurge(entryId: first, accountId: account, mayRemove: { true }))
            XCTAssertEqual(try Data(contentsOf: remainingFile), bytes)
            XCTAssertTrue(store.deleteEntryAttachmentsForVerifiedPurge(entryId: second, accountId: account, mayRemove: { true }))
            XCTAssertTrue(store.deleteEntryAttachmentsForVerifiedPurge(entryId: first, accountId: account, mayRemove: { true }))
            let tombstones = try XCTUnwrap(store.completeExportTombstones())
            XCTAssertTrue(tombstones.contains { $0.entryId == id && $0.attachmentId == item.id && $0.deleted != 0 })
            XCTAssertTrue(tombstones.contains { $0.entryId == copyID && $0.attachmentId == copied.id && $0.deleted != 0 })
            XCTAssertFalse(store.copyConflictAttachments([item], from: id, to: copyID,
                accountId: account, readOnly: false, authorized: { true }))
            XCTAssertFalse(fm.fileExists(atPath: copyFile.path))
        }
    }

    func testCompleteExportTombstonesDoesNotHealOrIgnoreRecoveryEvidence() throws {
        let key = "beary.attachment.tombstones.-1"
        let defaults = UserDefaults.standard
        let lastGood = BearyAuxStoreGuard.lastGoodKey(forKey: key)
        let quarantined = key + ".lastgood.corrupt-synthetic"
        func relatedKeys() -> [String] {
            defaults.dictionaryRepresentation().keys.filter { $0 == key || $0.hasPrefix(key + ".") }
        }
        let original = defaults.dictionaryRepresentation().filter { $0.key == key || $0.key.hasPrefix(key + ".") }
        for entry in relatedKeys() { defaults.removeObject(forKey: entry) }
        defer {
            for entry in relatedKeys() { defaults.removeObject(forKey: entry) }
            for (name, value) in original { defaults.set(value, forKey: name) }
        }
        let empty = try XCTUnwrap(BearyStoreSchema.encodeArray([BearyAttachmentSyncRecord](), encoder: JSONEncoder()))
        XCTAssertEqual(BearyDiaryAttachmentStore.completeExportTombstones()?.count, 0)
        defaults.set(empty, forKey: lastGood)
        XCTAssertNil(BearyDiaryAttachmentStore.completeExportTombstones())
        XCTAssertNil(defaults.object(forKey: key))
        XCTAssertEqual(defaults.data(forKey: lastGood), empty)
        defaults.removeObject(forKey: lastGood)
        defaults.set("unreadable original", forKey: quarantined)
        XCTAssertNil(BearyDiaryAttachmentStore.completeExportTombstones())
        XCTAssertEqual(defaults.string(forKey: quarantined), "unreadable original")
        defaults.removeObject(forKey: quarantined)
        let future = try JSONSerialization.data(withJSONObject: [
            "schemaVersion": BearyStoreSchema.currentVersion + 1, "items": [Any]()
        ])
        defaults.set(future, forKey: key)
        XCTAssertNil(BearyDiaryAttachmentStore.completeExportTombstones())
        XCTAssertEqual(defaults.data(forKey: key), future)
        defaults.set(empty, forKey: key)
        XCTAssertEqual(BearyDiaryAttachmentStore.completeExportTombstones()?.count, 0)
    }

    func testCompleteExportAttachmentMetaRejectsNewerSchema() throws {
        let entryId = "future-meta-" + UUID().uuidString
        let dir = try XCTUnwrap(BearyDiaryAttachmentStore.entryDirectory(
            entryId: entryId, accountId: -1, createRootDirectory: false))
        XCTAssertEqual(BearyDiaryAttachmentStore.completeExportAttachments(entryId: entryId, accountId: -1)?.count, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let future = try JSONSerialization.data(withJSONObject: [
            "schemaVersion": BearyStoreSchema.currentVersion + 1, "items": [Any]()
        ])
        let url = dir.appendingPathComponent("meta.json")
        try future.writeAtomically(to: url)
        XCTAssertNil(BearyDiaryAttachmentStore.completeExportAttachments(entryId: entryId, accountId: -1))
        XCTAssertEqual(try Data(contentsOf: url), future)
    }

    func testAllowedExtensions() {
        XCTAssertTrue(BearyDiaryAttachmentStore.isAllowedExtension("a.pdf"))
        XCTAssertTrue(BearyDiaryAttachmentStore.isAllowedExtension("a.PDF"))
        XCTAssertTrue(BearyDiaryAttachmentStore.isAllowedExtension("a.docx"))
        XCTAssertTrue(BearyDiaryAttachmentStore.isAllowedExtension("a.xlsx"))
        XCTAssertTrue(BearyDiaryAttachmentStore.isAllowedExtension("a.pptx"))
        XCTAssertTrue(BearyDiaryAttachmentStore.isAllowedExtension("a.txt"))
        XCTAssertTrue(BearyDiaryAttachmentStore.isAllowedExtension("a.md"))
        XCTAssertTrue(BearyDiaryAttachmentStore.isAllowedExtension("a.csv"))
        // 图片走照片入口、音频走语音路，不进文件附件。
        XCTAssertFalse(BearyDiaryAttachmentStore.isAllowedExtension("a.jpg"))
        XCTAssertFalse(BearyDiaryAttachmentStore.isAllowedExtension("a.png"))
        XCTAssertFalse(BearyDiaryAttachmentStore.isAllowedExtension("a.mp3"))
        XCTAssertFalse(BearyDiaryAttachmentStore.isAllowedExtension("a.m4a"))
        XCTAssertFalse(BearyDiaryAttachmentStore.isAllowedExtension("a.exe"))
        XCTAssertFalse(BearyDiaryAttachmentStore.isAllowedExtension("a"))
        XCTAssertFalse(BearyDiaryAttachmentStore.isAllowedExtension("a."))
    }

    func testMimeType() {
        XCTAssertEqual(BearyDiaryAttachmentStore.mimeType(forFileName: "a.pdf"), "application/pdf")
        XCTAssertEqual(BearyDiaryAttachmentStore.mimeType(forFileName: "a.txt"), "text/plain")
        XCTAssertNil(BearyDiaryAttachmentStore.mimeType(forFileName: "a.unknownext"))
        XCTAssertNil(BearyDiaryAttachmentStore.mimeType(forFileName: "a"))
    }

    func testPickerContentTypes() {
        let types = BearyDiaryAttachmentStore.pickerContentTypes()
        XCTAssertFalse(types.isEmpty)
        XCTAssertTrue(types.contains(UTType.pdf))
        XCTAssertTrue(types.contains(UTType.plainText))
    }

    func testStoredNameValidation() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("beary-attachment-test", isDirectory: true)
        let good = UUID().uuidString + ".pdf"
        XCTAssertTrue(BearyDiaryAttachmentStore.isAllowedStoredName(good, in: dir))
        // 路径穿越、非 UUID stem、非法扩展名一律拒绝。
        XCTAssertFalse(BearyDiaryAttachmentStore.isAllowedStoredName("../" + good, in: dir))
        XCTAssertFalse(BearyDiaryAttachmentStore.isAllowedStoredName("not-a-uuid.pdf", in: dir))
        XCTAssertFalse(BearyDiaryAttachmentStore.isAllowedStoredName(UUID().uuidString + ".jpg", in: dir))
        XCTAssertFalse(BearyDiaryAttachmentStore.isAllowedStoredName(UUID().uuidString, in: dir))
        XCTAssertFalse(BearyDiaryAttachmentStore.isAllowedStoredName("", in: dir))
    }

    func testAttachmentCodableRoundTrip() throws {
        let item = BearyDiaryAttachment(
            id: "id-1",
            fileName: "report.pdf",
            storedName: UUID().uuidString + ".pdf",
            size: 12345,
            mimeType: "application/pdf"
        )
        let data = try JSONEncoder().encode([item])
        let decoded = try JSONDecoder().decode([BearyDiaryAttachment].self, from: data)
        XCTAssertEqual(decoded, [item])
    }

    func testQuotaConstants() {
        XCTAssertEqual(BearyDiaryAttachmentStore.maxSingleFileBytes, 100 * 1024 * 1024)
    }

    func testQuotaGate() {
        let mb: Int64 = 1024 * 1024
        // 免费：只看单文件硬顶，无合计上限（定版只单份 10MB，
        // 编辑器门另判；合计 100MB 上限已拆除）。
        XCTAssertTrue(BearyDiaryAttachmentStore.isWithinQuota(size: 10 * mb, isPlus: false))
        XCTAssertTrue(BearyDiaryAttachmentStore.isWithinQuota(size: 100 * mb, isPlus: false))
        XCTAssertFalse(BearyDiaryAttachmentStore.isWithinQuota(size: 101 * mb, isPlus: false))
        XCTAssertFalse(BearyDiaryAttachmentStore.isWithinQuota(size: 0, isPlus: false))
        // Plus：单份不限（片5）。
        XCTAssertTrue(BearyDiaryAttachmentStore.isWithinQuota(size: 500 * mb, isPlus: true))
        XCTAssertFalse(BearyDiaryAttachmentStore.isWithinQuota(size: 0, isPlus: true))
    }

    // MARK: - meta 损坏止血（隔离＋last-good＋按目录重建）

    private func makeEntryDirWithFile(entryId: String) throws -> (dir: URL, item: BearyDiaryAttachment) {
        let dir = try XCTUnwrap(BearyDiaryAttachmentStore.entryDirectory(entryId: entryId, accountId: -1))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let storedName = UUID().uuidString + ".pdf"
        try Data("file-bytes".utf8).write(to: dir.appendingPathComponent(storedName))
        let item = BearyDiaryAttachment(
            id: UUID().uuidString, fileName: "report.pdf",
            storedName: storedName, size: 10, mimeType: "application/pdf")
        return (dir, item)
    }

    // Verified purge intentionally preserves quarantined files. Teardown
    // owns only the UUID fixture it created, never the shared store root.
    func testQuarantinedFixtureBlocksFirstInstallUntilRemoved() throws {
        typealias Store = BearyDiaryAttachmentStore
        let damaged = "damaged-" + UUID().uuidString
        let (dir, old) = try makeEntryDirWithFile(entryId: damaged)
        defer { if FileManager.default.fileExists(atPath: dir.path) { try? FileManager.default.removeItem(at: dir) } }
        Store.saveEntryAttachments([old], entryId: damaged, accountId: -1)
        let meta = try XCTUnwrap(Store.entryMetaURL(entryId: damaged, accountId: -1))
        try Data([0]).write(to: meta)
        _ = Store.entryAttachments(entryId: damaged, accountId: -1)
        XCTAssertFalse(Store.deleteEntryAttachments(entryId: damaged, accountId: -1))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent(old.storedName).path))

        let entry = "incoming-" + UUID().uuidString
        let (target, item) = try makeEntryDirWithFile(entryId: entry)
        defer { try? FileManager.default.removeItem(at: target) }
        let hash = try XCTUnwrap(Store.fileHash(at: target.appendingPathComponent(item.storedName)))
        var row = BearyAttachmentSyncRecord(attachmentId: item.id, entryId: entry,
            contentHash: hash, fileName: item.fileName, storedName: item.storedName,
            size: 999, mimeType: item.mimeType, updatedAt: 100, deleted: 0)
        func apply() -> [BearyAttachmentSyncRecord]? {
            Store.applyRemoteAttachments([row], accountId: -1, excludedEntryIds: [])
        }
        XCTAssertNil(apply())
        try FileManager.default.removeItem(at: dir)
        row.contentHash = String(repeating: "0", count: 64)
        XCTAssertNil(apply())
        row.contentHash = hash
        let result = try XCTUnwrap(apply())
        XCTAssertEqual(result.first { $0.attachmentId == item.id }?.size, Int64(item.size))
        XCTAssertEqual(Store.entryAttachments(entryId: entry, accountId: -1).first?.size, item.size)
    }

    func testCorruptMetaDoubleBadRebuildsFromDirectoryKeepingBytes() throws {
        let entryId = "corrupt-meta-" + UUID().uuidString
        let (dir, item) = try makeEntryDirWithFile(entryId: entryId)
        addTeardownBlock { try FileManager.default.removeItem(at: dir) }
        BearyDiaryAttachmentStore.saveEntryAttachments([item], entryId: entryId, accountId: -1)
        let metaURL = try XCTUnwrap(BearyDiaryAttachmentStore.entryMetaURL(entryId: entryId, accountId: -1))
        // meta 与 last-good 双坏：按目录现存文件重建，不删字节。
        try Data("{broken".utf8).write(to: metaURL)
        try Data("{also-broken".utf8).write(to: BearyAuxStoreGuard.lastGoodURL(for: metaURL))
        let rebuilt = BearyDiaryAttachmentStore.entryAttachments(entryId: entryId, accountId: -1)
        XCTAssertEqual(rebuilt.map { $0.storedName }, [item.storedName])
        XCTAssertEqual(rebuilt.first?.size, 10)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: dir.appendingPathComponent(item.storedName).path))
        // 坏 meta 已隔离保留，重建 meta 已写回可读。
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertTrue(names.contains { $0.hasPrefix("meta.json.corrupt-") })
        XCTAssertEqual(BearyDiaryAttachmentStore.entryAttachments(entryId: entryId, accountId: -1).count, 1)
    }

    func testCorruptMetaHealsFromLastGoodKeepingDisplayName() throws {
        let entryId = "heal-meta-" + UUID().uuidString
        let (dir, item) = try makeEntryDirWithFile(entryId: entryId)
        addTeardownBlock { try FileManager.default.removeItem(at: dir) }
        BearyDiaryAttachmentStore.saveEntryAttachments([item], entryId: entryId, accountId: -1)
        let metaURL = try XCTUnwrap(BearyDiaryAttachmentStore.entryMetaURL(entryId: entryId, accountId: -1))
        try Data("{broken".utf8).write(to: metaURL)
        let healed = BearyDiaryAttachmentStore.entryAttachments(entryId: entryId, accountId: -1)
        // save 已播种哈希/时间，自愈列带播种字段，身份与
        // 显示名与原项一致即自愈成功。
        XCTAssertEqual(healed.map { $0.id }, [item.id])
        XCTAssertEqual(healed.first?.fileName, item.fileName)
        XCTAssertNotNil(healed.first?.contentHash)
    }

    func testEmptySaveWithCorruptMetaDoesNotDeleteDirectoryBytes() throws {
        let entryId = "empty-save-" + UUID().uuidString
        let (dir, item) = try makeEntryDirWithFile(entryId: entryId)
        addTeardownBlock { try FileManager.default.removeItem(at: dir) }
        BearyDiaryAttachmentStore.saveEntryAttachments([item], entryId: entryId, accountId: -1)
        let metaURL = try XCTUnwrap(BearyDiaryAttachmentStore.entryMetaURL(entryId: entryId, accountId: -1))
        try Data("{broken".utf8).write(to: metaURL)
        try Data("{also-broken".utf8).write(to: BearyAuxStoreGuard.lastGoodURL(for: metaURL))
        // 旧口径：meta 损坏回空＋编辑保存空列删整目录字节。
        // 现行：空写入中止，文件与重建列原样保留。
        BearyDiaryAttachmentStore.saveEntryAttachments([], entryId: entryId, accountId: -1)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: dir.appendingPathComponent(item.storedName).path))
        XCTAssertEqual(BearyDiaryAttachmentStore.entryAttachments(entryId: entryId, accountId: -1).count, 1)
    }

    func testAttachmentCommitFailureKeepsRecoveryBytesAndRetryIsIdempotent() throws {
        let entryId = "commit-" + UUID().uuidString
        let name = UUID().uuidString + ".pdf"
        let item = BearyDiaryAttachment(id: UUID().uuidString, fileName: "report.pdf",
                                        storedName: name, size: 4, mimeType: "application/pdf")
        let draft = try XCTUnwrap(BearyDiaryAttachmentStore.draftFileURL(for: item, accountId: -1))
        let dir = try XCTUnwrap(BearyDiaryAttachmentStore.entryDirectory(entryId: entryId, accountId: -1))
        let meta = try XCTUnwrap(BearyDiaryAttachmentStore.entryMetaURL(entryId: entryId, accountId: -1))
        defer {
            try? FileManager.default.removeItem(at: draft)
            try? FileManager.default.removeItem(at: dir)
        }
        try Data("test".utf8).write(to: draft)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("{\"schemaVersion\":999,\"items\":[]}".utf8).write(to: meta)
        XCTAssertFalse(BearyDiaryAttachmentStore.adoptDraftAttachments([item], entryId: entryId, accountId: -1).isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: draft.path))
        try FileManager.default.removeItem(at: meta)
        XCTAssertTrue(BearyDiaryAttachmentStore.adoptDraftAttachments([item], entryId: entryId, accountId: -1).isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: draft.path))
        XCTAssertTrue(BearyDiaryAttachmentStore.adoptDraftAttachments([item], entryId: entryId, accountId: -1).isEmpty)
        XCTAssertEqual(BearyDiaryAttachmentStore.entryAttachments(entryId: entryId, accountId: -1).map(\.id), [item.id])
    }

    func testDeleteAllAttachmentsStillWorksWithGoodMeta() throws {
        let entryId = "delete-all-" + UUID().uuidString
        defer { BearyDiaryAttachmentStore.deleteEntryAttachments(entryId: entryId, accountId: -1) }
        let (dir, item) = try makeEntryDirWithFile(entryId: entryId)
        BearyDiaryAttachmentStore.saveEntryAttachments([item], entryId: entryId, accountId: -1)
        BearyDiaryAttachmentStore.commitEditAttachments(
            current: [], original: [item], entryId: entryId, accountId: -1)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: dir.appendingPathComponent(item.storedName).path))
        XCTAssertTrue(BearyDiaryAttachmentStore.entryAttachments(entryId: entryId, accountId: -1).isEmpty)
    }

    /// 附件同步记录合并：LWW、同毫秒墓碑胜。
    // 超 12 图溢出独立记录：描述符/id 严格对齐才认，
    // 生成只发第 13 张起且本机字节在位的。
    func testOverflowRecordGenerationAndValidation() {
        let hashes = (0..<15).map {
            String(repeating: "a", count: 63) + String($0 % 10)
        }
        let liveHash = String(repeating: "b", count: 64)
        let records = BearyDiaryAttachmentStore.overflowRecords(
            entryId: "entry-1", images: hashes,
            liveVideos: [hashes[12]: liveHash], updatedAt: 1000,
            byteSize: { _ in 42 })
        // 第 13/14/15 张图 + 第 13 张实况 = 4 条，顺序即位置。
        XCTAssertEqual(records.count, 4)
        XCTAssertEqual(records.map { $0.attachmentId }, [
            "ovf-entry-1-i12", "ovf-entry-1-l12",
            "ovf-entry-1-i13", "ovf-entry-1-i14",
        ])
        for record in records {
            XCTAssertTrue(
                BearyDiaryAttachmentStore.isValidSyncRecord(record))
            XCTAssertTrue(
                BearyDiaryAttachmentStore.isOverflowRecord(record))
        }
        let parsed = BearyDiaryAttachmentStore.overflowMedia(
            of: records[1])
        XCTAssertEqual(parsed?.kind, .live)
        XCTAssertEqual(parsed?.index, 12)
        XCTAssertEqual(parsed?.imageKey, hashes[12])
        // 12 张内不生成；本机缺字节不发空壳。
        XCTAssertTrue(BearyDiaryAttachmentStore.overflowRecords(
            entryId: "entry-1", images: Array(hashes.prefix(12)),
            liveVideos: nil, updatedAt: 1000,
            byteSize: { _ in 42 }).isEmpty)
        XCTAssertTrue(BearyDiaryAttachmentStore.overflowRecords(
            entryId: "entry-1", images: hashes,
            liveVideos: nil, updatedAt: 1000,
            byteSize: { _ in nil }).isEmpty)
    }

    func testOverflowRecordRejectsForgedShapes() {
        let hash = String(repeating: "c", count: 64)
        func record(id: String, fileName: String,
                    storedName: String, deleted: Int = 0)
            -> BearyAttachmentSyncRecord {
            BearyAttachmentSyncRecord(
                attachmentId: id, entryId: "entry-1",
                contentHash: hash, fileName: fileName,
                storedName: storedName, size: 42,
                mimeType: "application/octet-stream",
                updatedAt: 1000, deleted: deleted)
        }
        let good = record(
            id: "ovf-entry-1-i12",
            fileName: "beary-overflow-v1:image:12:\(hash)",
            storedName: "overflow-12.bin")
        XCTAssertTrue(BearyDiaryAttachmentStore.isValidSyncRecord(good))
        // id 与描述符位置对不上、storedName 冒充文档附件、
        // 位置落在槽位内、图哈希与内容哈希对不上：一律拒。
        XCTAssertFalse(BearyDiaryAttachmentStore.isValidSyncRecord(
            record(id: "ovf-entry-1-i13",
                   fileName: "beary-overflow-v1:image:12:\(hash)",
                   storedName: "overflow-12.bin")))
        XCTAssertFalse(BearyDiaryAttachmentStore.isValidSyncRecord(
            record(id: "ovf-entry-1-i12",
                   fileName: "beary-overflow-v1:image:12:\(hash)",
                   storedName: UUID().uuidString + ".pdf")))
        XCTAssertFalse(BearyDiaryAttachmentStore.isValidSyncRecord(
            record(id: "ovf-entry-1-i3",
                   fileName: "beary-overflow-v1:image:3:\(hash)",
                   storedName: "overflow-3.bin")))
        var mismatched = good
        mismatched.contentHash = String(repeating: "d", count: 64)
        XCTAssertFalse(
            BearyDiaryAttachmentStore.isValidSyncRecord(mismatched))
        // 墓碑同形状放行（删图传播）。
        var tombstone = good
        tombstone.deleted = 1
        XCTAssertTrue(
            BearyDiaryAttachmentStore.isValidSyncRecord(tombstone))
    }

    func testAttachmentSyncRecordMerge() {
        let live = BearyAttachmentSyncRecord(
            attachmentId: "a1", entryId: "e1", contentHash: "h1",
            fileName: "f.pdf", storedName: "s.pdf", size: 10,
            mimeType: "application/pdf", updatedAt: 100, deleted: 0)
        var tombstone = live
        tombstone.deleted = 1
        XCTAssertEqual(
            BearyAttachmentSyncRecord.merge(local: [live], remote: [tombstone]),
            [tombstone])
        var newer = live
        newer.updatedAt = 200
        XCTAssertEqual(
            BearyAttachmentSyncRecord.merge(local: [tombstone], remote: [newer]),
            [newer])
    }

    /// 同毫秒两活项 tie-break 对称收敛：两边互换
    /// local/remote 选同一胜者，输出按 id 稳定排序。
    func testAttachmentMergeTieBreakConverges() {
        let a = BearyAttachmentSyncRecord(
            attachmentId: "a2", entryId: "e1",
            contentHash: String(repeating: "a", count: 64),
            fileName: "f.pdf", storedName: "s.pdf", size: 10,
            mimeType: "application/pdf", updatedAt: 100, deleted: 0)
        var b = a
        b.contentHash = String(repeating: "b", count: 64)
        var other = a
        other.attachmentId = "a1"
        let ab = BearyAttachmentSyncRecord.merge(
            local: [a, other], remote: [b])
        let ba = BearyAttachmentSyncRecord.merge(
            local: [b], remote: [other, a])
        XCTAssertEqual(ab, ba)
        XCTAssertEqual(ab.map { $0.attachmentId }, ["a1", "a2"])
        XCTAssertEqual(ab.last, b)
    }

    /// 首次接收字节落盘：目标文件不存在也装得上
    /// （replaceItemAt 对不存在目标必失败的回归）。
    func testInstallAttachmentFileToMissingDestination() throws {
        let entryId = "test-install-\(UUID().uuidString)"
        let storedName = UUID().uuidString + ".pdf"
        let source = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "beary-attach-src-\(UUID().uuidString).pdf")
        let bytes = Data("attachment-bytes".utf8)
        try bytes.write(to: source)
        defer {
            try? FileManager.default.removeItem(at: source)
            if let dir = BearyDiaryAttachmentStore.entryDirectory(
                entryId: entryId, accountId: -1) {
                try? FileManager.default.removeItem(at: dir)
            }
        }
        let hash = try XCTUnwrap(
            BearyDiaryAttachmentStore.fileHash(at: source))
        let record = BearyAttachmentSyncRecord(
            attachmentId: "a1", entryId: entryId,
            contentHash: hash, fileName: "f.pdf",
            storedName: storedName, size: Int64(bytes.count),
            mimeType: "application/pdf", updatedAt: 100, deleted: 0)
        XCTAssertTrue(BearyDiaryAttachmentStore.installAttachmentFile(
            from: source, record: record, accountId: -1))
        let installed = try XCTUnwrap(
            BearyDiaryAttachmentStore.attachmentFileURL(
                record, accountId: -1))
        XCTAssertEqual(try Data(contentsOf: installed), bytes)
    }

    /// Remote-declared size is untrusted (R3 audit 01 S-02):
    /// hash-correct bytes with a lying size still count as
    /// present, applyRemote corrects the stored size to the
    /// measured value, and same-timestamp merge does not let
    /// the larger lying size beat the corrected record.
    func testLyingRemoteSizeCorrectedFromBytes() throws {
        let entryId = "test-lying-size-\(UUID().uuidString)"
        let storedName = UUID().uuidString + ".pdf"
        let source = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "beary-attach-src-\(UUID().uuidString).pdf")
        let bytes = Data("attachment-bytes".utf8)
        try bytes.write(to: source)
        defer {
            try? FileManager.default.removeItem(at: source)
            if let dir = BearyDiaryAttachmentStore.entryDirectory(
                entryId: entryId, accountId: -1) {
                try? FileManager.default.removeItem(at: dir)
            }
        }
        let hash = try XCTUnwrap(
            BearyDiaryAttachmentStore.fileHash(at: source))
        var record = BearyAttachmentSyncRecord(
            attachmentId: "a-lying", entryId: entryId,
            contentHash: hash, fileName: "f.pdf",
            storedName: storedName, size: Int64(bytes.count) + 999,
            mimeType: "application/pdf", updatedAt: 100, deleted: 0)
        XCTAssertTrue(BearyDiaryAttachmentStore.installAttachmentFile(
            from: source, record: record, accountId: -1))
        XCTAssertNotNil(BearyDiaryAttachmentStore.attachmentFileURL(
            record, accountId: -1))
        XCTAssertTrue(BearyDiaryAttachmentStore.missingByteRecords(
            [record], accountId: -1).isEmpty)
        let merged = try XCTUnwrap(
            BearyDiaryAttachmentStore.applyRemoteAttachments(
                [record], accountId: -1, excludedEntryIds: []))
        // applyRemote merges the whole local set (persistent
        // tombstones included) sorted by attachmentId, so
        // select this record by id, not by position.
        XCTAssertEqual(
            merged.first { $0.attachmentId == record.attachmentId }?.size,
            Int64(bytes.count))
        let stored = BearyDiaryAttachmentStore.entryAttachments(
            entryId: entryId, accountId: -1)
        XCTAssertEqual(
            stored.first { $0.id == record.attachmentId }?.size,
            bytes.count)
        var corrected = record
        corrected.size = Int64(bytes.count)
        XCTAssertEqual(
            BearyAttachmentSyncRecord.merge(
                local: [corrected], remote: [record]),
            [corrected])
        record.size = 1
        XCTAssertEqual(
            BearyDiaryAttachmentStore.correctingSize(
                record, accountId: -1).size,
            Int64(bytes.count))
    }

    /// 删除旧附件（meta 无哈希）墓碑带实算哈希：删文件
    /// 前 seededItem 补齐，对端才能按哈希删字节。
    func testDeleteLegacyAttachmentTombstoneCarriesHash() throws {
        let entryId = "test-tombstone-\(UUID().uuidString)"
        let attachmentId = "att-\(UUID().uuidString)"
        let storedName = UUID().uuidString + ".pdf"
        let dir = try XCTUnwrap(BearyDiaryAttachmentStore
            .entryDirectory(entryId: entryId, accountId: -1))
        try FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let bytes = Data("legacy-attachment".utf8)
        try bytes.write(to: dir.appendingPathComponent(storedName))
        // 旧 meta：无 contentHash/updatedAt。
        let meta = "[{\"id\":\"\(attachmentId)\",\"fileName\":\"f.pdf\",\"storedName\":\"\(storedName)\",\"size\":\(bytes.count)}]"
        try Data(meta.utf8).write(
            to: dir.appendingPathComponent("meta.json"))
        let expected = try XCTUnwrap(BearyDiaryAttachmentStore
            .fileHash(at: dir.appendingPathComponent(storedName)))
        BearyDiaryAttachmentStore.deleteEntryAttachments(
            entryId: entryId, accountId: -1)
        let tombstone = BearyDiaryAttachmentStore
            .attachmentTombstones()
            .first { $0.attachmentId == attachmentId }
        XCTAssertEqual(tombstone?.deleted, 1)
        XCTAssertEqual(tombstone?.contentHash, expected)
    }

    /// 并发记墓碑不互相覆盖：读-改-写同一把锁。
    func testConcurrentTombstonesAllRecorded() {
        let prefix = "att-concurrent-\(UUID().uuidString)-"
        DispatchQueue.concurrentPerform(iterations: 32) { index in
            BearyDiaryAttachmentStore.recordAttachmentTombstone(
                BearyDiaryAttachment(
                    id: prefix + String(index), fileName: "f.pdf",
                    storedName: "s.pdf", size: 1,
                    mimeType: "application/pdf",
                    contentHash: String(repeating: "a", count: 64),
                    updatedAt: 100),
                entryId: "e-concurrent")
        }
        let recorded = Set(BearyDiaryAttachmentStore
            .attachmentTombstones()
            .map { $0.attachmentId }
            .filter { $0.hasPrefix(prefix) })
        XCTAssertEqual(recorded.count, 32)
    }

    /// 旧 meta（无哈希/时间）解码兼容，播种字段可选。
    func testLegacyMetaDecodesWithoutSyncFields() throws {
        let json = """
        [{"id":"a1","fileName":"f.pdf","storedName":"s.pdf","size":10}]
        """
        let items = try JSONDecoder().decode(
            [BearyDiaryAttachment].self, from: Data(json.utf8))
        XCTAssertEqual(items.count, 1)
        XCTAssertNil(items[0].contentHash)
        XCTAssertNil(items[0].updatedAt)
    }

}

