import XCTest
import AVFoundation
import Foundation
import CloudKit

// 草稿同步 v1 单测：只测纯函数（payload 编解码、合并）与 applySyncedDrafts 落盘；
// 不发网络（BearyAPI 不进断言）。落盘用测试专用账号 987654，只读写测试运行器
// 自己沙箱的 Application Support，用完即删（见 BearyCoreTests.swift 节首说明）。
final class BearyDraftSyncTests: XCTestCase {
    func testLivePairAdmissionRollsBackOnlyUnadoptedStillOnVideoFailure() {
        var writes: [String] = []
        var deleted: [String] = []
        let failed = BearyDraftImageStore.commitLivePair(saveStill: {
            writes.append("still"); return "fixture.jpg"
        }, saveVideo: { still in
            XCTAssertEqual(still, "fixture.jpg"); writes.append("video"); return nil
        }, discard: { deleted.append($0) })
        XCTAssertNil(failed)
        XCTAssertEqual(writes, ["still", "video"])
        XCTAssertEqual(deleted, ["fixture.jpg"])
        let noStill = BearyDraftImageStore.commitLivePair(saveStill: { nil }, saveVideo: { _ in
            XCTFail("MOV cannot be written without a still"); return nil
        }, discard: { _ in XCTFail("No file to discard") })
        XCTAssertNil(noStill)
        let good = BearyDraftImageStore.commitLivePair(saveStill: { "another.jpg" },
            saveVideo: { still in XCTAssertEqual(still, "another.jpg"); return "another.mov" },
            discard: { _ in XCTFail("Verified pair should not be discarded") })
        XCTAssertEqual(good?.still, "another.jpg")
        XCTAssertEqual(good?.video, "another.mov")
    }

    func testMaterializedPendingImageMatchedByLocalProjectionAndOccurrence() {
        let hash = String(repeating: "a", count: 64)
        let videoHash = String(repeating: "b", count: 64)
        let a = BearyDraftImageItem(localFile: "a.jpg", serverKey: nil, state: .pending)
        let b = BearyDraftImageItem(localFile: "b.jpg", serverKey: nil, state: .pending)
        let c = BearyDraftImageItem(localFile: "c.jpg", serverKey: nil, state: .pending,
                                   liveVideoFile: "c.mov")
        let local = makeDraft(id: "same-draft", content: "local", updatedAt: 10, images: [a,b,c])
        var projection = local
        projection.images[0].serverKey = hash
        projection.images[1].serverKey = hash
        projection.images[2].serverKey = hash
        projection.images[2].liveVideoKey = videoHash
        let remoteImage = BearyDraftImageItem(localFile: nil, serverKey: hash, state: .uploaded)
        let remote = makeDraft(id: "same-draft", content: "remote", updatedAt: 20, images: [remoteImage,remoteImage])
        let result = BearyDraftSync.mergedDraft(remote: remote, local: local, materializedLocal: projection)
        XCTAssertEqual(result.images.count, 3)
        XCTAssertEqual(result.images.compactMap(\.localFile), ["a.jpg", "b.jpg", "c.jpg"])
        XCTAssertEqual(result.images[0].serverKey, hash)
        XCTAssertEqual(result.images[1].serverKey, hash)
        XCTAssertNil(result.images[2].serverKey)
        let outcome = BearyDraftSync.merge(records: [makeRecord(for: remote)], localDrafts: [local],
                                           materializedLocalRecords: [makeRecord(for: projection)])
        XCTAssertEqual(outcome.upserts.count, 1)
        XCTAssertEqual(outcome.upserts.first?.images.count, 3)
        let withoutProof = BearyDraftSync.mergedDraft(remote: remote, local: local)
        XCTAssertEqual(withoutProof.images.count, 5)
        projection.updatedAt = 9
        XCTAssertEqual(BearyDraftSync.mergedDraft(remote: remote, local: local, materializedLocal: projection).images.count, 5)
    }

    func testOriginalDraftSyncNeverSubstitutesSmallerPreview() {
        let originalHash = String(repeating: "a", count: 64)
        let previewHash = String(repeating: "b", count: 64)
        var image = BearyDraftImageItem(localFile: "fixture.jpg", serverKey: nil,
            state: .pending, uploadMode: "original", originalFile: "fixture.orig")
        var previewCalls = 0
        var originalCalls = 0
        let preview: (String) -> String? = { name in
            XCTAssertEqual(name, "fixture.jpg")
            previewCalls += 1
            return previewHash
        }
        let original: (String) -> String? = { name in
            XCTAssertEqual(name, "fixture.orig")
            originalCalls += 1
            return originalHash
        }
        XCTAssertEqual(BearyDraftSync.materializedImageKey(image, cachePreview: preview, cacheOriginal: original), originalHash)
        XCTAssertNil(BearyDraftSync.materializedImageKey(image, cachePreview: preview, cacheOriginal: { _ in nil }))
        image.originalFile = nil
        XCTAssertNil(BearyDraftSync.materializedImageKey(image, cachePreview: preview, cacheOriginal: original))
        XCTAssertEqual(previewCalls, 0)
        XCTAssertEqual(originalCalls, 1)
        image.originalFile = "fixture.orig"
        image.uploadMode = nil
        XCTAssertNil(BearyDraftSync.materializedImageKey(image, cachePreview: preview, cacheOriginal: original))
        image.uploadMode = "compressed"
        XCTAssertEqual(BearyDraftSync.materializedImageKey(image, cachePreview: preview, cacheOriginal: original), previewHash)
        XCTAssertEqual(previewCalls, 1)
    }

    func testLegacySlotRetryUsesIdentityNotMatchingDiaryText() {
        typealias Import = BearyDraftStore.LegacyImport
        let snapshot = Data("synthetic legacy format bytes".utf8)
        let v1 = BearyDraftStore.legacySlotIdentity(snapshot, format: "v1")
        let v2 = BearyDraftStore.legacySlotIdentity(snapshot, format: "v2")
        XCTAssertNotEqual(v1, v2)
        XCTAssertNotNil(UUID(uuidString: v1))
        XCTAssertEqual(v1, BearyDraftStore.legacySlotIdentity(snapshot, format: "v1"))
        let first = BearyDraft(draftId: v1, content: "same", images: [], clientReq: "nfixtureV1",
            updatedAt: 1, quoteImages: [], quoteDeleted: false)
        var unrelated = first
        unrelated.draftId = UUID().uuidString
        unrelated.clientReq = "notherDiary"
        XCTAssertFalse(Import.provesV1(first, in: [unrelated]))
        XCTAssertFalse(Import.provesV1(first, in: []))
        XCTAssertTrue(Import.provesV1(first, in: [first, unrelated]))
        var olderV2 = first
        olderV2.draftId = v2
        olderV2.clientReq = "nfixtureV2"
        var installed = olderV2
        installed.draftId = UUID().uuidString // previous releases generated random IDs
        XCTAssertTrue(Import.provesV2(olderV2, in: [installed, unrelated]))
        installed.content = "different at same time"
        XCTAssertFalse(Import.provesV2(olderV2, in: [installed]))
        installed.updatedAt = 2
        XCTAssertTrue(Import.provesV2(olderV2, in: [installed]))
        XCTAssertFalse(Import.provesV2(olderV2, in: [unrelated]))
    }

    func testStickerGestureReflow() {
        var flow = StampReflow()
        flow.suspended = true
        for _ in 0..<120 { // simultaneous pan, pinch and rotation
            XCTAssertFalse(flow.take(ready: true))
        }
        flow.suspended = false
        XCTAssertFalse(flow.take(ready: true)) // plain cancel
        let stale = flow.enqueue()
        flow.suspended = true
        for _ in 0..<3 { // queued text, late image, refreshAttachmentRow
            flow.pending = true
            XCTAssertFalse(flow.take(ready: true))
        }
        flow.suspended = false
        XCTAssertFalse(flow.take(ready: false)) // marked text
        XCTAssertTrue(flow.take(ready: true))
        XCTAssertNotEqual(flow.ticket, stale)
        XCTAssertFalse(flow.take(ready: true))
        flow.suspended = true
        flow.pending = true // late image followed by cancellation
        XCTAssertNil(flow.enqueue())
        flow.suspended = false
        XCTAssertTrue(flow.take(ready: true))
        XCTAssertFalse(flow.take(ready: true))
    }

    private let testAccountId = 987654

    func testQueuedDraftClearAdmissionRejectsOldSaveAndDeleteButAllowsNewLocalWrite() {
        let key = BearyLocalClearDurableState.inflightKey
        let prior = UserDefaults.standard.object(forKey: key)
        defer {
            BearyLocalClearDurableState.markCompleted()
            if let prior { UserDefaults.standard.set(prior, forKey: key) }
        }
        BearyLocalClearDurableState.markCompleted()
        let oldSave = BearyLocalClearDurableState.captureLocalMutation()
        let oldDelete = BearyLocalClearDurableState.captureLocalMutation()
        XCTAssertNotNil(oldSave)
        XCTAssertNotNil(oldDelete)
        var rows = ["same-id": "old"]
        BearyLocalClearDurableState.markUnresolved()
        let during = BearyLocalClearDurableState.captureLocalMutation()
        XCTAssertNil(during)
        // The fixture models the actual clear boundary; no real store data
        // is created, read, or deleted by this test.
        rows.removeAll()
        BearyLocalClearDurableState.markFailed()
        XCTAssertTrue(BearyLocalClearDurableState.hasUnresolved)
        let fresh = BearyLocalClearDurableState.captureLocalMutation()
        XCTAssertNotNil(fresh)
        XCTAssertTrue(BearyDraftStore.performAdmittedAsyncMutation(ticket: fresh) {
            rows["same-id"] = "new"
            return true
        })
        XCTAssertFalse(BearyDraftStore.performAdmittedAsyncMutation(ticket: oldSave) {
            rows["same-id"] = "old"
            return true
        })
        XCTAssertFalse(BearyDraftStore.performAdmittedAsyncMutation(ticket: oldDelete) {
            rows.removeValue(forKey: "same-id")
            return true
        })
        XCTAssertFalse(BearyDraftStore.performAdmittedAsyncMutation(ticket: during) {
            XCTFail("A during-clear ticket must never become current")
            return true
        })
        XCTAssertEqual(rows, ["same-id": "new"])
        let completedThenCleared = BearyLocalClearDurableState.captureLocalMutation()
        XCTAssertFalse(BearyDraftStore.performAdmittedAsyncMutation(ticket: completedThenCleared) {
            // A clear starting after admission invalidates the success
            // receipt. In production its draft phase drains this write lock.
            BearyLocalClearDurableState.markUnresolved()
            return true
        })
        BearyLocalClearDurableState.markCompleted()
        XCTAssertFalse(BearyLocalClearDurableState.acceptsLocalMutation(completedThenCleared))
        XCTAssertTrue(BearyLocalClearDurableState.acceptsLocalMutation(BearyLocalClearDurableState.captureLocalMutation()))
    }

    func testShortLocalClaimDrainsBeforeClearAndRetiresOriginalTicket() {
        let key = BearyLocalClearDurableState.inflightKey
        let prior = UserDefaults.standard.object(forKey: key)
        BearyLocalClearDurableState.markCompleted()
        let claimEntered = DispatchSemaphore(value: 0)
        let releaseClaim = DispatchSemaphore(value: 0)
        let claimFinished = DispatchSemaphore(value: 0)
        let drainStarted = DispatchSemaphore(value: 0)
        let drainFinished = DispatchSemaphore(value: 0)
        let workers = DispatchGroup()
        defer {
            releaseClaim.signal()
            XCTAssertTrue(workers.wait(timeout: .now() + 5) == .success)
            BearyLocalClearDurableState.markCompleted()
            if let prior { UserDefaults.standard.set(prior, forKey: key) }
        }
        guard let old = BearyLocalClearDurableState.captureLocalMutation() else {
            XCTFail("Expected original local admission")
            return
        }
        // Pure synthetic work. No directory or diary accesses, no real clear.
        DispatchQueue.global().async(group: workers) {
            _ = BearyLocalClearDurableState.withLocalMutation(old) {
                claimEntered.signal()
                // The defer above always releases this isolated worker.
                releaseClaim.wait()
                return true
            }
            claimFinished.signal()
        }
        guard claimEntered.wait(timeout: .now() + 5) == .success else {
            XCTFail("The short claim did not enter")
            return
        }
        BearyLocalClearDurableState.markUnresolved()
        XCTAssertFalse(BearyLocalClearDurableState.acceptsLocalMutation(old))
        XCTAssertNil(BearyLocalClearDurableState.captureLocalMutation())
        XCTAssertNil(BearyLocalClearDurableState.withLocalMutation(old) {
            XCTFail("Retired ticket admitted new work")
            return true
        })
        DispatchQueue.global().async(group: workers) {
            drainStarted.signal()
            BearyLocalClearDurableState.drainAdmittedLocalMutations()
            drainFinished.signal()
        }
        XCTAssertTrue(drainStarted.wait(timeout: .now() + 5) == .success)
        XCTAssertTrue(drainFinished.wait(timeout: .now() + .milliseconds(50)) == .timedOut)
        releaseClaim.signal()
        XCTAssertTrue(claimFinished.wait(timeout: .now() + 5) == .success)
        XCTAssertTrue(drainFinished.wait(timeout: .now() + 5) == .success)
        BearyLocalClearDurableState.markFailed()
        XCTAssertTrue(BearyLocalClearDurableState.hasUnresolved)
        XCTAssertNil(BearyLocalClearDurableState.withLocalMutation(old) { true })
        XCTAssertEqual(BearyLocalClearDurableState.withLocalMutation(
            BearyLocalClearDurableState.captureLocalMutation()) { true }, true)
    }

    private func deletionFixture(_ id: String, _ stamp: Int64, _ deleted: Int) -> BearyDraftSyncRecord {
        BearyDraftSyncRecord(draftId: id, title: nil, content: "", payload: "{}",
                             updatedAt: stamp, deleted: deleted)
    }

    func testQuarantinedLocalEchoCannotSettlePendingDeletion() {
        let tombstone = deletionFixture("fixture", 20, 1)
        XCTAssertTrue(BearyDraftDeletionSettlement.confirmedDeletionIDs(
            receipt: .unproven([tombstone]), pending: ["fixture": 20],
            persistedAbsent: ["fixture"], persistedLive: []).isEmpty)
        let mismatch = BearyDraftExchangeReceipt(records: [tombstone],
            confirmedRemoteRecords: [deletionFixture("fixture", 19, 1)])
        XCTAssertTrue(BearyDraftDeletionSettlement.confirmedDeletionIDs(
            receipt: mismatch, pending: ["fixture": 20], persistedAbsent: ["fixture"], persistedLive: []).isEmpty)
    }

    func testRealReceiptRequiresCurrentStampAndPersistedLocalResult() {
        let tombstone = deletionFixture("fixture", 20, 1)
        let proof = BearyDraftExchangeReceipt(records: [tombstone], confirmedRemoteRecords: [tombstone])
        XCTAssertEqual(BearyDraftDeletionSettlement.confirmedDeletionIDs(
            receipt: proof, pending: ["fixture": 20], persistedAbsent: ["fixture"], persistedLive: []), ["fixture"])
        XCTAssertTrue(BearyDraftDeletionSettlement.confirmedDeletionIDs(
            receipt: proof, pending: ["fixture": 21], persistedAbsent: ["fixture"], persistedLive: []).isEmpty)
        XCTAssertTrue(BearyDraftDeletionSettlement.confirmedDeletionIDs(
            receipt: proof, pending: ["fixture": 20], persistedAbsent: [], persistedLive: []).isEmpty)
        let duplicate = BearyDraftExchangeReceipt(records: [tombstone, tombstone], confirmedRemoteRecords: [tombstone])
        XCTAssertTrue(BearyDraftDeletionSettlement.confirmedDeletionIDs(
            receipt: duplicate, pending: ["fixture": 20], persistedAbsent: ["fixture"], persistedLive: []).isEmpty)
    }

    func testOldAndEqualLiveNeverRevivePendingDeletion() {
        let older = deletionFixture("a", 9, 0)
        let equal = deletionFixture("b", 10, 0)
        let newer = deletionFixture("c", 11, 0)
        let pending = ["a": Int64(10), "b": Int64(10), "c": Int64(10)]
        XCTAssertEqual(BearyDraftDeletionSettlement.recordsForApply([older, equal, newer], pending: pending), [newer])
        let proof = BearyDraftExchangeReceipt(records: [newer], confirmedRemoteRecords: [newer])
        XCTAssertTrue(BearyDraftDeletionSettlement.confirmedDeletionIDs(
            receipt: proof, pending: pending, persistedAbsent: [], persistedLive: []).isEmpty)
        XCTAssertEqual(BearyDraftDeletionSettlement.confirmedDeletionIDs(
            receipt: proof, pending: pending, persistedAbsent: [], persistedLive: ["c"]), ["c"])
    }

    /// 不访问任何文件：真实清除失效口径必须递增版本，撤掉旧损坏诊断。
    func testLocalClearInvalidatesDraftVersionAndDiagnosisWithoutDisk() {
        BearyDraftStore.writeLock.lock()
        defer { BearyDraftStore.writeLock.unlock() }
        let before = BearyDraftStore.currentCommittedVersion()
        BearyDraftStore.lastLoadError = .legacyCorrupt(backupURL: nil)
        BearyDraftStore.lastEditCheckpointError = .corrupt(backupURL: nil, accountId: nil,
                                                           fileURL: URL(fileURLWithPath: "/synthetic/checkpoint"),
                                                           entryId: "synthetic")
        BearyDraftStore.invalidateDraftClearStateUnderWriteLock()
        XCTAssertGreaterThan(BearyDraftStore.currentCommittedVersion(), before)
        XCTAssertNil(BearyDraftStore.lastLoadError)
        XCTAssertNil(BearyDraftStore.lastPartialRecovery)
        XCTAssertNil(BearyDraftStore.lastEditCheckpointError)
    }

    /// Uses only a UUID temporary fixture; the production read/backup core is shared.
    func testCheckpointReadAcrossClearDoesNotCreateBackupOrDiagnosis() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("beary-checkpoint-fixture-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("synthetic.json")
        try Data("invalid synthetic checkpoint".utf8).write(to: url)
        let admission = BearyDraftStore.currentCheckpointClearAdmission()
        let started = expectation(description: "queued read")
        let finished = expectation(description: "stale read rejected")
        BearyDraftStore.writeLock.lock()
        DispatchQueue.global().async {
            started.fulfill()
            let result = BearyDraftStore.readEditCheckpointAtURL(url, entryId: "synthetic",
                accountId: nil, admission: admission)
            if case .superseded = result {} else { XCTFail("old read must not reach backup") }
            finished.fulfill()
        }
        wait(for: [started], timeout: 3)
        BearyDraftStore.invalidateDraftClearStateUnderWriteLock()
        BearyDraftStore.writeLock.unlock()
        wait(for: [finished], timeout: 3)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["synthetic.json"])
        XCTAssertNil(BearyDraftStore.lastEditCheckpointError)
    }

    func testCheckpointReceiptRejectsReplacedBytesAndClearWithTempFixture() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("beary-checkpoint-receipt-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("synthetic.json")
        try Data("first invalid synthetic checkpoint".utf8).write(to: url)
        let admission = BearyDraftStore.currentCheckpointClearAdmission()
        let result = BearyDraftStore.readEditCheckpointAtURL(url, entryId: "synthetic",
            accountId: nil, admission: admission)
        guard case .damaged(let error, let receipt) = result else { return XCTFail("expected actual corrupt fixture result") }
        XCTAssertEqual(error.entryId, "synthetic")
        XCTAssertTrue(BearyDraftStore.isReadCheckpointReceiptCurrent(receipt, at: url))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).count, 2)
        try Data("new invalid synthetic checkpoint".utf8).write(to: url)
        XCTAssertFalse(BearyDraftStore.isReadCheckpointReceiptCurrent(receipt, at: url))
        BearyDraftStore.writeLock.lock()
        BearyDraftStore.invalidateDraftClearStateUnderWriteLock()
        BearyDraftStore.writeLock.unlock()
        let stale = BearyDraftStore.readEditCheckpointAtURL(url, entryId: "synthetic",
            accountId: nil, admission: admission)
        if case .superseded = stale {} else { XCTFail("clear admission must be checked before any backup") }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).count, 2)
        XCTAssertNil(BearyDraftStore.lastEditCheckpointError)
    }

    func testSongPlaybackActionAndLateTerminalRequests() {
        let a = BearySong(id: "a", title: "A", artist: "Example", artworkURL: nil,
                          previewURL: "https://example.invalid/preview-a", appleMusicURL: nil)
        let b = BearySong(id: "b", title: "B", artist: "Example", artworkURL: nil,
                          previewURL: "https://example.invalid/preview-b", appleMusicURL: nil)
        let external = BearySong(id: "c", title: "C", artist: "Example", artworkURL: nil,
                                 previewURL: nil, appleMusicURL: "https://example.invalid/external")
        let unavailable = BearySong(id: "d", title: "D", artist: "Example", artworkURL: nil,
                                    previewURL: nil, appleMusicURL: nil)
        var state = BearySongPlaybackState()
        XCTAssertEqual(state.action(for: a), .play)
        XCTAssertEqual(state.action(for: external), .openExternal)
        XCTAssertEqual(state.action(for: unavailable), .unavailable)
        let first = state.begin(songID: a.id)
        XCTAssertEqual(state.action(for: a), .pause)
        XCTAssertEqual(state.action(for: b), .play)
        XCTAssertEqual(state.action(for: external), .openExternal)
        let second = state.begin(songID: b.id)
        XCTAssertFalse(state.finish(first))
        XCTAssertEqual(state.action(for: b), .pause)
        let third = state.begin(songID: a.id)
        XCTAssertFalse(state.finish(first)) // same song, but an older request
        XCTAssertFalse(state.finish(second))
        XCTAssertEqual(state.action(for: a), .pause)
        XCTAssertTrue(state.finish(third)) // either current end, failure, or stop
        XCTAssertFalse(state.finish(third))
        XCTAssertEqual(state.action(for: a), .play)
    }

    func testEditorSongPreviewIntentRequiresExactOwnerAndSongAndHonestProgress() {
        let owner = UUID()
        let song = BearySong(id: "a", title: "A", artist: "Example", artworkURL: nil,
                             previewURL: "https://example.invalid/preview-a", appleMusicURL: nil)
        let changed = BearySong(id: "a", title: "A", artist: "Example", artworkURL: nil,
                                previewURL: "https://example.invalid/changed", appleMusicURL: nil)
        var intent = BearySongEditorPreviewIntent(owner: owner, song: song)
        XCTAssertFalse(intent.paused)
        XCTAssertFalse(intent.togglePause(owner: UUID(), song: song))
        XCTAssertFalse(intent.togglePause(owner: owner, song: changed))
        XCTAssertTrue(intent.togglePause(owner: owner, song: song))
        XCTAssertTrue(intent.paused)
        XCTAssertTrue(intent.togglePause(owner: owner, song: song))
        XCTAssertFalse(intent.paused)
        XCTAssertEqual(BearySongEditorPreviewIntent.fraction(elapsed: 4, duration: 10), 0.4)
        XCTAssertEqual(BearySongEditorPreviewIntent.fraction(elapsed: 11, duration: 10), 1)
        for duration in [0.0, -1.0, .infinity, .nan] {
            XCTAssertNil(BearySongEditorPreviewIntent.fraction(elapsed: 4, duration: duration))
        }
        XCTAssertNil(BearySongEditorPreviewIntent.fraction(elapsed: .nan, duration: 10))
        XCTAssertNil(BearySongEditorPreviewIntent.fraction(elapsed: -1, duration: 10))
    }

    func testEditorDocumentGenerationRejectsLateWorkEvenWhenReopeningSameDraft() {
        var identity = BearyDraftDocumentIdentity()
        let initial = identity.generation
        identity.replace() // open A
        let a = identity.generation
        XCTAssertFalse(identity.matches(initial))
        XCTAssertTrue(identity.matches(a))
        identity.replace() // switch B
        let b = identity.generation
        XCTAssertFalse(identity.matches(a))
        XCTAssertTrue(identity.matches(b))
        identity.replace() // reopen A
        XCTAssertFalse(identity.matches(a))
        XCTAssertFalse(identity.matches(b))
        XCTAssertTrue(identity.matches(identity.generation))
    }

    func testLocalSongSidecarFollowsDraftIdentityNotMostRecentSelection() throws {
        let suite = "beary.test.draftSong.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let a = BearySong(id: "a", title: "A", artist: "A", artworkURL: nil, previewURL: nil, appleMusicURL: nil)
        let b = BearySong(id: "b", title: "B", artist: "B", artworkURL: nil, previewURL: nil, appleMusicURL: nil)
        BearyDraftSongStore.set(a, draftId: "draft-A", defaults: defaults)
        XCTAssertNil(BearyDraftSongStore.song(draftId: "draft-B", defaults: defaults))
        BearyDraftSongStore.set(b, draftId: "draft-B", defaults: defaults)
        XCTAssertEqual(BearyDraftSongStore.song(draftId: "draft-A", defaults: defaults), a)
        XCTAssertEqual(BearyDraftSongStore.song(draftId: "draft-B", defaults: defaults), b)
        BearyDraftSongStore.set(nil, draftId: "draft-B", defaults: defaults)
        XCTAssertNil(BearyDraftSongStore.song(draftId: "draft-B", defaults: defaults))
        XCTAssertEqual(BearyDraftSongStore.song(draftId: "draft-A", defaults: defaults), a)
    }

    func testEditSongLegacyCheckpointExplicitRemovalAndMissingVersion() throws {
        let song = BearySong(id: "fixture", title: "Fixture", artist: "Example", artworkURL: nil,
                             previewURL: nil, appleMusicURL: nil)
        var checkpoint = BearyDraftStore.BearyEditCheckpoint(entryId: "fixture", accountId: -1,
            content: "Example", title: nil, weather: nil, temperature: nil,
            locationName: nil, locationDistrict: nil, locationLatitude: nil,
            locationLongitude: nil, images: [], updatedAt: 1)
        let legacy = try JSONDecoder().decode(BearyDraftStore.BearyEditCheckpoint.self,
            from: JSONEncoder().encode(checkpoint))
        XCTAssertNil(legacy.songIntent)
        let version = BearySongVersion(epoch: "legacy-v1", revision: 0)
        let removal = BearyEditSongIntent(original: song, desired: nil, expectedVersion: version)
        checkpoint.songIntent = removal
        let recovered = try JSONDecoder().decode(BearyDraftStore.BearyEditCheckpoint.self,
            from: JSONEncoder().encode(checkpoint))
        XCTAssertEqual(recovered.songIntent, removal)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(removal)) as? [String: Any])
        XCTAssertTrue(json["desired"] is NSNull)
        XCTAssertNotNil(json["original"])
        XCTAssertNotNil(json["expectedVersion"])
        XCTAssertNotNil(json["mutationID"])
        var missing = json
        for key in ["original", "desired", "expectedVersion", "mutationID"] {
            missing = json
            missing.removeValue(forKey: key)
            XCTAssertThrowsError(try JSONDecoder().decode(BearyEditSongIntent.self,
                from: JSONSerialization.data(withJSONObject: missing)))
        }
        XCTAssertTrue(removal.admits(BearySongReceipt(song: song, version: version, operationID: nil)))
        XCTAssertFalse(removal.admits(BearySongReceipt(song: nil, version: version, operationID: nil)))
    }

    func testPublishedSongRevisionRejectsABAAndOtherOperationEvenWhenEqual() throws {
        let suite = "beary.test.editSong.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func song(_ id: String) -> BearySong {
            BearySong(id: id, title: id, artist: "Example", artworkURL: nil, previewURL: nil, appleMusicURL: nil)
        }
        let old = song("A"), next = song("B"), other = song("C")
        defaults.set(try JSONEncoder().encode(["entry-A": old, "entry-B": other]), forKey: "beary.song.byEntry.v1")
        let first = try XCTUnwrap(BearyPublishedSongStore.read(entryID: "entry-A", defaults: defaults))
        XCTAssertEqual(first.version.revision, 0)
        let stale = BearyEditSongIntent(original: old, desired: next, expectedVersion: first.version)
        let away = BearyEditSongIntent(original: old, desired: other, expectedVersion: first.version)
        let moved = try XCTUnwrap(BearyPublishedSongStore.commit(away, entryID: "entry-A", defaults: defaults))
        let back = BearyEditSongIntent(original: other, desired: old, expectedVersion: moved.version)
        let restored = try XCTUnwrap(BearyPublishedSongStore.commit(back, entryID: "entry-A", defaults: defaults))
        XCTAssertGreaterThan(restored.version.revision, moved.version.revision)
        XCTAssertFalse(BearyPublishedSongStore.canCommit(stale, entryID: "entry-A", defaults: defaults))
        XCTAssertNil(BearyPublishedSongStore.commit(stale, entryID: "entry-A", defaults: defaults))
        let fresh = BearyEditSongIntent(original: old, desired: next, expectedVersion: restored.version)
        let done = try XCTUnwrap(BearyPublishedSongStore.commit(fresh, entryID: "entry-A", defaults: defaults))
        XCTAssertEqual(BearyPublishedSongStore.commit(fresh, entryID: "entry-A", defaults: defaults), done)
        XCTAssertNil(BearyPublishedSongStore.commit(stale, entryID: "entry-A", defaults: defaults))
        let delete = BearyEditSongIntent(original: next, desired: nil, expectedVersion: done.version)
        let gone = try XCTUnwrap(BearyPublishedSongStore.commit(delete, entryID: "entry-A", defaults: defaults))
        XCTAssertNil(gone.song)
        XCTAssertEqual(BearyPublishedSongStore.commit(delete, entryID: "entry-A", defaults: defaults), gone)
        XCTAssertEqual(BearyPublishedSongStore.read(entryID: "entry-B", defaults: defaults)?.song, other)
        // Valid or malformed rollback projection cannot replace v2.
        defaults.set(try JSONEncoder().encode(["entry-A": old]), forKey: "beary.song.byEntry.v1")
        XCTAssertEqual(BearyPublishedSongStore.read(entryID: "entry-A", defaults: defaults), gone)
        let corrupt = Data([0, 1, 2])
        defaults.set(corrupt, forKey: "beary.song.byEntry.v2")
        XCTAssertNil(BearyPublishedSongStore.read(entryID: "entry-A", defaults: defaults))
        XCTAssertNil(BearyPublishedSongStore.commit(delete, entryID: "entry-A", defaults: defaults))
        XCTAssertEqual(defaults.data(forKey: "beary.song.byEntry.v2"), corrupt)
    }

    func testLegacyPublicationWriterAdvancesRevisionAndClearEpoch() throws {
        let suite = "beary.test.songPublication.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let song = BearySong(id: "x", title: "X", artist: "Example", artworkURL: nil,
                            previewURL: nil, appleMusicURL: nil)
        let other = BearySong(id: "y", title: "Y", artist: "Example", artworkURL: nil,
                             previewURL: nil, appleMusicURL: nil)
        // Old publication callback still assigns the selected song, but its
        // write is versioned exactly like all local edit writes.
        XCTAssertTrue(BearyPublishedSongStore.setPublished(song, entryID: "entry", defaults: defaults))
        let published = try XCTUnwrap(BearyPublishedSongStore.read(entryID: "entry", defaults: defaults))
        let staleEdit = BearyEditSongIntent(original: song, desired: other, expectedVersion: published.version)
        XCTAssertTrue(BearyPublishedSongStore.setPublished(song, entryID: "entry", defaults: defaults))
        let newer = try XCTUnwrap(BearyPublishedSongStore.read(entryID: "entry", defaults: defaults))
        XCTAssertGreaterThan(newer.version.revision, published.version.revision)
        XCTAssertNil(BearyPublishedSongStore.commit(staleEdit, entryID: "entry", defaults: defaults))
        XCTAssertTrue(BearyPublishedSongStore.setPublished(other, entryID: "entry", defaults: defaults))
        XCTAssertEqual(BearyPublishedSongStore.read(entryID: "entry", defaults: defaults)?.song, other)
        // Clear admission is checked even within the store lock.
        XCTAssertFalse(BearyPublishedSongStore.setPublished(song, entryID: "entry", defaults: defaults,
            isCurrent: { false }))
        XCTAssertEqual(BearyPublishedSongStore.read(entryID: "entry", defaults: defaults)?.song, other)
        let beforeClear = try XCTUnwrap(BearyPublishedSongStore.read(entryID: "entry", defaults: defaults))
        XCTAssertTrue(BearyDraftSongStore.set(song, draftId: "draft", defaults: defaults))
        defaults.set("keep", forKey: "beary.song.recent.v1")
        XCTAssertTrue(BearyPublishedSongStore.clearDiarySongs(defaults: defaults))
        XCTAssertTrue(BearyDraftSongStore.clearDiarySongs(defaults: defaults))
        XCTAssertNil(BearyDraftSongStore.song(draftId: "draft", defaults: defaults))
        XCTAssertEqual(defaults.string(forKey: "beary.song.recent.v1"), "keep")
        let afterClear = try XCTUnwrap(BearyPublishedSongStore.read(entryID: "entry", defaults: defaults))
        XCTAssertNotEqual(afterClear.version.epoch, beforeClear.version.epoch)
        XCTAssertNil(BearyPublishedSongStore.commit(
            BearyEditSongIntent(original: other, desired: song, expectedVersion: beforeClear.version),
            entryID: "entry", defaults: defaults))
        XCTAssertFalse(BearyPublishedSongStore.setPublished(song, entryID: "entry", defaults: defaults,
            isCurrent: { false }))
        // A stale v1 projection cannot resurrect songs after an explicit clear.
        defaults.set(try JSONEncoder().encode(["entry": song]), forKey: "beary.song.byEntry.v1")
        XCTAssertNil(BearyPublishedSongStore.read(entryID: "entry", defaults: defaults)?.song)
        // A legitimate new mutation after clear is allowed under a new ticket.
        XCTAssertTrue(BearyPublishedSongStore.setPublished(song, entryID: "new-entry", defaults: defaults))
        XCTAssertEqual(BearyPublishedSongStore.read(entryID: "new-entry", defaults: defaults)?.song, song)
    }

    private func makeDraft(
        id: String,
        content: String,
        updatedAt: TimeInterval,
        title: String? = nil,
        images: [BearyDraftImageItem] = [],
        video: BearyDraftVideoItem? = nil
    ) -> BearyDraft {
        var draft = BearyDraft(
            draftId: id,
            content: content,
            title: title,
            images: images,
            clientReq: "n" + String(repeating: "a", count: 32),
            updatedAt: updatedAt,
            weather: nil,
            recipientId: nil,
            recipientName: nil,
            recipientAvatar: nil,
            quoteId: nil,
            quoteAuthorName: nil,
            quoteAuthorAvatar: nil,
            quoteCreatedAt: nil,
            quoteContent: nil,
            quoteImages: [],
            quoteIsPublic: nil,
            quoteDeleted: false)
        draft.video = video
        return draft
    }

    private func makeRecord(for draft: BearyDraft, deleted: Int = 0) -> BearyDraftSyncRecord {
        let payload = BearyDraftSync.payloadJSON(for: draft) ?? "{}"
        return BearyDraftSyncRecord(
            draftId: draft.draftId,
            title: draft.title,
            content: draft.content,
            payload: payload,
            updatedAt: BearyDraftSync.updatedAtMs(of: draft),
            deleted: deleted)
    }

    // MARK: - payload 编解码

    func testPayloadRoundTripKeepsMetadataDropsLocalFiles() {
        var draft = makeDraft(
            id: "draft-payload-1",
            content: "payload round trip",
            updatedAt: 1000,
            title: "Title",
            images: [
                BearyDraftImageItem(localFile: "local-a.jpg", serverKey: "7/1_ab12cd.jpg", state: .uploaded, liveVideoKey: "7/1_ab12cd_live", liveVideoFile: "local-a.mov", uploadMode: "original", originalFile: "local-a.orig", originalBytes: 1234, originalOversize: false),
                BearyDraftImageItem(localFile: "local-b.jpg", serverKey: nil, state: .pending),
            ])
        draft.weather = "Sunny"
        draft.temperature = 22
        draft.locationName = "Ningbo"
        draft.locationDistrict = "Yinzhou District"
        draft.locationLatitude = 29.86
        draft.locationLongitude = 121.55
        draft.visibilitySegmentIndex = 1
        draft.tags = ["a", "b"]
        draft.tzName = "Asia/Shanghai"
        var video = BearyDraftVideoItem()
        video.serverKey = "7/2_ab12cd.mp4"
        video.posterKey = "7/2_ab12cd.mp4_poster"
        video.duration = 12
        video.width = 720
        video.height = 1280
        video.state = .uploaded
        video.isOriginal = true
        draft.video = video

        let payload = BearyDraftSync.payloadJSON(for: draft)
        XCTAssertNotNil(payload)
        let record = BearyDraftSyncRecord(draftId: draft.draftId, title: draft.title, content: draft.content, payload: payload ?? "{}", updatedAt: BearyDraftSync.updatedAtMs(of: draft), deleted: 0)
        let decoded = BearyDraftSync.draft(from: record)
        XCTAssertNotNil(decoded)
        guard let decoded = decoded else { return }
        XCTAssertEqual(decoded.title, "Title")
        XCTAssertEqual(decoded.content, "payload round trip")
        XCTAssertEqual(decoded.images.count, 2)
        // 已上传图：key 留着，本机文件不进 payload、解回来是 nil。
        XCTAssertEqual(decoded.images[0].serverKey, "7/1_ab12cd.jpg")
        XCTAssertNil(decoded.images[0].localFile)
        XCTAssertEqual(decoded.images[0].liveVideoKey, "7/1_ab12cd_live")
        XCTAssertNil(decoded.images[0].liveVideoFile)
        XCTAssertNil(decoded.images[0].originalFile)
        XCTAssertEqual(decoded.images[0].originalBytes, 1234)
        // 待传图：无 key、态保留。
        XCTAssertNil(decoded.images[1].serverKey)
        XCTAssertNil(decoded.images[1].localFile)
        XCTAssertEqual(decoded.images[1].state, .pending)
        XCTAssertEqual(decoded.video?.serverKey, "7/2_ab12cd.mp4")
        XCTAssertEqual(decoded.video?.posterKey, "7/2_ab12cd.mp4_poster")
        XCTAssertEqual(decoded.video?.duration, 12)
        XCTAssertEqual(decoded.video?.isOriginal, true)
        XCTAssertEqual(decoded.weather, "Sunny")
        XCTAssertEqual(decoded.temperature, 22)
        XCTAssertEqual(decoded.locationName, "Ningbo")
        XCTAssertEqual(decoded.locationDistrict, "Yinzhou District")
        XCTAssertEqual(decoded.locationLatitude, 29.86)
        XCTAssertEqual(decoded.locationLongitude, 121.55)
        XCTAssertEqual(decoded.visibilitySegmentIndex, 1)
        XCTAssertEqual(decoded.tags, ["a", "b"])
        XCTAssertEqual(decoded.tzName, "Asia/Shanghai")
        XCTAssertEqual(decoded.updatedAt, 1000, accuracy: 0.001)
    }

    func testDraftFromBadPayloadReturnsNil() {
        let record = BearyDraftSyncRecord(draftId: "draft-bad-1", title: nil, content: "x", payload: "not-json", updatedAt: 1000, deleted: 0)
        XCTAssertNil(BearyDraftSync.draft(from: record))
    }

    func testRecordDecodesSnakeCase() {
        let json = """
        {"draft_id":"draft-snake-1","title":"t","content":"c","payload":"{}","updated_at":1700000000000,"deleted":0}
        """.data(using: .utf8) ?? Data()
        let record = try? BearyJSON.decoder.decode(BearyDraftSyncRecord.self, from: json)
        XCTAssertNotNil(record)
        XCTAssertEqual(record?.draftId, "draft-snake-1")
        XCTAssertEqual(record?.updatedAt, 1700000000000)
        XCTAssertEqual(record?.deleted, 0)
    }

    // MARK: - 合并

    func testMergeRemoteWinsPreservesLocalFiles() {
        let local = makeDraft(
            id: "draft-merge-1",
            content: "local old",
            updatedAt: 1000,
            images: [BearyDraftImageItem(localFile: "local-a.jpg", serverKey: "7/1_ab12cd.jpg", state: .uploaded)])
        let remoteDraft = makeDraft(
            id: "draft-merge-1",
            content: "remote new",
            updatedAt: 2000,
            title: "Remote Title",
            images: [BearyDraftImageItem(localFile: nil, serverKey: "7/1_ab12cd.jpg", state: .uploaded)])
        let outcome = BearyDraftSync.merge(records: [makeRecord(for: remoteDraft)], localDrafts: [local])
        XCTAssertEqual(outcome.upserts.count, 1)
        XCTAssertTrue(outcome.deletedIds.isEmpty)
        XCTAssertTrue(outcome.forcePushIds.isEmpty)
        let merged = outcome.upserts[0]
        XCTAssertEqual(merged.content, "remote new")
        XCTAssertEqual(merged.title, "Remote Title")
        // 同 key 的本地图项把本机文件带回来。
        XCTAssertEqual(merged.images.count, 1)
        XCTAssertEqual(merged.images[0].serverKey, "7/1_ab12cd.jpg")
        XCTAssertEqual(merged.images[0].localFile, "local-a.jpg")
    }

    func testMergeKeepsLocalPendingImagesDropsUploadedNotInRemote() {
        let local = makeDraft(
            id: "draft-merge-2",
            content: "local old",
            updatedAt: 1000,
            images: [
                BearyDraftImageItem(localFile: "pending.jpg", serverKey: nil, state: .pending),
                BearyDraftImageItem(localFile: "gone.jpg", serverKey: "7/9_ab12cd.jpg", state: .uploaded),
            ])
        let remoteDraft = makeDraft(id: "draft-merge-2", content: "remote new", updatedAt: 2000, images: [])
        let outcome = BearyDraftSync.merge(records: [makeRecord(for: remoteDraft)], localDrafts: [local])
        XCTAssertEqual(outcome.upserts.count, 1)
        let merged = outcome.upserts[0]
        // 待传图（只在本机）留着；已上传但远端没有的图按远端为准、不复活。
        XCTAssertEqual(merged.images.count, 1)
        XCTAssertNil(merged.images[0].serverKey)
        XCTAssertEqual(merged.images[0].localFile, "pending.jpg")
    }

    func testMergeLocalWinsForcePush() {
        let local = makeDraft(id: "draft-merge-3", content: "local new", updatedAt: 3000)
        let remoteDraft = makeDraft(id: "draft-merge-3", content: "remote old", updatedAt: 2000)
        let outcome = BearyDraftSync.merge(records: [makeRecord(for: remoteDraft)], localDrafts: [local])
        XCTAssertTrue(outcome.upserts.isEmpty)
        XCTAssertTrue(outcome.deletedIds.isEmpty)
        XCTAssertEqual(outcome.forcePushIds, ["draft-merge-3"])
    }

    func testResolvedSyncAccountIdSingleBucket() {
        // 单桶存储层恒传本地桶 id，须换成当前登录真号，
        // 否则删除墓碑被 guard 吞掉、同步把远端草稿拉回复活。
        XCTAssertEqual(BearyDraftSync.resolvedSyncAccountId(
            SessionManager.localAccountId, currentUserId: 42), 42)
        XCTAssertEqual(BearyDraftSync.resolvedSyncAccountId(
            nil, currentUserId: 42), 42)
        XCTAssertEqual(BearyDraftSync.resolvedSyncAccountId(
            7, currentUserId: 42), 7)
        XCTAssertNil(BearyDraftSync.resolvedSyncAccountId(
            SessionManager.localAccountId, currentUserId: nil))
    }

    func testMergedPendingDeleteMsKeepsNewer() {
        let merged = BearyDraftSync.mergedPendingDeleteMs(
            ["a": 100, "b": 200], ["b": 150, "c": 300])
        XCTAssertEqual(merged, ["a": 100, "b": 200, "c": 300])
    }

    func testMergeTombstoneDeletesOlderLocal() {
        let local = makeDraft(id: "draft-merge-4", content: "local old", updatedAt: 1000)
        let record = makeRecord(for: local, deleted: 1)
        // 墓碑的 updatedAt 须比本地新：用一篇远端草稿改时间戳造记录。
        var tombstone = record
        tombstone.updatedAt = 2000000
        let outcome = BearyDraftSync.merge(records: [tombstone], localDrafts: [local])
        XCTAssertTrue(outcome.upserts.isEmpty)
        XCTAssertEqual(outcome.deletedIds, ["draft-merge-4"])
        XCTAssertTrue(outcome.forcePushIds.isEmpty)
    }

    func testMergeTombstoneLocalWinsForcePush() {
        let local = makeDraft(id: "draft-merge-5", content: "local new", updatedAt: 3000)
        var tombstone = makeRecord(for: local, deleted: 1)
        tombstone.updatedAt = 2000000
        let outcome = BearyDraftSync.merge(records: [tombstone], localDrafts: [local])
        XCTAssertTrue(outcome.upserts.isEmpty)
        XCTAssertTrue(outcome.deletedIds.isEmpty)
        XCTAssertEqual(outcome.forcePushIds, ["draft-merge-5"])
    }

    func testMergeNewRemoteDraftInserts() {
        let remoteDraft = makeDraft(id: "draft-merge-6", content: "remote new draft", updatedAt: 2000)
        let outcome = BearyDraftSync.merge(records: [makeRecord(for: remoteDraft)], localDrafts: [])
        XCTAssertEqual(outcome.upserts.count, 1)
        XCTAssertEqual(outcome.upserts[0].content, "remote new draft")
    }

    // MARK: - 落盘应用

    private func applySyncedDrafts(upserts: [BearyDraft], deletedIds: [String]) -> Bool {
        guard let snapshot = BearyDraftStore.syncSnapshot(forAccount: testAccountId) else { return false }
        return BearyDraftStore.applySyncedDrafts(upserts: upserts, deletedIds: deletedIds, forAccount: testAccountId, expectedVersion: snapshot.version)
    }

    func testApplySyncedDraftsRoundTrip() {
        if let url = BearyDraftStore.fileURL(for: testAccountId) {
            try? FileManager.default.removeItem(at: url)
        }
        let d1 = makeDraft(id: "draft-store-1", content: "first draft", updatedAt: 1000)
        let d2 = makeDraft(id: "draft-store-2", content: "second draft", updatedAt: 2000)
        XCTAssertTrue(applySyncedDrafts(upserts: [d1, d2], deletedIds: []))
        var all = BearyDraftStore.loadAll(forAccount: testAccountId)
        XCTAssertEqual(all.count, 2)

        var d1Edited = d1
        d1Edited.content = "first draft edited"
        XCTAssertTrue(applySyncedDrafts(upserts: [d1Edited], deletedIds: ["draft-store-2"]))
        all = BearyDraftStore.loadAll(forAccount: testAccountId)
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all[0].draftId, "draft-store-1")
        XCTAssertEqual(all[0].content, "first draft edited")

        // 清理：删空后文件应消失，不留空数组文件。
        XCTAssertTrue(applySyncedDrafts(upserts: [], deletedIds: ["draft-store-1"]))
        all = BearyDraftStore.loadAll(forAccount: testAccountId)
        XCTAssertTrue(all.isEmpty)
    }

    func testStaleSyncCommitCannotRestoreDeletedDraft() throws {
        let draft = makeDraft(id: "cas-deleted", content: "synthetic", updatedAt: 1000)
        XCTAssertTrue(BearyDraftStore.saveAll([draft], forAccount: testAccountId))
        defer { _ = BearyDraftStore.saveAll([], forAccount: testAccountId) }
        let stale = try XCTUnwrap(BearyDraftStore.syncSnapshot(forAccount: testAccountId))
        var remote = draft
        remote.content = "remote stale decision"
        remote.updatedAt = 2000
        let outcome = BearyDraftSync.merge(records: [makeRecord(for: remote)], localDrafts: stale.drafts)
        XCTAssertEqual(outcome.upserts.count, 1)
        XCTAssertTrue(applySyncedDrafts(upserts: [], deletedIds: [draft.draftId]))
        XCTAssertFalse(BearyDraftStore.applySyncedDrafts(
            upserts: outcome.upserts, deletedIds: outcome.deletedIds,
            forAccount: testAccountId, expectedVersion: stale.version))
        XCTAssertTrue(BearyDraftStore.loadAll(forAccount: testAccountId).isEmpty)
    }

    func testStaleSyncTombstoneCannotEraseNewerLocalEdit() throws {
        let draft = makeDraft(id: "cas-edited", content: "original", updatedAt: 1000)
        XCTAssertTrue(BearyDraftStore.saveAll([draft], forAccount: testAccountId))
        defer { _ = BearyDraftStore.saveAll([], forAccount: testAccountId) }
        let stale = try XCTUnwrap(BearyDraftStore.syncSnapshot(forAccount: testAccountId))
        var edited = draft
        edited.content = "new local text"
        edited.updatedAt = 3000
        XCTAssertTrue(BearyDraftStore.saveAll([edited], forAccount: testAccountId))
        XCTAssertFalse(BearyDraftStore.applySyncedDrafts(
            upserts: [], deletedIds: [draft.draftId],
            forAccount: testAccountId, expectedVersion: stale.version))
        XCTAssertEqual(BearyDraftStore.loadAll(forAccount: testAccountId).first?.content, edited.content)
    }

    // MARK: - 游客草稿并入（并集＋冲突副本）

    func testMergedDraftsConflictNewerGuestWinsKeepsCopy() {
        let target = makeDraft(id: "d1", content: "account old", updatedAt: 1000)
        let guest = makeDraft(id: "d1", content: "guest new", updatedAt: 2000)
        let guestOnly = makeDraft(id: "d2", content: "guest only", updatedAt: 1500)
        let merged = BearyDraftStore.mergedDrafts(target: [target], incoming: [guest, guestOnly])
        XCTAssertEqual(merged.count, 3)
        XCTAssertEqual(merged.first(where: { $0.draftId == "d1" })?.content, "guest new")
        let copy = merged.first(where: { $0.content == "account old" })
        XCTAssertNotNil(copy)
        XCTAssertNotEqual(copy?.draftId, "d1")
        XCTAssertNotEqual(copy?.clientReq, target.clientReq)
        XCTAssertTrue(merged.contains(where: { $0.draftId == "d2" }))
    }

    func testMergedDraftsConflictOlderGuestLosesKeepsCopy() {
        let target = makeDraft(id: "d1", content: "account new", updatedAt: 2000)
        let guest = makeDraft(id: "d1", content: "guest old", updatedAt: 1000)
        let merged = BearyDraftStore.mergedDrafts(target: [target], incoming: [guest])
        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(merged.first(where: { $0.draftId == "d1" })?.content, "account new")
        XCTAssertTrue(merged.contains(where: { $0.content == "guest old" && $0.draftId != "d1" }))
    }

    func testMergedDraftsRetryDoesNotAccumulateConflictCopy() {
        let target = makeDraft(id: "d1", content: "account old", updatedAt: 1000)
        let guest = makeDraft(id: "d1", content: "guest new", updatedAt: 2000)
        let merged = BearyDraftStore.mergedDrafts(target: [target], incoming: [guest])
        XCTAssertEqual(merged.count, 2)
        let retried = BearyDraftStore.mergedDrafts(target: merged, incoming: [guest])
        XCTAssertEqual(retried.count, 2)
    }

    func testMergedDraftsSameContentOnlyTimestampDiffersNoCopy() {
        let target = makeDraft(id: "d1", content: "same", updatedAt: 1000)
        let guest = makeDraft(id: "d1", content: "same", updatedAt: 2000)
        let merged = BearyDraftStore.mergedDrafts(target: [target], incoming: [guest])
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged.first?.updatedAt, 2000)
    }

    func testCompleteDraftExportReadsRawFilesAndNeverMigratesOrUsesCache() throws {
        let url = try XCTUnwrap(BearyDraftStore.fileURL(for: testAccountId))
        let legacy = try XCTUnwrap(BearyDraftStore.legacyGlobalFileURL())
        let v2 = try XCTUnwrap(BearyDraftStore.legacyV2FileURL())
        let defaults = UserDefaults.standard
        for source in [url, legacy, v2] { try? FileManager.default.removeItem(at: source) }
        defaults.removeObject(forKey: BearyDraftStore.v1Key)
        defer {
            _ = BearyDraftStore.saveAll([], forAccount: testAccountId)
            for source in [url, legacy, v2] { try? FileManager.default.removeItem(at: source) }
            defaults.removeObject(forKey: BearyDraftStore.v1Key)
        }
        let draft = makeDraft(id: "export-raw", content: "synthetic", updatedAt: 1000,
                              images: [BearyDraftImageItem(localFile: "missing-synthetic.jpg", serverKey: nil, state: .pending)])
        XCTAssertTrue(BearyDraftStore.saveAll([draft], forAccount: testAccountId))
        XCTAssertEqual(BearyDraftStore.loadAll(forAccount: testAccountId).first?.content, "synthetic")
        XCTAssertEqual(BearyDraftStore.completeExportDrafts(forAccount: testAccountId)?.first?.images.first?.localFile,
                       "missing-synthetic.jpg")
        let currentBytes = try Data(contentsOf: url)
        let other = makeDraft(id: "legacy-distinct", content: "other synthetic draft", updatedAt: 900)
        let otherBytes = try JSONEncoder().encode([other])
        try otherBytes.writeAtomically(to: legacy)
        XCTAssertNil(BearyDraftStore.completeExportDrafts(forAccount: testAccountId))
        XCTAssertEqual(try Data(contentsOf: url), currentBytes)
        XCTAssertEqual(try Data(contentsOf: legacy), otherBytes)
        try FileManager.default.removeItem(at: legacy)
        let v2Bytes = Data("legacy v2 present".utf8)
        try v2Bytes.writeAtomically(to: v2)
        XCTAssertNil(BearyDraftStore.completeExportDrafts(forAccount: testAccountId))
        XCTAssertEqual(try Data(contentsOf: v2), v2Bytes)
        try FileManager.default.removeItem(at: v2)
        defaults.set("legacy v1 present", forKey: BearyDraftStore.v1Key)
        XCTAssertNil(BearyDraftStore.completeExportDrafts(forAccount: testAccountId))
        XCTAssertEqual(defaults.string(forKey: BearyDraftStore.v1Key), "legacy v1 present")
        defaults.removeObject(forKey: BearyDraftStore.v1Key)
        var envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: currentBytes) as? [String: Any])
        envelope["schemaVersion"] = BearyStoreSchema.currentVersion + 1
        let future = try JSONSerialization.data(withJSONObject: envelope)
        try future.writeAtomically(to: url)
        XCTAssertNil(BearyDraftStore.completeExportDrafts(forAccount: testAccountId))
        XCTAssertEqual(try Data(contentsOf: url), future)
        try FileManager.default.removeItem(at: url)
        defaults.set("invalid legacy", forKey: BearyDraftStore.v1Key)
        XCTAssertNil(BearyDraftStore.completeExportDrafts(forAccount: testAccountId))
        XCTAssertEqual(defaults.string(forKey: BearyDraftStore.v1Key), "invalid legacy")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        defaults.removeObject(forKey: BearyDraftStore.v1Key)
        XCTAssertEqual(BearyDraftStore.completeExportDrafts(forAccount: testAccountId)?.count, 0)
        let legacyData = try JSONEncoder().encode([draft])
        try legacyData.writeAtomically(to: legacy)
        XCTAssertEqual(BearyDraftStore.completeExportDrafts(forAccount: testAccountId)?.first?.draftId, "export-raw")
        XCTAssertEqual(try Data(contentsOf: legacy), legacyData)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    // Same no-host runner store as the strict export fixtures below.
    private func withOldDrafts(_ body: (URL, URL, URL, URL) throws -> Void) throws {
        let current = try XCTUnwrap(BearyDraftStore.fileURL(for: testAccountId))
        let old = try XCTUnwrap(BearyDraftStore.legacyGlobalFileURL())
        let v2 = try XCTUnwrap(BearyDraftStore.legacyV2FileURL())
        let marker = current.deletingLastPathComponent().appendingPathComponent(BearyDraftStore.retirementName)
        let defaults = UserDefaults.standard
        let oldValue = defaults.object(forKey: BearyDraftStore.v1Key)
        let previousMarker = current.deletingLastPathComponent().appendingPathComponent(BearyDraftStore.previousRetirementName)
        let paths = [current, old, v2, marker, previousMarker]
        let saved = try paths.map { url -> Data? in
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            return try Data(contentsOf: url)
        }
        defer {
            for (url, bytes) in zip(paths, saved) {
                try? FileManager.default.removeItem(at: url)
                if let bytes { XCTAssertNoThrow(try bytes.writeAtomically(to: url)) }
            }
            defaults.set(oldValue, forKey: BearyDraftStore.v1Key)
            BearyDraftStore.noteCommittedWrite()
        }
        for url in paths where FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        BearyDraftStore.noteCommittedWrite()
        defaults.set(Data(#"{"content":"first","imageKeys":[],"updatedAt":100}"#.utf8),
                     forKey: BearyDraftStore.v1Key)
        try Data(#"{"content":"second","images":[],"clientReq":"synthetic2","updatedAt":200}"#.utf8)
            .writeAtomically(to: v2)
        try body(current, old, v2, marker)
    }

    func testBothOldSlotsReachSameDurablePrimaryBeforeCleanup() throws {
        try withOldDrafts { current, _, v2, _ in
            let rows = try BearyDraftStore.loadAllResult(forAccount: testAccountId).get()
            XCTAssertEqual(rows.map(\.content), ["second", "first"])
            XCTAssertEqual(Set(rows.map(\.draftId)).count, 2)
            XCTAssertEqual(rows.first?.clientReq, "synthetic2")
            XCTAssertTrue(FileManager.default.fileExists(atPath: current.path))
            XCTAssertNil(UserDefaults.standard.object(forKey: BearyDraftStore.v1Key))
            XCTAssertFalse(FileManager.default.fileExists(atPath: v2.path))
            BearyDraftStore.noteCommittedWrite()
            let again = try BearyDraftStore.loadAllResult(forAccount: testAccountId).get()
            XCTAssertEqual(again.map(\.draftId), rows.map(\.draftId))
        }
    }

    func testBlankV2DoesNotConsumeUnmigratedV1() throws {
        try withOldDrafts { _, _, v2, _ in
            try Data(#"{"content":"","images":[],"clientReq":"synthetic2","updatedAt":200}"#.utf8)
                .writeAtomically(to: v2)
            XCTAssertEqual(try BearyDraftStore.loadAllResult(forAccount: testAccountId).get().map(\.content), ["first"])
        }
    }

    func testEitherDamagedSlotPreservesBothAndPreviewsReadableDraft() throws {
        for badFile in [true, false] {
            try withOldDrafts { current, _, v2, _ in
                let defaults = UserDefaults.standard
                if badFile { try Data([0xff]).writeAtomically(to: v2) }
                else { defaults.set(Data([0xff]), forKey: BearyDraftStore.v1Key) }
                let first = defaults.data(forKey: BearyDraftStore.v1Key)
                let second = try Data(contentsOf: v2)
                guard case .failure(.partialSaveFailed(let rows, 1, 1, let backup)) =
                    BearyDraftStore.loadAllResult(forAccount: testAccountId) else {
                    return XCTFail("A partial read must not install a primary")
                }
                defer { if let backup { try? FileManager.default.removeItem(at: backup) } }
                XCTAssertEqual(rows.map(\.content), [badFile ? "first" : "second"])
                XCTAssertEqual(try Data(contentsOf: v2), second)
                XCTAssertEqual(defaults.data(forKey: BearyDraftStore.v1Key), first)
                XCTAssertFalse(FileManager.default.fileExists(atPath: current.path))
            }
        }
    }

    func testFailedLegacyInstallPreviewsBothAndRetriesFromOriginalBytes() throws {
        try withOldDrafts { current, _, v2, _ in
            let staging = current.appendingPathExtension("tmp")
            let manager = FileManager.default
            guard !manager.fileExists(atPath: staging.path) else { return XCTFail("Unexpected staging file") }
            let first = UserDefaults.standard.data(forKey: BearyDraftStore.v1Key)
            let second = try Data(contentsOf: v2)
            try manager.createDirectory(at: staging, withIntermediateDirectories: false)
            defer { try? manager.removeItem(at: staging) }
            guard case .failure(.partialSaveFailed(let preview, 2, 0, nil)) =
                BearyDraftStore.loadAllResult(forAccount: testAccountId) else {
                return XCTFail("A failed installation cannot report migration success")
            }
            XCTAssertEqual(preview.map(\.content), ["second", "first"])
            XCTAssertFalse(manager.fileExists(atPath: current.path))
            XCTAssertEqual(try Data(contentsOf: v2), second)
            XCTAssertEqual(UserDefaults.standard.data(forKey: BearyDraftStore.v1Key), first)
            if manager.fileExists(atPath: staging.path) { try manager.removeItem(at: staging) }
            XCTAssertEqual(try BearyDraftStore.loadAllResult(forAccount: testAccountId).get().count, 2)
            XCTAssertTrue(manager.fileExists(atPath: current.path))
        }
    }

    func testPreviousClearMarkerSurvivesUpgradeWithoutPrimaryDrafts() throws {
        try withOldDrafts { current, old, v2, marker in
            let root = current.deletingLastPathComponent()
            let prior = root.appendingPathComponent("beary-retired-global-drafts-v1")
            let global = try JSONEncoder().encode([makeDraft(id: "retired", content: "retired", updatedAt: 300)])
            try global.writeAtomically(to: old)
            let second = try Data(contentsOf: v2)
            try BearyDraftStore.retirementBytes.writeAtomically(to: prior)
            BearyDraftStore.noteCommittedWrite()
            XCTAssertEqual(BearyDraftStore.legacyRetired(in: root), true)
            XCTAssertTrue(try BearyDraftStore.loadAllResult(forAccount: testAccountId).get().isEmpty)
            XCTAssertFalse(FileManager.default.fileExists(atPath: current.path))
            XCTAssertEqual(try Data(contentsOf: old), global)
            XCTAssertEqual(try Data(contentsOf: v2), second)
            try BearyDraftStore.retirementBytes.writeAtomically(to: marker)
            XCTAssertEqual(BearyDraftStore.legacyRetired(in: root), true)
            try Data("bad".utf8).writeAtomically(to: prior)
            XCTAssertNil(BearyDraftStore.legacyRetired(in: root))
            XCTAssertNil(BearyDraftStore.physicalExportInventory(in: root, accountId: testAccountId))
        }
    }

    func testExplicitDraftClearRetiresGlobalSourcesAcrossColdReadAndAccountQueue() throws {
        try withOldDrafts { current, old, v2, marker in
            let draft = makeDraft(id: "active", content: "active", updatedAt: 400)
            XCTAssertTrue(BearyDraftStore.saveAll([draft], forAccount: testAccountId))
            let global = try JSONEncoder().encode([draft])
            try global.writeAtomically(to: old)
            let second = try Data(contentsOf: v2)
            let first = UserDefaults.standard.data(forKey: BearyDraftStore.v1Key)
            let prior = UserDefaults.standard.object(forKey: BearyLocalClearDurableState.inflightKey)
            let account = BearyDraftStore.currentAccountId
            defer {
                BearyDraftStore.currentAccountId = account
                UserDefaults.standard.set(prior, forKey: BearyLocalClearDurableState.inflightKey)
            }
            XCTAssertNotEqual(BearyDraftStore.clearExplicitLocalBucketDraftFiles(), 0)
            XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
            BearyLocalClearDurableState.markUnresolved()
            BearyLocalClearDurableState.drainAdmittedLocalMutations()
            defer {
                if BearyLocalClearDurableState.explicitClearDrained {
                    BearyLocalClearDurableState.markFailed()
                }
            }
            let primary = try Data(contentsOf: current)
            try FileManager.default.createDirectory(at: marker, withIntermediateDirectories: false)
            XCTAssertNotEqual(BearyDraftStore.clearExplicitLocalBucketDraftFiles(), 0)
            XCTAssertEqual(try Data(contentsOf: current), primary)
            try FileManager.default.removeItem(at: marker)
            let previous = current.deletingLastPathComponent().appendingPathComponent(BearyDraftStore.previousRetirementName)
            try Data([0xff]).writeAtomically(to: previous)
            XCTAssertNil(BearyDraftStore.legacyRetired(in: current.deletingLastPathComponent()))
            XCTAssertEqual(BearyDraftStore.clearExplicitLocalBucketDraftFiles(), 0)
            XCTAssertEqual(try Data(contentsOf: previous), BearyDraftStore.retirementBytes)
            XCTAssertEqual(BearyDraftStore.legacyRetired(in: current.deletingLastPathComponent()), true)
            try FileManager.default.removeItem(at: previous)
            BearyLocalClearDurableState.markCompleted()
            BearyDraftStore.setAccount(testAccountId)
            BearyDraftStore.ioQueue.sync {}
            XCTAssertFalse(FileManager.default.fileExists(atPath: current.path))
            XCTAssertTrue(try BearyDraftStore.loadAllResult(forAccount: testAccountId).get().isEmpty)
            XCTAssertEqual(try Data(contentsOf: old), global)
            XCTAssertEqual(try Data(contentsOf: v2), second)
            XCTAssertEqual(UserDefaults.standard.data(forKey: BearyDraftStore.v1Key), first)
            XCTAssertNil(BearyDraftStore.strictDeletionSettlementDrafts(forAccount: testAccountId))
            let root = current.deletingLastPathComponent()
            var fresh = makeDraft(id: "post-clear", content: "new", updatedAt: 500)
            fresh.clientReq = "post-clear-request"
            XCTAssertTrue(BearyDraftStore.saveAll([fresh], forAccount: testAccountId))
            func inventory() -> BearyDraftStore.PhysicalExportInventory? {
                BearyDraftStore.physicalExportInventory(in: root, accountId: testAccountId)
            }
            let evidence = try XCTUnwrap(inventory())
            let exported = BearyDraftStore.activeBackupDrafts(forAccount: testAccountId, inventory: evidence)
            XCTAssertEqual(exported?.map(\.draftId), ["post-clear"])
            XCTAssertNil(BearyDraftStore.strictDeletionSettlementDrafts(forAccount: testAccountId))
            BearyDraftStore.withStrictReferencedLocalFiles(forAccount: testAccountId) { _ in
                XCTFail("Retirement is not physical cleanup authority")
            }
            try Data([0xff]).writeAtomically(to: marker)
            XCTAssertNil(inventory())
            XCTAssertNil(BearyDraftStore.activeBackupDrafts(forAccount: testAccountId, inventory: evidence))
            try FileManager.default.removeItem(at: marker)
            XCTAssertNil(inventory())
            XCTAssertNil(BearyDraftStore.activeBackupDrafts(forAccount: testAccountId, inventory: evidence))
            try BearyDraftStore.retirementBytes.writeAtomically(to: marker)
            XCTAssertEqual(try Data(contentsOf: old), global)
            XCTAssertEqual(try Data(contentsOf: v2), second)
            XCTAssertEqual(UserDefaults.standard.data(forKey: BearyDraftStore.v1Key), first)
            try FileManager.default.removeItem(at: current)
            try FileManager.default.removeItem(at: old)
            BearyDraftStore.noteCommittedWrite()
            XCTAssertTrue(try BearyDraftStore.loadAllResult(forAccount: testAccountId).get().isEmpty)
            XCTAssertTrue(BearyDraftStore.saveAll([draft], forAccount: testAccountId))
            XCTAssertEqual(try BearyDraftStore.loadAllResult(forAccount: testAccountId).get().first?.draftId, "active")
        }
    }

    func testDeletionSettlementRefusesPhysicalAmbiguityAndRepairEvidence() throws {
        // Uses the existing isolated XCTest runner store, never CloudKit/LAN.
        let current = try XCTUnwrap(BearyDraftStore.fileURL(for: testAccountId))
        let legacy = try XCTUnwrap(BearyDraftStore.legacyGlobalFileURL())
        let v2 = try XCTUnwrap(BearyDraftStore.legacyV2FileURL())
        let damage = URL(fileURLWithPath: current.path + ".bad-test-" + UUID().uuidString)
        let defaults = UserDefaults.standard
        for url in [current, legacy, v2] { try? FileManager.default.removeItem(at: url) }
        defaults.removeObject(forKey: BearyDraftStore.v1Key)
        defer {
            _ = BearyDraftStore.saveAll([], forAccount: testAccountId)
            for url in [current, legacy, v2, damage] { try? FileManager.default.removeItem(at: url) }
            defaults.removeObject(forKey: BearyDraftStore.v1Key)
        }
        let draft = makeDraft(id: "physical-proof", content: "synthetic", updatedAt: 1000)
        try JSONEncoder().encode([draft]).writeAtomically(to: legacy)
        // The legacy-only source must not be interpreted as an empty store.
        if let proof = BearyDraftStore.strictDeletionSettlementDrafts(forAccount: testAccountId) {
            XCTAssertEqual(proof.map(\.draftId), ["physical-proof"])
        }
        try JSONEncoder().encode([BearyDraft]()).writeAtomically(to: current)
        XCTAssertNil(BearyDraftStore.strictDeletionSettlementDrafts(forAccount: testAccountId))
        try FileManager.default.removeItem(at: legacy)
        try Data("synthetic partial repair evidence".utf8).writeAtomically(to: damage)
        XCTAssertNil(BearyDraftStore.strictDeletionSettlementDrafts(forAccount: testAccountId))
        XCTAssertTrue(FileManager.default.fileExists(atPath: damage.path))
        XCTAssertEqual(BearyDraftStore.completeExportDrafts(forAccount: testAccountId)?.count, 0)
    }

    func testMergeLegacyDraftBucketUnion() {
        defer {
            if let url = BearyDraftStore.fileURL(for: -1) {
                try? FileManager.default.removeItem(at: url)
            }
        }
        XCTAssertTrue(BearyDraftStore.saveAll(
            [makeDraft(id: "d1", content: "local", updatedAt: 1000)],
            forAccount: -1))
        // 存量账号草稿文件直写 legacy 路径。
        let base = BearyDraftStore.fileURL(for: -1)!.deletingLastPathComponent()
        let legacyURL = base.appendingPathComponent("beary_draft_v3_\(testAccountId).json")
        defer { try? FileManager.default.removeItem(at: legacyURL) }
        let legacyDrafts = [makeDraft(id: "d1", content: "legacy newer", updatedAt: 2000),
                            makeDraft(id: "d2", content: "legacy only", updatedAt: 2000)]
        let data = try! JSONEncoder().encode(legacyDrafts)
        try! data.write(to: legacyURL, options: .atomic)
        XCTAssertTrue(BearyDraftStore.mergeLegacyDraftBucket(from: testAccountId))
        let all = BearyDraftStore.loadAll(forAccount: -1)
        XCTAssertEqual(all.count, 3)
        XCTAssertEqual(all.first(where: { $0.draftId == "d1" })?.content, "legacy newer")
        XCTAssertTrue(all.contains(where: { $0.content == "local" }))
        // 源不删。
        XCTAssertTrue(FileManager.default.fileExists(atPath: legacyURL.path))
    }

    func testMergeEqualTimestampLexicographicWins() {
        // 同毫秒内容键字典序大者胜（四路统一 tie-break）：
        // "bbb" > "aaa"，远端大覆盖、本地大 forcePush，互换收敛同版。
        let localA = makeDraft(id: "draft-tie-1", content: "aaa", updatedAt: 2000)
        let remoteB = makeDraft(id: "draft-tie-1", content: "bbb", updatedAt: 2000)
        let remoteWins = BearyDraftSync.merge(records: [makeRecord(for: remoteB)], localDrafts: [localA])
        XCTAssertEqual(remoteWins.upserts.first?.content, "bbb")
        XCTAssertTrue(remoteWins.forcePushIds.isEmpty)
        let localWins = BearyDraftSync.merge(records: [makeRecord(for: localA)], localDrafts: [remoteB])
        XCTAssertTrue(localWins.upserts.isEmpty)
        XCTAssertEqual(localWins.forcePushIds, ["draft-tie-1"])
        // 同版同毫秒回读：内容不动，只记共同基线（双改判定用）；
        // 基线记下后再同版合并才是真不动。
        let same = BearyDraftSync.merge(records: [makeRecord(for: localA)], localDrafts: [localA])
        XCTAssertEqual(same.upserts.count, 1)
        XCTAssertEqual(same.upserts.first?.content, "aaa")
        XCTAssertEqual(same.upserts.first?.syncBaseUpdatedAt, 2000)
        XCTAssertTrue(same.forcePushIds.isEmpty)
        guard let basedLocal = same.upserts.first else {
            return XCTFail("same-version readback should record the sync base")
        }
        let again = BearyDraftSync.merge(records: [makeRecord(for: localA)], localDrafts: [basedLocal])
        XCTAssertTrue(again.upserts.isEmpty)
        XCTAssertTrue(again.forcePushIds.isEmpty)
    }

    func testMergedSetEqualTimestampLiveLexicographicWins() {
        func rec(_ content: String) -> BearyDraftSyncRecord {
            BearyDraftSyncRecord(draftId: "a", title: nil, content: content, payload: "{}",
                                 updatedAt: 100, deleted: 0)
        }
        // 活记录同毫秒内容键大者胜，不看本地／远端位置。
        XCTAssertEqual(
            BearyDraftSync.mergedSet(local: [rec("bbb")], remote: [rec("aaa")]).first?.content, "bbb")
        XCTAssertEqual(
            BearyDraftSync.mergedSet(local: [rec("aaa")], remote: [rec("bbb")]).first?.content, "bbb")
    }

    // 摆设审计第 4 条：payload 带 mediaHashes 清单（只认
    // 内容哈希 key），mediaHashes(inPayload:) 读回同清单。
    func testPayloadMediaHashes() {
        let hash = String(repeating: "a", count: 64)
        let liveHash = String(repeating: "b", count: 64)
        var draft = BearyDraft(
            draftId: "d1", content: "Body",
            images: [BearyDraftImageItem(
                localFile: nil, serverKey: hash, state: .uploaded,
                liveVideoKey: liveHash)],
            clientReq: "req", updatedAt: 100,
            weather: nil, recipientId: nil, recipientName: nil,
            recipientAvatar: nil, quoteId: nil, quoteAuthorName: nil,
            quoteAuthorAvatar: nil, quoteCreatedAt: nil,
            quoteContent: nil, quoteImages: ["beary/old.jpg"],
            quoteIsPublic: nil, quoteDeleted: false)
        draft.voice = BearyDraftVoiceItem(voiceId: "v1", duration: 3)
        let voiceHash = String(repeating: "c", count: 64)
        guard let payload = BearyDraftSync.payloadJSON(
            for: draft, voiceHash: voiceHash) else {
            return XCTFail("payload should encode")
        }
        XCTAssertEqual(
            BearyDraftSync.mediaHashes(inPayload: payload),
            [hash, liveHash, voiceHash])
    }

    func testCommittedReceiptRejectsMissingTrashedNewerAndChangedDraft() throws {
        var draft = makeDraft(id: "receipt", content: "body", updatedAt: 100)
        var primary = Entry()
        primary.id = "entry"
        primary.content = "body"
        primary.createdAt = 1000
        primary.updatedAt = 1000
        let fingerprint = try XCTUnwrap(draft.publicationFingerprint)
        let receipt = BearyPublishReceipt(entryId: "entry", clientReq: draft.clientReq, accountId: 1,
                                          draftFingerprint: fingerprint, expectedEntry: primary)
        func canRetry(_ current: Entry?, account: Int = 1, trashed: Bool = false, purged: Bool = false) -> Bool {
            receipt.permitsSidecarRetry(accountId: account, clientReq: draft.clientReq,
                draftFingerprint: draft.publicationFingerprint, current: current, resolvedId: "entry",
                trashed: trashed, purged: purged)
        }
        XCTAssertTrue(canRetry(primary))
        XCTAssertFalse(canRetry(nil))
        XCTAssertFalse(canRetry(primary, trashed: true))
        XCTAssertFalse(canRetry(primary, purged: true))
        XCTAssertFalse(canRetry(primary, account: 2))
        var newer = primary
        newer.content = "manual edit"
        newer.updatedAt = 2000
        XCTAssertFalse(canRetry(newer))
        newer = primary
        newer.faceLocked = 1
        XCTAssertFalse(canRetry(newer))
        draft.updatedAt = 300
        draft.lastPublishFailure = "retry"
        XCTAssertTrue(canRetry(primary))
        draft.content = "new recovery text"
        XCTAssertFalse(canRetry(primary))
    }

    func testLocalPublicationIntentPrecedesPrimaryAndCannotReplayAfterKill() throws {
        let draft = makeDraft(id: "local-intent", content: "synthetic draft", updatedAt: 100)
        XCTAssertTrue(BearyDraftStore.saveAll([draft], forAccount: testAccountId))
        defer { _ = BearyDraftStore.saveAll([], forAccount: testAccountId) }
        var primary = Entry()
        primary.id = draft.clientReq
        primary.content = draft.content
        primary.createdAt = 1000
        primary.updatedAt = 1000
        let receipt = BearyPublishReceipt(entryId: draft.clientReq, clientReq: draft.clientReq,
            accountId: testAccountId, draftFingerprint: draft.publicationFingerprint, expectedEntry: primary)
        XCTAssertTrue(receipt.permitsInitialLocalWrite(accountId: testAccountId, clientReq: draft.clientReq,
            draftFingerprint: draft.publicationFingerprint, entry: primary, existingRemainderIsClear: true))
        var wrotePrimary = false
        XCTAssertTrue(BearyDraftStore.commitLocalPublicationIntent(draftId: draft.draftId, receipt: receipt,
            forAccount: testAccountId, writePrimary: {
                // Read actual bytes during the primary callback: a kill after
                // this point has enough durable proof for receipt-only recovery.
                // The callback already holds the store lock; do not reenter
                // the complete-export API, which acquires the same lock.
                guard let url = BearyDraftStore.fileURL(for: self.testAccountId, createDirectory: false),
                      let data = try? Data(contentsOf: url),
                      let persisted = BearyStoreSchema.decodeArrayForCompleteExport(
                        BearyDraft.self, from: data, decoder: JSONDecoder()) else {
                    XCTFail("durable intent missing")
                    return false
                }
                XCTAssertEqual(persisted.first?.committedReceipt, receipt)
                wrotePrimary = true
                return true
            }))
        XCTAssertTrue(wrotePrimary)
        let restored = try XCTUnwrap(BearyDraftStore.completeExportDrafts(forAccount: testAccountId)?.first?.committedReceipt)
        func canRetry(_ current: Entry?, trashed: Bool = false, purged: Bool = false) -> Bool {
            restored.permitsSidecarRetry(accountId: testAccountId, clientReq: draft.clientReq,
                draftFingerprint: draft.publicationFingerprint, current: current, resolvedId: draft.clientReq,
                trashed: trashed, purged: purged)
        }
        XCTAssertTrue(canRetry(primary))
        XCTAssertFalse(canRetry(nil))
        XCTAssertFalse(canRetry(primary, trashed: true))
        XCTAssertFalse(canRetry(primary, purged: true))
        var edited = primary
        edited.content = "changed primary"
        XCTAssertFalse(canRetry(edited))
        XCTAssertFalse(BearyDraftStore.commitLocalPublicationIntent(draftId: draft.draftId, receipt: restored,
            forAccount: testAccountId, writePrimary: { XCTFail("must not replay primary"); return true }))
    }

    func testLocalPublicationIntentMissingOrUncertainPrimaryFailsClosed() throws {
        let draft = makeDraft(id: "intent-before-write", content: "preserved", updatedAt: 100)
        XCTAssertTrue(BearyDraftStore.saveAll([draft], forAccount: testAccountId))
        defer { _ = BearyDraftStore.saveAll([], forAccount: testAccountId) }
        var primary = Entry()
        primary.id = draft.clientReq
        primary.content = draft.content
        primary.createdAt = 1000
        primary.updatedAt = 1000
        let receipt = BearyPublishReceipt(entryId: draft.clientReq, clientReq: draft.clientReq,
            accountId: testAccountId, draftFingerprint: draft.publicationFingerprint, expectedEntry: primary)
        XCTAssertFalse(receipt.permitsInitialLocalWrite(accountId: testAccountId, clientReq: draft.clientReq,
            draftFingerprint: draft.publicationFingerprint, entry: primary, existingRemainderIsClear: false))
        var edited = draft
        edited.content = "new draft"
        XCTAssertTrue(BearyDraftStore.saveAll([edited], forAccount: testAccountId))
        XCTAssertFalse(BearyDraftStore.commitLocalPublicationIntent(draftId: draft.draftId, receipt: receipt,
            forAccount: testAccountId, writePrimary: { XCTFail("changed draft"); return true }))
        XCTAssertTrue(BearyDraftStore.saveAll([draft], forAccount: testAccountId))
        // Simulate failure after the receipt is durable but before the primary write.
        XCTAssertFalse(BearyDraftStore.commitLocalPublicationIntent(draftId: draft.draftId, receipt: receipt,
            forAccount: testAccountId, writePrimary: { false }))
        let recovered = try XCTUnwrap(BearyDraftStore.completeExportDrafts(forAccount: testAccountId)?.first)
        XCTAssertEqual(recovered.content, draft.content)
        XCTAssertEqual(recovered.committedReceipt, receipt)
        XCTAssertFalse(BearyDraftStore.commitLocalPublicationIntent(draftId: draft.draftId, receipt: receipt,
            forAccount: testAccountId, writePrimary: { XCTFail("uncertain publication"); return true }))
    }

    func testLegacyQuoteNeverRelayedOrIncludedInDraftMedia() throws {
        let ownHash = String(repeating: "a", count: 64)
        let sourceHash = String(repeating: "b", count: 64)
        var draft = makeDraft(id: "d1", content: "my draft", updatedAt: 100)
        draft.quoteId = "source"
        draft.quoteContent = "secret source"
        draft.quoteAuthorName = "secret author"
        draft.quoteImages = [sourceHash, ownHash]
        draft.images = [BearyDraftImageItem(localFile: nil, serverKey: ownHash, state: .uploaded)]
        let record = try XCTUnwrap(BearyDraftSync.record(for: draft))
        XCTAssertFalse(record.payload.contains("secret source"))
        XCTAssertFalse(record.payload.contains(sourceHash))
        XCTAssertEqual(BearyDraftSync.mediaHashes(for: draft), [ownHash])
        XCTAssertEqual(BearyDraftSync.draft(from: record)?.quoteId, "source")
        XCTAssertNil(BearyDraftSync.draft(from: record)?.quoteContent)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(record.payload.utf8)) as? [String: Any])
        object["quote_content"] = "secret source"
        object["quote_author_name"] = "secret author"
        object["quote_images"] = [sourceHash, ownHash]
        object["media_hashes"] = [sourceHash, ownHash]
        object["future_field"] = "keep this"
        var legacy = record
        legacy.payload = String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
        XCTAssertEqual(BearyDraftSync.mediaHashes(inPayload: legacy.payload), [ownHash])
        XCTAssertNil(BearyDraftSync.draft(from: legacy)?.quoteContent)
        let relay = try XCTUnwrap(BearyDraftSync.mergedSet(local: [], remote: [legacy]).first)
        XCTAssertEqual(relay.content, "my draft")
        XCTAssertEqual(relay.updatedAt, legacy.updatedAt)
        XCTAssertFalse(relay.payload.contains("secret source"))
        XCTAssertFalse(relay.payload.contains(sourceHash))
        XCTAssertTrue(relay.payload.contains("keep this"))
        XCTAssertEqual(BearyDraftSync.draft(from: relay)?.quoteId, "source")
        XCTAssertEqual(BearyDraftSync.mediaHashes(inPayload: relay.payload), [ownHash])
        XCTAssertEqual(BearyDraftSync.referenceOnlyRecord(relay), relay)
    }

    // R3 10 B-M01：远端 voice 无转录（旧版设备推的）时，
    // 同录音本地转录文本补回；state 归一 done，inserted
    // 保留远端值；远端已有文本时按整篇 LWW 不拼接。
    func testMergedDraftKeepsLocalTranscriptWhenRemoteEmpty() {
        var remote = makeDraft(id: "d1", content: "remote", updatedAt: 200)
        remote.voice = BearyDraftVoiceItem(voiceId: "v1", duration: 3)
        var local = makeDraft(id: "d1", content: "local", updatedAt: 100)
        local.voice = BearyDraftVoiceItem(
            voiceId: "v1", duration: 3,
            transcriptText: "hello", transcriptState: "done",
            transcriptInserted: true)
        let merged = BearyDraftSync.mergedDraft(remote: remote, local: local)
        XCTAssertEqual(merged.voice?.transcriptText, "hello")
        XCTAssertEqual(merged.voice?.transcriptState, "done")
        XCTAssertEqual(merged.voice?.transcriptInserted, false)

        var remoteWithText = remote
        remoteWithText.voice?.transcriptText = "remote text"
        let kept = BearyDraftSync.mergedDraft(remote: remoteWithText, local: local)
        XCTAssertEqual(kept.voice?.transcriptText, "remote text")

        var localTranscribing = local
        localTranscribing.voice?.transcriptState = "transcribing"
        let inFlight = BearyDraftSync.mergedDraft(
            remote: remote, local: localTranscribing)
        XCTAssertNil(inFlight.voice?.transcriptText)
    }

    func testMergedSetLWWAndTombstoneTie() {
        func rec(_ id: String, _ at: Int64, _ deleted: Int) -> BearyDraftSyncRecord {
            BearyDraftSyncRecord(draftId: id, title: nil, content: "c", payload: "{}",
                                 updatedAt: at, deleted: deleted)
        }
        let merged = BearyDraftSync.mergedSet(
            local: [rec("a", 300, 0), rec("b", 100, 1), rec("c", 100, 0)],
            remote: [rec("a", 200, 0), rec("b", 100, 0), rec("c", 100, 1)])
        XCTAssertEqual(merged.map { $0.draftId }, ["a", "b", "c"])
        XCTAssertEqual(merged[0].updatedAt, 300)
        XCTAssertEqual(merged[1].deleted, 1)
        XCTAssertEqual(merged[2].deleted, 1)
    }

    func testMergeBothChangedSinceBaseKeepsConflictCopy() {
        var local = makeDraft(id: "draft-conflict-1", content: "local edit", updatedAt: 2000)
        local.syncBaseUpdatedAt = 1000
        let remote = makeDraft(id: "draft-conflict-1", content: "remote edit", updatedAt: 3000)
        let outcome = BearyDraftSync.merge(records: [makeRecord(for: remote)], localDrafts: [local])
        XCTAssertTrue(outcome.upserts.contains { $0.draftId.hasPrefix("draft-conflict-1-conflict-") && $0.content == "local edit" })
        XCTAssertTrue(outcome.upserts.contains { $0.draftId == "draft-conflict-1" && $0.content == "remote edit" })
    }

    func testMergeSequentialRemoteWinNoConflictCopy() {
        var local = makeDraft(id: "draft-conflict-2", content: "base", updatedAt: 1000)
        local.syncBaseUpdatedAt = 1000
        let remote = makeDraft(id: "draft-conflict-2", content: "remote edit", updatedAt: 3000)
        let outcome = BearyDraftSync.merge(records: [makeRecord(for: remote)], localDrafts: [local])
        XCTAssertTrue(outcome.upserts.contains { $0.draftId == "draft-conflict-2" && $0.content == "remote edit" })
        XCTAssertFalse(outcome.upserts.contains { $0.draftId.hasPrefix("draft-conflict-2-conflict-") })
    }

    func testMergeStaleBaseAdvancesOnReadbackNoFalseConflict() {
        // 本地从基线 1000 改到 2000 并已推送：同版回读把基线
        // 推进到 2000，之后对端顺序改到 3000 不造假冲突副本。
        var local = makeDraft(id: "draft-seq-3", content: "v2", updatedAt: 2000)
        local.syncBaseUpdatedAt = 1000
        let readback = BearyDraftSync.merge(records: [makeRecord(for: local)], localDrafts: [local])
        XCTAssertEqual(readback.upserts.first?.syncBaseUpdatedAt, 2000)
        guard let based = readback.upserts.first else {
            return XCTFail("stale base should advance on same-version readback")
        }
        let remote = makeDraft(id: "draft-seq-3", content: "v3", updatedAt: 3000)
        let outcome = BearyDraftSync.merge(records: [makeRecord(for: remote)], localDrafts: [based])
        XCTAssertTrue(outcome.upserts.contains { $0.draftId == "draft-seq-3" && $0.content == "v3" })
        XCTAssertFalse(outcome.upserts.contains { $0.draftId.hasPrefix("draft-seq-3-conflict-") })
    }

    func testAutoWeatherLocationAloneHasNoContent() {
        var draft = makeDraft(id: "draft-empty-1", content: "", updatedAt: 1000)
        draft.weather = "sunny"
        draft.weatherAutoFilled = true
        draft.locationName = "Somewhere"
        draft.locationAutoFilled = true
        XCTAssertFalse(draft.hasContent)
        draft.weatherAutoFilled = false
        XCTAssertTrue(draft.hasContent)
    }
}

final class BearyDraftAssetPushPlanTests: XCTestCase {
    private func record(_ content: String, version: Int64 = 55, deleted: Int = 0) -> BearyDraftSyncRecord {
        BearyDraftSyncRecord(draftId: "fixture", title: nil, content: content,
            payload: "{}", updatedAt: version, deleted: deleted)
    }

    func testSameVersionRemoteTombstoneCannotBeOverwrittenByAssets() {
        XCTAssertEqual(BearyDraftAssetPushPlan.decide(local: record("active"),
            remote: record("", deleted: 1), localHashes: ["a"], remoteHashes: [],
            mirrorHashes: []), .skip)
        XCTAssertEqual(BearyDraftAssetPushPlan.decide(local: record("", deleted: 1),
            remote: record("active"), localHashes: [], remoteHashes: ["a"],
            mirrorHashes: []), .replace)
    }

    func testEqualVersionDifferentDocumentRepairsOnlyMutuallyReferencedMissingHashes() {
        XCTAssertEqual(BearyDraftAssetPushPlan.decide(local: record("local"),
            remote: record("remote"), localHashes: ["local", "both", "existing", "both"],
            remoteHashes: ["remote", "both", "existing"], mirrorHashes: ["existing"]),
            .repairAssets(["both"]))
        XCTAssertEqual(BearyDraftAssetPushPlan.decide(local: record("local"),
            remote: record("remote"), localHashes: ["local"],
            remoteHashes: ["remote"], mirrorHashes: []), .skip)
    }

    func testVersionsRemainAuthoritative() {
        XCTAssertEqual(BearyDraftAssetPushPlan.decide(local: record("older", version: 54),
            remote: record("newer"), localHashes: ["a"], remoteHashes: ["a"],
            mirrorHashes: []), .skip)
        XCTAssertEqual(BearyDraftAssetPushPlan.decide(local: record("newer", version: 56),
            remote: record("", deleted: 1), localHashes: ["a"], remoteHashes: [],
            mirrorHashes: []), .replace)
    }
}


final class BearyDraftRepairBoundaryTests: XCTestCase {
    func testLegacyCloudReferencesWithoutManifestDoNotBroadenExplicitEmptyOrLAN() throws {
        let photo = String(repeating: "a", count: 64)
        let live = String(repeating: "b", count: 64)
        let unrelated = String(repeating: "c", count: 64)
        let draft = BearyDraft(
            draftId: "synthetic", content: "test",
            images: [BearyDraftImageItem(localFile: nil, serverKey: photo, state: .uploaded, liveVideoKey: live)],
            clientReq: "test", updatedAt: 1,
            weather: nil, recipientId: nil, recipientName: nil, recipientAvatar: nil,
            quoteId: nil, quoteAuthorName: nil, quoteAuthorAvatar: nil, quoteCreatedAt: nil,
            quoteContent: nil, quoteImages: [unrelated], quoteIsPublic: nil, quoteDeleted: false)
        let payload = try XCTUnwrap(BearyDraftSync.payloadJSON(for: draft))
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any])
        object.removeValue(forKey: "media_hashes")
        object["quote_images"] = [unrelated]
        object["future_key"] = ["unchanged": true]
        func json() throws -> String {
            String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
        }
        let legacy = try json()
        XCTAssertEqual(BearyDraftSync.mediaHashes(inPayload: legacy), [])
        XCTAssertEqual(BearyDraftSync.mediaHashes(inPayload: legacy, cloudLegacyReferences: true), [photo, live])
        object["media_hashes"] = [String]()
        XCTAssertEqual(BearyDraftSync.mediaHashes(inPayload: try json(), cloudLegacyReferences: true), [])
        object["media_hashes"] = NSNull()
        XCTAssertEqual(BearyDraftSync.mediaHashes(inPayload: try json(), cloudLegacyReferences: true), [])
        object["media_hashes"] = [unrelated, live]
        XCTAssertEqual(BearyDraftSync.mediaHashes(inPayload: try json(), cloudLegacyReferences: true), [live])
    }

    func testExpiredAssetURLNeverUsedAndMissingOldBytesDefersWholeRepair() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let oldData = Data("old bytes".utf8)
        let newData = Data("new bytes".utf8)
        let old = BearyCrypto.sha256Hex(oldData), new = BearyCrypto.sha256Hex(newData)
        let expired = folder.appendingPathComponent("expired")
        try oldData.write(to: expired)
        let archived = CKAsset(fileURL: expired)
        try FileManager.default.removeItem(at: expired)
        let oldLocal = folder.appendingPathComponent(old)
        let newLocal = folder.appendingPathComponent(new)
        try oldData.write(to: oldLocal)
        try newData.write(to: newLocal)
        let candidates = [old: oldLocal, new: newLocal]
        func verified(_ hash: String) -> URL? {
            guard let file = candidates[hash],
                  BearyCloudKitSync.isVerifiedDraftRepairFile(file, hash: hash) else { return nil }
            return file
        }
        let plan = try XCTUnwrap(BearyDraftAssetReattachment.build(
            existing: [old], requested: [new], remoteOwned: [old, new], verifiedURL: verified))
        XCTAssertEqual(plan.map { $0.0 }, [old, new])
        XCTAssertEqual(plan.map { $0.1 }, [oldLocal, newLocal])
        XCTAssertNotEqual(plan[0].1, archived.fileURL)
        try Data("corrupt".utf8).write(to: oldLocal)
        XCTAssertNil(BearyDraftAssetReattachment.build(
            existing: [old], requested: [new], remoteOwned: [old, new], verifiedURL: verified))
        XCTAssertNil(BearyDraftAssetReattachment.build(
            existing: [old], requested: [new], remoteOwned: [new], verifiedURL: verified))
    }

    func testOldAcknowledgementNeverOwnsReplacementPendingOrRefetchedMirror() {
        final class Fixture {}
        let sent = Fixture(), replacement = Fixture(), oldMirror = Fixture(), refetched = Fixture()
        XCTAssertTrue(BearyDraftSendOwnership.sameIdentity(current: sent, sent: sent))
        XCTAssertFalse(BearyDraftSendOwnership.sameIdentity(current: replacement, sent: sent))
        XCTAssertFalse(BearyDraftSendOwnership.sameIdentity(current: refetched, sent: oldMirror))
        XCTAssertTrue(BearyDraftSendOwnership.sameIdentity(current: nil as Fixture?, sent: nil))
        XCTAssertFalse(BearyDraftSendOwnership.sameIdentity(current: refetched, sent: nil))
    }
}


/// Pure synthetic fixtures only. No SessionManager, store, keychain or sockets.
final class BearyRealtimeDraftIsolationTests: XCTestCase {
    private struct Owner: Equatable {
        var id = 1
        var session = 1
        var auth = 1
        var clear = 1
    }
    private typealias Scope = BearyRealtimeScope<Owner>
    private let presentation = UUID()

    private func scope(_ subject: Scope.Subject = .draft("A", clientReq: "a"),
                       document: Int = 0, owner: Owner = Owner(),
                       appearance: UUID? = nil, lan: Int = 1) -> Scope {
        Scope(subject: subject, document: document, presentation: appearance ?? presentation,
              owner: owner, lanEpoch: lan)
    }

    func testSwitchSameNumberReopenAndOwnerABA() {
        let original = scope()
        let id = UUID()
        var document = BearyDraftDocumentIdentity()
        document.replace()
        document.replace()
        let stale: [Scope?] = [
            nil, scope(.entry("A")), scope(.draft("B", clientReq: "a")),
            scope(.draft("A", clientReq: "new")), scope(document: document.generation),
            scope(owner: Owner(id: 2)), scope(owner: Owner(session: 3)),
            scope(owner: Owner(auth: 3)), scope(owner: Owner(clear: 2)),
            scope(appearance: UUID()), scope(lan: 3)
        ]
        for candidate in stale {
            XCTAssertFalse(original.accepts(candidate, subscription: id, active: id))
        }
        XCTAssertFalse(original.accepts(original, subscription: id, active: nil))
        XCTAssertFalse(original.accepts(original, subscription: id, active: UUID()))
        XCTAssertTrue(original.accepts(original, subscription: id, active: id))
    }

    func testStopIsImmediateAndOldCallbacksCannotRetireNewSubscription() throws {
        let old = BearyRealtimeLifetime()
        let first = try XCTUnwrap(old.current)
        old.rotate()
        XCTAssertNotEqual(old.current, first)
        XCTAssertTrue(old.stop())
        let fresh = BearyRealtimeLifetime()
        let replacement = try XCTUnwrap(fresh.current)
        XCTAssertFalse(old.stop())
        old.rotate()
        XCTAssertNil(old.current)
        XCTAssertFalse(scope().accepts(scope(), subscription: old.subscription, active: fresh.subscription))
        XCTAssertEqual(fresh.current, replacement)
    }

    func testDeferredDeliveryHonorsLocalEditsReconnectionAndDuplicates() {
        let pending = BearyRealtimeDelivery(subscription: UUID(), revision: UUID())
        let local = "\u{5408}\u{6210}[mood:demo]👋"
        let merged = local + "!"
        XCTAssertTrue(pending.permitsReplacement(active: pending, local: local, current: local, merged: merged))
        for active in [nil, BearyRealtimeDelivery(subscription: UUID(), revision: pending.revision),
                       BearyRealtimeDelivery(subscription: pending.subscription, revision: UUID())] {
            XCTAssertFalse(pending.permitsReplacement(active: active, local: local, current: local, merged: merged))
        }
        for n in 0..<100 {
            XCTAssertFalse(pending.permitsReplacement(active: pending, local: local,
                                                        current: local + String(n), merged: merged))
        }
        XCTAssertFalse(pending.permitsReplacement(active: pending, local: merged, current: merged, merged: merged))
        XCTAssertFalse(pending.permitsReplacement(active: pending, local: "\u{e9}", current: "e\u{301}", merged: merged))
    }

    private final class Worker {
        let queue = DispatchQueue(label: "B007.synthetic")
        let lifetime = BearyRealtimeLifetime()
        var replica = BearyRealtimeReplica(text: "A", tag: "local", version: UUID())
        let remote = BearyRealtimeNode(id: "peer:1", left: "seed:0", char: "!", deleted: false)
        var delivery: BearyRealtimeDelivery? {
            guard let revision = lifetime.current else { return nil }
            return .init(subscription: lifetime.subscription, revision: revision)
        }
    }

    func testDisconnectBetweenProjectionAndUIRejectsUnseenNodes() {
        let worker = Worker()
        let done = expectation(description: "no unseen remote baseline")
        worker.queue.async {
            guard let original = worker.delivery,
                  let projected = worker.replica.project([worker.remote], for: original) else {
                XCTFail("expected projection")
                done.fulfill()
                return
            }
            XCTAssertEqual(projected.text, "A!")
            XCTAssertEqual(worker.replica.document.text, "A")
            worker.lifetime.rotate()
            DispatchQueue.main.async {
                XCTAssertNotEqual(original, worker.delivery)
                worker.queue.async {
                    let current = worker.delivery
                    XCTAssertEqual(worker.replica.acknowledge(projected.id, decision: .notApplied, active: current), .retired)
                    XCTAssertEqual(worker.replica.document.text, "A")
                    XCTAssertNil(worker.replica.document.nodes[worker.remote.id])
                    XCTAssertEqual(worker.replica.acknowledge(projected.id, decision: .acceptedExact, active: original), .obsolete)
                    let ops = worker.replica.record(.init(version: UUID(), text: "Ax", cursor: 2), live: true)
                    XCTAssertEqual(ops?.map(\.char), ["x"])
                    XCTAssertFalse(ops?.contains(where: \.deleted) ?? true)
                    done.fulfill()
                }
            }
        }
        wait(for: [done], timeout: 5)
    }

    func testQueuedInputSurvivesTeardownAndAdoptWithoutAnotherKeystroke() throws {
        let worker = Worker()
        let done = expectation(description: "edit is independent of transport")
        let old = worker.delivery
        let version = try XCTUnwrap(worker.lifetime.noteInput())
        let text = "A\u{5408}\u{6210}👋[mood:demo]"
        worker.queue.async { worker.lifetime.rotate() }
        worker.queue.async { worker.lifetime.rotate() }
        worker.queue.async {
            XCTAssertNotEqual(old, worker.delivery)
            XCTAssertEqual(worker.lifetime.localVersion, version)
            let ops = worker.replica.record(.init(version: version, text: text, cursor: text.utf16.count), live: false)
            XCTAssertEqual(ops, [])
            XCTAssertEqual(worker.replica.localVersion, version)
            XCTAssertEqual(worker.replica.document.nodes["local:1"]?.left, "seed:0")
            XCTAssertNil(worker.replica.document.nodes["seed:1"])
            XCTAssertEqual(worker.replica.document.text, text)
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
    }

    func testIMEAndRapidEditsRetryOnVisibleBaselineAndCloseRejectsOldAck() throws {
        let worker = Worker()
        try worker.queue.sync {
            let delivery = try XCTUnwrap(worker.delivery)
            let p = try XCTUnwrap(worker.replica.project([worker.remote], for: delivery))
            for i in 0..<100 {
                XCTAssertNil(worker.replica.record(.init(version: UUID(), text: "Ax\(i)", cursor: 4), live: true))
            }
            XCTAssertEqual(worker.replica.document.text, "A")
            XCTAssertEqual(worker.replica.acknowledge(p.id, decision: .notApplied, active: delivery), .retry)
            let latest = try XCTUnwrap(worker.replica.deferred)
            XCTAssertEqual(latest.text, "Ax99")
            let edits = try XCTUnwrap(worker.replica.record(latest, live: true))
            XCTAssertFalse(edits.contains(where: \.deleted))
            let restaged = try XCTUnwrap(worker.replica.project([worker.remote], for: delivery))
            XCTAssertTrue(restaged.text.contains("x99"))
            XCTAssertTrue(restaged.text.contains("!"))
            XCTAssertEqual(worker.replica.acknowledge(restaged.id, decision: .acceptedExact, active: delivery), .committed)
            XCTAssertEqual(worker.replica.document.text, restaged.text)
            let duplicate = try XCTUnwrap(worker.replica.project([worker.remote], for: delivery))
            XCTAssertEqual(duplicate.text, restaged.text)
            worker.lifetime.stop()
            let reopened = Worker()
            XCTAssertEqual(worker.replica.acknowledge(duplicate.id, decision: .acceptedExact, active: reopened.delivery), .obsolete)
            XCTAssertEqual(reopened.replica.document.text, "A")
        }
    }

    func testEqualTextIsNotAnIdentityProofAndNormalPeersKeepTheirAnchors() throws {
        var a = BearyRealtimeReplica(text: "A", tag: "a", version: UUID())
        var b = BearyRealtimeReplica(text: "A", tag: "b", version: UUID())
        let ops = try XCTUnwrap(a.record(.init(version: UUID(), text: "AB", cursor: 2), live: true))
        let delivery = BearyRealtimeDelivery(subscription: UUID(), revision: UUID())
        let p = try XCTUnwrap(b.project(ops, for: delivery))
        XCTAssertEqual(b.document.text, "A")
        XCTAssertEqual(p.text, "AB")
        XCTAssertEqual(b.acknowledge(p.id, decision: .acceptedExact, active: delivery), .committed)
        XCTAssertEqual(a.document.nodes, b.document.nodes)
        let other = BearyRealtimeDocument(text: "AB", deviceTag: "c")
        XCTAssertEqual(other.text, a.document.text)
        XCTAssertNotEqual(other.nodes, a.document.nodes)
        let reply = try XCTUnwrap(b.record(.init(version: UUID(), text: "ABC", cursor: 3), live: true))
        XCTAssertEqual(reply.first?.left, "a:1")
        let incoming = try XCTUnwrap(a.project(reply, for: delivery))
        XCTAssertEqual(incoming.text, "ABC")
        XCTAssertEqual(a.acknowledge(incoming.id, decision: .acceptedExact, active: delivery), .committed)
        XCTAssertEqual(a.document.nodes, b.document.nodes)
    }

    func testOfflineQueueKeepsPeerIDsTombstonesAndSequenceAcrossAdopt() throws {
        let worker = Worker()
        let ready = expectation(description: "same graph across transport changes")
        try worker.queue.sync {
            let d = try XCTUnwrap(worker.delivery)
            let p = try XCTUnwrap(worker.replica.project([worker.remote], for: d))
            XCTAssertEqual(worker.replica.acknowledge(p.id, decision: .acceptedExact, active: d), .committed)
            _ = try XCTUnwrap(worker.replica.record(.init(version: UUID(), text: "A!x", cursor: 3), live: true))
        }
        let version = try XCTUnwrap(worker.lifetime.noteInput())
        worker.queue.async { worker.lifetime.rotate() }
        worker.queue.async { worker.lifetime.rotate() }
        worker.queue.async {
            let offline = worker.replica.record(.init(version: version, text: "A!y", cursor: 3), live: false)
            XCTAssertEqual(offline, [])
            XCTAssertEqual(worker.replica.document.text, "A!y")
            XCTAssertEqual(worker.replica.localVersion, worker.lifetime.localVersion)
            XCTAssertEqual(worker.replica.document.nodes["peer:1"], worker.remote)
            XCTAssertEqual(worker.replica.document.nodes["local:1"]?.deleted, true)
            XCTAssertEqual(worker.replica.document.nodes["local:2"]?.left, "peer:1")
            XCTAssertNil(worker.replica.document.nodes["seed:1"])
            let live = worker.replica.record(.init(version: UUID(), text: "A!yz", cursor: 4), live: true)
            XCTAssertEqual(live?.map(\.id), ["local:3"])
            XCTAssertEqual(live?.first?.left, "local:2")
            ready.fulfill()
        }
        wait(for: [ready], timeout: 5)
    }

    func testAcceptedBeforeDisconnectPreservesLegacyPeerDeletionAfterReconnect() {
        for append in [false, true] {
            let worker = Worker()
            let done = expectation(description: "old peer tombstone after UI and teardown")
            worker.queue.async {
                // Use the legacy graph's actual operations in both directions.
                var peer = BearyRealtimeDocument(text: "A", deviceTag: "peer")
                let insertion = peer.applyLocalChange(newText: "A!")
                let deletion = peer.applyLocalChange(newText: "A")
                XCTAssertEqual(insertion, [worker.remote])
                XCTAssertEqual(deletion.first?.id, "peer:1")
                XCTAssertEqual(deletion.first?.deleted, true)
                guard let original = worker.delivery,
                      let p = worker.replica.project(insertion, for: original) else {
                    XCTFail("missing stage")
                    done.fulfill()
                    return
                }
                DispatchQueue.main.async {
                    XCTAssertEqual(worker.delivery, original)
                    let visible = p.text
                    XCTAssertEqual(visible, "A!")
                    let version = append ? worker.lifetime.noteInput() : nil
                    worker.queue.async { worker.lifetime.rotate() }
                    if let version {
                        worker.queue.async {
                            let input = BearyRealtimeReplica.Input(version: version, text: visible + "x", cursor: 3)
                            XCTAssertNil(worker.replica.record(input, live: false))
                        }
                    }
                    worker.queue.async {
                        defer { done.fulfill() }
                        XCTAssertTrue(worker.replica.awaitingEditor)
                        let retired = worker.delivery
                        XCTAssertNotEqual(original, retired)
                        XCTAssertEqual(worker.replica.acknowledge(p.id, decision: .acceptedExact, active: retired), .retired)
                        XCTAssertEqual(worker.replica.document.nodes["peer:1"], worker.remote)
                        XCTAssertNil(worker.replica.document.nodes["seed:1"])
                        if let version {
                            guard let input = worker.replica.deferred else { return XCTFail("lost local input") }
                            XCTAssertEqual(worker.replica.record(input, live: false), [])
                            XCTAssertEqual(worker.replica.localVersion, version)
                            XCTAssertEqual(worker.replica.document.nodes["local:1"]?.left, "peer:1")
                        }
                        XCTAssertEqual(worker.replica.document.text, append ? "A!x" : "A!")
                        XCTAssertFalse(worker.replica.awaitingEditor)
                        XCTAssertFalse(worker.replica.isFrozen)
                        worker.lifetime.rotate()
                        guard let fresh = worker.delivery,
                              let reply = worker.replica.project(deletion, for: fresh) else {
                            return XCTFail("reconnection failed")
                        }
                        XCTAssertEqual(reply.text, append ? "Ax" : "A")
                        XCTAssertEqual(worker.replica.acknowledge(p.id, decision: .unknown, active: fresh), .obsolete)
                        XCTAssertEqual(worker.replica.acknowledge(reply.id, decision: .acceptedExact, active: fresh), .committed)
                        XCTAssertEqual(worker.replica.document.nodes["peer:1"]?.deleted, true)
                        // Negative control: identical visible text, different node IDs.
                        var reseeded = BearyRealtimeDocument(text: visible, deviceTag: "local")
                        reseeded.merge(deletion)
                        XCTAssertEqual(reseeded.text, "A!")
                    }
                }
            }
            wait(for: [done], timeout: 5)
        }
    }

    func testAcceptedWithDeferredLiveInputUsesPeerAnchorOnce() throws {
        let worker = Worker()
        let active = try XCTUnwrap(worker.delivery)
        let p = try XCTUnwrap(worker.replica.project([worker.remote], for: active))
        for text in ["A!x", "A!xy"] {
            XCTAssertNil(worker.replica.record(.init(version: UUID(), text: text, cursor: text.utf16.count), live: true))
        }
        XCTAssertEqual(worker.replica.acknowledge(p.id, decision: .acceptedExact, active: active), .committed)
        let latest = try XCTUnwrap(worker.replica.deferred)
        let batch = try XCTUnwrap(worker.replica.record(latest, live: true))
        XCTAssertEqual(batch.map(\.char), ["x", "y"])
        XCTAssertEqual(batch.first?.left, "peer:1")
        XCTAssertFalse(batch.contains(where: \.deleted))
        XCTAssertNil(worker.replica.deferred)
        XCTAssertEqual(worker.replica.document.text, "A!xy")
    }

    func testUnknownRenderAndInexactDeferredDiffFreezeOnlyThatReplica() throws {
        for unknown in [false, true] {
            let worker = Worker()
            let active = try XCTUnwrap(worker.delivery)
            let p = try XCTUnwrap(worker.replica.project([worker.remote], for: active))
            // local:1 sorts behind peer:1 so the interior edit cannot round-trip.
            let input = BearyRealtimeReplica.Input(version: UUID(), text: "Ax!", cursor: 2)
            XCTAssertNil(worker.replica.record(input, live: true))
            worker.lifetime.rotate()
            let rotated = try XCTUnwrap(worker.delivery)
            if unknown {
                XCTAssertEqual(worker.replica.acknowledge(p.id, decision: .unknown, active: rotated), .freeze)
                XCTAssertEqual(worker.replica.document.text, "A")
            } else {
                XCTAssertEqual(worker.replica.acknowledge(p.id, decision: .acceptedExact, active: rotated), .retired)
                XCTAssertNil(worker.replica.record(input, live: false))
                XCTAssertEqual(worker.replica.document.text, "A!")
                XCTAssertEqual(worker.replica.document.nodes["peer:1"], worker.remote)
            }
            XCTAssertTrue(worker.replica.isFrozen)
            XCTAssertNil(worker.replica.project([worker.remote], for: rotated))
            XCTAssertNil(worker.replica.record(input, live: true))
            XCTAssertNotEqual(worker.replica.localVersion, input.version)
            XCTAssertFalse(Worker().replica.isFrozen)
        }
    }

    func testInexactOfflineChangeCannotReseedOrAdvertiseTheWrongVersion() throws {
        let version = UUID()
        var replica = BearyRealtimeReplica(text: "AB", tag: "a", version: version)
        let original = replica.document.nodes
        // With legacy ordering seed:1 sorts before a:1, so this insertion
        // cannot be represented by the existing single difference.
        XCTAssertNil(replica.record(.init(version: UUID(), text: "AxB", cursor: 2), live: false))
        XCTAssertEqual(replica.document.nodes, original)
        XCTAssertEqual(replica.localVersion, version)
        let recovered = UUID()
        XCTAssertEqual(replica.record(.init(version: recovered, text: "ABx", cursor: 3), live: false), [])
        XCTAssertEqual(replica.localVersion, recovered)
        XCTAssertEqual(replica.document.nodes["a:1"]?.left, "seed:1")
    }
}

final class BearyDraftSendCycleTests: XCTestCase {
    func testOldEngineCannotFinishOrOwnNewCycleAfterReset() {
        final class EngineFixture {}
        let oldEngine = EngineFixture(), newEngine = EngineFixture()
        // Old event passed an outer check before reset.
        let old = BearyDraftSendCycle(engine: oldEngine)
        var current = BearyDraftSendCycle(engine: newEngine)
        let newToken = current.token
        XCTAssertFalse(current.finish(engine: oldEngine))
        XCTAssertEqual(current.depth, 1)
        XCTAssertFalse(current.permits(engine: oldEngine, token: old.token))
        XCTAssertFalse(current.permits(engine: newEngine, token: old.token))
        XCTAssertTrue(current.permits(engine: newEngine, token: newToken))
        XCTAssertTrue(current.finish(engine: newEngine))
    }

    func testOverlappingUnidentifiedSDKCyclesFailClosedUntilBothFinish() {
        final class EngineFixture {}
        let engine = EngineFixture()
        var cycle = BearyDraftSendCycle(engine: engine)
        XCTAssertTrue(cycle.permits(engine: engine, token: cycle.token))
        cycle.overlap()
        XCTAssertFalse(cycle.permits(engine: engine, token: cycle.token))
        XCTAssertFalse(cycle.finish(engine: engine))
        XCTAssertFalse(cycle.permits(engine: engine, token: cycle.token))
        XCTAssertTrue(cycle.finish(engine: engine))
        let next = BearyDraftSendCycle(engine: engine)
        XCTAssertNotEqual(next.token, cycle.token)
        XCTAssertTrue(next.permits(engine: engine, token: next.token))
    }
}

// The production worker runs on synthetic files, with its draft store redirected.
final class BearyRecordingRecoveryTests: XCTestCase {
    private var root: URL!
    private var tmp: URL { root.appendingPathComponent("tmp") }
    private var library: URL { root.appendingPathComponent("voice") }
    private var store: URL { root.appendingPathComponent("drafts.json") }
    private let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        for url in [tmp, library] { try fm.createDirectory(at: url, withIntermediateDirectories: true) }
        try write([])
    }

    override func tearDownWithError() throws { try fm.removeItem(at: root) }

    private func write(_ drafts: [BearyDraft]) throws {
        try XCTUnwrap(BearyStoreSchema.encodeArray(drafts, encoder: JSONEncoder())).writeAtomically(to: store)
    }

    private func read() -> [BearyDraft]? {
        guard let bytes = try? Data(contentsOf: store) else { return nil }
        return BearyStoreSchema.decodeArrayForCompleteExport(BearyDraft.self, from: bytes, decoder: JSONDecoder())
    }

    private func recovery(userId: Int? = nil) -> BearyRecordingRecovery {
        var worker = BearyRecordingRecovery(tmp: tmp, directory: library,
            ticket: BearyLocalClearDurableState.captureLocalMutation())
        worker.readDrafts = { self.read() }
        worker.fence = BearyPeoplePublicationFence()
        worker.owner = .init(userId: userId, resolvedGuest: userId == nil, bucket: -1, fence: worker.fence)
        worker.draftDestination = { self.store }
        worker.readEntries = { _ in [] }
        worker.readTrash = { [] }
        worker.writeDrafts = { rows in (try? self.write(rows)) != nil }
        return worker
    }

    private func recording() throws -> URL {
        let url = tmp.appendingPathComponent("beary-voice-record-" + UUID().uuidString + ".m4a")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1))
        let samples = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 132300))
        samples.frameLength = 132300
        let channel = try XCTUnwrap(samples.floatChannelData?[0])
        for i in 0..<132300 { channel[i] = Float(sin(Double(i) * 0.03) * 0.05) }
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1
        ])
        try file.write(from: samples)
        return url
    }

    func testLegacyCopySaveReadbackAndRestart() throws {
        for failure in ["copy", "save", "readback", "metadata"] {
            let source = try recording()
            let bytes = try Data(contentsOf: source)
            let previous = Set(try XCTUnwrap(read()).map { $0.draftId })
            var first = recovery()
            switch failure {
            case "copy": first.copy = { _, _ in throw CocoaError(.fileWriteOutOfSpace) }
            case "save": first.writeDrafts = { _ in false }
            case "readback":
                var written = false
                first.writeDrafts = { rows in written = true; return (try? self.write(rows)) != nil }
                first.readDrafts = { written ? nil : self.read() }
            default: first.duration = { _ in nil }
            }
            first.recoverLegacy()
            XCTAssertEqual(try Data(contentsOf: source), bytes)
            XCTAssertEqual(read()?.count, previous.count + (failure == "readback" ? 1 : 0))
            recovery().recoverLegacy()
            recovery().recoverLegacy()
            let rows = try XCTUnwrap(read()).filter { !previous.contains($0.draftId) }
            XCTAssertEqual(rows.count, 1)
            let row = try XCTUnwrap(rows.first)
            let voice = try XCTUnwrap(row.voice)
            XCTAssertEqual(voice.duration, 3)
            XCTAssertTrue(row.deviceOnly)
            XCTAssertEqual(try Data(contentsOf: library.appendingPathComponent(voice.voiceId + ".m4a")), bytes)
            XCTAssertFalse(fm.fileExists(atPath: source.path))
        }
    }

    func testCompletedStageSurvivesInterruptedRenameAndTmpPurge() throws {
        let source = try recording()
        let original = try Data(contentsOf: source)
        var first = recovery()
        first.copy = { src, dst in
            try self.fm.copyItem(at: src, to: dst)
            throw CocoaError(.fileWriteUnknown)
        }
        first.recoverLegacy()
        XCTAssertEqual(read()?.count, 0)
        XCTAssertEqual(try Data(contentsOf: source), original)
        try fm.removeItem(at: source)
        recovery().recoverLegacy()
        let voice = try XCTUnwrap(read()?.first?.voice)
        XCTAssertEqual(try Data(contentsOf: library.appendingPathComponent(voice.voiceId + ".m4a")), original)
        XCTAssertEqual(read()?.count, 1)
    }

    func testIdenticalLegacyBytesAreTwoSourcesAndClearRetiresFailedTransfers() throws {
        let original = try recording()
        try fm.copyItem(at: original, to: tmp.appendingPathComponent("beary-voice-record-other.m4a"))
        recovery().recoverLegacy()
        XCTAssertEqual(Set(try XCTUnwrap(read()).compactMap { $0.voice?.voiceId }).count, 2)
        let pending = try recording()
        var first = recovery()
        first.writeDrafts = { _ in false }
        first.recoverLegacy()
        XCTAssertTrue(fm.fileExists(atPath: pending.path))
        let empty = tmp.appendingPathComponent("beary-voice-record-empty.m4a")
        try Data().write(to: empty)
        XCTAssertEqual(BearyRecordingRecovery.clearLegacy(in: tmp), 0)
        XCTAssertFalse(fm.fileExists(atPath: empty.path))
        try fm.removeItem(at: library)
        try write([])
        recovery().recoverLegacy()
        XCTAssertEqual(read()?.count, 0)
    }

    func testUncertainReceiptCannotRecreateDeletedDraftOrRemoveChangedBytes() throws {
        let source = try recording()
        var first = recovery()
        var written = false
        first.writeDrafts = { rows in written = true; return (try? self.write(rows)) != nil }
        first.readDrafts = { written ? nil : self.read() }
        first.recoverLegacy()
        let row = try XCTUnwrap(read()?.first)
        let audio = library.appendingPathComponent(try XCTUnwrap(row.voice).voiceId + ".m4a")
        try write([])
        recovery().recoverLegacy()
        XCTAssertEqual(read()?.count, 0)
        XCTAssertTrue(fm.fileExists(atPath: source.path))
        try write([row, row])
        recovery().recoverLegacy()
        XCTAssertTrue(fm.fileExists(atPath: source.path))
        try write([row])
        try Data([1, 2, 3]).writeAtomically(to: audio)
        recovery().recoverLegacy()
        XCTAssertTrue(fm.fileExists(atPath: source.path))
    }

    private typealias Origin = BearyRecordingRecovery.Origin

    private func marked(_ origin: Origin?) throws -> (voice: BearyDraftVoiceItem, url: URL, audio: URL) {
        let id = UUID().uuidString
        let audio = library.appendingPathComponent(id + ".m4a")
        let url = library.appendingPathComponent(id + BearyRecordingRecovery.suffix)
        try fm.moveItem(at: recording(), to: audio)
        if let origin {
            XCTAssertTrue(BearyRecordingRecovery.Marker.begin(voiceId: id, createdAtMs: 5_000,
                accountId: origin.accountId, origin: origin, at: url))
            BearyRecordingRecovery.Marker.bindUnpublishedAudio(audio)
        } else {
            try BearyRecordingRecovery.Marker(voiceId: id, createdAtMs: 5_000,
                version: nil, origin: nil).write(to: url)
        }
        return (BearyDraftVoiceItem(voiceId: id, duration: 3), url, audio)
    }

    private func localEntry() throws -> Entry {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(Entry.self, from: Data(
            #"{"id":"old","content":"original","device_only":true,"created_at":1000}"#.utf8))
    }

    // Same pre-materialization gate, CK mapper, LAN encoder and hash extractor as production.
    // A non-private control must reach the byte reader so an empty spy cannot pass by accident.
    private func checkOutbound(_ rows: [BearyDraft], audio: URL, expected: Int = 0) throws {
        var bytes = 0
        var expectedHashes: [String] = []
        let records = BearyDraftSync.outboundRecords(rows, accountId: -1, shouldContinue: { true }) { row, _ in
            guard let data = try? Data(contentsOf: audio) else { XCTFail("fixture missing"); return (row, nil) }
            let hash = BearyCrypto.sha256Hex(data)
            bytes += data.count
            expectedHashes.append(hash)
            return (row, hash)
        }
        let cloud = records.map { BearyCloudKitRecord.record(forDraftRecord: $0) }
        let lan = try XCTUnwrap(BearyLANJSON.array(from: records))
        let hashes = records.flatMap { BearyDraftSync.mediaHashes(inPayload: $0.payload) }
        XCTAssertEqual(cloud.count, expected)
        XCTAssertEqual(lan.count, expected)
        XCTAssertEqual(hashes, expectedHashes)
        XCTAssertEqual(hashes.count, expected)
        if expected == 0 { XCTAssertEqual(bytes, 0) }
        else { XCTAssertEqual(bytes, try Data(contentsOf: audio).count) }
    }

    func testDeviceOnlyEditCheckpointSurvivesRestartWithoutOutboundDraft() throws {
        var entry = try localEntry()
        entry.authorId = 73
        XCTAssertTrue(entry.isDeviceOnly)
        let worker = recovery(userId: 73)
        let document = BearyRecordingRecovery.EditorDocument(BearyDraftDocumentIdentity(),
            session: .init(accountId: 73, sessionGeneration: 1, authEpoch: 1), ticket: worker.ticket, fence: worker.fence)
        let capture = try XCTUnwrap(document.capture(.microphone, accountId: 73, fresh: nil,
            owner: worker.owner, entry: entry, draftId: nil, request: nil, deviceOnly: entry.isDeviceOnly))
        let media = try marked(capture.origin)
        let original = try Data(contentsOf: media.audio)
        let url = root.appendingPathComponent("beary_edit_checkpoint_-1_old.json")
        let checkpoint = BearyDraftStore.BearyEditCheckpoint(entryId: "old", accountId: 73,
            content: "edited text", title: nil, weather: nil, temperature: nil, locationName: nil,
            locationDistrict: nil, locationLatitude: nil, locationLongitude: nil, images: [],
            voice: media.voice, updatedAt: 7)
        XCTAssertTrue(BearyDraftStore.writeEditCheckpoint(checkpoint, to: url))
        let saved = try Data(contentsOf: url)
        for _ in 0..<2 {
            var restarted = recovery(userId: 73)
            restarted.readEntries = { [entry] _ in [entry] }
            restarted.recoverReferences(before: 10_000)
            let rows = try XCTUnwrap(read())
            XCTAssertTrue(rows.isEmpty)
            try checkOutbound(rows, audio: media.audio)
            XCTAssertEqual(try Data(contentsOf: url), saved)
            XCTAssertEqual(try Data(contentsOf: media.audio), original)
            XCTAssertEqual(entry.content, "original")
            XCTAssertFalse(fm.fileExists(atPath: media.url.path))
        }
    }

    func testUncertainCheckpointOwnerArchiveAndLegacyNeverCreateAnOutgoingRow() throws {
        let unknown = try marked(nil)
        let edit = try marked(Origin(kind: .entry, documentId: "old", accountId: -1, deviceOnly: true))
        let fresh = try marked(Origin.composer(.microphone, accountId: -1, owner: recovery().owner,
            entry: nil, draftId: nil, request: nil, deviceOnly: false))
        let bad = root.appendingPathComponent("beary_edit_checkpoint_-1_unrelated.json")
        try Data("{".utf8).write(to: bad)
        recovery().recoverReferences(before: 10_000)
        XCTAssertEqual(read()?.count, 0)
        try fm.removeItem(at: bad)
        var unreadable = recovery()
        unreadable.readEntries = { _ in nil }
        unreadable.recoverReferences(before: 10_000)
        unreadable = recovery()
        unreadable.readDrafts = { nil }
        unreadable.recoverReferences(before: 10_000)
        XCTAssertEqual(read()?.count, 0)
        XCTAssertTrue(fm.fileExists(atPath: fresh.url.path))
        for _ in 0..<2 { recovery().recoverReferences(before: 10_000) }
        for held in [unknown, edit] {
            XCTAssertTrue(fm.fileExists(atPath: held.url.path))
            XCTAssertTrue(fm.fileExists(atPath: held.audio.path))
        }
        let rows = try XCTUnwrap(read())
        XCTAssertEqual(rows.count, 1)
        var control = try XCTUnwrap(rows.first)
        XCTAssertEqual(control.voice?.voiceId, fresh.voice.voiceId)
        XCTAssertTrue(control.deviceOnly)
        XCTAssertFalse(fm.fileExists(atPath: fresh.url.path))
        try checkOutbound(rows, audio: fresh.audio)
        control.deviceOnly = false
        try checkOutbound([control], audio: fresh.audio, expected: 1)
    }

    func testExistingDraftAndPublishedOwnerOnlyRetireTheirMarkers() throws {
        let draft = try marked(Origin.composer(.microphone, accountId: -1, owner: recovery().owner,
            entry: nil, draftId: nil, request: nil, deviceOnly: false))
        var row = BearyRecordingRecovery.localDraft(draft.voice, id: UUID().uuidString,
                                                     request: BearyDraftStore.newClientReq())
        row.content = "existing"
        row.deviceOnly = false
        try write([row])
        var entry = try localEntry()
        let published = try marked(Origin(kind: .entry, documentId: entry.id, accountId: -1, deviceOnly: true))
        entry.voiceKey = BearyCrypto.sha256Hex(try Data(contentsOf: published.audio))
        var worker = recovery()
        worker.readEntries = { [entry] _ in [entry] }
        worker.recoverReferences(before: 10_000)
        XCTAssertEqual(read()?.map { $0.content }, ["existing"])
        for media in [draft, published] {
            XCTAssertFalse(fm.fileExists(atPath: media.url.path))
            XCTAssertTrue(fm.fileExists(atPath: media.audio.path))
        }
    }

    func testCheckpointOwnerMismatchAndDeletedRecoveryStayPending() throws {
        let entry = try localEntry()
        let media = try marked(Origin(kind: .entry, documentId: entry.id, accountId: 10, deviceOnly: true))
        let url = root.appendingPathComponent("beary_edit_checkpoint_-1_old.json")
        let checkpoint = BearyDraftStore.BearyEditCheckpoint(entryId: "old", accountId: 11,
            content: "other owner", title: nil, weather: nil, temperature: nil, locationName: nil,
            locationDistrict: nil, locationLatitude: nil, locationLongitude: nil, images: [],
            voice: media.voice, updatedAt: 7)
        XCTAssertTrue(BearyDraftStore.writeEditCheckpoint(checkpoint, to: url))
        var worker = recovery(userId: 10)
        worker.readEntries = { _ in [entry] }
        worker.recoverReferences(before: 10_000)
        XCTAssertTrue(fm.fileExists(atPath: media.url.path))
        XCTAssertEqual(read()?.count, 0)
        let fresh = try marked(Origin.composer(.microphone, accountId: 10, owner: recovery(userId: 10).owner,
            entry: nil, draftId: nil, request: nil, deviceOnly: true))
        worker.readDrafts = {
            guard let rows = self.read(), !rows.contains(where: { $0.voice?.voiceId == fresh.voice.voiceId })
            else { return nil }
            return rows
        }
        worker.recoverReferences(before: 10_000)
        XCTAssertEqual(read()?.count, 1)
        try write([])
        recovery(userId: 10).recoverReferences(before: 10_000)
        XCTAssertTrue(fm.fileExists(atPath: fresh.url.path))
        XCTAssertTrue(fm.fileExists(atPath: fresh.audio.path))
        XCTAssertEqual(read()?.count, 0)
    }

    func testMarkerFailureRetryReadbackAndClear() throws {
        let media = try marked(Origin.composer(.microphone, accountId: -1, owner: recovery().owner,
            entry: nil, draftId: nil, request: nil, deviceOnly: true))
        let retired = BearyRecordingRecovery(tmp: tmp, directory: library, ticket: nil)
        retired.recoverReferences(before: 10_000)
        recovery().recoverReferences(before: 5_000)
        var failed = recovery()
        failed.draftDestination = { nil }
        failed.recoverReferences(before: 10_000)
        XCTAssertEqual(read()?.count, 0)
        var reads = 0
        var uncertain = recovery()
        uncertain.readDrafts = { reads += 1; return reads == 1 ? self.read() : nil }
        uncertain.recoverReferences(before: 10_000)
        XCTAssertEqual(read()?.count, 1)
        XCTAssertTrue(fm.fileExists(atPath: media.url.path))
        recovery().recoverReferences(before: 10_000)
        XCTAssertEqual(read()?.count, 1)
        XCTAssertFalse(fm.fileExists(atPath: media.url.path))
        try fm.removeItem(at: library)
        try write([])
        recovery().recoverReferences(before: 10_000)
        XCTAssertEqual(read()?.count, 0)
        XCTAssertFalse(fm.fileExists(atPath: library.path))
    }

    func testResetAndFirstOpenUseEditorProofThroughCaptureFilesAndRestart() throws {
        typealias Marker = BearyRecordingRecovery.Marker
        for user in [Int(73), nil] {
            let worker = recovery(userId: user)
            let session = BearyBookmarkProjection.Owner(accountId: user ?? -1, sessionGeneration: 4, authEpoch: 7)
            var identity = BearyDraftDocumentIdentity()
            for reset in [false, true] {
                if reset { identity.replace() }
                let document = BearyRecordingRecovery.EditorDocument(identity, session: session,
                    ticket: worker.ticket, fence: worker.fence)
                for action in [Origin.Action.microphone, .imported] {
                    let capture = try XCTUnwrap(document.capture(action, accountId: reset ? nil : session.accountId,
                        fresh: reset ? session : nil, owner: worker.owner, entry: nil, draftId: nil,
                        request: nil, deviceOnly: false))
                    XCTAssertEqual(capture.origin.localOwner, session.accountId)
                    XCTAssertTrue(capture.document.accepts(identity, current: session, ticket: worker.ticket, fence: worker.fence))
                    let source = try recording()
                    let id: String
                    if action == .microphone {
                        let reserved = BearyLocalClearDurableState.withLocalMutation(capture.document.ticket) {
                            Marker.reserve(in: library, accountId: capture.origin.accountId, origin: capture.origin, ext: "m4a")
                        }
                        let file = try XCTUnwrap(reserved ?? nil)
                        id = file.voiceId
                        try fm.copyItem(at: source, to: file.url)
                        Marker.bindUnpublishedAudio(file.url)
                    } else {
                        let file = try XCTUnwrap(Marker.importAudio(from: source, accountId: capture.origin.accountId,
                            origin: capture.origin, clearTicket: capture.document.ticket) { self.library })
                        id = file.voiceId
                    }
                    let marker = library.appendingPathComponent(id + BearyRecordingRecovery.suffix)
                    let audio = library.appendingPathComponent(id + ".m4a")
                    let initial = try Data(contentsOf: marker)
                    let count = try XCTUnwrap(read()).count
                    recovery(userId: 99).recoverReferences(before: Int.max)
                    XCTAssertEqual(read()?.count, count)
                    XCTAssertEqual(try Data(contentsOf: marker), initial)
                    for _ in 0..<2 {
                        recovery(userId: user).recoverReferences(before: Int.max)
                        let rows = try XCTUnwrap(read())
                        let row = try XCTUnwrap(rows.first { $0.voice?.voiceId == id })
                        XCTAssertEqual(rows.count, count + 1)
                        XCTAssertTrue(row.hasContent && row.deviceOnly)
                        XCTAssertFalse(fm.fileExists(atPath: marker.path))
                        XCTAssertEqual(try Data(contentsOf: audio), try Data(contentsOf: source))
                        try checkOutbound(rows, audio: audio)
                    }
                }
            }
        }
    }

    func testEditorProofCannotBeReboundByPermissionOrPickerCallbacks() throws {
        typealias Session = BearyBookmarkProjection.Owner
        let account = Session(accountId: 73, sessionGeneration: 1, authEpoch: 4)
        let other = Session(accountId: 99, sessionGeneration: 2, authEpoch: 5)
        var identity = BearyDraftDocumentIdentity()
        identity.replace()
        let worker = recovery(userId: 73)
        let document = BearyRecordingRecovery.EditorDocument(identity, session: account,
            ticket: worker.ticket, fence: worker.fence)
        for action in [Origin.Action.microphone, .imported] {
            func start(_ id: Int?, fresh: Session?) -> BearyRecordingRecovery.Capture? {
                document.capture(action, accountId: id, fresh: fresh, owner: worker.owner, entry: nil,
                                 draftId: nil, request: nil, deviceOnly: false)
            }
            XCTAssertNil(start(nil, fresh: nil))
            XCTAssertNil(start(-1, fresh: account))
            XCTAssertNil(start(nil, fresh: other))
            XCTAssertNil(start(99, fresh: nil))
            let capture = try XCTUnwrap(start(nil, fresh: account))
            for invalid in [other, Session(accountId: 73, sessionGeneration: 2, authEpoch: 4),
                            Session(accountId: 73, sessionGeneration: 1, authEpoch: 6)] {
                XCTAssertFalse(capture.document.accepts(identity, current: invalid, ticket: worker.ticket, fence: worker.fence))
            }
            XCTAssertFalse(capture.document.accepts(identity, current: account, ticket: nil, fence: worker.fence))
            var next = identity
            next.replace()
            XCTAssertFalse(capture.document.accepts(next, current: account, ticket: worker.ticket, fence: worker.fence))
        }
        let draft = try XCTUnwrap(document.capture(.imported, accountId: 73, fresh: nil, owner: worker.owner,
            entry: nil, draftId: "existing", request: "original", deviceOnly: true))
        XCTAssertEqual(draft.origin.kind, .draft)
        XCTAssertEqual(draft.origin.clientReq, "original")
        let entry = try localEntry()
        let edit = try XCTUnwrap(document.capture(.microphone, accountId: 73, fresh: nil, owner: worker.owner,
            entry: entry, draftId: nil, request: nil, deviceOnly: false))
        XCTAssertTrue(edit.origin.owns(entry))
        worker.fence.retirePreparedRow(ownerChanged: true)
        XCTAssertFalse(edit.document.accepts(identity, current: account, ticket: worker.ticket, fence: worker.fence))
        XCTAssertFalse(draft.document.accepts(identity, current: account, ticket: worker.ticket, fence: worker.fence))
        let source = try recording()
        XCTAssertNil(BearyRecordingRecovery.Marker.importAudio(from: source, accountId: 73, origin: draft.origin,
            clearTicket: nil) { self.library })
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: library.path).isEmpty)
    }

    func testNewComposerCaptureBeforeFirstSaveForSignedInAndNilGuest() throws {
        for user in [Int(73), nil] {
            let worker = recovery(userId: user)
            let owner = try XCTUnwrap(worker.owner)
            for action in [Origin.Action.microphone, .imported] {
                let origin = Origin.composer(action, accountId: user, owner: owner, entry: nil,
                                             draftId: nil, request: nil, deviceOnly: false)
                let media = try marked(origin)
                let bytes = try Data(contentsOf: media.audio)
                let count = try XCTUnwrap(read()).count
                recovery(userId: 99).recoverReferences(before: 10_000)
                XCTAssertEqual(read()?.count, count)
                XCTAssertTrue(fm.fileExists(atPath: media.url.path))
                for _ in 0..<2 {
                    recovery(userId: user).recoverReferences(before: 10_000)
                    let rows = try XCTUnwrap(read())
                    XCTAssertEqual(rows.count, count + 1)
                    let row = try XCTUnwrap(rows.first { $0.voice?.voiceId == media.voice.voiceId })
                    XCTAssertTrue(row.deviceOnly && row.hasContent && row.committedReceipt == nil)
                    XCTAssertEqual(try Data(contentsOf: media.audio), bytes)
                    XCTAssertFalse(fm.fileExists(atPath: media.url.path))
                    try checkOutbound(rows, audio: media.audio)
                }
            }
        }
    }

    func testDraftSourceRequestAndPrivateTextSurviveRecovery() throws {
        for user in [Int(73), nil] {
            let worker = recovery(userId: user)
            let request = BearyDraftStore.newClientReq()
            let session = BearyBookmarkProjection.Owner(accountId: user ?? -1, sessionGeneration: 1, authEpoch: 1)
            let document = BearyRecordingRecovery.EditorDocument(BearyDraftDocumentIdentity(), session: session,
                ticket: worker.ticket, fence: worker.fence)
            let capture = try XCTUnwrap(document.capture(.imported, accountId: session.accountId, fresh: nil,
                owner: worker.owner, entry: nil, draftId: "same", request: request, deviceOnly: true))
            let media = try marked(capture.origin)
            var source = BearyRecordingRecovery.localDraft(media.voice, id: "same", request: "other")
            source.content = "synthetic private text"
            source.updatedAt = 1
            source.voice = nil
            try write([source])
            worker.recoverReferences(before: 10_000)
            XCTAssertNil(read()?.first?.voice)
            XCTAssertTrue(fm.fileExists(atPath: media.url.path))
            source.clientReq = request
            try write([source])
            for _ in 0..<2 {
                recovery(userId: user).recoverReferences(before: 10_000)
                let rows = try XCTUnwrap(read())
                XCTAssertEqual(rows.count, 1)
                XCTAssertEqual(rows.first?.content, source.content)
                XCTAssertEqual(rows.first?.clientReq, request)
                XCTAssertEqual(rows.first?.voice?.voiceId, media.voice.voiceId)
                try checkOutbound(rows, audio: media.audio)
            }
        }
    }

    func testNoOwnerProofAndUncheckpointedEditRemainHeld() throws {
        var worker = recovery(userId: 73)
        var entry = try localEntry()
        entry.authorId = 73
        worker.readEntries = { [entry] _ in [entry] }
        let unresolved = BearyRecordingRecovery.Owner(userId: nil, resolvedGuest: false, bucket: -1)
        XCTAssertNil(unresolved)
        let guest = try marked(Origin.composer(.microphone, accountId: nil, owner: unresolved,
            entry: nil, draftId: nil, request: nil, deviceOnly: false))
        let edit = try marked(Origin.composer(.imported, accountId: 73, owner: worker.owner,
            entry: entry, draftId: nil, request: nil, deviceOnly: true))
        let old = try marked(Origin(kind: .newDraft, documentId: nil, accountId: nil, deviceOnly: false))
        for _ in 0..<2 {
            worker.recoverReferences(before: 10_000)
            recovery().recoverReferences(before: 10_000)
        }
        for item in [guest, edit, old] {
            XCTAssertTrue(fm.fileExists(atPath: item.url.path))
            XCTAssertTrue(fm.fileExists(atPath: item.audio.path))
        }
        XCTAssertEqual(read()?.count, 0)
        try checkOutbound(try XCTUnwrap(read()), audio: edit.audio)
    }

    func testChangedEntryOwnerDuringProbeOrBeforeRetirementCannotConsumeMarker() throws {
        var worker = recovery(userId: 73)
        var entry = try localEntry()
        entry.authorId = 73
        let media = try marked(Origin.composer(.imported, accountId: 73, owner: worker.owner,
            entry: entry, draftId: nil, request: nil, deviceOnly: true))
        entry.voiceKey = BearyCrypto.sha256Hex(try Data(contentsOf: media.audio))
        var other = entry
        other.authorId = 99
        other.updatedAt = 6_000
        var reads = 0
        worker.readEntries = { _ in reads += 1; return reads == 1 ? [entry] : [other] }
        worker.recoverReferences(before: 10_000)
        XCTAssertEqual(reads, 2)
        XCTAssertTrue(fm.fileExists(atPath: media.url.path))
        worker.readEntries = { _ in [other] }
        worker.recoverReferences(before: 10_000)
        XCTAssertTrue(fm.fileExists(atPath: media.url.path))
        worker.readEntries = { _ in [entry] }
        let fence = worker.fence
        worker.beforeInstall = { _ in fence.begin(); fence.end() }
        worker.recoverReferences(before: 10_000)
        XCTAssertTrue(fm.fileExists(atPath: media.url.path))
        worker.beforeInstall = nil
        worker.recoverReferences(before: 10_000)
        XCTAssertFalse(fm.fileExists(atPath: media.url.path))
        XCTAssertTrue(fm.fileExists(atPath: media.audio.path))
        XCTAssertEqual(read()?.count, 0)
    }

    func testOwnerPublicationAndClearRetirementRejectStagedDraftAndAllowSafeRestart() throws {
        let media = try marked(Origin.composer(.microphone, accountId: 73, owner: recovery(userId: 73).owner,
            entry: nil, draftId: nil, request: nil, deviceOnly: false))
        let initial = try Data(contentsOf: media.url)
        for scenario in 0..<3 {
            var worker = recovery(userId: 73)
            let fence = worker.fence
            var attempted = false
            worker.beforeInstall = { _ in
                attempted = true
                switch scenario {
                case 0: fence.begin(); fence.end()
                case 1: fence.retirePreparedRow(ownerChanged: true)
                default: fence.retirePreparedRow() // same invalidation used by markUnresolved
                }
            }
            worker.recoverReferences(before: 10_000)
            XCTAssertTrue(attempted)
            XCTAssertEqual(read()?.count, 0)
            XCTAssertEqual(try Data(contentsOf: media.url), initial)
        }
        var worker = recovery(userId: 73)
        let fence = worker.fence
        worker.beforeInstall = { url in
            if url == media.url { fence.retirePreparedRow(ownerChanged: true) }
        }
        worker.recoverReferences(before: 10_000)
        XCTAssertEqual(read()?.count, 1)
        XCTAssertTrue(fm.fileExists(atPath: media.url.path))
        recovery(userId: 99).recoverReferences(before: 10_000)
        XCTAssertTrue(fm.fileExists(atPath: media.url.path))
        recovery(userId: 73).recoverReferences(before: 10_000)
        XCTAssertFalse(fm.fileExists(atPath: media.url.path))
        XCTAssertEqual(read()?.count, 1)
        try checkOutbound(try XCTUnwrap(read()), audio: media.audio)
    }

    func testSyncableSourceNeverReceivesRecoveredMediaOrLosesText() throws {
        let worker = recovery(userId: 73)
        let request = BearyDraftStore.newClientReq()
        let media = try marked(Origin.composer(.microphone, accountId: 73, owner: worker.owner,
            entry: nil, draftId: "source", request: request, deviceOnly: false))
        var source = BearyRecordingRecovery.localDraft(media.voice, id: "source", request: request)
        source.voice = nil
        source.content = "synthetic original"
        source.updatedAt = 1
        source.deviceOnly = false
        try write([source])
        worker.recoverReferences(before: 10_000)
        let rows = try XCTUnwrap(read())
        XCTAssertEqual(rows.count, 2)
        let preserved = try XCTUnwrap(rows.first { $0.draftId == "source" })
        XCTAssertNil(preserved.voice)
        XCTAssertEqual(preserved.content, source.content)
        XCTAssertFalse(preserved.deviceOnly)
        let restored = try XCTUnwrap(rows.first { $0.voice?.voiceId == media.voice.voiceId })
        XCTAssertTrue(restored.deviceOnly && restored.hasContent)
        try checkOutbound([restored], audio: media.audio)
    }

    private typealias DraftFiles = BearyDraftStore.CommitFiles
    private typealias ProofMarker = BearyRecordingRecovery.Marker

    private func temporaryDraftFiles() -> DraftFiles {
        var version: UInt64 = 0
        return DraftFiles(destination: { self.store }, voiceDirectory: library, load: {
            if !self.fm.fileExists(atPath: self.store.path) { return [] }
            return self.read()
        }, version: { version }, committed: { version += 1 }, localSave: { _ in })
    }

    private func syncableRecording(_ id: String, request: String = BearyDraftStore.newClientReq()) throws
        -> (draft: BearyDraft, marker: ProofMarker, audio: URL, url: URL) {
        let media = try marked(Origin.composer(.microphone, accountId: 73, owner: recovery(userId: 73).owner,
            entry: nil, draftId: nil, request: request, deviceOnly: false))
        var draft = BearyRecordingRecovery.localDraft(media.voice, id: id, request: request)
        draft.deviceOnly = false
        draft.content = "local text"
        let marker = try JSONDecoder().decode(ProofMarker.self, from: Data(contentsOf: media.url))
        XCTAssertTrue(marker.isUnpublished(media.audio))
        return (draft, marker, media.audio, media.url)
    }

    private func applyRemote(_ draft: BearyDraft, deleted: Bool, files: DraftFiles) throws -> Bool {
        let snapshot = try XCTUnwrap(files.load())
        let record = BearyDraftSyncRecord(draftId: draft.draftId, title: draft.title, content: draft.content,
            payload: try XCTUnwrap(BearyDraftSync.payloadJSON(for: draft)),
            updatedAt: BearyDraftSync.updatedAtMs(of: draft) + 1000, deleted: deleted ? 1 : 0)
        let outcome = BearyDraftSync.merge(records: [record], localDrafts: snapshot)
        if deleted { XCTAssertEqual(outcome.deletedIds, [draft.draftId]) }
        else { XCTAssertEqual(outcome.upserts.first?.voice?.voiceId, draft.voice?.voiceId) }
        return BearyDraftStore.applySyncedDrafts(upserts: outcome.upserts, deletedIds: outcome.deletedIds,
            files: files, expectedVersion: files.version())
    }

    func testEmptyDraftDeletePreservesExactlyTheUndoAttachmentBytes() throws {
        let payload = Data("%PDF-1.4 synthetic undo fixture".utf8)
        let item = BearyDiaryAttachment(id: UUID().uuidString, fileName: "pending.pdf",
            storedName: UUID().uuidString + ".pdf", size: payload.count, mimeType: "application/pdf")
        let other = BearyDiaryAttachment(id: UUID().uuidString, fileName: "other.pdf",
            storedName: UUID().uuidString + ".pdf", size: payload.count, mimeType: "application/pdf")
        let retainedURL = root.appendingPathComponent(item.storedName)
        let otherURL = root.appendingPathComponent(other.storedName)
        try payload.write(to: retainedURL)
        try payload.write(to: otherURL)
        var row = BearyDraft(draftId: UUID().uuidString, content: "", title: nil,
            images: [], clientReq: BearyDraftStore.newClientReq(), updatedAt: 1,
            weather: nil, recipientId: nil, recipientName: nil, recipientAvatar: nil,
            quoteId: nil, quoteAuthorName: nil, quoteAuthorAvatar: nil, quoteCreatedAt: nil,
            quoteContent: nil, quoteImages: [], quoteIsPublic: nil, quoteDeleted: false)
        row.attachments = [item, other]
        try write([row])
        let files = temporaryDraftFiles()
        func cleanup(_ items: [BearyDiaryAttachment]) {
            for attachment in items { try? fm.removeItem(at: root.appendingPathComponent(attachment.storedName)) }
        }
        // Real last-row CRUD delete (the pre-fix path passes both files to cleanup).
        XCTAssertTrue(BearyDraftStore.delete(draftId: row.draftId, matchingFingerprint: nil,
            preservingAttachment: item, files: files, onDelete: {}, removeAttachments: cleanup))
        XCTAssertFalse(fm.fileExists(atPath: store.path))
        XCTAssertEqual(try Data(contentsOf: retainedURL), payload)
        XCTAssertFalse(fm.fileExists(atPath: otherURL.path))
        // Undo recreates a draft row using the existing file identity.
        row.draftId = UUID().uuidString
        row.attachments = [item]
        XCTAssertTrue(BearyDraftStore.save(row, files: files))
        XCTAssertEqual(files.load()?.first?.attachments?.first?.id, item.id)
        XCTAssertEqual(try Data(contentsOf: retainedURL), payload)
        // Ordinary deletion/clear does not preserve bytes.
        XCTAssertTrue(BearyDraftStore.delete(draftId: row.draftId, matchingFingerprint: nil,
            files: files, onDelete: {}, removeAttachments: cleanup))
        XCTAssertFalse(fm.fileExists(atPath: retainedURL.path))
    }

    func testDeleteRejectsUncommittedLegacyDraftUntilMigrationSucceeds() throws {
        let recording = try syncableRecording(UUID().uuidString)
        let row = recording.draft
        try write([row])
        let legacy = root.appendingPathComponent("legacy.json")
        try fm.moveItem(at: store, to: legacy)
        let original = try Data(contentsOf: legacy)
        let proof = try Data(contentsOf: recording.url)
        var commits = 0
        var deletes = 0
        var cleanups = 0
        let files = DraftFiles(destination: { self.store }, voiceDirectory: library, load: {
            if self.fm.fileExists(atPath: self.store.path) { return self.read() }
            guard self.fm.fileExists(atPath: legacy.path) else { return [] }
            guard let data = try? Data(contentsOf: legacy) else { return nil }
            return BearyStoreSchema.decodeArrayStrict(BearyDraft.self, from: data, decoder: JSONDecoder())
        }, version: { UInt64(commits) }, committed: { commits += 1 }, localSave: { _ in XCTFail() })
        func delete() -> Bool {
            BearyDraftStore.delete(draftId: row.draftId, matchingFingerprint: nil, files: files,
                                   onDelete: { deletes += 1 }, removeAttachments: { _ in cleanups += 1 })
        }
        XCTAssertFalse(delete())
        XCTAssertEqual([commits, deletes, cleanups], [0, 0, 0])
        XCTAssertEqual(try Data(contentsOf: legacy), original)
        XCTAssertEqual(try Data(contentsOf: recording.url), proof)
        XCTAssertEqual(files.load()?.first?.draftId, row.draftId)
        try fm.moveItem(at: legacy, to: store)
        XCTAssertTrue(delete())
        XCTAssertEqual([commits, deletes, cleanups], [1, 1, 1])
        XCTAssertFalse(fm.fileExists(atPath: store.path))
        XCTAssertEqual(files.load()?.count, 0)
        XCTAssertTrue(delete())
        XCTAssertEqual([commits, deletes, cleanups], [2, 1, 1])
    }

    func testSaveWithFailedProofUnlinkThenRemoteDeleteAndRestart() throws {
        let source = try syncableRecording("first")
        let bytes = try Data(contentsOf: source.audio)
        var files = temporaryDraftFiles()
        var attempts = 0
        files.unlinkProof = { url in
            attempts += 1
            XCTAssertTrue(self.fm.fileExists(atPath: url.path))
            XCTAssertEqual(self.read()?.count, attempts == 1 ? 0 : 1)
            return false
        }
        XCTAssertTrue(BearyDraftStore.save(source.draft, files: files))
        XCTAssertEqual(read()?.first?.deviceOnly, false)
        XCTAssertFalse(source.marker.isUnpublished(source.audio))
        XCTAssertTrue(try applyRemote(source.draft, deleted: true, files: files))
        XCTAssertEqual(attempts, 2)
        let capture = try XCTUnwrap(source.marker.captureId)
        let receipt = root.appendingPathComponent("voice.retired-" + capture.uuidString)
        XCTAssertEqual(try Data(contentsOf: receipt), Data(capture.uuidString.utf8))
        XCTAssertEqual(files.version(), 2)
        XCTAssertFalse(fm.fileExists(atPath: store.path))
        // A missing last-row store is an empty store, not a failed read.
        let reopened = temporaryDraftFiles()
        for account in [73, 99, 73] {
            var worker = recovery(userId: account)
            worker.readDrafts = reopened.load
            worker.recoverReferences(before: 10_000)
            XCTAssertFalse(self.fm.fileExists(atPath: store.path))
        }
        XCTAssertEqual(try Data(contentsOf: source.audio), bytes)
        XCTAssertTrue(fm.fileExists(atPath: source.url.path))
        try checkOutbound(try XCTUnwrap(reopened.load()), audio: source.audio)
    }

    func testRemoteReplacementAndDeletionFenceBothOwnersButNotIndependentCapture() throws {
        let old = try syncableRecording("same")
        let newer = try syncableRecording("same", request: old.draft.clientReq)
        let separate = try syncableRecording("other")
        let files = temporaryDraftFiles()
        try write([old.draft]) // previous release left a live proof on disk
        XCTAssertFalse(BearyDraftStore.applySyncedDrafts(upserts: [], deletedIds: ["same"],
            files: files, expectedVersion: 1))
        XCTAssertTrue(old.marker.isUnpublished(old.audio))
        XCTAssertTrue(try applyRemote(newer.draft, deleted: false, files: files))
        XCTAssertEqual(read()?.first?.voice?.voiceId, newer.marker.voiceId)
        XCTAssertFalse(old.marker.isUnpublished(old.audio))
        XCTAssertFalse(newer.marker.isUnpublished(newer.audio))
        XCTAssertTrue(try applyRemote(newer.draft, deleted: true, files: files))
        XCTAssertTrue(separate.marker.isUnpublished(separate.audio))
        for account in [99, 73, 73] {
            var worker = recovery(userId: account)
            worker.readDrafts = files.load
            worker.recoverReferences(before: 10_000)
            let rows = try XCTUnwrap(files.load())
            XCTAssertEqual(rows.compactMap { $0.voice?.voiceId }, account == 99 ? [] : [separate.marker.voiceId])
            XCTAssertTrue(rows.allSatisfy { $0.deviceOnly })
            try checkOutbound(rows, audio: separate.audio)
        }
        for source in [old, newer, separate] { XCTAssertTrue(fm.fileExists(atPath: source.audio.path)) }
    }

    func testFailedStagingAndBlockedRetirementPreserveOldRowAndNewAudio() throws {
        let old = try syncableRecording("edit")
        let edited = try syncableRecording("edit", request: old.draft.clientReq)
        try write([old.draft])
        var files = temporaryDraftFiles()
        let bytes = try Data(contentsOf: edited.audio)
        let staged = store.appendingPathExtension("tmp")
        try fm.createDirectory(at: staged, withIntermediateDirectories: false)
        XCTAssertFalse(BearyDraftStore.save(edited.draft, files: files))
        XCTAssertTrue(edited.marker.isUnpublished(edited.audio))
        XCTAssertTrue(old.marker.isUnpublished(old.audio))
        let capture = try XCTUnwrap(old.marker.captureId)
        let blocked = root.appendingPathComponent("voice.retired-" + capture.uuidString)
        try fm.createDirectory(at: blocked, withIntermediateDirectories: false)
        files.unlinkProof = { _ in false }
        XCTAssertFalse(try applyRemote(old.draft, deleted: true, files: files))
        XCTAssertEqual(files.version(), 0)
        XCTAssertEqual(read()?.first?.voice?.voiceId, old.marker.voiceId)
        XCTAssertEqual(read()?.first?.content, "local text")
        XCTAssertEqual(try Data(contentsOf: edited.audio), bytes)
        XCTAssertTrue(fm.fileExists(atPath: edited.url.path))
        XCTAssertFalse(old.marker.isUnpublished(old.audio))
        try fm.removeItem(at: blocked)
        XCTAssertTrue(BearyDraftStore.save(edited.draft, files: files))
        XCTAssertEqual(read()?.first?.voice?.voiceId, edited.marker.voiceId)
        XCTAssertFalse(old.marker.isUnpublished(old.audio))
        XCTAssertFalse(edited.marker.isUnpublished(edited.audio))
    }

    func testMissingStagedFileAfterWithdrawalLeavesSourceIntactForExplicitRetry() throws {
        let source = try syncableRecording("retry")
        let bytes = try Data(contentsOf: source.audio)
        var files = temporaryDraftFiles()
        files.unlinkProof = { proof in
            let tmp = self.store.appendingPathExtension("tmp")
            XCTAssertTrue(self.fm.fileExists(atPath: tmp.path))
            try? self.fm.removeItem(at: tmp)
            return ProofMarker.unlinkProof(proof)
        }
        XCTAssertFalse(BearyDraftStore.save(source.draft, files: files))
        XCTAssertEqual(files.version(), 0)
        XCTAssertEqual(try Data(contentsOf: source.audio), bytes)
        XCTAssertTrue(fm.fileExists(atPath: source.url.path))
        XCTAssertFalse(source.marker.isUnpublished(source.audio))
        files.unlinkProof = ProofMarker.unlinkProof
        XCTAssertTrue(BearyDraftStore.save(source.draft, files: files))
        XCTAssertEqual(read()?.first?.voice?.voiceId, source.marker.voiceId)
    }

    func testBulkRestoreReplacementAndOlderRemoteTombstoneLeaveNoAutoClaim() throws {
        let source = try syncableRecording("restore")
        let replacement = try syncableRecording("restore")
        let files = temporaryDraftFiles()
        let corrupt = Data("[".utf8)
        try corrupt.writeAtomically(to: store)
        XCTAssertFalse(BearyDraftStore.saveAll([replacement.draft], files: files))
        XCTAssertEqual(try Data(contentsOf: store), corrupt)
        XCTAssertTrue(replacement.marker.isUnpublished(replacement.audio))
        try write([source.draft])
        XCTAssertTrue(BearyDraftStore.saveAll([replacement.draft], files: files))
        XCTAssertFalse(source.marker.isUnpublished(source.audio))
        XCTAssertFalse(replacement.marker.isUnpublished(replacement.audio))
        let stale = try syncableRecording("stale")
        try write([replacement.draft, stale.draft])
        XCTAssertTrue(try applyRemote(stale.draft, deleted: true, files: files))
        XCTAssertFalse(stale.marker.isUnpublished(stale.audio))
        XCTAssertTrue(BearyDraftStore.saveAll([], files: files))
        for _ in 0..<2 { recovery(userId: 73).recoverReferences(before: 10_000) }
        XCTAssertEqual(read()?.count, 0)
        for item in [source, replacement, stale] {
            XCTAssertTrue(fm.fileExists(atPath: item.audio.path))
        }
    }

    func testPublicationIntentAndAdoptionSurviveSkippedCleanupTrashAndPurge() throws {
        typealias Marker = BearyRecordingRecovery.Marker
        let request = BearyDraftStore.newClientReq()
        let media = try marked(Origin.composer(.microphone, accountId: 73, owner: recovery(userId: 73).owner,
            entry: nil, draftId: nil, request: request, deviceOnly: true))
        let source = try Data(contentsOf: media.audio)
        let markerData = try Data(contentsOf: media.url)
        let marker = try JSONDecoder().decode(Marker.self, from: markerData)
        XCTAssertTrue(marker.isUnpublished(media.audio))
        let draft = BearyRecordingRecovery.localDraft(media.voice, id: "source", request: request)
        try write([draft])
        var entry = try localEntry()
        entry.id = request
        entry.authorId = 73
        entry.voiceKey = BearyCrypto.sha256Hex(source)
        entry.voiceFileExtension = "m4a"
        let receipt = BearyPublishReceipt(entryId: request, clientReq: request, accountId: 73,
            draftFingerprint: draft.publicationFingerprint, expectedEntry: entry)
        XCTAssertTrue(receipt.permitsInitialLocalWrite(accountId: 73, clientReq: request,
            draftFingerprint: draft.publicationFingerprint, entry: entry, existingRemainderIsClear: true))
        XCTAssertFalse(Marker.claimPublication(draft, receipt: receipt, accountId: 99, in: library))
        XCTAssertTrue(marker.isUnpublished(media.audio))
        let primary = root.appendingPathComponent("entry.json")
        XCTAssertTrue(BearyDraftStore.commitLocalPublicationIntent(draftId: draft.draftId, receipt: receipt,
            forAccount: 73, directory: library, load: read, save: { rows in
                XCTAssertFalse(marker.isUnpublished(media.audio))
                return (try? self.write(rows)) != nil
            }, writePrimary: {
                XCTAssertEqual(self.read()?.first?.committedReceipt, receipt)
                return (try? JSONEncoder().encode(entry).writeAtomically(to: primary)) != nil
            }))
        let target = library.appendingPathComponent(BearyVoiceFileNaming.sanitizedId(request) + ".m4a")
        XCTAssertTrue(Marker.copyForCommit(source: media.audio, target: target) {
            BearyVoiceWaveform.hashFile($0, isCurrent: { true })
        })
        XCTAssertEqual(try Data(contentsOf: target), source)
        try write([]) // publish deleted the draft but its asynchronous cleanup never ran
        let stored = try JSONDecoder().decode(Entry.self, from: Data(contentsOf: primary))
        let item = TrashItem(id: request, content: stored.content, createdAt: stored.createdAt, publishAt: nil,
            deletedAt: 9_000, daysLeft: 30, isDeviceOnly: true, entrySnapshot: stored)
        let trash = root.appendingPathComponent("trash.json")
        try JSONEncoder().encode([item]).writeAtomically(to: trash)
        try fm.removeItem(at: primary)
        for purged in [false, true] {
            if purged {
                try fm.removeItem(at: target)
                try JSONEncoder().encode([TrashItem]()).writeAtomically(to: trash)
            }
            for _ in 0..<2 {
                var worker = recovery(userId: 73)
                worker.readTrash = { try? JSONDecoder().decode([TrashItem].self, from: Data(contentsOf: trash)) }
                worker.recoverReferences(before: 10_000)
                XCTAssertEqual(read()?.count, 0)
                XCTAssertEqual(try Data(contentsOf: media.url), markerData)
                XCTAssertEqual(try Data(contentsOf: media.audio), source)
                try checkOutbound(try XCTUnwrap(read()), audio: media.audio)
            }
        }
    }

    func testTrashVoicePhysicalAdoptionAndUncertainSnapshotsCannotCreateDraft() throws {
        var worker = recovery(userId: 73)
        let media = try marked(Origin.composer(.imported, accountId: 73, owner: worker.owner,
            entry: nil, draftId: nil, request: nil, deviceOnly: false))
        var entry = try localEntry()
        let bytes = try Data(contentsOf: media.audio)
        let target = library.appendingPathComponent("old.m4a")
        var item = TrashItem(id: "old", content: nil, createdAt: 1000, publishAt: nil, deletedAt: 7_000, daysLeft: nil)
        worker.readTrash = { nil }
        worker.recoverReferences(before: 10_000)
        worker.readTrash = { [item] in [item] }
        worker.recoverReferences(before: 10_000)
        entry.voiceKey = BearyCrypto.sha256Hex(bytes)
        item.entrySnapshot = entry
        worker.readTrash = { [item] in [item] }
        worker.recoverReferences(before: 10_000)
        entry.voiceKey = nil
        item.entrySnapshot = entry
        try fm.copyItem(at: media.audio, to: target)
        worker.readTrash = { [item] in [item] }
        worker.recoverReferences(before: 10_000)
        try fm.removeItem(at: target)
        var reads = 0
        worker.readTrash = { [item] in reads += 1; return reads == 1 ? [] : [item] }
        worker.recoverReferences(before: 10_000)
        XCTAssertEqual(read()?.count, 0)
        XCTAssertEqual(try Data(contentsOf: media.audio), bytes)
        XCTAssertTrue(fm.fileExists(atPath: media.url.path))
        worker.readTrash = { [] }
        worker.beforeInstall = { _ in
            XCTAssertTrue(BearyRecordingRecovery.Marker.withdraw(media.voice.voiceId, in: self.library))
        }
        worker.recoverReferences(before: 10_000)
        recovery(userId: 73).recoverReferences(before: 10_000)
        XCTAssertEqual(read()?.count, 0)
        XCTAssertTrue(fm.fileExists(atPath: media.url.path))
    }

    func testReplacedSourceAndPreProofMarkerDoNotAuthorizeRecovery() throws {
        let owner = recovery(userId: 73).owner
        let origin = Origin.composer(.microphone, accountId: 73, owner: owner,
            entry: nil, draftId: nil, request: nil, deviceOnly: true)
        let stale = try marked(origin)
        let replaced = try marked(origin)
        try BearyRecordingRecovery.Marker(voiceId: stale.voice.voiceId, createdAtMs: 5_000,
            version: 3, origin: origin).write(to: stale.url)
        try fm.moveItem(at: replaced.audio, to: tmp.appendingPathComponent("moved.m4a"))
        try fm.copyItem(at: stale.audio, to: replaced.audio)
        let first = try marked(origin)
        let second = try XCTUnwrap(BearyRecordingRecovery.Marker.reserve(in: library,
            accountId: 73, origin: origin, ext: "m4a"))
        try fm.copyItem(at: first.audio, to: second.url)
        BearyRecordingRecovery.Marker.bindUnpublishedAudio(second.url)
        for _ in 0..<2 {
            recovery(userId: 73).recoverReferences(before: Int.max)
            let rows = try XCTUnwrap(read())
            XCTAssertEqual(rows.count, 2)
            XCTAssertEqual(Set(rows.compactMap { $0.voice?.voiceId }), Set([first.voice.voiceId, second.voiceId]))
            for held in [stale, replaced] {
                XCTAssertTrue(fm.fileExists(atPath: held.url.path))
                XCTAssertTrue(fm.fileExists(atPath: held.audio.path))
            }
            try checkOutbound(rows, audio: first.audio)
        }
    }

    func testOfflineCaptureStaysWithItsDocumentAndNeverAcquiresLaterOwner() throws {
        typealias Marker = BearyRecordingRecovery.Marker
        typealias Session = BearyBookmarkProjection.Owner
        for (id, resolved, unknown, expired) in [(Int?.none, false, true, false), (73, true, true, false),
                                                (73, true, false, true), (nil, false, false, false)] {
            let worker = recovery(userId: id)
            let owner = BearyRecordingRecovery.Owner.resolved(userId: id, identityResolved: resolved,
                authUnknown: unknown, expired: expired, bucket: -1)
            XCTAssertNil(owner)
            let session = Session(accountId: id ?? -1, sessionGeneration: 1, authEpoch: 1)
            var identity = BearyDraftDocumentIdentity()
            for action in [Origin.Action.microphone, .imported] {
                identity.replace()
                let document = BearyRecordingRecovery.EditorDocument(identity, session: session,
                    ticket: worker.ticket, fence: worker.fence)
                let capture = try XCTUnwrap(document.capture(action, accountId: action == .imported ? nil : session.accountId,
                    fresh: session, owner: owner, entry: nil, draftId: nil, request: nil, deviceOnly: true))
                XCTAssertTrue(document.accepts(identity, current: session, ticket: worker.ticket, fence: worker.fence))
                XCTAssertFalse(document.accepts(identity, current: Session(accountId: 99, sessionGeneration: 2, authEpoch: 2),
                    ticket: worker.ticket, fence: worker.fence))
                XCTAssertFalse(document.accepts(identity, current: session, ticket: nil, fence: worker.fence))
                let source = try recording()
                let voiceId: String
                if action == .microphone {
                    let file = try XCTUnwrap(Marker.reserve(in: library, accountId: capture.origin.accountId,
                        origin: capture.origin, ext: "m4a"))
                    try fm.copyItem(at: source, to: file.url)
                    Marker.bindUnpublishedAudio(file.url)
                    voiceId = file.voiceId
                } else {
                    voiceId = try XCTUnwrap(Marker.importAudio(from: source, accountId: capture.origin.accountId,
                        origin: capture.origin, clearTicket: worker.ticket) { self.library }).voiceId
                }
                let audio = library.appendingPathComponent(voiceId + ".m4a")
                let markerURL = library.appendingPathComponent(voiceId + BearyRecordingRecovery.suffix)
                let marker = try JSONDecoder().decode(Marker.self, from: Data(contentsOf: markerURL))
                XCTAssertEqual(marker.origin?.unresolved, true)
                XCTAssertNil(marker.origin?.localOwner)
                XCTAssertFalse(marker.isUnpublished(audio))
                let voice = BearyDraftVoiceItem(voiceId: voiceId, duration: 3)
                try write([BearyRecordingRecovery.localDraft(voice, id: "local", request: "offline")])
                XCTAssertEqual(read()?.first?.voice?.voiceId, voiceId)
                try checkOutbound(try XCTUnwrap(read()), audio: audio)
                try write([])
                for user in [id, 99, nil] { recovery(userId: user).recoverReferences(before: Int.max) }
                XCTAssertEqual(read()?.count, 0)
                XCTAssertEqual(try Data(contentsOf: audio), try Data(contentsOf: source))
                XCTAssertTrue(fm.fileExists(atPath: markerURL.path))
            }
        }
    }

    func testNewPublishedOwnerDuringProbeDoesNotCreateSecondDraft() throws {
        var worker = recovery(userId: 73)
        let media = try marked(Origin.composer(.imported, accountId: 73, owner: worker.owner,
            entry: nil, draftId: nil, request: nil, deviceOnly: false))
        var entry = try localEntry()
        entry.voiceKey = BearyCrypto.sha256Hex(try Data(contentsOf: media.audio))
        var probes = 0
        worker.readEntries = { _ in probes += 1; return probes == 1 ? [] : [entry] }
        for _ in 0..<2 { worker.recoverReferences(before: 10_000) }
        XCTAssertEqual(read()?.count, 0)
        XCTAssertTrue(fm.fileExists(atPath: media.url.path))
        XCTAssertTrue(fm.fileExists(atPath: media.audio.path))
        try checkOutbound(try XCTUnwrap(read()), audio: media.audio)
    }
}

extension BearyDraftSyncTests {
    func testStickerAttachmentRoundTripAndPoseAdmission() throws {
        let pose = DiaryStamp(x: 0.35,y: 1.4,width: 0.31,angle: -0.23,z: 1)
        let old = BearyDiaryAttachment(id: "fixture",fileName: pose.name,storedName: "fixture.pdf",
            size: 12,mimeType: "application/pdf",contentHash: String(repeating: "a",count: 64),updatedAt: 7)
        let restored = try JSONDecoder().decode(BearyDiaryAttachment.self,from: JSONEncoder().encode(old))
        XCTAssertEqual(restored.diaryStamp,pose)
        var moved = restored
        moved.fileName = DiaryStamp(x: 0.7,y: 0.5,width: 0.25,angle: 1,z: 2).name
        XCTAssertFalse(moved.isPoseUpdate(from: old))
        moved.updatedAt = 8
        XCTAssertTrue(moved.isPoseUpdate(from: old))
        moved.storedName = "other.pdf"
        XCTAssertFalse(moved.isPoseUpdate(from: old))
        XCTAssertNil(DiaryStamp.decode("BearySticker2_100_200_3000_0_1.pdf"))
        XCTAssertNil(DiaryStamp.decode("BearySticker1_100_200_3000_0_9999999999999999999999.pdf"))
    }
}

extension BearyDraftSyncTests {
    func testStickerLibraryRequiresExactOwnerAndPartition() {
        var row = Entry()
        row.id = "sticker-test"
        row.authorId = testAccountId
        row.updatedAt = 1
        func count(_ rows: [Entry],_ partition: DiaryStamp.Partition,blocked: Set<String> = []) -> Int {
            DiaryStamp.sources(rows,account: testAccountId,blocked: blocked,partition: partition).count
        }
        XCTAssertEqual(count([row],.ordinary),1)
        XCTAssertEqual(count([row],.ordinary,blocked: ["sticker-test"]),0)
        XCTAssertEqual(count([row,row],.ordinary),0)
        var locked = row
        locked.updatedAt = 2
        locked.faceLocked = 1
        XCTAssertEqual(count([row,locked],.ordinary),0)
        XCTAssertEqual(count([row,locked],.locked),1)
        locked.archived = 1
        XCTAssertEqual(count([locked],.locked),0)
        XCTAssertEqual(count([locked],.vault),1)
        locked.isMine = false
        XCTAssertEqual(count([locked],.vault),0)
        row.authorId = testAccountId + 1
        row.isMine = true
        XCTAssertEqual(count([row],.ordinary),0)
    }

    func testStickerRevokedBeforePublication() throws {
        typealias Store = BearyDiaryAttachmentStore
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("%PDF-1.4 fixture".utf8).write(to: url)
        let staged = try XCTUnwrap(Store.prepareDraftFile(sourceURL: url,
            fileName: DiaryStamp(x: 0.3,y: 0.4,width: 0.32,angle: 0,z: 1).name))
        let proof = try XCTUnwrap(BearyEntrySyncStore.RowSnapshot.capture())
        let ticket = try XCTUnwrap(BearyLocalClearDurableState.captureLocalMutation())
        let target = try XCTUnwrap(Store.draftFileURL(for: staged.item,accountId: testAccountId))
        XCTAssertNil(staged.publish(accountId: testAccountId,clearTicket: ticket,source: proof,authorized: { false }))
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
    }

    func testStickerLastRemovalRequiresReceipt() throws {
        typealias Store = BearyDiaryAttachmentStore
        let entry = UUID().uuidString
        let dir = try XCTUnwrap(Store.entryDirectory(entryId: entry,accountId: testAccountId))
        try FileManager.default.createDirectory(at: dir,withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let bytes = Data("%PDF-1.4 synthetic fixture".utf8)
        let url = dir.appendingPathComponent(UUID().uuidString + ".pdf")
        try bytes.write(to: url)
        let original = BearyDiaryAttachment(id: UUID().uuidString,
            fileName: DiaryStamp(x: 0.3,y: 0.4,width: 0.32,angle: 0,z: 1).name,
            storedName: url.lastPathComponent,size: bytes.count,mimeType: "application/pdf",
            contentHash: try XCTUnwrap(Store.fileHash(at: url)),updatedAt: 7)
        let shelf = try XCTUnwrap(Store.shelfRoot(testAccountId)).appendingPathComponent(entry)
        defer { try? FileManager.default.removeItem(at: shelf) }
        let hash = try XCTUnwrap(original.contentHash)
        let destination = shelf.appendingPathComponent(hash + ".pdf")
        let key = "beary.attachment.tombstones.-1"
        let saved = [key,BearyAuxStoreGuard.lastGoodKey(forKey: key)].map { ($0,UserDefaults.standard.object(forKey: $0)) }
        defer {
            for (name,value) in saved { UserDefaults.standard.set(value,forKey: name) }
            Thread.current.threadDictionary.removeObject(forKey: "BearyShelfFullPath")
        }
        let remote = BearyAttachmentSyncRecord(attachmentId: original.id,entryId: entry,contentHash: hash,
            fileName: original.fileName,storedName: original.storedName,size: Int64(bytes.count),
            mimeType: original.mimeType,updatedAt: 9,deleted: 1)
        #if DEBUG
        Thread.current.threadDictionary["BearyShelfFullPath"] = destination.path
        Store.saveEntryAttachments([original],entryId: entry,accountId: testAccountId)
        XCTAssertFalse(Store.restoreAttachmentTombstone(original,entry: entry,account: testAccountId))
        XCTAssertFalse(Store.preflightRemoteRemovals([remote],accountId: testAccountId))
        Store.removeDisplayedAttachment(original,entryId: entry,accountId: testAccountId)
        Store.saveEntryAttachments([],entryId: entry,accountId: testAccountId)
        XCTAssertEqual(Store.completeExportAttachments(entryId: entry,accountId: testAccountId),[original])
        XCTAssertFalse(Store.attachmentTombstones().contains { $0.attachmentId == original.id })
        XCTAssertEqual(try Data(contentsOf: url),bytes)
        Thread.current.threadDictionary.removeObject(forKey: "BearyShelfFullPath")
        // Simulate interruption after copy, before membership publication.
        try bytes.write(to: destination)
        XCTAssertTrue(Store.preflightRemoteRemovals([remote],accountId: testAccountId))
        Store.removeDisplayedAttachment(original,entryId: entry,accountId: testAccountId)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(try Data(contentsOf: destination),bytes)
        XCTAssertEqual(Store.shelfItems(entry,testAccountId)?.count,1)
        #endif
    }

    func testStickerLegacyAttachmentExchange() throws {
        typealias Store = BearyDiaryAttachmentStore
        let entry = UUID().uuidString
        let hash = String(repeating: "a",count: 64)
        let placement = BearyAttachmentSyncRecord(attachmentId: UUID().uuidString,entryId: entry,contentHash: hash,
            fileName: DiaryStamp(x: 0.3,y: 0.4,width: 0.32,angle: 0,z: 1).name,
            storedName: UUID().uuidString + ".pdf",size: 64,mimeType: "application/pdf",updatedAt: 7,deleted: 0)
        var shared = placement
        shared.attachmentId = UUID().uuidString
        shared.storedName = UUID().uuidString + ".pdf"
        shared.fileName = "Shared.pdf"
        var library = placement
        library.attachmentId = Store.shelfID(entry,testAccountId,hash)
        library.storedName = "stlib1.\(testAccountId).1.pdf"
        let all = [placement,shared,library]
        XCTAssertEqual(Store.transportRows(all,format: Store.shelfFormat),all)
        XCTAssertEqual(Store.transportRows(all,format: "unknown"),[placement,shared])
        let wire = try JSONEncoder().encode(Store.transportRows(all,format: nil))
        var edited = try JSONDecoder().decode([BearyAttachmentSyncRecord].self,from: wire)
        XCTAssertEqual(edited,[placement,shared])
        XCTAssertTrue(edited.allSatisfy { Store.isValidStoredNameShape($0.storedName) })
        edited[0].updatedAt += 1
        let merged = BearyAttachmentSyncRecord.merge(local: all,remote: edited)
        XCTAssertTrue(merged.contains(library) && merged.contains(shared) && merged.contains(edited[0]))
    }

    func testStickerShelfRetentionAndRemoval() throws {
        typealias Store = BearyDiaryAttachmentStore
        let entry = UUID().uuidString
        let dir = try XCTUnwrap(Store.entryDirectory(entryId: entry,accountId: testAccountId))
        try FileManager.default.createDirectory(at: dir,withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let bytes = Data("%PDF-1.4 synthetic fixture".utf8)
        let url = dir.appendingPathComponent(UUID().uuidString + ".pdf")
        try bytes.write(to: url)
        let original = BearyDiaryAttachment(id: UUID().uuidString,
            fileName: DiaryStamp(x: 0.3,y: 0.4,width: 0.32,angle: 0,z: 1).name,
            storedName: url.lastPathComponent,size: bytes.count,mimeType: "application/pdf",
            contentHash: try XCTUnwrap(Store.fileHash(at: url)),updatedAt: 7)
        let shelf = try XCTUnwrap(Store.shelfRoot(testAccountId)).appendingPathComponent(entry)
        defer { try? FileManager.default.removeItem(at: shelf) }
        Store.saveEntryAttachments([original],entryId: entry,accountId: testAccountId)
        for _ in 0..<2 {
            XCTAssertTrue(Store.retainStickers([original],entry: entry,account: testAccountId))
        }
        let rows = try XCTUnwrap(Store.shelfItems(entry,testAccountId))
        XCTAssertEqual(rows.count,1)
        let copy = try XCTUnwrap(rows.first)
        XCTAssertFalse(Store.isValidStoredNameShape(copy.storedName))
        XCTAssertTrue(Store.isValidStoredNameShape(original.storedName))
        XCTAssertNil(Store.shelfURL(copy,entry: entry,account: testAccountId+1))
        let retained = try XCTUnwrap(Store.shelfURL(copy,entry: entry,account: testAccountId))
        let proof = try XCTUnwrap(BearyEntrySyncStore.RowSnapshot.capture())
        let ticket = try XCTUnwrap(BearyLocalClearDurableState.captureLocalMutation())
        func hide(_ item: BearyDiaryAttachment,_ hidden: Bool,_ allowed: Bool) -> Bool {
            Store.setShelfHidden(hidden,item: item,entry: entry,account: testAccountId,ticket: ticket,source: proof) { allowed }
        }
        XCTAssertFalse(hide(copy,true,false))
        let meta = shelf.appendingPathComponent("meta.json")
        let prior = try Data(contentsOf: meta)
        XCTAssertTrue(hide(copy,true,true))
        XCTAssertEqual(try Data(contentsOf: url),bytes)
        XCTAssertTrue(Store.retainStickers([original],entry: entry,account: testAccountId))
        let hidden = try XCTUnwrap(Store.shelfItems(entry,testAccountId)?.first)
        XCTAssertTrue(hidden.storedName.hasSuffix(".1.pdf"))
        XCTAssertFalse(hide(copy,false,true))
        if DiaryStamp.enabled {
            XCTAssertTrue(Store.restoreShelf(copy,from: url,entry: entry,account: testAccountId))
            XCTAssertEqual(Store.shelfItems(entry,testAccountId),[hidden])
        }
        XCTAssertTrue(hide(hidden,false,true))
        XCTAssertEqual(Store.shelfItems(entry,testAccountId)?.first?.storedName,copy.storedName)
        try FileManager.default.removeItem(at: dir)
        XCTAssertEqual(try Data(contentsOf: retained),bytes)
        try prior.write(to: BearyAuxStoreGuard.lastGoodURL(for: meta))
        XCTAssertNotEqual(try Data(contentsOf: meta),prior)
        XCTAssertTrue(Store.revokeEntryAttachmentReplica(entryId: entry,accountId: testAccountId))
        XCTAssertFalse(FileManager.default.fileExists(atPath: shelf.path))
    }

    func testStickerPreparedWriterReopenAndStaleEdit() throws {
        typealias Store = BearyDiaryAttachmentStore
        let entry = UUID().uuidString
        let dir = try XCTUnwrap(Store.entryDirectory(entryId: entry,accountId: testAccountId))
        try FileManager.default.createDirectory(at: dir,withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let bytes = Data("%PDF-1.4 synthetic fixture".utf8)
        let url = dir.appendingPathComponent(UUID().uuidString + ".pdf")
        try bytes.write(to: url)
        let original = BearyDiaryAttachment(id: UUID().uuidString,
            fileName: DiaryStamp(x: 0.3,y: 0.4,width: 0.32,angle: 0,z: 1).name,
            storedName: url.lastPathComponent,size: bytes.count,mimeType: "application/pdf",
            contentHash: try XCTUnwrap(Store.fileHash(at: url)),updatedAt: 7)
        Store.saveEntryAttachments([original],entryId: entry,accountId: testAccountId)
        var moved = original
        moved.fileName = DiaryStamp(x: 0.6,y: 0.8,width: 0.35,angle: -0.2,z: 2).name
        moved.updatedAt = 8
        let effects = Store.EditAttachmentEffects()
        let snapshot = try XCTUnwrap(effects.snapshot(entryId: entry,original: [original]))
        func prepare() -> Store.PreparedEditAttachments? {
            Store.prepareEditAttachments(current: [moved],original: [original],entryId: entry,
                accountId: testAccountId,priorRemoved: [],effects: effects,effectSnapshot: snapshot,isCurrent: { true })
        }
        let plan = try XCTUnwrap(prepare())
        XCTAssertTrue(Store.withPreparedEditAttachments(plan) { Store.commitPreparedEditAttachments(plan) } == true)
        XCTAssertEqual(Store.entryAttachments(entryId: entry,accountId: testAccountId),[moved])
        XCTAssertEqual(try Data(contentsOf: url),bytes)
        XCTAssertNil(prepare())
    }
}
