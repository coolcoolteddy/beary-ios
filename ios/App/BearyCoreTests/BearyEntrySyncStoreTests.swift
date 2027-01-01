import CloudKit
import CryptoKit
import XCTest

final class BearyInstallStoreProbeTests: XCTestCase {
    func testEmptyHistoryAndUnknownAreDistinct() throws {
        let fm = FileManager.default
        let parent = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = parent.appendingPathComponent("Application Support")
        let bucket = root.appendingPathComponent("beary_entry_sync_-1")
        func probe() -> Bool? { BearyEntrySyncStore.emptyInstallStore(root: root) }

        XCTAssertNil(BearyEntrySyncStore.emptyInstallStore(root: nil))
        XCTAssertNil(probe())
        try fm.createDirectory(at: parent, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: parent) }
        XCTAssertEqual(probe(), true)
        XCTAssertFalse(fm.fileExists(atPath: root.path))
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        XCTAssertEqual(probe(), true)
        try fm.createDirectory(at: bucket, withIntermediateDirectories: false)
        XCTAssertEqual(probe(), true)
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: bucket.path).isEmpty)
        try Data().write(to: bucket.appendingPathComponent("2026-12-31.json"))
        XCTAssertEqual(probe(), false)
        try fm.removeItem(at: bucket)
        for name in ["beary_entry_sync_42", "beary_entry_sync_-1.bak", "beary_entry_sync_-1.staging",
                     "beary_trash_sync_-1", "beary_entry_attachments_-1.restore-intent"] {
            let path = root.appendingPathComponent(name)
            try Data().write(to: path)
            XCTAssertEqual(probe(), false, name)
            try fm.removeItem(at: path)
        }
        try Data().write(to: bucket)
        XCTAssertNil(probe())
        try fm.removeItem(at: bucket)
        try fm.createSymbolicLink(at: bucket, withDestinationURL: parent)
        XCTAssertNil(probe())
        try fm.removeItem(at: root)
        try Data().write(to: root)
        XCTAssertNil(probe())
    }
}

// Hostless XCTest has no app keychain entitlement. Called only under the
// tombstone lock. Keep real per-process secret material out of defaults.
enum HostlessReceiptKey {
    private static var secret: SymmetricKey?
    static func load(create: Bool) -> SymmetricKey? {
        if secret == nil && create { secret = SymmetricKey(size: .bits256) }
        return secret
    }
}

// ===== 第四轮审计 02 / 17：同步存储核单测 =====
//
// 覆盖 BearyEntrySyncStore / BearyTrashSyncStore 的磁盘行为：
//   - 写盘失败时 commitFullSync / saveAll 返回 false（不谎报成功）；
//   - r17-C2 全有或全无：commitFullSync 任一日写盘失败时好日期也不发布
//     （活盘原样不动），而不是“好日期照常落盘”；旧日文件变空数组文件
//     （= 已同步、该日为空），不再删文件；
//   - 回读校验：主文件完整字节不符即判失败，不能借缓存或备份。
//
// 口径说明：已同步标记（syncedAccountIdThisLaunch）由编排层 finishDiaryRun /
// finishTrashRun 在 finalizeDay / finalizeTrash 与完整性校验都通过时才置——
// 本文件测的是它所依赖的存储核契约（false = 不可记已同步），编排层的
// 三行门控由代码审查 + PR CI 覆盖，不在此用网络与 SessionManager 搭台测。
// 测试桶用固定大号测试账号，setUp / tearDown 各清一次，不碰真实账号桶。

// Exercise the production queue on synthetic files only. No SessionManager
// mutation, keychain, user account directory or transport calls.
final class BearyPendingFileReceiptTests: XCTestCase {
    typealias File = BearyEntrySyncStore.PendingFile
    typealias Row = BearyEntrySyncStore.PendingPublishRefetch
    private let day = "2026-12-26"

    private func fixture() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory.appendingPathComponent("beary_publish_refetch.json")
    }

    private func initial(_ url: URL) throws -> File {
        try XCTUnwrap(File.read(url)?.enqueue(id: "e1", day: day, now: 100, commit: { $0() }))
    }

    private func entry() throws -> Entry {
        try JSONDecoder().decode(Entry.self, from: Data(
            #"{"id":"e1","createdAt":10,"updatedAt":11,"content":"alpha"}"#.utf8))
    }

    func testExactReceiptConsumesOnlyRequestedRowAndNeverReplays() throws {
        let url = try fixture(), value = try entry()
        let one = try initial(url)
        let file = try XCTUnwrap(one.enqueue(id: "e2", day: day, now: 101, commit: { $0() }))
        let item = try XCTUnwrap(file.items.first)
        let next = try XCTUnwrap(file.settle(item, original: value, primary: value,
            result: .success(value), kind: .lan, commit: { $0() }))
        XCTAssertEqual(next.items, Array(file.items.dropFirst()))
        XCTAssertNil(file.settle(item, original: value, primary: value,
            result: .success(value), kind: .lan, commit: { $0() }))
        XCTAssertEqual(File.read(url)?.items.map(\.entryId), ["e2"])
    }

    func testSameIDRefreshAndByteIdenticalReplacementRetireOriginal() throws {
        let url = try fixture(), value = try entry()
        let old = try initial(url), item = try XCTUnwrap(old.items.first)
        let new = try XCTUnwrap(old.enqueue(id: "e1", day: day, now: 99, commit: { $0() }))
        XCTAssertEqual(new.items.first?.enqueuedAtMs, 101)
        XCTAssertNil(old.settle(item, original: value, primary: value,
            result: .success(value), kind: .lan, commit: { $0() }))
        XCTAssertNil(new.settle(item, original: value, primary: value,
            result: .success(value), kind: .lan, commit: { $0() }))
        let data = try Data(contentsOf: url)
        try data.write(to: url, options: .atomic)
        let current = try XCTUnwrap(new.items.first)
        XCTAssertNil(new.settle(current, original: value, primary: value,
            result: .success(value), kind: .lan, commit: { $0() }))
        XCTAssertEqual(try Data(contentsOf: url), data)
    }

    func testPeerPlaceholderAndDeviceOnlyCannotChangeRoad() throws {
        var value = try entry()
        value.id = BearyLANIdMap.lanId(forClientReq: "fixture")
        XCTAssertFalse(BearyEntrySync.RefetchRoad.permitsPending(value, kind: .local))
        XCTAssertFalse(BearyEntrySync.RefetchRoad.permitsPending(value, kind: .iCloud))
        XCTAssertTrue(BearyEntrySync.RefetchRoad.permitsPending(value, kind: .lan))
        value.id = "e1"
        value.deviceOnly = true
        XCTAssertFalse(BearyEntrySync.RefetchRoad.permitsPending(value, kind: .lan))
        XCTAssertFalse(BearyEntrySync.RefetchRoad.permitsPending(value, kind: .iCloud))
        XCTAssertTrue(BearyEntrySync.RefetchRoad.permitsPending(value, kind: .local))
    }

    func testNotFoundAndExhaustionKeepIntentThenValidManualReplyResolves() throws {
        let url = try fixture(), value = try entry()
        var file = try initial(url)
        let cap = BearyEntrySyncStore.publishRefetchMaxAttempts
        for attempt in 1...(cap + 1) {
            let item = try XCTUnwrap(file.items.first)
            file = try XCTUnwrap(file.settle(item, original: value, primary: value,
                result: .failure(.notFound), kind: .lan, commit: { $0() }))
            XCTAssertEqual(File.read(url)?.items.first?.attempts, min(attempt, cap))
        }
        let item = try XCTUnwrap(file.items.first)
        XCTAssertNotNil(file.settle(item, original: value, primary: value,
            result: .success(value), kind: .lan, commit: { $0() }))
        XCTAssertEqual(File.read(url)?.items.count, 0)
    }

    func testSameTimestampDifferentContentsAndNewVersionCannotSettle() throws {
        let url = try fixture(), value = try entry()
        let file = try initial(url), item = try XCTUnwrap(file.items.first)
        var changed = value
        changed.content = "beta"
        var renamed = value
        renamed.id = "e2"
        var updated = value
        updated.updatedAt = 12
        var unknown = value
        unknown.updatedAt = nil
        for other in [changed, renamed, updated, unknown] {
            XCTAssertFalse(BearyEntrySyncStore.matchesRefetch(item, original: value, primary: other,
                result: .success(value), kind: .lan))
            XCTAssertFalse(BearyEntrySyncStore.matchesRefetch(item, original: value, primary: value,
                result: .success(other), kind: .lan))
        }
        XCTAssertFalse(BearyEntrySyncStore.matchesRefetch(item, original: value, primary: nil,
            result: .success(value), kind: .lan))
        var displayed = value
        displayed.isMine = true
        XCTAssertFalse(BearyEntrySyncStore.matchesRefetch(item, original: value, primary: value,
            result: .success(displayed), kind: .local))
        XCTAssertFalse(BearyEntrySyncStore.matchesRefetch(item, original: value, primary: value,
            result: .success(displayed), kind: .lan))
        var local = value
        local.authorId = 7
        local.localOrigin = true
        XCTAssertTrue(BearyEntrySyncStore.matchesRefetch(item, original: local, primary: local,
            result: .success(value), kind: .iCloud))
        XCTAssertFalse(BearyEntrySyncStore.matchesRefetch(item, original: local, primary: local,
            result: .success(changed), kind: .iCloud))
    }

    func testOfflineEchoRequiresExplicitDeviceOnlyAndNeverConfirmsPeerID() throws {
        let url = try fixture()
        let file = try initial(url), item = try XCTUnwrap(file.items.first)
        var value = try entry()
        value.localOrigin = true
        for flag in [nil, false] as [Bool?] {
            value.deviceOnly = flag
            var echo = value
            echo.isMine = true
            XCTAssertFalse(BearyEntrySync.RefetchRoad.permitsPending(value, kind: .local))
            XCTAssertNil(file.settle(item, original: value, primary: value,
                result: .success(echo), kind: .local, commit: { $0() }))
            XCTAssertEqual(File.read(url)?.items, [item])
        }
        value.deviceOnly = true
        var echo = value
        echo.isMine = true
        XCTAssertNil(file.settle(item, original: value, primary: value,
            result: .success(value), kind: .iCloud, commit: { $0() }))
        XCTAssertNotNil(file.settle(item, original: value, primary: value,
            result: .success(echo), kind: .local, commit: { $0() }))
        XCTAssertEqual(File.read(url)?.items.count, 0)
        value.id = BearyLANIdMap.lanId(forClientReq: "fixture")
        XCTAssertFalse(BearyEntrySync.RefetchRoad.permitsPending(value, kind: .local))
        XCTAssertFalse(BearyEntrySync.RefetchRoad.permitsPending(value, kind: .lan))
    }

    func testCKRecordRoundTripUnlockDefaultsButNeverRealChanges() throws {
        let url = try fixture()
        let file = try initial(url), item = try XCTUnwrap(file.items.first)
        var value = try entry()
        value.createdAt = 1_735_689_600_000
        value.updatedAt = 1_735_689_600_100
        value.content = nil
        value.tags = []
        value.images = []
        value.imgDims = [:]
        value.liveVideos = [:]
        value.archived = 0
        value.faceLocked = 0
        var locked = value
        locked.faceLocked = 1
        let record: CKRecord = try XCTUnwrap(BearyCloudKitRecord.record(for: locked))
        let before = try XCTUnwrap(BearyCloudKitRecord.entry(from: record))
        XCTAssertEqual(before.faceLocked, 1)
        BearyCloudKitRecord.update(record, with: value)
        let back = try XCTUnwrap(BearyCloudKitRecord.entry(from: record))
        XCTAssertNil(back.faceLocked)
        XCTAssertNil(back.archived)
        XCTAssertNil(back.tags)
        XCTAssertNil(back.images)
        XCTAssertNil(back.imgDims)
        XCTAssertNil(back.liveVideos)
        XCTAssertEqual(back.content, "")
        func matches(_ original: Entry, _ primary: Entry, _ fetched: Entry) -> Bool {
            BearyEntrySyncStore.matchesRefetch(item, original: original, primary: primary,
                result: .success(fetched), kind: .iCloud)
        }
        XCTAssertFalse(matches(value, value, before))
        XCTAssertFalse(matches(locked, locked, back))
        XCTAssertFalse(matches(value, back, back))
        XCTAssertFalse(matches(value, value, value))
        var archived = back, edited = back, media = back, newer = back
        archived.archived = 1
        edited.content = "changed"
        media.liveVideos = ["still": "motion"]
        newer.updatedAt = 1_735_689_600_101
        for changed in [archived, edited, media, newer] {
            XCTAssertFalse(matches(value, value, changed))
        }
        XCTAssertNotNil(file.settle(item, original: value, primary: value,
            result: .success(back), kind: .iCloud, commit: { $0() }))
        XCTAssertEqual(File.read(url)?.items.count, 0)
    }

    func testTimeoutCommitsOnceAndAdvancesToHealthyFollowerDespiteLateReply() throws {
        let url = try fixture(), first = try entry()
        var second = first
        second.id = "e2"
        let file = try XCTUnwrap(initial(url).enqueue(id: "e2", day: day, now: 101, commit: { $0() }))
        let attempts = BearyEntrySync.RefetchAttempts()
        var follower: UUID?
        var advances = 0
        let firstID = try XCTUnwrap(attempts.begin(accountId: 7, file: file, item: file.items[0],
            original: first, kind: .lan, current: { true }, primary: { first }, commit: { $0() },
            advance: { [weak attempts] next in
                advances += 1
                XCTAssertEqual(next.items.map(\.attempts), [1, 0])
                follower = attempts?.begin(accountId: 7, file: next, item: next.items[1],
                    original: second, kind: .lan, current: { true }, primary: { second }, commit: { $0() },
                    advance: { _ in advances += 1 })
            }))
        attempts.timeout(accountId: 8, attempt: firstID)
        XCTAssertEqual(attempts[7], firstID)
        attempts.timeout(accountId: 7, attempt: firstID)
        let secondID = try XCTUnwrap(follower)
        attempts.finish(accountId: 7, attempt: firstID, result: .success(first))
        attempts.timeout(accountId: 7, attempt: firstID)
        XCTAssertEqual(attempts[7], secondID)
        XCTAssertEqual(File.read(url)?.items.map(\.attempts), [1, 0])
        attempts.finish(accountId: 7, attempt: secondID, result: .success(second))
        attempts.timeout(accountId: 7, attempt: secondID)
        XCTAssertEqual(advances, 2)
        XCTAssertNil(attempts[7])
        XCTAssertEqual(File.read(url)?.items.map(\.entryId), ["e1"])
        XCTAssertEqual(File.read(url)?.items.first?.attempts, 1)
    }

    func testRouteSwitchClearOfflineAndTwoSourcesCannotSpendNewAttempt() throws {
        let url = try fixture(), value = try entry()
        let file = try initial(url), item = try XCTUnwrap(file.items.first)
        let attempts = BearyEntrySync.RefetchAttempts()
        var route = BearySyncTransportKind.lan
        var epoch = 3, auth = 4, purge = 5
        var active = true
        var source = 1
        var primary = value
        var commits = true
        var advances = 0
        func begin() throws -> UUID {
            let road = BearyTransportCommitIdentity(accountId: 7, kind: route, routeEpoch: epoch,
                authEpoch: auth, purgeGeneration: purge)
            let captured = source
            return try XCTUnwrap(attempts.begin(accountId: 7, file: file, item: item,
                original: value, kind: road.kind, current: {
                    captured == source && road.matches(accountId: 7, kind: route, routeEpoch: epoch,
                        authEpoch: auth, purgeGeneration: purge, transportActive: active)
                },
                primary: { primary }, commit: { commits && $0() }, advance: { _ in advances += 1 }))
        }
        let lan = try begin()
        route = .iCloud
        attempts.finish(accountId: 7, attempt: lan, result: .success(value))
        let cloud = try begin()
        source += 1
        attempts.timeout(accountId: 7, attempt: cloud)
        let reconnected = try begin()
        epoch += 1
        attempts.finish(accountId: 7, attempt: reconnected, result: .success(value))
        let signedOut = try begin()
        auth += 1
        attempts.timeout(accountId: 7, attempt: signedOut)
        let purged = try begin()
        purge += 1
        attempts.finish(accountId: 7, attempt: purged, result: .success(value))
        let lost = try begin()
        active = false
        attempts.timeout(accountId: 7, attempt: lost)
        active = true
        let cleared = try begin()
        attempts.removeAll()
        let current = try begin()
        for old in [lan, cloud, reconnected, signedOut, purged, lost, cleared] {
            attempts.finish(accountId: 7, attempt: old, result: .success(value))
        }
        XCTAssertEqual(attempts[7], current)
        primary.content = "changed"
        attempts.timeout(accountId: 7, attempt: current)
        primary = value
        commits = false
        attempts.timeout(accountId: 7, attempt: try begin())
        XCTAssertEqual(advances, 0)
        XCTAssertEqual(File.read(url)?.items, [item])
        commits = true
        attempts.finish(accountId: 7, attempt: try begin(), result: .failure(.network(URLError(.notConnectedToInternet))))
        XCTAssertEqual(advances, 1)
        XCTAssertEqual(File.read(url)?.items.first?.attempts, 1)
    }

    func testForcedTimeoutAtCapCannotAdvanceReplacedFile() throws {
        let url = try fixture(), value = try entry()
        var file = try initial(url)
        for _ in 0..<BearyEntrySyncStore.publishRefetchMaxAttempts {
            file = try XCTUnwrap(file.settle(file.items[0], original: value, primary: value,
                result: .failure(.notFound), kind: .lan, commit: { $0() }))
        }
        let attempts = BearyEntrySync.RefetchAttempts()
        let id = try XCTUnwrap(attempts.begin(accountId: 7, file: file, item: file.items[0],
            original: value, kind: .lan, current: { true }, primary: { value }, commit: { $0() },
            advance: { _ in XCTFail("stale batch advanced") }))
        let fresh = try XCTUnwrap(file.enqueue(id: "e1", day: day, now: 102, commit: { $0() }))
        attempts.timeout(accountId: 7, attempt: id)
        XCTAssertEqual(File.read(url)?.items, fresh.items)
        XCTAssertEqual(fresh.items.first?.attempts, 0)
    }

    func testDeniedCommitAndRetirementDuringCheckKeepOriginalBytes() throws {
        let url = try fixture(), value = try entry()
        let file = try initial(url), item = try XCTUnwrap(file.items.first)
        let data = try Data(contentsOf: url)
        XCTAssertNil(file.settle(item, original: value, primary: value,
            result: .success(value), kind: .lan, commit: { _ in false }))
        XCTAssertNil(file.settle(item, original: value, primary: value,
            result: .success(value), kind: .lan, commit: { install in
                do { try data.write(to: url, options: .atomic) } catch { XCTFail(); return false }
                return install()
            }))
        XCTAssertEqual(try Data(contentsOf: url), data)
    }

    func testCorruptMixedDuplicateUnknownAndQuarantinedQueueNeverRewritten() throws {
        let url = try fixture(), value = try entry()
        let file = try initial(url), item = try XCTUnwrap(file.items.first)
        let valid = String(decoding: try JSONEncoder().encode(item), as: UTF8.self)
        for raw in ["[", "[\(valid),{}]", "[\(valid),\(valid)]",
                    "{\"schemaVersion\":9,\"items\":[\(valid)]}",
                    "{\"schemaVersion\":1,\"items\":[],\"items\":[]}",
                    "[\(valid.replacingOccurrences(of: day, with: "2026-02-30"))]"] {
            let data = Data(raw.utf8)
            try data.write(to: url)
            XCTAssertNil(File.read(url))
            XCTAssertNil(file.settle(item, original: value, primary: value,
                result: .success(value), kind: .lan, commit: { $0() }))
            XCTAssertEqual(try Data(contentsOf: url), data)
        }
        try Data("[\(valid)]".utf8).write(to: url)
        XCTAssertEqual(File.read(url)?.items, [item])
        try Data("[]".utf8).write(to: url.appendingPathExtension("bad-old.json"))
        XCTAssertNil(File.read(url))
    }

    func testSwapCopiesOpaqueQueueAndQuarantineButRejectsUnreadableInput() throws {
        let url = try fixture(), staged = try fixture()
        let sidecar = url.appendingPathExtension("bad-old.json")
        try Data("[".utf8).write(to: url)
        try Data("bad".utf8).write(to: sidecar)
        let dir = url.deletingLastPathComponent(), target = staged.deletingLastPathComponent()
        XCTAssertTrue(BearyEntrySyncStore.stagePendingRefetch(from: dir, to: target))
        XCTAssertEqual(try Data(contentsOf: staged), try Data(contentsOf: url))
        XCTAssertEqual(try Data(contentsOf: staged.appendingPathExtension("bad-old.json")), try Data(contentsOf: sidecar))
        XCTAssertFalse(BearyEntrySyncStore.stagePendingRefetch(from: dir, to: target))
        let bad = try fixture(), fresh = try fixture()
        try FileManager.default.createDirectory(at: bad, withIntermediateDirectories: false)
        XCTAssertNil(File.read(bad))
        XCTAssertFalse(BearyEntrySyncStore.stagePendingRefetch(from: bad.deletingLastPathComponent(),
                                                             to: fresh.deletingLastPathComponent()))
    }

    func testSwapOnlyAcceptsMissingFileOrReadableDirectory() throws {
        let root = try fixture().deletingLastPathComponent()
        let target = try fixture().deletingLastPathComponent()
        let live = root.appendingPathComponent("live", isDirectory: true)
        let fm = FileManager.default
        XCTAssertTrue(BearyEntrySyncStore.stagePendingRefetch(from: live, to: target))
        let blocker = Data("block".utf8)
        XCTAssertTrue(fm.createFile(atPath: live.path, contents: blocker))
        XCTAssertTrue(BearyEntrySyncStore.stagePendingRefetch(from: live, to: target))
        // A file in the parent path produces ENOTDIR, not an absent live node.
        XCTAssertFalse(BearyEntrySyncStore.stagePendingRefetch(from: live.appendingPathComponent("child"), to: target))
        XCTAssertEqual(try Data(contentsOf: live), blocker)
        try fm.removeItem(at: live)
        try fm.createDirectory(at: live, withIntermediateDirectories: false)
        XCTAssertTrue(BearyEntrySyncStore.stagePendingRefetch(from: live, to: target))
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: live.path) }
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: live.path)
        XCTAssertThrowsError(try fm.contentsOfDirectory(atPath: live.path))
        XCTAssertFalse(BearyEntrySyncStore.stagePendingRefetch(from: live, to: target))
    }

    func testSwapRejectsLiveSymlinkEvenWhenTargetIsReadableOrMissing() throws {
        let link = try fixture(), other = try fixture()
        let target = try fixture().deletingLastPathComponent()
        let fm = FileManager.default
        try fm.createSymbolicLink(at: link, withDestinationURL: other.deletingLastPathComponent())
        XCTAssertFalse(BearyEntrySyncStore.stagePendingRefetch(from: link, to: target))
        try fm.removeItem(at: link)
        try fm.createSymbolicLink(at: link, withDestinationURL: other)
        XCTAssertFalse(BearyEntrySyncStore.stagePendingRefetch(from: link, to: target))
    }

    func testAnonymousOrQuarantinedDayCannotProvePrimary() throws {
        let dir = try fixture().deletingLastPathComponent()
        let url = dir.appendingPathComponent(day + ".json")
        let data = try BearyJSON.encoder.encode([entry()])
        try data.write(to: url)
        XCTAssertEqual(BearyEntrySyncStore.refetchOriginals(in: dir, ids: ["e1"])?.count, 1)
        try Data("[{}]".utf8).write(to: url)
        XCTAssertNil(BearyEntrySyncStore.refetchOriginals(in: dir, ids: ["e1"]))
        try data.write(to: url)
        try Data("[]".utf8).write(to: url.appendingPathExtension("bad-old.json"))
        XCTAssertNil(BearyEntrySyncStore.refetchOriginals(in: dir, ids: ["e1"]))
    }
}

/// Isolated repair receipts use only a UUID temporary fixture, never the
/// shared app bucket or a real diary.
final class BearyRepairDayReceiptTests: XCTestCase {
    func testMaintenancePublicationAdmissionDoesNotEnterAlreadyActiveFence() {
        let fence = BearyPeoplePublicationFence()
        fence.begin()
        XCTAssertNil(fence.withPublicationIfIdle {
            XCTFail("Maintenance entered during a clear/publication")
            return true
        })
        fence.end()
        XCTAssertEqual(fence.withPublicationIfIdle {
            XCTAssertNil(fence.current())
            return true
        }, true)
        XCTAssertNotNil(fence.current())
    }

    func testPartiallyDamagedAndNewerFileIsUnknownWithoutQuarantineOrOverwrite() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let entry = BearySyncTestHelpers.makeEntry(id: "synthetic-repair-source", createdAtMs: 1735689600000)
        let raw = try JSONSerialization.jsonObject(with: BearyJSON.encoder.encode(entry))
        let primary = root.appendingPathComponent("2025-01-01.json")
        let partial = try JSONSerialization.data(withJSONObject: [
            "schemaVersion": BearyStoreSchema.currentVersion, "items": [raw, "damaged"]
        ])
        try partial.write(to: primary)
        guard case .unknown = BearyEntrySyncStore.strictRepairDayRead(at: primary) else {
            return XCTFail("A partially damaged primary cannot prove complete or missing")
        }
        XCTAssertNil(BearyEntrySyncStore.writeVerifiedMissingRepairDayFile(entries: [entry], to: primary))
        XCTAssertEqual(try Data(contentsOf: primary), partial)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [primary.lastPathComponent])
        let newer = try JSONSerialization.data(withJSONObject: [
            "schemaVersion": BearyStoreSchema.currentVersion + 1, "items": [raw]
        ])
        try newer.write(to: primary)
        guard case .unknown = BearyEntrySyncStore.strictRepairDayRead(at: primary) else {
            return XCTFail("A newer primary is not repairable absence")
        }
        XCTAssertNil(BearyEntrySyncStore.writeVerifiedMissingRepairDayFile(entries: [entry], to: primary))
        XCTAssertEqual(try Data(contentsOf: primary), newer)
    }

    func testRepairPublicationRevokedAfterStagingLeavesNoPrimaryOrTemporaryFile() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let primary = root.appendingPathComponent("2025-01-01.json")
        let entry = BearySyncTestHelpers.makeEntry(id: "synthetic-repair-revocation", createdAtMs: 1735689600000)
        var checks = 0
        let receipt = BearyEntrySyncStore.writeVerifiedMissingRepairDayFile(entries: [entry],
            to: primary, mayPublish: {
                checks += 1
                return checks < 3
            })
        XCTAssertNil(receipt)
        XCTAssertEqual(checks, 3)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
        guard case .missing = BearyEntrySyncStore.strictRepairDayRead(at: primary) else {
            return XCTFail("Revoked staged repair cannot create a primary")
        }
    }

    func testKnownMissingRepairCreatesVerifiedFileAndNeverReplacesExistingPrimary() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let primary = root.appendingPathComponent("2025-01-01.json")
        let entry = BearySyncTestHelpers.makeEntry(id: "synthetic-repair-source", createdAtMs: 1735689600000)
        guard case .missing = BearyEntrySyncStore.strictRepairDayRead(at: primary) else {
            return XCTFail("Expected proven absent fixture")
        }
        XCTAssertNotNil(BearyEntrySyncStore.writeVerifiedMissingRepairDayFile(entries: [entry], to: primary))
        let original = try Data(contentsOf: primary)
        guard case .complete(let restored, _) = BearyEntrySyncStore.strictRepairDayRead(at: primary) else {
            return XCTFail("Expected strict physical receipt")
        }
        XCTAssertEqual(restored.map(\.id), [entry.id])
        XCTAssertNil(BearyEntrySyncStore.writeVerifiedMissingRepairDayFile(entries: [], to: primary))
        XCTAssertEqual(try Data(contentsOf: primary), original)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [primary.lastPathComponent])
    }
}

final class BearyEntrySyncStoreTests: XCTestCase {
    private let testAccountId = 987654321

    override func setUp() {
        super.setUp()
        BearySyncTestHelpers.purgeSyncStores(accountId: testAccountId)
        BearyTombstoneStore.clearAll(accountId: testAccountId)
        BearySyncOutbox.purge(accountId: -1) // 单桶共用一份，清表只认 -1
    }

    override func tearDown() {
        BearyTombstoneStore.clearAll(accountId: testAccountId)
        BearySyncTestHelpers.purgeSyncStores(accountId: testAccountId)
        BearySyncOutbox.purge(accountId: -1) // 单桶共用一份，清表只认 -1
        super.tearDown()
    }

    func testVoiceFreeTrashCannotReplacePrivateSnapshotsOrDropTheirProtection() {
        let row = BearySyncTestHelpers.makeEntry(id: "private-trash", createdAtMs: 1735689600000)
        let item = TrashItem(id: "private-trash", content: nil, createdAt: row.createdAt,
                             publishAt: nil, deletedAt: 1735689603000, daysLeft: 10, entrySnapshot: row)
        XCTAssertTrue(BearyEntrySyncStore.permitsTrashRestore(item, replacing: nil))
        var local = item
        local.isFaceLocked = true
        XCTAssertFalse(BearyEntrySyncStore.permitsTrashRestore(item, replacing: local))
        local = item
        local.entrySnapshot?.deviceOnly = true
        XCTAssertFalse(BearyEntrySyncStore.permitsTrashRestore(item, replacing: local))
        XCTAssertFalse(BearyEntrySyncStore.permitsTrashRestore(local, replacing: nil))
        local = item
        local.entrySnapshot?.faceLocked = 1
        XCTAssertFalse(BearyEntrySyncStore.permitsTrashRestore(item, replacing: local))
        XCTAssertFalse(BearyEntrySyncStore.permitsTrashRestore(local, replacing: nil))
        local = item
        local.entrySnapshot = nil
        XCTAssertFalse(BearyEntrySyncStore.permitsTrashRestore(local, replacing: item))
    }

    func testRestoreDoesNotPublishUnresolvedImageOrVideoReferences() {
        let key = String(repeating: "a", count: 64)
        func canPublish(_ refs: Int, _ stored: String?, _ valid: Bool) -> Bool {
            BearyEntrySyncStore.acceptsRestoreMedia(key: key, referenceCount: refs,
                                                    installed: stored, localCopyVerified: valid)
        }
        XCTAssertFalse(canPublish(0, nil, false))
        XCTAssertTrue(canPublish(0, nil, true))
        XCTAssertFalse(canPublish(1, nil, true))
        XCTAssertFalse(canPublish(1, String(repeating: "b", count: 64), false))
        XCTAssertTrue(canPublish(1, key, false))
        XCTAssertFalse(canPublish(2, key, true))
    }

    func testFailedRestoreRetryRequiresUnchangedOriginEvenAtSameRevision() {
        let row = BearySyncTestHelpers.makeEntry(id: "restore-origin", createdAtMs: 1735689600000)
        XCTAssertTrue(BearyEntrySyncStore.matchesRestoreOrigin(nil, nil))
        XCTAssertTrue(BearyEntrySyncStore.matchesRestoreOrigin(row, row))
        XCTAssertFalse(BearyEntrySyncStore.matchesRestoreOrigin(nil, row))
        XCTAssertFalse(BearyEntrySyncStore.matchesRestoreOrigin(row, nil))
        var changed = row
        changed.content = "modified after the failure"
        XCTAssertFalse(BearyEntrySyncStore.matchesRestoreOrigin(changed, row))
        changed = row
        changed.deviceOnly = true
        XCTAssertFalse(BearyEntrySyncStore.matchesRestoreOrigin(changed, row))
    }

    func testBackupCannotUseNewerVoiceFreeDiaryToUnlockOrReplaceDeviceOnly() throws {
        var current = BearySyncTestHelpers.makeEntry(id: "restore-private", createdAtMs: 1735689600000)
        current.authorId = testAccountId
        current.updatedAt = current.createdAt
        current.faceLocked = 1
        var incoming = current
        incoming.content = "synthetic replacement"
        incoming.updatedAt = 1735689602000
        for flag in [nil, 0, 2, -1] as [Int?] {
            incoming.faceLocked = flag
            XCTAssertFalse(BearyEntrySyncStore.permitsBackupReplacement(current, with: incoming))
        }
        incoming.faceLocked = 1
        XCTAssertTrue(BearyEntrySyncStore.permitsBackupReplacement(current, with: incoming))
        current.faceLocked = 0
        incoming.faceLocked = 0
        XCTAssertTrue(BearyEntrySyncStore.permitsBackupReplacement(current, with: incoming))
        current.deviceOnly = true
        for flag in [nil, false, true] as [Bool?] {
            incoming.deviceOnly = flag
            XCTAssertFalse(BearyEntrySyncStore.permitsBackupReplacement(current, with: incoming))
        }
        current.deviceOnly = false
        XCTAssertFalse(BearyEntrySyncStore.permitsBackupReplacement(current, with: incoming))
        incoming.deviceOnly = false
        current.archived = 1
        XCTAssertFalse(BearyEntrySyncStore.permitsBackupReplacement(current, with: incoming))
    }

    func testMCPInboxStrictDayNeverClobbersRecoveryAndConfirmsNewDay() throws {
        let account = testAccountId
        let day = "2025-01-01"
        var fixture = BearySyncTestHelpers.makeEntry(id: "mcp-synthetic", createdAtMs: 1735689600000)
        fixture.tzName = "UTC"
        fixture.authorId = account
        let row = fixture
        let url = try XCTUnwrap(BearyEntrySyncStore.dayFileURL(accountId: account, dayKey: day))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        func seed(_ expected: Bool) {
            let done = expectation(description: "strict physical inbox receipt")
            DispatchQueue.global(qos: .userInitiated).async {
                XCTAssertEqual(BearyEntrySyncStore.seedLocalCopyIfAbsent(accountId: account,
                    entry: row, requirePrimaryReceipt: true), expected)
                done.fulfill()
            }
            wait(for: [done], timeout: 10)
        }
        let unknown = Data([0xff])
        try unknown.write(to: url)
        seed(false)
        XCTAssertEqual(try Data(contentsOf: url), unknown)
        try FileManager.default.removeItem(at: url)
        let backup = try XCTUnwrap(BearyEntrySyncStore.backupDir(accountId: account))
        try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: true)
        let previous = backup.appendingPathComponent(day + ".json")
        try BearyJSON.encoder.encode([row]).write(to: previous)
        seed(false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        try FileManager.default.removeItem(at: previous)
        seed(true)
        let original = try Data(contentsOf: url)
        seed(true)
        XCTAssertEqual(try Data(contentsOf: url), original)
        let checked = expectation(description: "exact current and retired inbox submission")
        DispatchQueue.global(qos: .userInitiated).async {
            guard let receipt = BearyEntrySyncStore.mcpInboxReceipt(accountId: account, ids: ["mcp-synthetic"]) else {
                XCTFail("Expected real physical receipt"); checked.fulfill(); return
            }
            var starts = 0
            XCTAssertTrue(receipt.submitIfCurrent { starts += 1; return true })
            let publication = BearyPeoplePublicationFence.shared.current()
            // Retirement is not required to change the publication number.
            BearyPeoplePublicationFence.shared.retirePreparedRow()
            XCTAssertEqual(BearyPeoplePublicationFence.shared.current(), publication)
            XCTAssertFalse(receipt.submitIfCurrent { starts += 1; return true })
            XCTAssertEqual(starts, 1)
            checked.fulfill()
        }
        wait(for: [checked], timeout: 10)
        BearyTombstoneStore.record(.delete, entryId: "mcp-synthetic", accountId: account)
        seed(false)
        XCTAssertEqual(try Data(contentsOf: url), original)
    }

    // Exercise the same #4542 reader as detail/edit. Capture a NEW fence after each
    // mutation too: a current generation alone never proves that a row is exposable.
    func testDetailPaperRejectsFreshTrashBlockedDuplicateAndStaleProof() throws {
        let account = testAccountId
        let id = "synthetic-paper"
        let day = "2025-01-01"
        var entry = BearySyncTestHelpers.makeEntry(id: id, createdAtMs: 1735689600000)
        entry.authorId = account
        entry.tzName = "UTC"
        entry.isMine = true
        let original = entry
        func check(_ allowed: Bool, file: StaticString = #filePath, line: UInt = #line) throws {
            let row = try XCTUnwrap(BearyEntrySyncStore.RowSnapshot.capture())
            let done = expectation(description: "strict paper source")
            DispatchQueue.global(qos: .userInitiated).async {
                XCTAssertFalse(Thread.isMainThread)
                XCTAssertEqual(BearyEntrySyncStore.matchesCommentSource(original, accountId: account, source: row),
                               allowed, file: file, line: line)
                done.fulfill()
            }
            wait(for: [done], timeout: 10)
        }
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: account, dayKey: day, entries: [original]))
        try check(true)
        let first = try XCTUnwrap(BearyEntrySyncStore.RowSnapshot.capture())
        XCTAssertFalse(first.admitsCommentCallback { false })
        var unrelated = BearySyncTestHelpers.makeEntry(id: "synthetic-other", createdAtMs: 1735776000000)
        unrelated.authorId = account
        unrelated.tzName = "UTC"
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: account, dayKey: "2025-01-02", entries: [unrelated]))
        XCTAssertFalse(first.admitsCommentCallback { true })
        try check(true)
        let beforeTrash = try XCTUnwrap(BearyEntrySyncStore.RowSnapshot.capture())
        let trash = BearySyncTestHelpers.makeTrashItem(id: id, deletedAtMs: 1735689601000)
        XCTAssertTrue(BearyTrashSyncStore.saveAll(accountId: account, items: [trash]))
        XCTAssertFalse(beforeTrash.admitsCommentCallback { true })
        try check(false)
        XCTAssertTrue(BearyTrashSyncStore.saveAll(accountId: account, items: []))
        try check(true)
        BearyTombstoneStore.record(.delete, entryId: id, accountId: account)
        try check(false)
        BearyTombstoneStore.record(.restore, entryId: id, accountId: account)
        try check(true)
        let other = try XCTUnwrap(BearyEntrySyncStore.dayFileURL(accountId: account, dayKey: "2025-01-02"))
        try BearyJSON.encoder.encode([original]).write(to: other)
        try check(false)
        try Data([0xff]).write(to: other)
        try check(false)
        try BearyJSON.encoder.encode([Entry]()).write(to: other)
        try check(true)
        let beforeLock = try XCTUnwrap(BearyEntrySyncStore.RowSnapshot.capture())
        entry.faceLocked = 1
        entry.faceLockedAt = 1735689602000
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: account, dayKey: day, entries: [entry]))
        XCTAssertFalse(beforeLock.admitsCommentCallback { true })
        try check(false)
    }

    func testPeoplePrivacyFenceRevokesWithoutRevisionMarkerWrite() throws {
        let day = "2025-01-01"
        let source = BearySyncTestHelpers.makeEntry(id: "synthetic-visible", createdAtMs: 1735689600000)
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: day, entries: [source]))
        let marker = try XCTUnwrap(BearyEntrySyncStore.revisionMarkerURL(accountId: testAccountId))
        let future = try JSONSerialization.data(withJSONObject: ["schemaVersion": BearyStoreSchema.currentVersion + 1])
        try future.write(to: marker)
        let oldRevision = BearyEntrySyncStore.archiveRevision(accountId: testAccountId)
        let oldProof = BearyPeoplePublicationFence.shared.current()
        var protected = source
        protected.faceLocked = 1
        protected.updatedAt = 1735689601000
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: day, entries: [protected]))
        XCTAssertEqual(try Data(contentsOf: marker), future)
        XCTAssertEqual(BearyEntrySyncStore.archiveRevision(accountId: testAccountId), oldRevision)
        XCTAssertNotEqual(BearyPeoplePublicationFence.shared.current(), oldProof)
    }

    func testPeoplePrivacyFenceRevokesOnTrashPageAndDirectoryPurgeWithoutSyncSequenceChange() {
        let oldProof = BearyPeoplePublicationFence.shared.current()
        let sequence = BearyTrashSyncStore.currentWriteSequence()
        let item = BearySyncTestHelpers.makeTrashItem(id: "synthetic-trash", deletedAtMs: 1735689700000)
        XCTAssertTrue(BearyTrashSyncStore.mergeTrashPage(accountId: testAccountId, items: [item]))
        XCTAssertEqual(BearyTrashSyncStore.currentWriteSequence(), sequence)
        let pageProof = BearyPeoplePublicationFence.shared.current()
        XCTAssertNotEqual(pageProof, oldProof)
        BearyTrashSyncStore.purgeAccount(accountId: testAccountId)
        XCTAssertNotEqual(BearyPeoplePublicationFence.shared.current(), pageProof)
        XCTAssertEqual(BearyTrashSyncStore.currentWriteSequence(), sequence)
    }

    // MARK: - 有界日缓存

    func testDayReadCacheKeepsHotDaysAndNeverExceedsCapacity() {
        typealias Key = BearyEntrySyncStore.DayCacheKey
        func key(_ day: Int) -> Key {
            Key(primaryDirectory: "/fixture/primary", backupDirectory: "/fixture/backup",
                dayKey: String(day))
        }
        var cache = BearyEntrySyncStore.DayReadCache()
        for day in 0..<512 {
            cache.store(key(day), fingerprint: "initial", entries: [])
            XCTAssertLessThanOrEqual(cache.count, 512)
        }
        XCTAssertNotNil(cache.lookup(key(0), fingerprint: "initial"))
        cache.store(key(512), fingerprint: "initial", entries: [])
        XCTAssertEqual(cache.count, 512)
        XCTAssertNotNil(cache.lookup(key(0), fingerprint: "initial"))
        XCTAssertNil(cache.lookup(key(1), fingerprint: "initial"))
        XCTAssertNotNil(cache.lookup(key(2), fingerprint: "initial"))
        cache.store(key(512), fingerprint: "replacement", entries: nil)
        XCTAssertEqual(cache.count, 512)
        XCTAssertNil(cache.lookup(key(512), fingerprint: "initial"))
        let missing = cache.lookup(key(512), fingerprint: "replacement")
        XCTAssertNotNil(missing)
        XCTAssertNil(missing?.entries)
        XCTAssertNotNil(cache.lookup(key(2), fingerprint: "initial"))
    }

    func testDayReadCacheRejectsOtherPhysicalDirectoriesAndChangedFingerprint() {
        typealias Key = BearyEntrySyncStore.DayCacheKey
        let original = Key(primaryDirectory: "/fixture/a", backupDirectory: "/fixture/a.bak", dayKey: "2025-02-03")
        let otherPrimary = Key(primaryDirectory: "/fixture/b", backupDirectory: "/fixture/a.bak", dayKey: original.dayKey)
        let otherBackup = Key(primaryDirectory: "/fixture/a", backupDirectory: "/fixture/b.bak", dayKey: original.dayKey)
        var cache = BearyEntrySyncStore.DayReadCache(capacity: 3)
        let entry = BearySyncTestHelpers.makeEntry(id: "synthetic-day-cache", createdAtMs: 1738540800000)
        cache.store(original, fingerprint: "same-metadata", entries: [entry])
        XCTAssertNil(cache.lookup(otherPrimary, fingerprint: "same-metadata"))
        XCTAssertNil(cache.lookup(otherBackup, fingerprint: "same-metadata"))
        XCTAssertNil(cache.lookup(original, fingerprint: "changed-metadata"))
        cache.store(otherPrimary, fingerprint: "same-metadata", entries: nil)
        XCTAssertNotNil(cache.lookup(otherPrimary, fingerprint: "same-metadata"))
        XCTAssertNil(cache.lookup(otherPrimary, fingerprint: "same-metadata")?.entries)
        XCTAssertEqual(cache.lookup(original, fingerprint: "same-metadata")?.entries?.first?.id, entry.id)
    }

    func testLoadDayCacheObservesChangedPrimaryFingerprintAndSharedPhysicalBucket() throws {
        let day = "2025-01-01"
        var source = BearySyncTestHelpers.makeEntry(id: "synthetic-cache-source", createdAtMs: 1735689600000)
        source.content = "synthetic old"
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: day, entries: [source]))
        let primary = try XCTUnwrap(BearyEntrySyncStore.dayFileURL(accountId: testAccountId, dayKey: day))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)],
                                              ofItemAtPath: primary.path)
        let originalFingerprint = BearyEntrySyncStore.dayFileFingerprint(accountId: testAccountId, dayKey: day)
        XCTAssertEqual(BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: day)?.first?.content, "synthetic old")
        // A different logical account deliberately reads the same local bucket.
        XCTAssertEqual(BearyEntrySyncStore.dayFileURL(accountId: -1, dayKey: day), primary)
        XCTAssertEqual(BearyEntrySyncStore.loadDay(accountId: -1, dayKey: day)?.first?.content, "synthetic old")
        source.content = "synthetic updated"
        source.faceLocked = 1
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: day, entries: [source]))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_100)],
                                              ofItemAtPath: primary.path)
        XCTAssertNotEqual(BearyEntrySyncStore.dayFileFingerprint(accountId: -1, dayKey: day), originalFingerprint)
        let loaded = try XCTUnwrap(BearyEntrySyncStore.loadDay(accountId: -1, dayKey: day)?.first)
        XCTAssertEqual(loaded.content, "synthetic updated")
        XCTAssertEqual(loaded.faceLocked, 1)
    }

    // MARK: - 日文件写盘

    func testSaveDayRoundTripReturnsTrue() {
        let entry = BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: 1735689600000)
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: "2025-01-01", entries: [entry]))
        let loaded = BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-01")
        XCTAssertEqual(loaded?.count, 1)
        XCTAssertEqual(loaded?.first?.id, "e1")
    }

    func testVerifiedDayReceiptRejectsOldPrimaryAndFailedWrite() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let primary = root.appendingPathComponent("primary/2025-01-01.json")
        let backup = root.appendingPathComponent("backup/2025-01-01.json")
        var old = BearySyncTestHelpers.makeEntry(id: "same-id", createdAtMs: 1735689600000)
        old.content = "old-text"
        var updated = old
        updated.content = "new-text"
        XCTAssertNotNil(BearyEntrySyncStore.writeVerifiedDayFile(entries: [old], to: primary))
        XCTAssertNotNil(BearyEntrySyncStore.writeVerifiedDayFile(entries: [old], to: backup))
        let primaryBytes = try Data(contentsOf: primary)
        let backupBytes = try Data(contentsOf: backup)

        // Fault: the writer reports success without replacing the primary.
        XCTAssertNil(BearyEntrySyncStore.writeVerifiedDayFile(entries: [updated], to: primary, write: { _, _ in }))
        XCTAssertEqual(try Data(contentsOf: primary), primaryBytes)
        // Fault: the atomic replacement fails before touching the file.
        XCTAssertNil(BearyEntrySyncStore.writeVerifiedDayFile(entries: [updated], to: primary, write: { _, _ in
            throw CocoaError(.fileWriteUnknown)
        }))
        XCTAssertEqual(try Data(contentsOf: primary), primaryBytes)
        // Fault: a missing primary cannot borrow the same-ID backup.
        try FileManager.default.removeItem(at: primary)
        XCTAssertNil(BearyEntrySyncStore.writeVerifiedDayFile(entries: [updated], to: primary, write: { _, _ in }))
        XCTAssertEqual(try Data(contentsOf: backup), backupBytes)
    }

    func testVerifiedDayReceiptRejectsPartialBytesAndDoesNotGuessRollback() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let primary = root.appendingPathComponent("primary/2025-01-01.json")
        let backup = root.appendingPathComponent("backup/2025-01-01.json")
        let entry = BearySyncTestHelpers.makeEntry(id: "synthetic", createdAtMs: 1735689600000)
        XCTAssertNotNil(BearyEntrySyncStore.writeVerifiedDayFile(entries: [entry], to: backup))
        let original = try Data(contentsOf: backup)
        let partial = Data([0x7b])
        XCTAssertNil(BearyEntrySyncStore.writeVerifiedDayFile(entries: [entry], to: primary, write: { _, url in
            try partial.writeAtomically(to: url)
        }))
        // Do not replace an unexpected primary with guessed backup bytes.
        XCTAssertEqual(try Data(contentsOf: primary), partial)
        XCTAssertEqual(try Data(contentsOf: backup), original)
    }

    func testPrimaryWriteObserverDistinguishesPreflightAndAttemptedWrite() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.ensureDirectory(at: root)
        let blocked = root.appendingPathComponent("not-directory")
        try Data([0x01]).write(to: blocked)
        let entry = BearySyncTestHelpers.makeEntry(id: "synthetic-observer", createdAtMs: 1735689600000)
        var events: [String] = []
        XCTAssertNil(BearyEntrySyncStore.writeVerifiedDayFile(entries: [entry],
            to: blocked.appendingPathComponent("2025-01-01.json"), willWrite: { events.append("attempt") },
            write: { _, _ in events.append("write") }))
        XCTAssertTrue(events.isEmpty)
        let primary = root.appendingPathComponent("primary/2025-01-01.json")
        XCTAssertNil(BearyEntrySyncStore.writeVerifiedDayFile(entries: [entry], to: primary,
            willWrite: { events.append("attempt") }, write: { _, url in
                events.append("write")
                try Data([0x7b]).writeAtomically(to: url)
            }))
        XCTAssertEqual(events, ["attempt", "write"])
        XCTAssertNotNil(BearyEntrySyncStore.writeVerifiedDayFile(entries: [entry], to: primary,
            willWrite: { events.append("verified-attempt") }))
        XCTAssertEqual(events, ["attempt", "write", "verified-attempt"])
    }

    func testScopedEditorVoiceReplacementPreservesExactSyntheticSlotsUntilSidecar() throws {
        let base = try XCTUnwrap(BearyPaths.appSupport)
        let voiceDir = base.appendingPathComponent("beary_voice_\(BearyEntrySyncStore.localBucketAccountId)", isDirectory: true)
        try FileManager.ensureDirectory(at: voiceDir)
        let oldHash = String(repeating: "a", count: 64)
        let newHash = String(repeating: "b", count: 64)
        let laterHash = String(repeating: "c", count: 64)
        // Each fixture uses an unpredictable synthetic filename, never a
        // real diary. The writer contract must preserve both old ext and
        // source==target bytes for the exact scoped edit, not remote writes.
        for ext in ["m4a", "wav"] {
            let id = UUID().uuidString
            let oldURL = voiceDir.appendingPathComponent("\(id).m4a")
            let target = voiceDir.appendingPathComponent("\(id).\(ext)")
            let transcript = voiceDir.appendingPathComponent("\(id).transcript.json")
            defer {
                try? FileManager.default.removeItem(at: oldURL)
                try? FileManager.default.removeItem(at: target)
                try? FileManager.default.removeItem(at: transcript)
            }
            let oldBytes = Data([1, 2, 3])
            let text = Data([4, 5, 6])
            try oldBytes.write(to: oldURL)
            try text.write(to: transcript)
            var entry = BearySyncTestHelpers.makeEntry(id: id, createdAtMs: 1735689600000)
            entry.voiceKey = oldHash
            entry.voiceFileExtension = "m4a"
            entry.updatedAt = 1735689600000
            XCTAssertTrue(BearyEntrySyncStore.upsertEntry(accountId: testAccountId, entry: entry))
            let day = try XCTUnwrap(BearyBeijingDay.dayKey(ofMs: try XCTUnwrap(entry.createdAt), tzName: entry.tzName))
            entry.voiceKey = newHash
            entry.voiceFileExtension = ext
            entry.updatedAt = 1735689601000
            let wrong = BearyEntrySyncStore.EditorVoiceReplacement(entryId: id, dayKey: day, voiceHash: oldHash)
            XCTAssertFalse(BearyEntrySyncStore.upsertEntry(accountId: testAccountId, entry: entry, editorVoiceReplacement: wrong))
            XCTAssertEqual(try Data(contentsOf: oldURL), oldBytes)
            let scope = BearyEntrySyncStore.EditorVoiceReplacement(entryId: id, dayKey: day, voiceHash: newHash)
            XCTAssertTrue(BearyEntrySyncStore.upsertEntry(accountId: testAccountId, entry: entry, editorVoiceReplacement: scope))
            XCTAssertEqual(try Data(contentsOf: oldURL), oldBytes)
            XCTAssertEqual(try Data(contentsOf: transcript), text)
            // Simulate a successful primary but failed/not-yet-run sidecar:
            // all original slots remain. The ordinary following writer still
            // has its pre-existing replacement sweep semantics.
            entry.voiceKey = laterHash
            entry.updatedAt = 1735689602000
            XCTAssertTrue(BearyEntrySyncStore.upsertEntry(accountId: testAccountId, entry: entry))
            XCTAssertFalse(FileManager.default.fileExists(atPath: oldURL.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: transcript.path))
        }
    }

    func testStagedDayReceiptsRejectChangedFileSetAndWrongDestination() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let staging = root.appendingPathComponent("staging", isDirectory: true)
        let another = root.appendingPathComponent("another", isDirectory: true)
        let primary = staging.appendingPathComponent("2025-01-01.json")
        let empty = staging.appendingPathComponent("2025-01-02.json")
        var entry = BearySyncTestHelpers.makeEntry(id: "same-id", createdAtMs: 1735689600000)
        entry.content = "one"
        let first = try XCTUnwrap(BearyEntrySyncStore.writeVerifiedDayFile(entries: [entry], to: primary))
        let second = try XCTUnwrap(BearyEntrySyncStore.writeVerifiedDayFile(entries: [], to: empty))
        let receipts = ["2025-01-01": first, "2025-01-02": second]
        XCTAssertTrue(BearyEntrySyncStore.verifyStagedDayReceipts(directory: staging, receipts: receipts))
        // Exact copied bytes at a different destination are not its receipt.
        try FileManager.default.copyItem(at: staging, to: another)
        XCTAssertFalse(BearyEntrySyncStore.verifyStagedDayReceipts(directory: another, receipts: receipts))
        let unexpected = staging.appendingPathComponent("2025-01-03.json")
        XCTAssertNotNil(BearyEntrySyncStore.writeVerifiedDayFile(entries: [], to: unexpected))
        XCTAssertFalse(BearyEntrySyncStore.verifyStagedDayReceipts(directory: staging, receipts: receipts))
        try FileManager.default.removeItem(at: unexpected)
        // Same ID and count, even same length, is not the staged version.
        entry.content = "two"
        XCTAssertNotNil(BearyEntrySyncStore.writeVerifiedDayFile(entries: [entry], to: primary))
        XCTAssertFalse(BearyEntrySyncStore.verifyStagedDayReceipts(directory: staging, receipts: receipts))
        try FileManager.default.removeItem(at: empty)
        XCTAssertFalse(BearyEntrySyncStore.verifyStagedDayReceipts(directory: staging, receipts: receipts))
    }

    func testFreshDayFingerprintMatchesUntilActualDiskWrite() {
        let key = "2025-01-01"
        var entry = BearySyncTestHelpers.makeEntry(id: "fresh", createdAtMs: 1735689600000)
        entry.content = "A"
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: key, entries: [entry]))
        let first = BearyEntrySyncStore.dayFileFingerprint(accountId: testAccountId, dayKey: key)
        XCTAssertEqual(BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: key)?.first?.content, "A")
        XCTAssertEqual(first, BearyEntrySyncStore.dayFileFingerprint(accountId: testAccountId, dayKey: key))

        // Different byte length makes the portable metadata test deterministic,
        // rather than relying on a file system's modification-time precision.
        entry.content = "Updated source snapshot"
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: key, entries: [entry]))
        XCTAssertNotEqual(first, BearyEntrySyncStore.dayFileFingerprint(accountId: testAccountId, dayKey: key))
        XCTAssertEqual(BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: key)?.first?.content,
                       "Updated source snapshot")
    }

    func testLoadDayNormalizesSingleBucketOwnership() {
        // 单桶归一：存量篇 authorId 旧正号、isMine 旧会话 false，
        // 读出即本人（详情评论／⋯ 不再被账号判定藏掉）；authorId
        // 不改，嵌套 quote 的显式 false 不递归归一。
        var entry = BearySyncTestHelpers.makeEntry(id: "legacy", createdAtMs: 1735689600000)
        entry.authorId = 424242
        entry.isMine = false
        var quote = Quote(localEntry: entry)!
        quote.id = "quoted"
        quote.isMine = false
        entry.quote = quote
        XCTAssertTrue(BearyEntrySyncStore.saveDay(
            accountId: testAccountId, dayKey: "2025-01-01", entries: [entry]))
        let loaded = BearyEntrySyncStore.loadDay(
            accountId: testAccountId, dayKey: "2025-01-01")?.first
        XCTAssertEqual(loaded?.isMine, true)
        XCTAssertEqual(loaded?.authorId, 424242)
        XCTAssertEqual(loaded?.quote?.isMine, false)
    }

    func testPlaceholderFlagNeverSurvivesLocalBucket() {
        // placeholder 是服务端 viewer 相对旗（非作者私密占位），
        // 本地桶只装自己的日记：存量脏文件读出清旗（引用选择页
        // 不再把没上锁的本人篇显成「上锁日记」），新写盘不落旗；
        // 真上锁 faceLocked 不受清旗影响，仍不进引用候选。
        let dir = BearyEntrySyncStore.accountDir(accountId: testAccountId)!
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dirty = #"[{"id":"dirty","created_at":1735776000000,"content":"just posted","placeholder":true,"face_locked":0}]"#
        XCTAssertTrue(FileManager.default.createFile(
            atPath: dir.appendingPathComponent("2025-01-02.json").path,
            contents: Data(dirty.utf8)))
        var locked = BearySyncTestHelpers.makeEntry(id: "lock", createdAtMs: 1735772400000)
        locked.faceLocked = 1
        locked.placeholder = true
        XCTAssertTrue(BearyEntrySyncStore.saveDay(
            accountId: testAccountId, dayKey: "2025-01-01", entries: [locked]))
        let loadedDirty = BearyEntrySyncStore.loadDay(
            accountId: testAccountId, dayKey: "2025-01-02")?.first
        XCTAssertNil(loadedDirty?.placeholder)
        XCTAssertEqual(loadedDirty?.isMine, true)
        XCTAssertEqual(loadedDirty?.content, "just posted")
        let loadedLocked = BearyEntrySyncStore.loadDay(
            accountId: testAccountId, dayKey: "2025-01-01")?.first
        XCTAssertNil(loadedLocked?.placeholder)
        XCTAssertEqual(loadedLocked?.faceLocked, 1)
        // 写盘清旗独立断言：直读原始文件，不经 loadDay 归一掩盖。
        let raw = try? String(
            contentsOf: dir.appendingPathComponent("2025-01-01.json"), encoding: .utf8)
        XCTAssertEqual(raw?.contains("placeholder"), false)
        let recent = BearyEntrySyncStore.loadRecentVisibleEntries(
            accountId: testAccountId, limit: 50)
        XCTAssertEqual(recent.map { $0.id }, ["dirty"])
        XCTAssertNil(recent.first?.placeholder)
    }

    func testLoadRecentVisibleEntriesStopsAtLimitAndFilters() {
        // 引用选择页只读最近日文件：凑够 limit 即停，暗格/上锁/自身不进，
        // 结果按 createdAt 倒序截断；无存档回空（空态，不等服务器）。
        XCTAssertTrue(BearyEntrySyncStore.loadRecentVisibleEntries(
            accountId: testAccountId, limit: 2).isEmpty)
        var archived = BearySyncTestHelpers.makeEntry(id: "arch", createdAtMs: 1735776000000)
        archived.archived = 1
        var locked = BearySyncTestHelpers.makeEntry(id: "lock", createdAtMs: 1735772400000)
        locked.faceLocked = 1
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: "2025-01-02", entries: [
            archived, locked,
            BearySyncTestHelpers.makeEntry(id: "new", createdAtMs: 1735768800000),
            BearySyncTestHelpers.makeEntry(id: "self", createdAtMs: 1735765200000),
        ]))
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: "2025-01-01", entries: [
            BearySyncTestHelpers.makeEntry(id: "old", createdAtMs: 1735689600000),
        ]))
        let recent = BearyEntrySyncStore.loadRecentVisibleEntries(
            accountId: testAccountId, limit: 2, excludingId: "self")
        XCTAssertEqual(recent.map { $0.id }, ["new", "old"])
    }

    func testSaveDayFailsWhenAccountDirectoryBlocked() {
        // 账号目录位置被一个普通文件占住：建目录与写盘都失败，须报 false。
        let dir = BearyEntrySyncStore.accountDir(accountId: testAccountId)!
        XCTAssertTrue(FileManager.default.createFile(atPath: dir.path, contents: Data("x".utf8)))
        let entry = BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: 1735689600000)
        XCTAssertFalse(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: "2025-01-01", entries: [entry]))
        XCTAssertNil(BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-01"))
    }

    // MARK: - 全量提交

    func testCommitFullSyncSuccessEmptiesStaleDays() {
        // 先留一个不在新集合里的旧日文件，提交成功后该日应变空数组文件
        // （= 已同步、该日为空），而不是被删掉（r17-C2 空日约定：文件缺失
        // 只代表从未同步/写盘失败，与确认空可区分）。
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: "2024-12-31", entries: [BearySyncTestHelpers.makeEntry(id: "old", createdAtMs: 1735657200000)]))
        let committed = BearyEntrySyncStore.commitFullSync(accountId: testAccountId, grouped: [
            "2025-01-01": [BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: 1735689600000)],
        ])
        XCTAssertTrue(committed)
        XCTAssertEqual(BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2024-12-31")?.count, 0)
        XCTAssertEqual(BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-01")?.first?.id, "e1")
        // 换盘成功后完整性标记在位（总数 = 本批总篇数）。
        XCTAssertTrue(BearyEntrySyncStore.isArchiveComplete(accountId: testAccountId))
        XCTAssertEqual(BearyEntrySyncStore.loadCompletion(accountId: testAccountId)?.entryCount, 1)
    }

    func testCommitFullSyncKeepsRecoverableBackupWhenLiveIsBlocked() throws {
        let fm = FileManager.default
        let live = try XCTUnwrap(BearyEntrySyncStore.accountDir(accountId: testAccountId))
        let backup = try XCTUnwrap(BearyEntrySyncStore.backupDir(accountId: testAccountId))
        let key = "2025-01-01"
        let row = BearySyncTestHelpers.makeEntry(id: "recoverable", createdAtMs: 1735689600000)
        XCTAssertTrue(BearyEntrySyncStore.commitFullSync(accountId: testAccountId, grouped: [key: [row]]))
        let queue = "beary_publish_refetch.json"
        let bytes = Data("opaque".utf8)
        try bytes.write(to: live.appendingPathComponent(queue))
        try fm.moveItem(at: live, to: backup)
        let dayFile = backup.appendingPathComponent(key + ".json")
        let original = try Data(contentsOf: dayFile)
        let blocker = Data("block".utf8)
        XCTAssertTrue(fm.createFile(atPath: live.path, contents: blocker))
        XCTAssertFalse(BearyEntrySyncStore.commitFullSync(accountId: testAccountId, grouped: [:]))
        XCTAssertEqual(try Data(contentsOf: live), blocker)
        XCTAssertEqual(try Data(contentsOf: dayFile), original)
        XCTAssertEqual(try Data(contentsOf: backup.appendingPathComponent(queue)), bytes)
        XCTAssertEqual(BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: key)?.first?.id, "recoverable")

        // Once unblocked, reuse normal recovery and carry both opaque files through the swap.
        try fm.removeItem(at: live)
        let bad = queue + ".bad-old.json"
        let damaged = Data([0xff, 0, 0x7b])
        try damaged.write(to: backup.appendingPathComponent(bad))
        XCTAssertTrue(BearyEntrySyncStore.commitFullSync(accountId: testAccountId, grouped: [key: [row]]))
        XCTAssertEqual(try Data(contentsOf: live.appendingPathComponent(queue)), bytes)
        XCTAssertEqual(try Data(contentsOf: live.appendingPathComponent(bad)), damaged)
        XCTAssertEqual(try Data(contentsOf: dayFile), original)
    }

    func testCommitFullSyncRejectsLinkedLiveWithoutRemovingTargetMarker() throws {
        let fm = FileManager.default
        let live = try XCTUnwrap(BearyEntrySyncStore.accountDir(accountId: testAccountId))
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: dir) }
        let marker = dir.appendingPathComponent(BearyEntrySyncStore.completionMarkerName)
        let original = Data("marker".utf8)
        try original.write(to: marker)
        try fm.createSymbolicLink(atPath: live.path, withDestinationPath: dir.path)
        XCTAssertFalse(BearyEntrySyncStore.commitFullSync(accountId: testAccountId, grouped: [:]))
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: live.path), dir.path)
        XCTAssertEqual(try Data(contentsOf: marker), original)
    }

    func testArchiveRevisionStrictlyIncreasesAcrossFullCommit() {
        // 搜索索引凭修订号相等跳过重建：换盘后标记随活盘走、读不到按 0，
        // 修订号绝不能重置回小值与索引存量撞等（2026-12-16 搜索恒空）。
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: "2025-01-01", entries: [BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: 1735689600000)]))
        let before = BearyEntrySyncStore.archiveRevision(accountId: testAccountId)
        XCTAssertGreaterThan(before, 0)
        XCTAssertTrue(BearyEntrySyncStore.commitFullSync(accountId: testAccountId, grouped: [
            "2025-01-02": [BearySyncTestHelpers.makeEntry(id: "e2", createdAtMs: 1735776000000)],
        ]))
        let afterCommit = BearyEntrySyncStore.archiveRevision(accountId: testAccountId)
        XCTAssertGreaterThan(afterCommit, before)
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: "2025-01-02", entries: [BearySyncTestHelpers.makeEntry(id: "e2", createdAtMs: 1735776000000)]))
        XCTAssertGreaterThan(BearyEntrySyncStore.archiveRevision(accountId: testAccountId), afterCommit)
    }

    func testCommitFullSyncPartialFailurePublishesNothing() {
        // 旧日文件（不在新集合里）先落盘。
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: "2024-12-31", entries: [BearySyncTestHelpers.makeEntry(id: "old", createdAtMs: 1735657200000)]))
        // 非法日键（带 /）让 staging 写盘失败：全有或全无——整体报 false，
        // 好日期也不发布，活盘原样不动（旧日文件仍读得到旧内容），不写标记。
        // 注：直接堵活盘日文件路径测不到失败——staging 是全新目录，换盘会把
        // 堵路的目录整个搬进 .bak；故用非法日键做 staging 写盘失败的故障注入。
        let committed = BearyEntrySyncStore.commitFullSync(accountId: testAccountId, grouped: [
            "2025-01-01": [BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: 1735689600000)],
            "bad/key": [BearySyncTestHelpers.makeEntry(id: "e2", createdAtMs: 1735776000000)],
        ])
        XCTAssertFalse(committed)
        XCTAssertNil(BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-01"))
        XCTAssertEqual(BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2024-12-31")?.first?.id, "old")
        XCTAssertFalse(BearyEntrySyncStore.isArchiveComplete(accountId: testAccountId))
    }

    func testGroupByDayUsesBeijingDayBoundary() {
        // 2025-01-01 00:00 UTC = 北京 2025-01-01 08:00 → 归 2025-01-01；
        // 2024-12-31 15:00 UTC = 北京 2024-12-31 23:00 → 归 2024-12-31；
        // 无 createdAt 的条目丢弃。
        let noDateDecoder = JSONDecoder()
        noDateDecoder.keyDecodingStrategy = .convertFromSnakeCase
        let noDate = try! noDateDecoder.decode(Entry.self, from: Data("{\"id\": \"no-date\", \"content\": \"x\"}".utf8))
        let result = BearyEntrySyncStore.groupByDay([
            BearySyncTestHelpers.makeEntry(id: "new-year", createdAtMs: 1735689600000),
            BearySyncTestHelpers.makeEntry(id: "eve", createdAtMs: 1735657200000),
            noDate,
        ])
        XCTAssertEqual(result.grouped["2025-01-01"]?.map({ $0.id }), ["new-year"])
        XCTAssertEqual(result.grouped["2024-12-31"]?.map({ $0.id }), ["eve"])
        XCTAssertEqual(result.grouped.keys.count, 2)
        // 无 createdAt 的条目丢弃并计数（第四轮增量 04：跳过数供编排层拦截提交）。
        XCTAssertEqual(result.skippedCount, 1)
    }

    /// 按篇时区分组（专家14 S-14-03）：同一绝对时刻在不同
    /// tzName 下归不同日；DST 跳时/回拨不偏日；非法/空时区
    /// 回落 Asia/Shanghai（BearyBeijingDay.timeZone 口径）。
    /// 时间戳均为绝对毫秒，不依赖测试机时区。
    func testGroupByDayUsesEntryTimeZoneAndDST() {
        func entry(_ id: String, _ ms: Int, _ tz: String?) -> Entry {
            var e = BearySyncTestHelpers.makeEntry(id: id, createdAtMs: ms)
            e.tzName = tz
            return e
        }
        // 2026-01-01 05:30 UTC：纽约 00:30（1月1日），上海 13:30（1月1日）；
        // 2026-01-01 02:00 UTC：纽约 2025-12-31 21:00，上海 2026-01-01 10:00。
        let sameMs = 1767232800000
        var result = BearyEntrySyncStore.groupByDay([
            entry("ny", sameMs, "America/New_York"),
            entry("sh", sameMs, "Asia/Shanghai"),
        ])
        XCTAssertEqual(result.grouped["2025-12-31"]?.map({ $0.id }), ["ny"])
        XCTAssertEqual(result.grouped["2026-01-01"]?.map({ $0.id }), ["sh"])

        // 春季跳时 2026-03-08：01:30 EST 与 03:30 EDT 同归 3月8日。
        result = BearyEntrySyncStore.groupByDay([
            entry("before-gap", 1772951400000, "America/New_York"),
            entry("after-gap", 1772955000000, "America/New_York"),
        ])
        XCTAssertEqual(
            Set(result.grouped["2026-03-08"]?.map({ $0.id }) ?? []),
            ["before-gap", "after-gap"])
        XCTAssertEqual(result.grouped.keys.count, 1)

        // 秋季回拨 2026-11-01：两个 01:30（EDT/EST）同归 11月1日，
        // 绝对顺序不影响分组。
        result = BearyEntrySyncStore.groupByDay([
            entry("first-0130", 1793511000000, "America/New_York"),
            entry("second-0130", 1793514600000, "America/New_York"),
        ])
        XCTAssertEqual(
            Set(result.grouped["2026-11-01"]?.map({ $0.id }) ?? []),
            ["first-0130", "second-0130"])
        XCTAssertEqual(result.grouped.keys.count, 1)

        // 非法/空/缺失时区回落上海：同 sameMs 归 2026-01-01。
        result = BearyEntrySyncStore.groupByDay([
            entry("bad", sameMs, "Not/AZone"),
            entry("empty", sameMs, ""),
            entry("nil", sameMs, nil),
        ])
        XCTAssertEqual(
            Set(result.grouped["2026-01-01"]?.map({ $0.id }) ?? []),
            ["bad", "empty", "nil"])

        // 闰日跨时区：2024-02-29 15:30 UTC 上海已 23:30（2月29日），
        // 2024-02-29 16:30 UTC 上海 3月1日 00:30、纽约仍 2月29日 11:30。
        result = BearyEntrySyncStore.groupByDay([
            entry("leap-sh", 1709220600000, "Asia/Shanghai"),
            entry("mar-sh", 1709224200000, "Asia/Shanghai"),
            entry("leap-ny", 1709224200000, "America/New_York"),
        ])
        XCTAssertEqual(result.grouped["2024-02-29"]?.compactMap({ $0.id }).sorted(),
                       ["leap-ny", "leap-sh"])
        XCTAssertEqual(result.grouped["2024-03-01"]?.map({ $0.id }), ["mar-sh"])
    }

    // MARK: - 部分归档可读（离线搜索部分态）

    /// 帮手：不经 saveDay 直接写一日文件（绕开标记计数维护，专造
    /// “总数对不上标记”的部分态；编码口径与落盘一致）。
    private func writeDayFileRaw(dayKey: String, entries: [Entry]) {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let data = try! encoder.encode(entries)
        let url = BearyEntrySyncStore.dayFileURL(accountId: testAccountId, dayKey: dayKey)!
        try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! data.writeAtomically(to: url)
    }

    func testWelcomeBackAnchorUsesOnlyUniqueStrictLiveVisibleEntries() throws {
        let old = BearySyncTestHelpers.makeEntry(id: "old-quote", createdAtMs: 1735689600000)
        var locked = BearySyncTestHelpers.makeEntry(id: "locked", createdAtMs: 1735776000000)
        locked.faceLocked = 1
        var archived = BearySyncTestHelpers.makeEntry(id: "vault", createdAtMs: 1735862400000)
        archived.archived = 1
        XCTAssertTrue(BearyEntrySyncStore.commitFullSync(accountId: testAccountId, grouped: [
            "2025-01-01": [old], "2025-01-02": [locked], "2025-01-03": [archived]
        ]))
        let anchor = BearyEntrySyncStore.loadWelcomeBackArchive(accountId: testAccountId)?.latestVisible
        XCTAssertEqual(anchor?.id, old.id)
        XCTAssertEqual(anchor?.isMine, true)
        // Same ID across days is ambiguous even when the ordinary list's
        // deduplicated count still matches its complete marker.
        var duplicate = old
        duplicate.faceLocked = 1
        writeDayFileRaw(dayKey: "2025-01-04", entries: [duplicate])
        XCTAssertNil(BearyEntrySyncStore.loadWelcomeBackArchive(accountId: testAccountId))
    }

    func testWelcomeBackAnchorNeverFallsBackToUnreadableLiveDay() throws {
        let old = BearySyncTestHelpers.makeEntry(id: "old-unlocked", createdAtMs: 1735689600000)
        XCTAssertTrue(BearyEntrySyncStore.commitFullSync(accountId: testAccountId, grouped: ["2025-01-01": [old]]))
        let live = try XCTUnwrap(BearyEntrySyncStore.dayFileURL(accountId: testAccountId, dayKey: "2025-01-01"))
        let backup = try XCTUnwrap(BearyEntrySyncStore.backupDir(accountId: testAccountId))
        try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: true)
        let backupDay = backup.appendingPathComponent("2025-01-01.json")
        if FileManager.default.fileExists(atPath: backupDay.path) { try FileManager.default.removeItem(at: backupDay) }
        try FileManager.default.copyItem(at: live, to: backupDay)
        try Data("not json".utf8).writeAtomically(to: live)
        // General timeline recovery remains unchanged, quote must fail closed.
        XCTAssertEqual(BearyEntrySyncStore.loadAllEntries(accountId: testAccountId)?.first?.id, old.id)
        XCTAssertNil(BearyEntrySyncStore.loadWelcomeBackArchive(accountId: testAccountId))
    }

    func testStrictQuoteSourceNeverUsesNewerDayInsteadOfNewerEdit() throws {
        var visible = BearySyncTestHelpers.makeEntry(id: "ref", createdAtMs: 1735776000000)
        visible.updatedAt = 1000
        visible.content = "synthetic source"
        XCTAssertTrue(BearyEntrySyncStore.commitFullSync(accountId: testAccountId, grouped: ["2025-01-02": [visible]]))
        XCTAssertEqual(BearyEntrySyncStore.strictQuoteSource(accountId: testAccountId, entryId: "ref")?.content,
                       "synthetic source")
        var locked = visible
        locked.createdAt = 1735689600000
        locked.updatedAt = 2000
        locked.faceLocked = 1
        writeDayFileRaw(dayKey: "2025-01-01", entries: [locked])
        XCTAssertNil(BearyEntrySyncStore.strictQuoteSource(accountId: testAccountId, entryId: "ref"))
        locked.updatedAt = 1000
        writeDayFileRaw(dayKey: "2025-01-01", entries: [locked])
        XCTAssertNil(BearyEntrySyncStore.strictQuoteSource(accountId: testAccountId, entryId: "ref"))
    }

    func testStrictQuoteSourceRejectsUnsupportedArchiveVersions() throws {
        var source = BearySyncTestHelpers.makeEntry(id: "ref", createdAtMs: 1735689600000)
        source.content = "synthetic source"
        XCTAssertTrue(BearyEntrySyncStore.commitFullSync(accountId: testAccountId, grouped: ["2025-01-01": [source]]))
        XCTAssertEqual(BearyEntrySyncStore.strictQuoteSource(accountId: testAccountId, entryId: "ref")?.content,
                       "synthetic source")
        let marker = try XCTUnwrap(BearyEntrySyncStore.completionMarkerURL(accountId: testAccountId))
        let markerBytes = try Data(contentsOf: marker)
        var markerObject = try XCTUnwrap(JSONSerialization.jsonObject(with: markerBytes) as? [String: Any])
        markerObject["schemaVersion"] = BearyStoreSchema.currentVersion + 1
        let futureMarker = try JSONSerialization.data(withJSONObject: markerObject)
        try futureMarker.writeAtomically(to: marker)
        XCTAssertNil(BearyEntrySyncStore.strictQuoteSource(accountId: testAccountId, entryId: "ref"))
        XCTAssertEqual(try Data(contentsOf: marker), futureMarker)
        try markerBytes.writeAtomically(to: marker)
        let day = try XCTUnwrap(BearyEntrySyncStore.dayFileURL(accountId: testAccountId, dayKey: "2025-01-01"))
        let future = try XCTUnwrap(BearyStoreSchema.encodeArray([source], encoder: BearyJSON.encoder))
        var dayObject = try XCTUnwrap(JSONSerialization.jsonObject(with: future) as? [String: Any])
        dayObject["schemaVersion"] = BearyStoreSchema.currentVersion + 1
        let futureDay = try JSONSerialization.data(withJSONObject: dayObject)
        try futureDay.writeAtomically(to: day)
        XCTAssertNil(BearyEntrySyncStore.strictQuoteSource(accountId: testAccountId, entryId: "ref"))
        XCTAssertEqual(try Data(contentsOf: day), futureDay)
    }

    func testSeparateNewDiariesWithIdenticalTextAndDateKeepBothIDs() throws {
        let firstID = BearyDraftStore.newClientReq()
        let secondID = BearyDraftStore.newClientReq()
        XCTAssertNotEqual(firstID, secondID)
        let first = BearySyncTestHelpers.makeEntry(id: firstID, createdAtMs: 1735689600000, title: "Same", content: "Same text")
        let second = BearySyncTestHelpers.makeEntry(id: secondID, createdAtMs: 1735689600000, title: "Same", content: "Same text")
        let day = "2025-01-01"
        XCTAssertTrue(BearyEntrySyncStore.commitFullSync(accountId: testAccountId, grouped: [day: [first, second]]))
        let saved = try XCTUnwrap(BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: day))
        XCTAssertEqual(saved.count, 2)
        XCTAssertEqual(Set(saved.compactMap(\.id)), Set([firstID, secondID]))
        var proposed = first
        proposed.content = "Edit only the first entry"
        XCTAssertNil(BearyEntrySyncStore.mergeEditProposal(original: first, proposal: proposed, current: second))
    }

    func testPublicationReceiptRejectsUnsupportedDaySchema() throws {
        let existing = BearySyncTestHelpers.makeEntry(id: "existing", createdAtMs: 1735689600000)
        XCTAssertTrue(BearyEntrySyncStore.commitFullSync(accountId: testAccountId, grouped: ["2025-01-01": [existing]]))
        XCTAssertTrue(BearyEntrySyncStore.localPublicationIdIsUnused(accountId: testAccountId, entryId: "new-id"))
        XCTAssertFalse(BearyEntrySyncStore.localPublicationIdIsUnused(accountId: testAccountId, entryId: "existing"))
        let day = try XCTUnwrap(BearyEntrySyncStore.dayFileURL(accountId: testAccountId, dayKey: "2025-01-01"))
        let bytes = try Data(contentsOf: day)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        object["schemaVersion"] = BearyStoreSchema.currentVersion + 1
        let future = try JSONSerialization.data(withJSONObject: object)
        try future.writeAtomically(to: day)
        XCTAssertFalse(BearyEntrySyncStore.localPublicationIdIsUnused(accountId: testAccountId, entryId: "new-id"))
        XCTAssertNil(BearyEntrySyncStore.strictReceiptEntries(accountId: testAccountId, matching: ["existing"]))
        XCTAssertEqual(try Data(contentsOf: day), future)
    }

    func testStrictQuoteSourceNeverUsesVisibleBackupWhenPrimaryDamaged() throws {
        var source = BearySyncTestHelpers.makeEntry(id: "ref", createdAtMs: 1735689600000)
        source.content = "synthetic source"
        XCTAssertTrue(BearyEntrySyncStore.commitFullSync(accountId: testAccountId, grouped: ["2025-01-01": [source]]))
        let primary = try XCTUnwrap(BearyEntrySyncStore.dayFileURL(accountId: testAccountId, dayKey: "2025-01-01"))
        let backupDir = try XCTUnwrap(BearyEntrySyncStore.backupDir(accountId: testAccountId))
        try FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true)
        let backup = backupDir.appendingPathComponent("2025-01-01.json")
        if FileManager.default.fileExists(atPath: backup.path) { try FileManager.default.removeItem(at: backup) }
        try FileManager.default.copyItem(at: primary, to: backup)
        let corrupt = Data("bad primary".utf8)
        try corrupt.writeAtomically(to: primary)
        XCTAssertNil(BearyEntrySyncStore.strictQuoteSource(accountId: testAccountId, entryId: "ref"))
        XCTAssertEqual(try Data(contentsOf: primary), corrupt)
        XCTAssertEqual(BearyEntrySyncStore.loadReadableEntries(accountId: testAccountId, byIds: ["ref"])?.first?.content,
                       "synthetic source")
    }

    func testMCPReadRejectsCorruptProtectedPrimaryDespiteOrdinaryBackup() throws {
        typealias Proof = BearyEntrySyncStore.MCPResultProof
        let day = "2025-01-01"
        var row = BearySyncTestHelpers.makeEntry(id: "mcp-out", createdAtMs: 1735689600000, content: "synthetic")
        XCTAssertTrue(BearyEntrySyncStore.commitFullSync(accountId: testAccountId, grouped: [day: [row]]))
        let first = try XCTUnwrap(Proof.capture(accountId: testAccountId))
        XCTAssertEqual(try XCTUnwrap(first.entries()).count, 1)
        row.faceLocked = 1
        XCTAssertTrue(BearyEntrySyncStore.commitFullSync(accountId: testAccountId, grouped: [day: [row]]))
        XCTAssertFalse(first.submit { XCTFail("Stale aggregate started"); return true })
        XCTAssertEqual(Proof.capture(accountId: testAccountId)?.entries()?.count, 0)
        let backup = try XCTUnwrap(BearyEntrySyncStore.backupDir(accountId: testAccountId))
        let bytes = try Data(contentsOf: backup.appendingPathComponent(day + ".json"))
        let old = try XCTUnwrap(BearyStoreSchema.decodeArrayForCompleteExport(
            Entry.self, from: bytes, decoder: BearyJSON.decoder))
        XCTAssertEqual(Proof.eligible(old, excluding: []).count, 1)
        let primary = try XCTUnwrap(BearyEntrySyncStore.dayFileURL(accountId: testAccountId, dayKey: day))
        let corrupt = Data("corrupt".utf8)
        try corrupt.writeAtomically(to: primary)
        let retry = try XCTUnwrap(Proof.capture(accountId: testAccountId))
        XCTAssertNil(retry.entries())
        XCTAssertEqual(try Data(contentsOf: primary), corrupt)
    }

    func testMCPResultStartRechecksCountAndBodyOnRetry() throws {
        typealias Proof = BearyEntrySyncStore.MCPResultProof
        let row = BearySyncTestHelpers.makeEntry(id: "ordinary", createdAtMs: 1735689600000)
        var vault = row
        vault.id = "vault"
        vault.archived = 1
        var local = row
        local.id = "device"
        local.deviceOnly = true
        XCTAssertTrue(BearyEntrySyncStore.commitFullSync(accountId: testAccountId,
            grouped: ["2025-01-01": [row, vault, local]]))
        var sends = [Int]()
        func attempt(_ beforeStart: () -> Void, authorized: Bool = true) throws -> Bool {
            let proof = try XCTUnwrap(Proof.capture(accountId: testAccountId))
            let rows = try XCTUnwrap(proof.entries())
            XCTAssertEqual(rows.compactMap { $0.id }, ["ordinary"])
            beforeStart()
            let dispatch: BearyAPI.MCPSubmission = { token, resume in
                proof.submit {
                    guard authorized, token == "fixture" else { return false }
                    resume()
                    return true
                }
            }
            return dispatch("fixture") { sends.append(rows.count) }
        }
        XCTAssertFalse(try attempt({}, authorized: false))
        XCTAssertFalse(try attempt { BearyPeoplePublicationFence.shared.retirePreparedRow() })
        XCTAssertFalse(try attempt { BearyPeoplePublicationFence.shared.retirePreparedRow(ownerChanged: true) })
        XCTAssertTrue(try attempt {})
        XCTAssertFalse(try attempt {
            BearyTombstoneStore.record(.delete, entryId: "ordinary", accountId: testAccountId)
        })
        XCTAssertEqual(sends, [1])
        XCTAssertEqual(Proof.capture(accountId: testAccountId)?.entries()?.count, 0)
    }

    func testOrdinaryExportRequiresStablePhysicalCompletionMarker() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: dir) }
        let markerURL = dir.appendingPathComponent("complete.marker")
        func read(empty: Bool = false, current: () -> Bool = { true }) -> [Entry]? {
            BearyEntrySyncStore.strictOrdinaryExportOwners(in: dir, markerURL: markerURL,
                                                          genuinelyEmpty: { empty }, isCurrent: current)
        }
        XCTAssertEqual(read(empty: true)?.count, 0)
        XCTAssertNil(read(empty: false))
        let row = BearySyncTestHelpers.makeEntry(id: "marker-owner", createdAtMs: 1735689600000)
        try JSONEncoder().encode([row]).write(to: dir.appendingPathComponent("2025-01-01.json"))
        XCTAssertNil(read(empty: true))
        let foreign = BearyEntrySyncStore.EntrySyncCompletion(accountId: 42, entryCount: 1, syncedAtMs: 1735689600000)
        try JSONEncoder().encode(foreign).write(to: markerURL, options: .atomic)
        XCTAssertNil(read(empty: true))
        let local = BearyEntrySyncStore.EntrySyncCompletion(accountId: -1, entryCount: 1, syncedAtMs: 1735689600000)
        let localBytes = try JSONEncoder().encode(local)
        try localBytes.write(to: markerURL, options: .atomic)
        XCTAssertEqual(read()?.compactMap(\.id), ["marker-owner"])
        var checks = 0
        XCTAssertNil(read {
            checks += 1
            if checks == 2 {
                do { try localBytes.write(to: markerURL, options: .atomic) }
                catch { XCTFail("Fixture replacement failed") }
            }
            return true
        })
        XCTAssertGreaterThanOrEqual(checks, 2)
        XCTAssertEqual(read()?.compactMap(\.id), ["marker-owner"])
        XCTAssertNil(read(current: { false }))
        // The real local empty-bucket path uses the same no-marker proof.
        XCTAssertEqual(BearyEntrySyncStore.strictOrdinaryExportOwners(accountId: testAccountId, isCurrent: { true })?.count, 0)
    }

    func testCompleteExportRefusesPartiallyReadableArchive() throws {
        XCTAssertEqual(BearyDiaryBookStore.completeExportEntries(accountId: testAccountId)?.count, 0)
        let first = BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: 1735689600000)
        let second = BearySyncTestHelpers.makeEntry(id: "e2", createdAtMs: 1735776000000)
        XCTAssertTrue(BearyEntrySyncStore.commitFullSync(accountId: testAccountId, grouped: [
            "2025-01-01": [first], "2025-01-02": [second]
        ]))
        XCTAssertEqual(BearyDiaryBookStore.completeExportEntries(accountId: testAccountId)?.compactMap { $0.id }, ["e2", "e1"])
        let markerURL = try XCTUnwrap(BearyEntrySyncStore.completionMarkerURL(accountId: testAccountId))
        let markerBytes = try Data(contentsOf: markerURL)
        var markerObject = try XCTUnwrap(JSONSerialization.jsonObject(with: markerBytes) as? [String: Any])
        markerObject["schemaVersion"] = BearyStoreSchema.currentVersion + 1
        let futureMarker = try JSONSerialization.data(withJSONObject: markerObject)
        try futureMarker.writeAtomically(to: markerURL)
        XCTAssertNil(BearyDiaryBookStore.completeExportEntries(accountId: testAccountId))
        XCTAssertEqual(try Data(contentsOf: markerURL), futureMarker)
        try markerBytes.writeAtomically(to: markerURL)
        let damaged = try XCTUnwrap(BearyEntrySyncStore.dayFileURL(accountId: testAccountId, dayKey: "2025-01-02"))
        try Data("not json".utf8).writeAtomically(to: damaged)
        XCTAssertEqual(BearyDiaryBookStore.localEntries(accountId: testAccountId).compactMap { $0.id }, ["e1"])
        XCTAssertNil(BearyDiaryBookStore.completeExportEntries(accountId: testAccountId))
        writeDayFileRaw(dayKey: "2025-01-02", entries: [second])
        XCTAssertEqual(BearyDiaryBookStore.completeExportEntries(accountId: testAccountId)?.count, 2)
        BearyEntrySyncStore.removeCompletion(accountId: testAccountId)
        XCTAssertNil(BearyDiaryBookStore.completeExportEntries(accountId: testAccountId))
    }

    func testCompleteExportTrashDistinguishesEmptyAndDamaged() throws {
        XCTAssertEqual(BearyTrashSyncStore.completeExportItems(accountId: testAccountId)?.count, 0)
        let item = BearySyncTestHelpers.makeTrashItem(id: "t1", deletedAtMs: 1735689600000)
        XCTAssertTrue(BearyTrashSyncStore.saveAll(accountId: testAccountId, items: [item]))
        XCTAssertEqual(BearyTrashSyncStore.completeExportItems(accountId: testAccountId)?.map { $0.id }, ["t1"])
        let url = try XCTUnwrap(BearyTrashSyncStore.fileURL(accountId: testAccountId))
        try Data("bad json".utf8).writeAtomically(to: url)
        XCTAssertNil(BearyTrashSyncStore.completeExportItems(accountId: testAccountId))
    }

    func testPrivacyCommitRejectsFailedWriteAndUnverifiedReadback() {
        var entry = BearySyncTestHelpers.makeEntry(id: "privacy-commit-fixture", createdAtMs: 1735689600000)
        entry.deviceOnly = true
        entry.images = [String(repeating: "a", count: 64)]
        entry.updatedAt = 1735689600001
        var reads = 0
        XCTAssertFalse(BearyEntrySyncStore.verifyPrivacyCommit(entry, write: { _ in false }, read: {
            reads += 1
            return entry
        }))
        XCTAssertEqual(reads, 0)
        var stale = entry
        stale.deviceOnly = false
        XCTAssertFalse(BearyEntrySyncStore.verifyPrivacyCommit(entry, write: { _ in true }, read: { stale }))
        stale.deviceOnly = true
        stale.images = ["server-key"]
        XCTAssertFalse(BearyEntrySyncStore.verifyPrivacyCommit(entry, write: { _ in true }, read: { stale }))
        XCTAssertFalse(BearyEntrySyncStore.verifyPrivacyCommit(entry, write: { _ in true }, read: { nil }))
        XCTAssertTrue(BearyEntrySyncStore.verifyPrivacyCommit(entry, write: { _ in true }, read: { entry }))
        XCTAssertTrue(BearyEntrySyncStore.commitPrivacyEntry(accountId: testAccountId, proposal: entry))
        XCTAssertTrue(BearyEntrySyncStore.loadEntries(accountId: testAccountId, byIds: ["privacy-commit-fixture"])?.first?.isDeviceOnly == true)
    }

    func testLoadReadableEntriesSkipsUnrecoverableDay() {
        // 两日全量提交（标记总数 2）；随后把其中一日活盘文件写坏
        // （本支是全新账号、无 .bak 可回落，该日不可恢复）。
        XCTAssertTrue(BearyEntrySyncStore.commitFullSync(accountId: testAccountId, grouped: [
            "2025-01-01": [BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: 1735689600000)],
            "2025-01-02": [BearySyncTestHelpers.makeEntry(id: "e2", createdAtMs: 1735776000000)],
        ]))
        XCTAssertTrue(BearyEntrySyncStore.isArchiveComplete(accountId: testAccountId))
        let badURL = BearyEntrySyncStore.dayFileURL(accountId: testAccountId, dayKey: "2025-01-02")!
        try! Data("not json".utf8).writeAtomically(to: badURL)
        // 全量读盘整体 nil（任一日不可恢复即不认）；部分读盘只返回可读日。
        XCTAssertNil(BearyEntrySyncStore.loadAllEntries(accountId: testAccountId))
        XCTAssertEqual(BearyEntrySyncStore.loadReadableEntries(accountId: testAccountId)?.map({ $0.id }), ["e1"])
        // 按 id 取回（部分态）：坏日里的 id 取不到，好日里的能取到，不判 nil。
        XCTAssertEqual(BearyEntrySyncStore.loadReadableEntries(accountId: testAccountId, byIds: ["e1", "e2"])?.map({ $0.id }), ["e1"])
        // 对照：严格取回任一日坏即整体 nil。
        XCTAssertNil(BearyEntrySyncStore.loadEntries(accountId: testAccountId, byIds: ["e1", "e2"]))
    }

    func testLoadReadableEntriesIgnoresCountMismatch() {
        // 一日全量提交（标记总数 1）；再直接落第二日（不维护标记计数），
        // 标记总数对不上实际篇数。
        XCTAssertTrue(BearyEntrySyncStore.commitFullSync(accountId: testAccountId, grouped: [
            "2025-01-01": [BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: 1735689600000)],
        ]))
        writeDayFileRaw(dayKey: "2025-01-02", entries: [BearySyncTestHelpers.makeEntry(id: "e2", createdAtMs: 1735776000000)])
        // 全量读盘整体 nil（总数对不上）；部分读盘返回全部可读日，不判 nil。
        XCTAssertNil(BearyEntrySyncStore.loadAllEntries(accountId: testAccountId))
        XCTAssertEqual(BearyEntrySyncStore.loadReadableEntries(accountId: testAccountId)?.map({ $0.id }), ["e2", "e1"])
    }

    func testLoadReadableEntriesNilWithoutMarker() {
        // 只有落盘日、无完整性标记：不认部分态（fail-closed），调用方走服务端。
        writeDayFileRaw(dayKey: "2025-01-01", entries: [BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: 1735689600000)])
        BearyEntrySyncStore.removeCompletion(accountId: testAccountId)
        XCTAssertFalse(BearyEntrySyncStore.isArchiveComplete(accountId: testAccountId))
        XCTAssertNil(BearyEntrySyncStore.loadAllEntries(accountId: testAccountId))
        XCTAssertNil(BearyEntrySyncStore.loadReadableEntries(accountId: testAccountId))
        // 只读投影显式 opt-in（搜索/修复重建）：无标记仍读本账号目录
        // 可读日，调用方按部分归档呈现；默认口径不变（上一行）。
        XCTAssertEqual(BearyEntrySyncStore.loadReadableEntries(accountId: testAccountId, requireCompletionMarker: false)?.map({ $0.id }), ["e1"])
    }

    func testLocalBucketSaveDayHealsCompletionMarker() {
        // 游客/本地桶（-1）没有同步轮次写标记：saveDay 后标记自愈，
        // loadAllEntries 能读回（否则合集/记忆/搜索恒空）。
        let localId = BearyEntrySyncStore.localBucketAccountId
        BearySyncTestHelpers.purgeSyncStores(accountId: localId)
        defer { BearySyncTestHelpers.purgeSyncStores(accountId: localId) }
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: localId, dayKey: "2025-01-01", entries: [BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: 1735689600000)]))
        XCTAssertTrue(BearyEntrySyncStore.isArchiveComplete(accountId: localId))
        XCTAssertEqual(BearyEntrySyncStore.loadAllEntries(accountId: localId)?.map({ $0.id }), ["e1"])
        // 再写另一日：标记全量重扫对齐，总数跟上。
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: localId, dayKey: "2025-01-02", entries: [BearySyncTestHelpers.makeEntry(id: "e2", createdAtMs: 1735776000000)]))
        XCTAssertEqual(BearyEntrySyncStore.loadCompletion(accountId: localId)?.entryCount, 2)
        XCTAssertEqual(BearyEntrySyncStore.loadAllEntries(accountId: localId)?.map({ $0.id }), ["e2", "e1"])
    }

    func testLocalBucketHealCountsPreexistingDays() {
        // 存量游客数据：日文件已在盘上但无标记（旧版写进去的），
        // 下一次任意 saveDay 自愈时总数含存量，不只算新写的那日。
        let localId = BearyEntrySyncStore.localBucketAccountId
        BearySyncTestHelpers.purgeSyncStores(accountId: localId)
        defer { BearySyncTestHelpers.purgeSyncStores(accountId: localId) }
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: localId, dayKey: "2025-01-01", entries: [BearySyncTestHelpers.makeEntry(id: "old", createdAtMs: 1735689600000)]))
        BearyEntrySyncStore.removeCompletion(accountId: localId)
        XCTAssertNil(BearyEntrySyncStore.loadAllEntries(accountId: localId))
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: localId, dayKey: "2025-01-02", entries: [BearySyncTestHelpers.makeEntry(id: "new", createdAtMs: 1735776000000)]))
        XCTAssertEqual(BearyEntrySyncStore.loadCompletion(accountId: localId)?.entryCount, 2)
        XCTAssertEqual(BearyEntrySyncStore.loadAllEntries(accountId: localId)?.map({ $0.id }), ["new", "old"])
    }

    func testLocalBucketHealRefusesWhenDayUnreadable() {
        // 本地桶有坏日文件时不建标记（fail-closed），不把坏盘误认完整。
        let localId = BearyEntrySyncStore.localBucketAccountId
        BearySyncTestHelpers.purgeSyncStores(accountId: localId)
        defer { BearySyncTestHelpers.purgeSyncStores(accountId: localId) }
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: localId, dayKey: "2025-01-01", entries: [BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: 1735689600000)]))
        BearyEntrySyncStore.removeCompletion(accountId: localId)
        let badURL = BearyEntrySyncStore.dayFileURL(accountId: localId, dayKey: "2025-01-02")!
        try! FileManager.default.createDirectory(at: badURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! Data("not json".utf8).writeAtomically(to: badURL)
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: localId, dayKey: "2025-01-03", entries: [BearySyncTestHelpers.makeEntry(id: "e3", createdAtMs: 1735862400000)]))
        XCTAssertFalse(BearyEntrySyncStore.isArchiveComplete(accountId: localId))
        XCTAssertNil(BearyEntrySyncStore.loadAllEntries(accountId: localId))
    }

    func testLoadReadableEntriesNilWhenNoDayReadable() {
        // 归档损坏：唯一一日不可恢复——部分读盘同样 nil，维持 fail-closed。
        XCTAssertTrue(BearyEntrySyncStore.commitFullSync(accountId: testAccountId, grouped: [
            "2025-01-01": [BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: 1735689600000)],
        ]))
        let badURL = BearyEntrySyncStore.dayFileURL(accountId: testAccountId, dayKey: "2025-01-01")!
        try! Data("not json".utf8).writeAtomically(to: badURL)
        XCTAssertNil(BearyEntrySyncStore.loadAllEntries(accountId: testAccountId))
        XCTAssertNil(BearyEntrySyncStore.loadReadableEntries(accountId: testAccountId))
    }

    // MARK: - 回收站整桶写盘

    func testTrashSaveAllRoundTripReturnsTrue() {
        let item = BearySyncTestHelpers.makeTrashItem(id: "t1", deletedAtMs: 1735689600000)
        XCTAssertTrue(BearyTrashSyncStore.saveAll(accountId: testAccountId, items: [item]))
        XCTAssertEqual(BearyTrashSyncStore.loadAll(accountId: testAccountId)?.first?.id, "t1")
    }

    func testTrashSaveAllFailsWhenAccountDirectoryBlocked() {
        let dir = BearyTrashSyncStore.accountDir(accountId: testAccountId)!
        XCTAssertTrue(FileManager.default.createFile(atPath: dir.path, contents: Data("x".utf8)))
        XCTAssertFalse(BearyTrashSyncStore.saveAll(accountId: testAccountId, items: [BearySyncTestHelpers.makeTrashItem(id: "t1", deletedAtMs: 1735689600000)]))
        XCTAssertNil(BearyTrashSyncStore.loadAll(accountId: testAccountId))
    }

    // MARK: - 发布后补拉待办（第三批体验检查第 1 项）

    func testPendingPublishRefetchAddLoadRemoveRoundTrip() {
        XCTAssertEqual(BearyEntrySyncStore.loadPendingPublishRefetch(accountId: testAccountId).count, 0)
        XCTAssertTrue(BearyEntrySyncStore.addPendingPublishRefetch(accountId: testAccountId, entryId: "e1", dayKey: "2026-11-17"))
        XCTAssertTrue(BearyEntrySyncStore.addPendingPublishRefetch(accountId: testAccountId, entryId: "e2", dayKey: "2026-11-17"))
        // 同 id 重复入队不重复记。
        XCTAssertTrue(BearyEntrySyncStore.addPendingPublishRefetch(accountId: testAccountId, entryId: "e1", dayKey: "2026-11-17"))
        let loaded = BearyEntrySyncStore.loadPendingPublishRefetch(accountId: testAccountId)
        XCTAssertEqual(loaded.map({ $0.entryId }), ["e1", "e2"])
        XCTAssertEqual(loaded.first?.dayKey, "2026-11-17")
        XCTAssertEqual(loaded.first?.attempts, 0)
        // 摘队只摘指定 id，不在队里的 id 也返回 true。
        XCTAssertTrue(BearyEntrySyncStore.removePendingPublishRefetch(accountId: testAccountId, entryId: "e1"))
        XCTAssertTrue(BearyEntrySyncStore.removePendingPublishRefetch(accountId: testAccountId, entryId: "missing"))
        XCTAssertEqual(BearyEntrySyncStore.loadPendingPublishRefetch(accountId: testAccountId).map({ $0.entryId }), ["e2"])
        // 清空即无待办。
        XCTAssertTrue(BearyEntrySyncStore.savePendingPublishRefetch(accountId: testAccountId, items: []))
        XCTAssertEqual(BearyEntrySyncStore.loadPendingPublishRefetch(accountId: testAccountId).count, 0)
    }

    func testPendingPublishRefetchCorruptFileReadsAsEmpty() {
        // 待办文件损坏按无待办处理（下次全量同步仍会拉回，不拦同步）。
        XCTAssertTrue(BearyEntrySyncStore.addPendingPublishRefetch(accountId: testAccountId, entryId: "e1", dayKey: "2026-11-17"))
        let dir = BearyEntrySyncStore.accountDir(accountId: testAccountId)!
        let url = dir.appendingPathComponent("beary_publish_refetch.json")
        XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: Data("not-json".utf8)))
        XCTAssertEqual(BearyEntrySyncStore.loadPendingPublishRefetch(accountId: testAccountId).count, 0)
    }

    // MARK: - 片5：本地桶并入与本地独有篇保护

    private var localBucketId: Int { BearyEntrySyncStore.localBucketAccountId }

    /// 清 -1 桶与两边 sidecar（books／语音／附件／冲突快照），
    /// 并入测试前后各调一次，不碰真实账号数据（测试环境沙箱）。
    private func purgeLocalBucketAndSidecars() {
        BearyEntrySyncStore.purgeAccount(accountId: localBucketId)
        BearyDiaryBookStore.clearLocalBucketSource()
        BearyDiaryAttachmentStore.clearLocalBucketSource()
        BearySyncConflictSnapshotStore.purgeAccount(accountId: testAccountId)
        BearySyncConflictSnapshotStore.purgeAccount(accountId: localBucketId)
        BearyTrashSyncStore.purgeAccount(accountId: testAccountId)
        BearyTrashSyncStore.purgeAccount(accountId: localBucketId)
        // The shared -1 bookmark store restores absent primaries from
        // last-good. Clearing only primary keys leaks a prior test's LWW
        // tombstones into this fixture. Use the real complete reset.
        XCTAssertTrue(BearyBookmarkSyncStore.clearLocalBookmarkTables())
        for accountId in [testAccountId, localBucketId] {
            if let url = BearyDiaryTemplateStore.fileURL(accountId: accountId) {
                try? FileManager.default.removeItem(at: url)
            }
        }
        if let base = BearyEntrySyncStore.accountDir(accountId: localBucketId)?.deletingLastPathComponent(),
           let names = try? FileManager.default.contentsOfDirectory(atPath: base.path) {
            for name in names where name.hasPrefix("beary_edit_checkpoint_") {
                try? FileManager.default.removeItem(at: base.appendingPathComponent(name))
            }
        }
        if let url = BearyDiaryBookStore.fileURL(accountId: testAccountId) {
            try? FileManager.default.removeItem(at: url)
        }
        if let dir = BearyDiaryBookStore.coverImageDirectory(accountId: testAccountId) {
            try? FileManager.default.removeItem(at: dir)
        }
        if let base = BearyEntrySyncStore.accountDir(accountId: localBucketId)?.deletingLastPathComponent() {
            for name in ["beary_voice_\(localBucketId)", "beary_voice_\(testAccountId)",
                         "beary_draft_attachments_\(localBucketId)", "beary_draft_attachments_\(testAccountId)",
                         "beary_entry_attachments_\(testAccountId)"] {
                try? FileManager.default.removeItem(at: base.appendingPathComponent(name))
            }
        }
    }

    private func guestEntry(id: String, createdAtMs: Int, updatedAtMs: Int? = nil, content: String? = nil) -> Entry {
        var entry = BearySyncTestHelpers.makeEntry(id: id, createdAtMs: createdAtMs, updatedAtMs: updatedAtMs, content: content)
        entry.authorId = localBucketId
        entry.isMine = true
        return entry
    }

    // MARK: - 单桶迁移（2026-12-15）

    private func writeLegacyDay(dayKey: String, entries: [Entry], accountId: Int? = nil) {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let data = try! encoder.encode(entries)
        let dir = BearyEntrySyncStore.legacyAccountDir(accountId: accountId ?? testAccountId)!
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try! data.writeAtomically(to: dir.appendingPathComponent("\(dayKey).json"))
    }

    private func purgeLegacyBucket() {
        if let dir = BearyEntrySyncStore.legacyAccountDir(accountId: testAccountId) {
            try? FileManager.default.removeItem(at: dir)
        }
        if let dir = BearyEntrySyncStore.legacyBackupDir(accountId: testAccountId) {
            try? FileManager.default.removeItem(at: dir)
        }
        if let base = BearyEntrySyncStore.accountDir(accountId: localBucketId)?.deletingLastPathComponent(),
           let names = try? FileManager.default.contentsOfDirectory(atPath: base.path) {
            for name in names where name.hasPrefix("beary_single_bucket_legacy_backup_\(testAccountId)_") {
                try? FileManager.default.removeItem(at: base.appendingPathComponent(name))
            }
        }
    }

    func testSingleBucketMigrationMergesLegacyEntriesAndRetainsSource() {
        purgeLocalBucketAndSidecars()
        purgeLegacyBucket()
        defer { purgeLocalBucketAndSidecars(); purgeLegacyBucket() }
        var deviceOnly = guestEntry(id: "g-device", createdAtMs: 1735689600000)
        deviceOnly.deviceOnly = true
        var vaulted = guestEntry(id: "g-vault", createdAtMs: 1735776000000)
        vaulted.archived = 1
        vaulted.faceLocked = 1
        let sample = guestEntry(id: "sample-1", createdAtMs: 1735689600000)
        writeLegacyDay(dayKey: "2025-01-01", entries: [deviceOnly, sample])
        writeLegacyDay(dayKey: "2025-01-02", entries: [vaulted])

        let outcome = BearyEntrySyncStore.mergeLegacyBucket(from: testAccountId)
        XCTAssertTrue(outcome.fullySucceeded)
        XCTAssertEqual(outcome.mergedEntryCount, 2)
        let day1 = BearyEntrySyncStore.loadDay(accountId: localBucketId, dayKey: "2025-01-01") ?? []
        XCTAssertEqual(day1.map({ $0.id }), ["g-device"])
        XCTAssertEqual(day1.first?.deviceOnly, true)
        XCTAssertEqual(day1.first?.localOrigin, true)
        let day2 = BearyEntrySyncStore.loadDay(accountId: localBucketId, dayKey: "2025-01-02") ?? []
        XCTAssertEqual(day2.first?.archived, 1)
        XCTAssertEqual(day2.first?.faceLocked, 1)
        // 源不删（留存改名由 migrateLegacyBucketsToSingleBucket 做），
        // 重复并入幂等不重复。
        let again = BearyEntrySyncStore.mergeLegacyBucket(from: testAccountId)
        XCTAssertTrue(again.fullySucceeded)
        XCTAssertEqual(BearyEntrySyncStore.loadDay(accountId: localBucketId, dayKey: "2025-01-01")?.count, 1)
    }

    func testHistoricalMediaCollisionAbortsBeforePublishingDiary() throws {
        purgeLocalBucketAndSidecars()
        purgeLegacyBucket()
        defer { purgeLocalBucketAndSidecars(); purgeLegacyBucket() }
        let base = try XCTUnwrap(BearyPaths.appSupport)
        let sourceRoot = base.appendingPathComponent("beary_own_media_\(testAccountId)", isDirectory: true)
        let targetRoot = base.appendingPathComponent("beary_own_media_\(localBucketId)", isDirectory: true)
        let name = "synthetic-migration-conflict-" + UUID().uuidString
        let source = sourceRoot.appendingPathComponent(name)
        let target = targetRoot.appendingPathComponent(name)
        for dir in [sourceRoot, targetRoot] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        defer {
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: target)
        }
        try Data([1]).write(to: source)
        try Data([2]).write(to: target)
        writeLegacyDay(dayKey: "2025-01-01", entries: [guestEntry(id: "media-collision", createdAtMs: 1735689600000)])
        let result = BearyEntrySyncStore.mergeLegacyBucket(from: testAccountId)
        XCTAssertFalse(result.fullySucceeded)
        XCTAssertTrue(result.sidecarsFailed)
        XCTAssertEqual(result.mergedEntryCount, 0)
        XCTAssertTrue((BearyEntrySyncStore.loadDay(accountId: localBucketId, dayKey: "2025-01-01") ?? []).isEmpty)
        XCTAssertEqual(try Data(contentsOf: source), Data([1]))
        XCTAssertEqual(try Data(contentsOf: target), Data([2]))
    }

    func testSingleBucketMigrationConflictNewerLegacyWinsWithSnapshot() {
        purgeLocalBucketAndSidecars()
        purgeLegacyBucket()
        defer { purgeLocalBucketAndSidecars(); purgeLegacyBucket() }
        var existing = BearySyncTestHelpers.makeEntry(id: "c1", createdAtMs: 1735689600000, updatedAtMs: 1735689600000, content: "old local")
        existing.localOrigin = true
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: localBucketId, dayKey: "2025-01-01", entries: [existing]))
        let incoming = guestEntry(id: "c1", createdAtMs: 1735689600000, updatedAtMs: 1735776000000, content: "new legacy")
        writeLegacyDay(dayKey: "2025-01-01", entries: [incoming])

        let outcome = BearyEntrySyncStore.mergeLegacyBucket(from: testAccountId)
        XCTAssertTrue(outcome.fullySucceeded)
        XCTAssertEqual(BearyEntrySyncStore.loadDay(accountId: localBucketId, dayKey: "2025-01-01")?.first?.content, "new legacy")
        let snapshots = BearySyncConflictSnapshotStore.loadConflictSnapshots(accountId: localBucketId, entryId: "c1")
        XCTAssertEqual(snapshots.first?.content, "old local")
    }

    func testSingleBucketMigrationWinnerLandsInOwnDayBucket() {
        purgeLocalBucketAndSidecars()
        purgeLegacyBucket()
        defer { purgeLocalBucketAndSidecars(); purgeLegacyBucket() }
        var existing = BearySyncTestHelpers.makeEntry(id: "c2", createdAtMs: 1735689600000, updatedAtMs: 1735689600000, content: "old local")
        existing.localOrigin = true
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: localBucketId, dayKey: "2025-01-01", entries: [existing]))
        // 胜者改过日期：createdAt 在 1 月 2 日，须落 1 月 2 日桶。
        let incoming = guestEntry(id: "c2", createdAtMs: 1735776000000, updatedAtMs: 1735862400000, content: "new legacy")
        writeLegacyDay(dayKey: "2025-01-02", entries: [incoming])

        let outcome = BearyEntrySyncStore.mergeLegacyBucket(from: testAccountId)
        XCTAssertTrue(outcome.fullySucceeded)
        XCTAssertTrue((BearyEntrySyncStore.loadDay(accountId: localBucketId, dayKey: "2025-01-01") ?? []).isEmpty)
        XCTAssertEqual(BearyEntrySyncStore.loadDay(accountId: localBucketId, dayKey: "2025-01-02")?.first?.content, "new legacy")
    }

    func testSingleBucketMigrationVoiceSameNameDifferentBytesKept() {
        purgeLocalBucketAndSidecars()
        purgeLegacyBucket()
        defer { purgeLocalBucketAndSidecars(); purgeLegacyBucket() }
        let base = BearyPaths.appSupport!
        let targetVoice = base.appendingPathComponent("beary_voice_-1", isDirectory: true)
        let sourceVoice = base.appendingPathComponent("beary_voice_\(testAccountId)", isDirectory: true)
        try! FileManager.default.createDirectory(at: targetVoice, withIntermediateDirectories: true)
        try! FileManager.default.createDirectory(at: sourceVoice, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sourceVoice) }
        XCTAssertTrue(FileManager.default.createFile(
            atPath: targetVoice.appendingPathComponent("v9.m4a").path, contents: Data("target".utf8)))
        XCTAssertTrue(FileManager.default.createFile(
            atPath: sourceVoice.appendingPathComponent("v9.m4a").path, contents: Data("source".utf8)))
        writeLegacyDay(dayKey: "2025-01-01", entries: [guestEntry(id: "v9", createdAtMs: 1735689600000)])

        let outcome = BearyEntrySyncStore.mergeLegacyBucket(from: testAccountId)
        XCTAssertTrue(outcome.fullySucceeded)
        // 原名保留目标份，源份另存 legacy 副本，不静默丢弃；重试不增生。
        XCTAssertEqual(try? Data(contentsOf: targetVoice.appendingPathComponent("v9.m4a")), Data("target".utf8))
        let alt = targetVoice.appendingPathComponent("v9-legacy-\(testAccountId).m4a")
        XCTAssertEqual(try? Data(contentsOf: alt), Data("source".utf8))
        let again = BearyEntrySyncStore.mergeLegacyBucket(from: testAccountId)
        XCTAssertTrue(again.fullySucceeded)
    }

    func testSingleBucketMigrationArchivedLoserSkipsSnapshot() {
        purgeLocalBucketAndSidecars()
        purgeLegacyBucket()
        defer { purgeLocalBucketAndSidecars(); purgeLegacyBucket() }
        let existing = BearySyncTestHelpers.makeEntry(id: "c3", createdAtMs: 1735689600000, updatedAtMs: 1735776000000, content: "newer")
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: localBucketId, dayKey: "2025-01-01", entries: [existing]))
        var incoming = guestEntry(id: "c3", createdAtMs: 1735689600000, updatedAtMs: 1735689600000, content: "vault older")
        incoming.archived = 1
        writeLegacyDay(dayKey: "2025-01-01", entries: [incoming])

        let outcome = BearyEntrySyncStore.mergeLegacyBucket(from: testAccountId)
        XCTAssertTrue(outcome.fullySucceeded)
        XCTAssertTrue(BearySyncConflictSnapshotStore.loadConflictSnapshots(accountId: localBucketId, entryId: "c3").isEmpty)
        // 暗格标记取或：胜者也带暗格，不泄漏。
        XCTAssertEqual(BearyEntrySyncStore.loadDay(accountId: localBucketId, dayKey: "2025-01-01")?.first?.archived, 1)
    }

    func testSingleBucketMigrationBadDayRetainedOthersMerge() {
        purgeLocalBucketAndSidecars()
        purgeLegacyBucket()
        defer { purgeLocalBucketAndSidecars(); purgeLegacyBucket() }
        writeLegacyDay(dayKey: "2025-01-01", entries: [guestEntry(id: "g1", createdAtMs: 1735689600000)])
        let sourceDir = BearyEntrySyncStore.legacyAccountDir(accountId: testAccountId)!
        XCTAssertTrue(FileManager.default.createFile(
            atPath: sourceDir.appendingPathComponent("2025-01-02.json").path, contents: Data("not-json".utf8)))

        let outcome = BearyEntrySyncStore.mergeLegacyBucket(from: testAccountId)
        XCTAssertFalse(outcome.fullySucceeded)
        XCTAssertEqual(outcome.failedDayKeys, ["2025-01-02"])
        XCTAssertEqual(BearyEntrySyncStore.loadDay(accountId: localBucketId, dayKey: "2025-01-01")?.first?.id, "g1")
        // 源保留重试：修好坏日后并完。
        writeLegacyDay(dayKey: "2025-01-02", entries: [guestEntry(id: "g2", createdAtMs: 1735776000000)])
        let retry = BearyEntrySyncStore.mergeLegacyBucket(from: testAccountId)
        XCTAssertTrue(retry.fullySucceeded)
        XCTAssertEqual(BearyEntrySyncStore.loadDay(accountId: localBucketId, dayKey: "2025-01-02")?.first?.id, "g2")
    }

    func testBookmarkFixtureResetCannotRestorePriorTestsTombstones() {
        purgeLocalBucketAndSidecars()
        defer { purgeLocalBucketAndSidecars() }
        let id = "fixture-reset-" + UUID().uuidString
        let liveKey = BearyBookmarkSyncStore.key(accountId: localBucketId)
        let removedKey = BearyBookmarkSyncStore.removedKey(accountId: localBucketId)
        XCTAssertEqual(BearyBookmarkSyncStore.setBookmarked(entryId: id, accountId: testAccountId, bookmarked: true), .changed(true))
        XCTAssertEqual(BearyBookmarkSyncStore.setBookmarked(entryId: id, accountId: testAccountId, bookmarked: false), .changed(false))
        let oldAdmission = BearyBookmarkSyncStore.remoteAdmission()
        let defaults = UserDefaults.standard
        let backupKey = BearyAuxStoreGuard.lastGoodKey(forKey: removedKey)
        XCTAssertNotNil((defaults.object(forKey: backupKey) as? [String: Int])?[id])
        // Reproduce the old fixture bug: deleting only the primary cannot
        // mean a true empty table when a tombstone backup still exists.
        defaults.removeObject(forKey: removedKey)
        XCTAssertNotNil(BearyBookmarkSyncStore.removedTable(accountId: localBucketId)[id])
        let evidenceKey = liveKey + ".corrupt-fixture-\(UUID().uuidString)"
        defaults.set("synthetic quarantine evidence", forKey: evidenceKey)
        purgeLocalBucketAndSidecars()
        XCTAssertNil(defaults.object(forKey: liveKey))
        XCTAssertNil(defaults.object(forKey: removedKey))
        XCTAssertNil(defaults.object(forKey: BearyAuxStoreGuard.lastGoodKey(forKey: liveKey)))
        XCTAssertNil(defaults.object(forKey: backupKey))
        XCTAssertNil(defaults.object(forKey: evidenceKey))
        XCTAssertEqual(BearyBookmarkSyncStore.completeExportRecords(accountId: localBucketId), [])
        XCTAssertEqual(BearyBookmarkSyncStore.mergeRemote([
            BearyBookmarkSyncRecord(entryId: id, bookmarkedAt: 1, deleted: 0)
        ], accountId: testAccountId, admission: oldAdmission), .stale)
        XCTAssertEqual(BearyBookmarkSyncStore.completeExportRecords(accountId: localBucketId), [])
    }

    func testSingleBucketMigrationBookmarksAndTrashUnion() {
        purgeLocalBucketAndSidecars()
        purgeLegacyBucket()
        defer { purgeLocalBucketAndSidecars(); purgeLegacyBucket() }
        UserDefaults.standard.set(["keep": 100, "clash": 100],
            forKey: BearyBookmarkSyncStore.key(accountId: localBucketId))
        UserDefaults.standard.set(["keep": 100, "clash": 200, "legacy-only": 300],
            forKey: "beary.v2.bookmarks.\(testAccountId)")
        UserDefaults.standard.set(["removed-legacy": 400],
            forKey: "beary.v2.bookmarks.removed.\(testAccountId)")
        defer {
            UserDefaults.standard.removeObject(forKey: "beary.v2.bookmarks.\(testAccountId)")
            UserDefaults.standard.removeObject(forKey: "beary.v2.bookmarks.removed.\(testAccountId)")
        }
        let outcome = BearyEntrySyncStore.mergeLegacyBucket(from: testAccountId)
        XCTAssertTrue(outcome.fullySucceeded)
        XCTAssertEqual(BearyBookmarkSyncStore.bookmarks(accountId: localBucketId),
                       ["keep": 100, "clash": 200, "legacy-only": 300])
        XCTAssertEqual(BearyBookmarkSyncStore.removedTable(accountId: localBucketId),
                       ["removed-legacy": 400])
    }

    func testMCPSnapshotReceiptDecoderRejectsUnownedAndPreservesClearRetention() throws {
        let id = "fixture-entry"
        let now = 4_000_000_000
        let pending = BearyEntrySnapshot(id: 7, entryId: id, content: "old fixture", createdAt: now, starred: 0)
        let local = BearyEntrySnapshot(id: -8, entryId: id, content: "new fixture", createdAt: now, starred: 0)
        let stale = BearyEntrySnapshot(id: -9, entryId: id, content: "expired fixture", createdAt: 1, starred: 0)
        var record = BearySnapshotCache.Record(savedAt: 1, snapshots: [pending, local, stale], pendingClear: true)
        let encoder = JSONEncoder()
        XCTAssertEqual(BearySnapshotCache.verifiedMCPRecord(try encoder.encode(record), entryId: id, nowMs: now), [local])
        record.snapshots[0].entryId = "foreign-entry"
        XCTAssertNil(BearySnapshotCache.verifiedMCPRecord(try encoder.encode(record), entryId: id, nowMs: now))
        record.snapshots[0].entryId = nil
        XCTAssertNil(BearySnapshotCache.verifiedMCPRecord(try encoder.encode(record), entryId: id, nowMs: now))
        XCTAssertNil(BearySnapshotCache.verifiedMCPRecord(try encoder.encode(record), entryId: "alias/entry", nowMs: now))
        XCTAssertNil(BearySnapshotCache.verifiedMCPRecord(Data("bad fixture".utf8), entryId: id, nowMs: now))
    }

    func testActiveConflictPrivacyIsSymmetric() {
        let plain = guestEntry(id: "privacy", createdAtMs: 1)
        for bits in 0..<8 {
            var row = plain
            row.faceLocked = bits & 1
            row.archived = (bits >> 1) & 1
            row.deviceOnly = (bits & 4) != 0
            row.localOrigin = true
            XCTAssertEqual(BearySyncConflictSnapshotStore.allowsDiarySnapshot(row, plain), bits == 0)
            XCTAssertEqual(BearySyncConflictSnapshotStore.allowsDiarySnapshot(plain, row), bits == 0)
        }
    }

    func testConflictDeleteRequiresCompleteReadAndPreservesOtherRows() throws {
        typealias Store = BearySyncConflictSnapshotStore
        let id = "delete-" + UUID().uuidString
        let dir = try XCTUnwrap(Store.legacyDirectoryURL(accountId: localBucketId))
        let url = dir.appendingPathComponent(id + ".json")
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: url) }
        let row = BearyEntrySnapshot(id: nil, entryId: id, content: "one", title: nil, createdAt: 10, starred: 0)
        func remove() -> Bool { Store.deleteConflictSnapshot(accountId: localBucketId, snapshot: row) }
        XCTAssertTrue(remove())
        var other = row
        other.title = UUID().uuidString
        let valid = try XCTUnwrap(BearyStoreSchema.encodeArray([row, other], encoder: BearyJSON.encoder))
        let invalid = [
            Data("{".utf8),
            Data(("[{\"entry_id\":\"" + id + "\",\"content\":\"one\",\"created_at\":10},42]").utf8),
            Data("[{\"entry_id\":\"foreign\"}]".utf8),
            Data("{\"schemaVersion\":999999,\"items\":[]}".utf8),
            try XCTUnwrap(BearyStoreSchema.encodeArray([row, row], encoder: BearyJSON.encoder))
        ]
        for data in invalid {
            try data.write(to: url)
            XCTAssertFalse(remove())
            XCTAssertEqual(try Data(contentsOf: url), data)
        }
        try valid.write(to: url)
        XCTAssertTrue(remove())
        XCTAssertEqual(Store.loadConflictSnapshots(accountId: localBucketId, entryId: id), [other])
        let remaining = try Data(contentsOf: url)
        XCTAssertTrue(remove())
        XCTAssertEqual(try Data(contentsOf: url), remaining)
        XCTAssertTrue(Store.deleteConflictSnapshot(accountId: localBucketId, snapshot: other))
        XCTAssertFalse(fm.fileExists(atPath: url.path))
        XCTAssertTrue(remove())
    }

    func testConflictDeleteReadDeniedDoesNotClaimSuccess() throws {
        typealias Store = BearySyncConflictSnapshotStore
        let id = "denied-" + UUID().uuidString
        let dir = try XCTUnwrap(Store.legacyDirectoryURL(accountId: localBucketId))
        let url = dir.appendingPathComponent(id + ".json")
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let row = BearyEntrySnapshot(id: nil, entryId: id, content: "protected", title: nil, createdAt: 1, starred: 0)
        let data = try XCTUnwrap(BearyStoreSchema.encodeArray([row], encoder: BearyJSON.encoder))
        try data.write(to: url)
        defer {
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            try? fm.removeItem(at: url)
        }
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        guard (try? Data(contentsOf: url)) == nil else { throw XCTSkip("Host bypasses read permissions") }
        XCTAssertFalse(Store.deleteConflictSnapshot(accountId: localBucketId, snapshot: row))
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        XCTAssertEqual(try Data(contentsOf: url), data)
    }

    func testConflictSnapshotsLoadAllAndDeleteSingle() {
        // 可见箱读全部（P0-4）：多篇合并倒序、单删只删首条、删空删文件。
        purgeLocalBucketAndSidecars()
        defer { purgeLocalBucketAndSidecars() }
        XCTAssertTrue(BearySyncConflictSnapshotStore.saveConflictSnapshot(
            accountId: testAccountId, entryId: "v1", content: "first", title: nil))
        XCTAssertTrue(BearySyncConflictSnapshotStore.saveConflictSnapshot(
            accountId: testAccountId, entryId: "v2", content: "second", title: "t2"))
        let all = BearySyncConflictSnapshotStore.loadAllConflictSnapshots(accountId: testAccountId)
        XCTAssertEqual(all.count, 2)
        XCTAssertEqual(Set(all.compactMap({ $0.entryId })), ["v1", "v2"])
        // 倒序：createdAt 非递增。
        XCTAssertGreaterThanOrEqual(all[0].createdAt ?? 0, all[1].createdAt ?? 0)
        // 删 v1 那条：只剩 v2，单篇读 v1 为空（文件已删）。
        let v1 = all.first(where: { $0.entryId == "v1" })!
        XCTAssertTrue(BearySyncConflictSnapshotStore.deleteConflictSnapshot(accountId: testAccountId, snapshot: v1))
        XCTAssertEqual(BearySyncConflictSnapshotStore.loadAllConflictSnapshots(accountId: testAccountId).map({ $0.entryId }), ["v2"])
        XCTAssertTrue(BearySyncConflictSnapshotStore.loadConflictSnapshots(accountId: testAccountId, entryId: "v1").isEmpty)
        // 重删同一条幂等成功；删最后一条后全部为空。
        XCTAssertTrue(BearySyncConflictSnapshotStore.deleteConflictSnapshot(accountId: testAccountId, snapshot: v1))
        let v2 = BearySyncConflictSnapshotStore.loadAllConflictSnapshots(accountId: testAccountId)[0]
        XCTAssertTrue(BearySyncConflictSnapshotStore.deleteConflictSnapshot(accountId: testAccountId, snapshot: v2))
        XCTAssertTrue(BearySyncConflictSnapshotStore.loadAllConflictSnapshots(accountId: testAccountId).isEmpty)
    }

    func testLocalOriginSaveDayNilKeepsAndExplicitFalseClears() {
        var entry = BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: 1735689600000)
        entry.localOrigin = true
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: "2025-01-01", entries: [entry]))
        // 本地回写没带标记（nil）：沿用旧盘 true。
        var localRewrite = BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: 1735689600000, content: "edited")
        localRewrite.localOrigin = nil
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: "2025-01-01", entries: [localRewrite]))
        XCTAssertEqual(BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-01")?.first?.localOrigin, true)
        // 服务端拉回（mergeDayPage）且版本更新：显式清除。
        // （同毫秒 tie-break 本地指纹胜时保留本地版与标记待推，
        // 不走清除路——清除合同用严格更新的拉回版验。）
        let pulled = BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: 1735689600000, updatedAtMs: 1735689601000, content: "from server")
        XCTAssertTrue(BearyEntrySyncStore.mergeDayPage(accountId: testAccountId, grouped: ["2025-01-01": [pulled]]))
        XCTAssertEqual(BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-01")?.first?.localOrigin, false)
    }

    func testFingerprintIgnoresVisibilityAndMergeClearsLocalOrigin() {
        // 2026-12-21 真机死锁：本地存量篇 visibility 非空、
        // iCloud 拉回版恒 nil，指纹恒不同使同 updatedAt 的篇
        // 约一半本地胜、localOrigin 永不清、待同步计数不变。
        var local = BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: 1735689600000, updatedAtMs: 2000)
        local.visibility = "private"
        local.isPublic = false
        local.localOrigin = true
        var pulled = BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: 1735689600000, updatedAtMs: 2000)
        pulled.visibility = nil
        pulled.isPublic = nil
        XCTAssertEqual(BearyEntrySyncStore.contentFingerprint(local),
                       BearyEntrySyncStore.contentFingerprint(pulled))
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: "2025-01-01", entries: [local]))
        XCTAssertTrue(BearyEntrySyncStore.mergeDayPage(accountId: testAccountId, grouped: ["2025-01-01": [pulled]]))
        let stored = BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-01")?.first
        XCTAssertEqual(stored?.localOrigin, false)
        XCTAssertEqual(stored?.visibility, "private")
    }

    func testFinalizeAndCleanupKeepLocalOnlyEntriesAndMarkerCountsThem() {
        var localOnly = BearySyncTestHelpers.makeEntry(id: "local1", createdAtMs: 1735689600000)
        localOnly.localOrigin = true
        var deviceOnly = BearySyncTestHelpers.makeEntry(id: "device1", createdAtMs: 1735776000000)
        deviceOnly.deviceOnly = true
        let fetched = BearySyncTestHelpers.makeEntry(id: "s1", createdAtMs: 1735689600000)
        let stale = BearySyncTestHelpers.makeEntry(id: "stale", createdAtMs: 1735776000000)
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: "2025-01-01", entries: [fetched, localOnly]))
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: "2025-01-02", entries: [deviceOnly, stale]))
        // 收尾：见日只拉到 s1，未见日整日不在拉到集合；保留篇不删，
        // 非保留的 stale 照常清掉。
        let preserved: Set<String> = ["local1", "device1"]
        XCTAssertTrue(BearyEntrySyncStore.finalizeDay(
            accountId: testAccountId, dayKey: "2025-01-01", entryIds: ["s1"], preservedIds: preserved))
        XCTAssertTrue(BearyEntrySyncStore.cleanupDaysNotIn(
            accountId: testAccountId, seenDayKeys: ["2025-01-01"], preservedIds: preserved))
        XCTAssertEqual(Set((BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-01") ?? []).compactMap({ $0.id })),
                       ["s1", "local1"])
        XCTAssertEqual((BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-02") ?? []).map({ $0.id }),
                       ["device1"])
        // 标记计数含保留篇（拉到 1＋保留 2）：loadAllEntries 读得到全量。
        XCTAssertTrue(BearyEntrySyncStore.writeCompletion(accountId: testAccountId, entryCount: 3))
        XCTAssertEqual(BearyEntrySyncStore.loadAllEntries(accountId: testAccountId)?.count, 3)
    }

    // MARK: - 140 照片止血：哈希媒体保值／LWW／恢复

    private var hashKey: String { String(repeating: "a", count: 64) }

    func testMergeDayPageLWWKeepsNewerLocalHashVersion() {
        var local = BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: 1735689600000, updatedAtMs: 2000)
        local.images = [hashKey]
        local.localOrigin = true
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: "2025-01-01", entries: [local]))
        // 拉回旧服务端版（旧 key、updatedAt 更小）：本地哈希版整篇保留。
        var pulledOld = BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: 1735689600000, updatedAtMs: 1000, content: "old")
        pulledOld.images = ["123/old.jpg"]
        XCTAssertTrue(BearyEntrySyncStore.mergeDayPage(accountId: testAccountId, grouped: ["2025-01-01": [pulledOld]]))
        var stored = BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-01")?.first
        XCTAssertEqual(stored?.images, [hashKey])
        XCTAssertEqual(stored?.localOrigin, true)
        XCTAssertEqual(stored?.updatedAt, 2000)
        // 拉回同版（updatedAt 相等，推已确认）：以拉回版为准、清标记。
        var pulledSame = BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: 1735689600000, updatedAtMs: 2000)
        pulledSame.images = [hashKey]
        XCTAssertTrue(BearyEntrySyncStore.mergeDayPage(accountId: testAccountId, grouped: ["2025-01-01": [pulledSame]]))
        stored = BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-01")?.first
        XCTAssertEqual(stored?.localOrigin, false)
    }

    func testSaveDayPreservesHashImagesAgainstOlderServerVersion() {
        var local = BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: 1735689600000, updatedAtMs: 2000)
        local.images = [hashKey]
        local.liveVideos = [hashKey: String(repeating: "b", count: 64)]
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: "2025-01-01", entries: [local]))
        // 旧服务端版经任意写盘路入盘：媒体不被旧 key 盖回。
        var serverOld = BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: 1735689600000, updatedAtMs: 1000, content: "from server")
        serverOld.images = ["123/old.jpg"]
        serverOld.liveVideos = ["123/old.jpg": "123/old.mov"]
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: "2025-01-01", entries: [serverOld]))
        var stored = BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-01")?.first
        XCTAssertEqual(stored?.images, [hashKey])
        XCTAssertEqual(stored?.liveVideos, [hashKey: String(repeating: "b", count: 64)])
        // 严格更新的真新版（对端改图）：放行，不保旧哈希。
        var serverNew = BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: 1735689600000, updatedAtMs: 3000, content: "edited")
        serverNew.images = ["123/new.jpg"]
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: "2025-01-01", entries: [serverNew]))
        stored = BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-01")?.first
        XCTAssertEqual(stored?.images, ["123/new.jpg"])
    }

    func testOverlayingLocalHashMediaReadSide() {
        var local = BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: 1735689600000, updatedAtMs: 2000)
        local.images = [hashKey]
        var remote = BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: 1735689600000, updatedAtMs: 1000)
        remote.images = ["123/old.jpg"]
        XCTAssertEqual(BearyEntrySyncStore.overlayingLocalHashMedia(remote, local: local).images, [hashKey])
        // 回包严格更新：不叠。
        remote.updatedAt = 3000
        XCTAssertEqual(BearyEntrySyncStore.overlayingLocalHashMedia(remote, local: local).images, ["123/old.jpg"])
        // 张数不等也叠（141 真因）：服务端删副本时把 key 从服务端行
        // 剥掉，回包图片组是空或子集，张数相等条件会把叠加打穿。
        remote.updatedAt = 1000
        local.images = [hashKey, String(repeating: "d", count: 64)]
        remote.images = ["123/old.jpg"]
        XCTAssertEqual(BearyEntrySyncStore.overlayingLocalHashMedia(remote, local: local).images,
                       [hashKey, String(repeating: "d", count: 64)])
        local.images = [hashKey]
        remote.images = []
        XCTAssertEqual(BearyEntrySyncStore.overlayingLocalHashMedia(remote, local: local).images,
                       [hashKey])
        remote.images = nil
        XCTAssertEqual(BearyEntrySyncStore.overlayingLocalHashMedia(remote, local: local).images,
                       [hashKey])
        // 回包带另一套哈希（真新版媒体）：不叠。
        remote.images = [String(repeating: "c", count: 64)]
        XCTAssertEqual(BearyEntrySyncStore.overlayingLocalHashMedia(remote, local: local).images,
                       [String(repeating: "c", count: 64)])
    }

    func testRecoverHashMediaFromBackup() throws {
        // 活盘已被服务端剥 key 版盖回（图片组为空，141 真因）；
        // .bak 里留着哈希版。
        var live = BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: 1735689600000, updatedAtMs: 1000)
        live.images = []
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: "2025-01-01", entries: [live]))
        var backup = BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: 1735689600000, updatedAtMs: 2000)
        backup.images = [hashKey]
        let backupDir = try XCTUnwrap(BearyEntrySyncStore.backupDir(accountId: testAccountId))
        try FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true)
        let data = try BearyJSON.encoder.encode([backup])
        try data.writeAtomically(to: backupDir.appendingPathComponent("2025-01-01.json"))
        XCTAssertEqual(BearyEntrySyncStore.recoverHashMediaFromBackup(accountId: testAccountId), 1)
        let stored = BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-01")?.first
        XCTAssertEqual(stored?.images, [hashKey])
        XCTAssertEqual(stored?.localOrigin, true)
        XCTAssertGreaterThan(stored?.updatedAt ?? 0, 2000)
        // 再跑一遍无可恢复（已是哈希版）。
        XCTAssertEqual(BearyEntrySyncStore.recoverHashMediaFromBackup(accountId: testAccountId), 0)
    }

    func testSaveDayFallsBackToBackupHashMedia() throws {
        // 142 同类：活盘已被剥空版盖回，.bak 还留哈希版——任意写盘
        // 路入盘剥空版时拿 .bak 叠回，不等迁移扫的恢复路。
        var live = BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: 1735689600000, updatedAtMs: 1000)
        live.images = []
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: "2025-01-01", entries: [live]))
        var backup = BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: 1735689600000, updatedAtMs: 2000)
        backup.images = [hashKey]
        backup.localOrigin = true
        let backupDir = try XCTUnwrap(BearyEntrySyncStore.backupDir(accountId: testAccountId))
        try FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true)
        try BearyJSON.encoder.encode([backup])
            .writeAtomically(to: backupDir.appendingPathComponent("2025-01-01.json"))
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: "2025-01-01", entries: [live]))
        XCTAssertEqual(BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-01")?.first?.images,
                       [hashKey])
    }

    func testCommitFullSyncOverlaysHashMedia() {
        // 142 同类：commitFullSync 直写 staging 不经 saveDay 保值，
        // 拉回剥空版整表换盘不得盖掉活盘哈希版。
        var local = BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: 1735689600000, updatedAtMs: 2000)
        local.images = [hashKey]
        local.localOrigin = true
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: "2025-01-01", entries: [local]))
        var pulled = BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: 1735689600000, updatedAtMs: 1000)
        pulled.images = []
        XCTAssertTrue(BearyEntrySyncStore.commitFullSync(
            accountId: testAccountId, grouped: ["2025-01-01": [pulled]]))
        XCTAssertEqual(BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-01")?.first?.images,
                       [hashKey])
    }

    func testRescueOrphanHashMediaUniqueDimsOnly() {
        // 坏篇只剩 imgDims；孤儿尺寸全局唯一才挂回，撞尺寸不挂。
        var broken = BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: 1735689600000, updatedAtMs: 1000)
        broken.images = []
        broken.imgDims = ["123/old.jpg": [4032, 3024]]
        var ambiguous = BearySyncTestHelpers.makeEntry(id: "e2", createdAtMs: 1735693200000, updatedAtMs: 1000)
        ambiguous.images = []
        ambiguous.imgDims = ["123/other.jpg": [100, 100]]
        XCTAssertTrue(BearyEntrySyncStore.saveDay(
            accountId: testAccountId, dayKey: "2025-01-01", entries: [broken, ambiguous]))
        let orphan = String(repeating: "e", count: 64)
        let clashA = String(repeating: "f", count: 64)
        let clashB = String(repeating: "0", count: 64)
        let result = BearyEntrySyncStore.rescueOrphanHashMedia(
            accountId: testAccountId,
            cacheHashDims: [orphan: [4032, 3024], clashA: [100, 100], clashB: [100, 100]])
        XCTAssertEqual(result.reattached, 1)
        XCTAssertEqual(result.broken, 2)
        XCTAssertEqual(result.orphans, 3)
        let stored = BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-01") ?? []
        XCTAssertEqual(stored.first(where: { $0.id == "e1" })?.images, [orphan])
        XCTAssertEqual(stored.first(where: { $0.id == "e1" })?.localOrigin, true)
        XCTAssertEqual(stored.first(where: { $0.id == "e2" })?.images, [])
    }

    // MARK: - 140 新发日记不见：读侧合并本地独有篇

    func testSaveDayPreservingLocalOnlyKeepsAbsentLocalEntries() {
        // 盘上：服务端旧篇 + 本地新篇（localOrigin）+ 只留本机篇。
        let serverOld = BearySyncTestHelpers.makeEntry(id: "s1", createdAtMs: 1735689600000)
        var localNew = BearySyncTestHelpers.makeEntry(id: "local-new", createdAtMs: 1735693200000)
        localNew.localOrigin = true
        var deviceOnly = BearySyncTestHelpers.makeEntry(id: "device1", createdAtMs: 1735686000000)
        deviceOnly.deviceOnly = true
        XCTAssertTrue(BearyEntrySyncStore.saveDay(
            accountId: testAccountId, dayKey: "2025-01-01",
            entries: [localNew, serverOld, deviceOnly]))
        // 时间线当日面板拉回服务端旧列表（不含本地新篇）写缓存：
        // 本地独有篇不被整日替换删掉，顺序按 createdAt 倒序。
        XCTAssertTrue(BearyEntrySyncStore.saveDayPreservingLocalOnly(
            accountId: testAccountId, dayKey: "2025-01-01", entries: [serverOld]))
        XCTAssertEqual(
            (BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-01") ?? []).map({ $0.id }),
            ["local-new", "s1", "device1"])
        // saveDay 全局语义不变：删帖／同步收尾的 intentional 删除
        // 仍能整日替换清掉本地篇，不被本入口挡住。
        XCTAssertTrue(BearyEntrySyncStore.saveDay(
            accountId: testAccountId, dayKey: "2025-01-01", entries: [serverOld]))
        XCTAssertEqual(
            (BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-01") ?? []).map({ $0.id }),
            ["s1"])
    }

    func testMergingLocalOnlyEntriesForDisplay() {
        // 模型合并显示：服务端列表 + 盘上本地独有篇；同 id 无基线
        // 老分叉默认本地已编辑版胜（MCP 止血，不再恒显服务端旧版），
        // 非本地独有的缺席篇不并（已删旧篇不复活）。
        let serverNew = BearySyncTestHelpers.makeEntry(id: "s2", createdAtMs: 1735693200000)
        let serverOld = BearySyncTestHelpers.makeEntry(id: "s1", createdAtMs: 1735689600000, content: "server")
        var localNewest = BearySyncTestHelpers.makeEntry(id: "local-new", createdAtMs: 1735696800000)
        localNewest.localOrigin = true
        var localDuplicate = BearySyncTestHelpers.makeEntry(id: "s1", createdAtMs: 1735689600000, content: "local")
        localDuplicate.localOrigin = true
        let absentServer = BearySyncTestHelpers.makeEntry(id: "gone", createdAtMs: 1735696800000)
        let merged = BearyEntrySyncStore.mergingLocalOnlyEntries(
            into: [serverNew, serverOld],
            existing: [localNewest, localDuplicate, absentServer])
        XCTAssertEqual(merged.map({ $0.id }), ["local-new", "s2", "s1"])
        XCTAssertEqual(merged.last?.content, "local")
        // 无基线老分叉合并时补记基线为当前服务端指纹。
        XCTAssertEqual(merged.last?.serverBaselineFingerprint,
                       BearyEntrySyncStore.contentFingerprint(serverOld))
        // 同 id 本地胜时篇数不变但内容已换，合并结果不回原样。
        let replaced = BearyEntrySyncStore.mergingLocalOnlyEntries(
            into: [serverNew, serverOld], existing: [localDuplicate])
        XCTAssertEqual(replaced.map({ $0.id }), ["s2", "s1"])
        XCTAssertEqual(replaced.last?.content, "local")
    }

    // MARK: - MCP 止血：基线判定／先落本地／清理保留

    func testMergeDecisionBaselineNotAlwaysLocalWins() {
        let serverBase = BearySyncTestHelpers.makeEntry(
            id: "m1", createdAtMs: 1735689600000, updatedAtMs: 1000, content: "base")
        let baseline = BearyEntrySyncStore.contentFingerprint(serverBase)
        // 只有本地改过：本地胜。
        var localEdited = BearySyncTestHelpers.makeEntry(
            id: "m1", createdAtMs: 1735689600000, updatedAtMs: 2000, content: "local edit")
        localEdited.localOrigin = true
        localEdited.serverBaselineFingerprint = baseline
        XCTAssertEqual(BearyEntrySyncStore.mergeDecision(local: localEdited, server: serverBase), .local)
        // 本地没改过（收藏落本地副本）、服务端改过：服务端胜，不恒胜。
        var seeded = serverBase
        seeded.localOrigin = true
        seeded.serverBaselineFingerprint = baseline
        let serverNew = BearySyncTestHelpers.makeEntry(
            id: "m1", createdAtMs: 1735689600000, updatedAtMs: 3000, content: "server edit")
        XCTAssertEqual(BearyEntrySyncStore.mergeDecision(local: seeded, server: serverNew), .server)
        // 真双改：新者胜。
        XCTAssertEqual(BearyEntrySyncStore.mergeDecision(local: localEdited, server: serverNew),
                       .conflictServerWins)
        var localNewer = localEdited
        localNewer.updatedAt = 4000
        XCTAssertEqual(BearyEntrySyncStore.mergeDecision(local: localNewer, server: serverNew),
                       .conflictLocalWins)
        // 真双改同毫秒：内容指纹字典序大者胜（四路统一 tie-break），
        // 互换本地／服务端视角胜者内容不变，不再本地恒胜翻转。
        var tieA = BearySyncTestHelpers.makeEntry(
            id: "m1", createdAtMs: 1735689600000, updatedAtMs: 3000, content: "tie aaa")
        tieA.localOrigin = true
        tieA.serverBaselineFingerprint = baseline
        var tieB = BearySyncTestHelpers.makeEntry(
            id: "m1", createdAtMs: 1735689600000, updatedAtMs: 3000, content: "tie bbb")
        tieB.localOrigin = true
        tieB.serverBaselineFingerprint = baseline
        let aWins = BearyEntrySyncStore.contentFingerprint(tieA)
            > BearyEntrySyncStore.contentFingerprint(tieB)
        XCTAssertEqual(BearyEntrySyncStore.mergeDecision(local: tieA, server: tieB),
                       aWins ? .conflictLocalWins : .conflictServerWins)
        XCTAssertEqual(BearyEntrySyncStore.mergeDecision(local: tieB, server: tieA),
                       aWins ? .conflictServerWins : .conflictLocalWins)
        // 无基线老分叉默认本地胜；普通同步副本不胜。
        var oldFork = localEdited
        oldFork.serverBaselineFingerprint = nil
        XCTAssertEqual(BearyEntrySyncStore.mergeDecision(local: oldFork, server: serverNew), .local)
        var plainCopy = localEdited
        plainCopy.localOrigin = nil
        XCTAssertEqual(BearyEntrySyncStore.mergeDecision(local: plainCopy, server: serverBase), .server)
        // 元标记（上锁）不算内容改动：指纹不变。
        var locked = seeded
        locked.faceLocked = 1
        locked.updatedAt = 5000
        XCTAssertEqual(BearyEntrySyncStore.contentFingerprint(locked), baseline)
    }

    func testSeedLocalCopyIfAbsentAndRefreshUnchangedCopy() {
        let server = BearySyncTestHelpers.makeEntry(
            id: "m1", createdAtMs: 1735689600000, updatedAtMs: 1000, content: "from mcp")
        // 本地无副本：收藏／上锁先落本地，带 localOrigin＋基线。
        XCTAssertTrue(BearyEntrySyncStore.seedLocalCopyIfAbsent(accountId: testAccountId, entry: server))
        var stored = BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-01")?.first
        XCTAssertEqual(stored?.content, "from mcp")
        XCTAssertEqual(stored?.localOrigin, true)
        XCTAssertEqual(stored?.serverBaselineFingerprint,
                       BearyEntrySyncStore.contentFingerprint(server))
        // 服务端更新且本地没改过：再落一次刷新副本、基线推进。
        let serverNew = BearySyncTestHelpers.makeEntry(
            id: "m1", createdAtMs: 1735689600000, updatedAtMs: 2000, content: "mcp updated")
        XCTAssertTrue(BearyEntrySyncStore.seedLocalCopyIfAbsent(accountId: testAccountId, entry: serverNew))
        stored = BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-01")?.first
        XCTAssertEqual(stored?.content, "mcp updated")
        XCTAssertEqual(stored?.serverBaselineFingerprint,
                       BearyEntrySyncStore.contentFingerprint(serverNew))
        // 本地已编辑（偏离基线）时不被显示版覆盖。
        var localEdited = serverNew
        localEdited.content = "local edit"
        localEdited.localOrigin = true
        localEdited.serverBaselineFingerprint = BearyEntrySyncStore.contentFingerprint(serverNew)
        XCTAssertTrue(BearyEntrySyncStore.upsertEntry(accountId: testAccountId, entry: localEdited))
        XCTAssertTrue(BearyEntrySyncStore.seedLocalCopyIfAbsent(accountId: testAccountId, entry: serverNew))
        stored = BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-01")?.first
        XCTAssertEqual(stored?.content, "local edit")
    }

    func testProtectedEntriesSurviveSyncCleanupAndFullCommit() {
        // 收藏／上锁／暗格副本（非 localOrigin 的存量副本）与本地
        // 独有篇同为同步清理保留集；普通旧篇照常清。
        var bookmarked = BearySyncTestHelpers.makeEntry(id: "fav", createdAtMs: 1735689600000)
        bookmarked.authorId = testAccountId
        var locked = BearySyncTestHelpers.makeEntry(id: "locked", createdAtMs: 1735689600000)
        locked.faceLocked = 1
        var vaulted = BearySyncTestHelpers.makeEntry(id: "vault", createdAtMs: 1735776000000)
        vaulted.archived = 1
        let stale = BearySyncTestHelpers.makeEntry(id: "stale", createdAtMs: 1735776000000)
        XCTAssertTrue(BearyEntrySyncStore.saveDay(
            accountId: testAccountId, dayKey: "2025-01-01", entries: [bookmarked, locked]))
        XCTAssertTrue(BearyEntrySyncStore.saveDay(
            accountId: testAccountId, dayKey: "2025-01-02", entries: [vaulted, stale]))
        UserDefaults.standard.set(
            ["fav": 123, "ghost": 456],
            forKey: BearyBookmarkSyncStore.key(accountId: testAccountId))
        defer {
            UserDefaults.standard.removeObject(
                forKey: BearyBookmarkSyncStore.key(accountId: testAccountId))
        }
        let protectedIds = Set(BearyEntrySyncStore.protectedLocalEntries(accountId: testAccountId)
            .compactMap { $0.id })
        // 收藏表里盘上无副本的 ghost 不计入保留集（标记计数不虚高）。
        XCTAssertEqual(protectedIds, ["fav", "locked", "vault"])
        XCTAssertTrue(BearyEntrySyncStore.cleanupDaysNotIn(
            accountId: testAccountId, seenDayKeys: [], preservedIds: protectedIds))
        XCTAssertEqual(Set((BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-01") ?? [])
            .compactMap { $0.id }), ["fav", "locked"])
        XCTAssertEqual((BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-02") ?? [])
            .map { $0.id }, ["vault"])
        // 整批换盘同样不删保留副本。
        XCTAssertTrue(BearyEntrySyncStore.commitFullSync(accountId: testAccountId, grouped: [
            "2025-01-03": [BearySyncTestHelpers.makeEntry(id: "s1", createdAtMs: 1735862400000)],
        ]))
        XCTAssertEqual(Set((BearyEntrySyncStore.loadAllEntries(accountId: testAccountId) ?? [])
            .compactMap { $0.id }), ["fav", "locked", "vault", "s1"])
    }

    func testSaveDayPreservingLocalOnlyConflictSnapshotDeduped() {
        BearySyncConflictSnapshotStore.purgeAccount(accountId: testAccountId)
        defer { BearySyncConflictSnapshotStore.purgeAccount(accountId: testAccountId) }
        let serverBase = BearySyncTestHelpers.makeEntry(
            id: "m1", createdAtMs: 1735689600000, updatedAtMs: 1000, content: "base")
        var localEdited = BearySyncTestHelpers.makeEntry(
            id: "m1", createdAtMs: 1735689600000, updatedAtMs: 2000, content: "local edit")
        localEdited.localOrigin = true
        localEdited.serverBaselineFingerprint = BearyEntrySyncStore.contentFingerprint(serverBase)
        XCTAssertTrue(BearyEntrySyncStore.saveDay(
            accountId: testAccountId, dayKey: "2025-01-01", entries: [localEdited]))
        // 服务端旧版整日替换：本地已编辑版不被盖掉。
        XCTAssertTrue(BearyEntrySyncStore.saveDayPreservingLocalOnly(
            accountId: testAccountId, dayKey: "2025-01-01", entries: [serverBase]))
        XCTAssertEqual(BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-01")?.first?.content,
                       "local edit")
        // 真双改且服务端更新：服务端胜落盘，本地输家存冲突快照；
        // 重复合并同一冲突不重复存（指纹去重）。
        let serverNew = BearySyncTestHelpers.makeEntry(
            id: "m1", createdAtMs: 1735689600000, updatedAtMs: 3000, content: "server edit")
        // 上一轮合并已把基线推进到 serverBase 指纹，本地仍偏离。
        XCTAssertTrue(BearyEntrySyncStore.saveDayPreservingLocalOnly(
            accountId: testAccountId, dayKey: "2025-01-01", entries: [serverNew]))
        XCTAssertEqual(BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-01")?.first?.content,
                       "server edit")
        var snapshots = BearySyncConflictSnapshotStore.loadConflictSnapshots(
            accountId: testAccountId, entryId: "m1")
        XCTAssertEqual(snapshots.map { $0.content }, ["local edit"])
        XCTAssertTrue(BearySyncConflictSnapshotStore.saveConflictSnapshot(
            accountId: testAccountId, entryId: "m1", content: "local edit", title: nil))
        snapshots = BearySyncConflictSnapshotStore.loadConflictSnapshots(
            accountId: testAccountId, entryId: "m1")
        XCTAssertEqual(snapshots.count, 1)
    }
    // MARK: - 本地墓碑（批1止血支3）

    func testVerifiedPurgeRequiresPersistenceAndRestoresExactPriorOnFailure() throws {
        let suite = "beary.test.purge.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = "beary.tombstone.pending.-1"
        let backupKey = BearyAuxStoreGuard.lastGoodKey(forKey: key)
        let original = ["ref": "purge-local|1234|old-device", "other": "restore"]
        let previousBackup = ["ref": "purge-local|1234|old-device"]
        defaults.set(original, forKey: key)
        defaults.set(previousBackup, forKey: backupKey)
        var removalCalls = 0
        XCTAssertFalse(BearyTombstoneStore.withVerifiedPurge(
            accountId: testAccountId, entryId: "ref", localOnly: false,
            defaults: defaults, confirmPersistence: { _ in false }) {
            removalCalls += 1
            return .removed
        })
        XCTAssertEqual(removalCalls, 0)
        XCTAssertEqual(defaults.object(forKey: key) as? [String: String], original)
        XCTAssertEqual(defaults.object(forKey: backupKey) as? [String: String], previousBackup)
        XCTAssertFalse(BearyTombstoneStore.withVerifiedPurge(
            accountId: testAccountId, entryId: "ref", localOnly: false,
            defaults: defaults, confirmPersistence: { _ in true }) {
            removalCalls += 1
            XCTAssertEqual((defaults.object(forKey: key) as? [String: String])?["ref"], "purge|1234|old-device")
            XCTAssertEqual(defaults.object(forKey: key) as? [String: String],
                           defaults.object(forKey: backupKey) as? [String: String])
            return .unchanged
        })
        XCTAssertEqual(removalCalls, 1)
        XCTAssertEqual(defaults.object(forKey: key) as? [String: String], original)
        XCTAssertEqual(defaults.object(forKey: backupKey) as? [String: String], previousBackup)
        XCTAssertFalse(BearyTombstoneStore.withVerifiedPurge(
            accountId: testAccountId, entryId: "ref", localOnly: false,
            defaults: defaults, confirmPersistence: { _ in true }) {
            return .uncertain
        })
        XCTAssertEqual((defaults.object(forKey: key) as? [String: String])?["ref"], "purge|1234|old-device")
    }

    #if DEBUG
    func testInterruptedPurgeResumesAfterOrdinaryDirectoryAndTrashDisappear() throws {
        typealias Store = BearyDiaryAttachmentStore
        let fm = FileManager.default
        let account = testAccountId
        var item = BearySyncTestHelpers.makeTrashItem(id: UUID().uuidString, deletedAtMs: 1735689600000)
        item.entrySnapshot = purgeEntry(item.id)
        let ordinary = try XCTUnwrap(Store.entryDirectory(entryId: item.id, accountId: account))
        let root = try XCTUnwrap(Store.shelfRoot(account))
        let target = root.appendingPathComponent(item.id)
        let other = root.appendingPathComponent(UUID().uuidString)
        let bytes = Data("synthetic PDF".utf8)
        let filename = BearyCrypto.sha256Hex(bytes) + ".pdf"
        let faults = Thread.current.threadDictionary
        defer {
            faults.removeObject(forKey: "BearyPurgeFailurePath")
            for url in [ordinary,target,other] { try? fm.removeItem(at: url) }
        }
        for url in [ordinary,target,other] { try fm.createDirectory(at: url, withIntermediateDirectories: true) }
        for url in [target,other] { try bytes.write(to: url.appendingPathComponent(filename)) }
        XCTAssertTrue(BearyTrashSyncStore.saveAll(accountId: account, items: [item]))
        faults["BearyPurgeFailurePath"] = target.path
        XCTAssertFalse(BearyTombstonePropagation.writePurge(accountId: account, admission: .fixture(account, check: { true }), item: item))
        XCTAssertTrue(BearyTombstoneStore.ids(.purge, accountId: account).contains(item.id))
        XCTAssertFalse(fm.fileExists(atPath: ordinary.path))
        XCTAssertTrue(fm.fileExists(atPath: target.path))
        XCTAssertEqual(BearyTrashSyncStore.completeExportItems(accountId: account)?.map { $0.id }, [item.id])
        XCTAssertFalse(BearyTombstonePropagation.resumeTerminalPurges(accountId: account, admission: .fixture(account, check: { true })))
        XCTAssertTrue(BearyTrashSyncStore.removeItem(accountId: account, entryId: item.id))
        faults.removeObject(forKey: "BearyPurgeFailurePath")
        XCTAssertTrue(BearyTombstonePropagation.resumeTerminalPurges(accountId: account, admission: .fixture(account, check: { true })))
        XCTAssertFalse(fm.fileExists(atPath: target.path))
        let late = BearyAttachmentSyncRecord(attachmentId: UUID().uuidString, entryId: item.id,
            contentHash: BearyCrypto.sha256Hex(bytes), fileName: "fixture.pdf", storedName: UUID().uuidString + ".pdf",
            size: Int64(bytes.count), mimeType: "application/pdf", updatedAt: 1, deleted: 0)
        XCTAssertFalse(Store.installAttachmentBytes(bytes, record: late, accountId: account))
        XCTAssertFalse(fm.fileExists(atPath: ordinary.path))
        XCTAssertTrue(BearyTombstonePropagation.resumeTerminalPurges(accountId: account, admission: .fixture(account, check: { true })))
        XCTAssertEqual(try Data(contentsOf: other.appendingPathComponent(filename)), bytes)
        faults["BearyPurgeFailurePath"] = other.path
        XCTAssertFalse(Store.revokeEntryAttachmentReplica(entryId: other.lastPathComponent, accountId: account))
        faults.removeObject(forKey: "BearyPurgeFailurePath")
        XCTAssertTrue(Store.revokeEntryAttachmentReplica(entryId: other.lastPathComponent, accountId: account))
        XCTAssertFalse(BearyTombstoneStore.ids(.purge, accountId: account).contains(other.lastPathComponent))
    }
    #endif

    func testTerminalReplayKeepsAttachmentWhenDayCannotProveAbsence() throws {
        let account = testAccountId
        var item = BearySyncTestHelpers.makeTrashItem(id: UUID().uuidString, deletedAtMs: 1735689600000)
        item.entrySnapshot = purgeEntry(item.id)
        let dir = try XCTUnwrap(BearyDiaryAttachmentStore.entryDirectory(entryId: item.id, accountId: account))
        let day = try XCTUnwrap(BearyEntrySyncStore.dayFileURL(accountId: account, dayKey: "2025-01-01"))
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let bytes = Data("synthetic".utf8)
        let media = dir.appendingPathComponent(UUID().uuidString + ".pdf")
        try bytes.write(to: media)
        let attachment = BearyDiaryAttachment(id: UUID().uuidString, fileName: "fixture.pdf",
            storedName: media.lastPathComponent, size: bytes.count, mimeType: "application/pdf")
        BearyDiaryAttachmentStore.saveEntryAttachments([attachment], entryId: item.id, accountId: account)
        let listed = try XCTUnwrap(BearyDiaryAttachmentStore.completeExportAttachments(entryId: item.id, accountId: account))
        XCTAssertEqual(listed.map(\.storedName), [media.lastPathComponent])
        try fm.createDirectory(at: day.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("[42]".utf8).write(to: day)
        XCTAssertTrue(BearyTrashSyncStore.saveAll(accountId: account, items: [item]))
        XCTAssertFalse(BearyTombstonePropagation.writePurge(accountId: account, admission: .fixture(account, check: { true }), item: item))
        XCTAssertFalse(BearyTombstoneStore.ids(.purge, accountId: account).contains(item.id))
        XCTAssertTrue(BearyTrashSyncStore.registerTerminalPurge(accountId: account, expected: item, authorized: { true }))
        XCTAssertFalse(BearyTombstonePropagation.resumeTerminalPurges(accountId: account, admission: .fixture(account, check: { true })))
        XCTAssertEqual(try Data(contentsOf: media), bytes)
        // Even a repaired day cannot authorize removal of unlisted bytes.
        let orphan = dir.appendingPathComponent("unlisted.pdf")
        try bytes.write(to: orphan)
        try Data("[]".utf8).write(to: day)
        XCTAssertFalse(BearyTombstonePropagation.resumeTerminalPurges(accountId: account, admission: .fixture(account, check: { true })))
        XCTAssertEqual(try Data(contentsOf: orphan), bytes)
        XCTAssertEqual(try Data(contentsOf: media), bytes)
        try fm.removeItem(at: orphan)
        XCTAssertTrue(BearyTombstonePropagation.resumeTerminalPurges(accountId: account, admission: .fixture(account, check: { true })))
        XCTAssertFalse(fm.fileExists(atPath: media.path))
    }

    func testPrivateCKAdmissionKeepsCleanupThroughPaginationAndRefresh() throws {
        let account = testAccountId
        let id = UUID().uuidString
        var source = BearySyncTestHelpers.makeTrashItem(id: id, deletedAtMs: 1735689600000)
        source.entrySnapshot = purgeEntry(id)
        let record = try XCTUnwrap(BearyCloudKitRecord.record(forTrash: source))
        let wire = try XCTUnwrap(BearyCloudKitRecord.trashItem(from: record, verifyingIdentity: true))
        XCTAssertNil(wire.entrySnapshot?.authorId)
        let item = try BearyEntrySyncStore.admittedTrash(wire, account: account)
        XCTAssertTrue(BearyTrashSyncStore.saveAll(accountId: account, items: [item]))
        let raw = try XCTUnwrap(BearyTrashSyncStore.rawPurgeItems(accountId: account)?.first)
        XCTAssertEqual(raw.entrySnapshot?.authorId, account)
        XCTAssertTrue(BearyTrashSyncStore.registerTerminalPurge(accountId: account, expected: raw, authorized: { true }))
        XCTAssertTrue(BearyTrashSyncStore.mergeTrashPage(accountId: account, items: [item]))
        XCTAssertTrue(BearyTrashSyncStore.finalizeTrash(accountId: account, seenIds: []))
        XCTAssertTrue(BearyTrashSyncStore.saveAll(accountId: account, items: [item]))
        XCTAssertEqual(BearyTrashSyncStore.rawPurgeItems(accountId: account)?.count, 0)
        XCTAssertFalse(BearyTombstonePropagation.writeRestore(accountId: account, entry: purgeEntry(id)))
        XCTAssertEqual(BearyTombstoneStore.pendingCleanup(account + 1)?.contains(id), false)
        XCTAssertEqual(BearyTombstoneStore.pendingCleanup(account)?.contains(id), true)
        XCTAssertTrue(BearyTombstonePropagation.resumeTerminalPurges(accountId: account, admission: .fixture(account, check: { true })))
        XCTAssertEqual(BearyTombstoneStore.pendingCleanup(account)?.contains(id), false)
        XCTAssertTrue(BearyTombstoneStore.ids(.purge, accountId: account).contains(id))
    }

    func testSignedPendingCleanupRequiresCurrentRestoredOwnerAfterRefresh() throws {
        typealias Admission = BearyTombstonePropagation.CleanupAdmission
        let account = testAccountId
        let session = SessionManager.shared
        let old = (session.currentUser, session.identityResolved, session.cleanupProof)
        defer {
            session.currentUser = old.0
            session.identityResolved = old.1
            session.cleanupProof = old.2
        }
        let profile = Data("{\"user\":{\"id\":\(account)}}".utf8)
        session.currentUser = try XCTUnwrap(JSONDecoder().decode(MeResponse.self, from: profile).user)
        session.identityResolved = false
        let binding = SessionManager.CleanupProof(account: account, installed: "mock", restored: (account, "mock"))
        session.cleanupProof = binding
        let id = UUID().uuidString
        var item = BearySyncTestHelpers.makeTrashItem(id: id, deletedAtMs: 1735689600000)
        item.entrySnapshot = purgeEntry(id)
        XCTAssertTrue(BearyTrashSyncStore.saveAll(accountId: account, items: [item]))
        let request = try XCTUnwrap(Admission.capture(account))
        XCTAssertNil(BearyTombstonePropagation.applyRemotePurgesConfirmed([], accountId: account,
            admission: request, current: { true }))
        XCTAssertTrue(BearyTrashSyncStore.registerTerminalPurge(accountId: account, expected: item,
            authorized: { request.valid(account) }))
        session.cleanupProof = nil
        XCTAssertTrue(BearyTrashSyncStore.finalizeTrash(accountId: account, seenIds: []))
        session.cleanupProof = binding
        XCTAssertFalse(BearyTombstonePropagation.resumeTerminalPurges(accountId: account, admission: request))
        XCTAssertTrue(BearyTombstoneStore.pendingCleanup(account)?.contains(id) == true)
        XCTAssertTrue(BearyTombstonePropagation.resumeTerminalPurges(accountId: account, admission: Admission.capture(account)))
        XCTAssertTrue(BearyTombstoneStore.pendingCleanup(account)?.contains(id) == false)
    }

    func testTerminalReceiptRequiresAuthenticatedBytes() throws {
        let account = testAccountId
        let id = UUID().uuidString
        let record = BearyPurgeSyncRecord(entryId: id, purgedAt: 777, deviceId: "fixture")
        XCTAssertEqual(BearyTombstoneStore.applyRemotePurges([record], accountId: account,
            retaining: [id], authorized: { false }), [])
        XCTAssertEqual(BearyTombstoneStore.pendingCleanup(account), [])
        XCTAssertEqual(BearyTombstoneStore.applyRemotePurges([record], accountId: account,
            retaining: [id], authorized: { true }), [id])
        XCTAssertEqual(BearyTombstoneStore.pendingCleanup(account), [id])
        let defaults = UserDefaults.standard
        let key = try XCTUnwrap(defaults.dictionaryRepresentation().keys.first {
            $0.hasSuffix(".cleanup.v1") && defaults.dictionary(forKey: $0)?[id] != nil
        })
        let signed = try XCTUnwrap(defaults.dictionary(forKey: key))
        var mac = try XCTUnwrap(signed[id] as? Data)
        XCTAssertEqual(mac.count, 32)
        guard !mac.isEmpty else { return }
        mac[mac.startIndex] ^= 1
        defaults.set([id: mac], forKey: key)
        XCTAssertFalse(BearyTombstoneStore.acknowledgeCleanup(id, account: account, authorized: { true }))
        defaults.set(signed, forKey: key)
        XCTAssertTrue(BearyTombstoneStore.acknowledgeCleanup(id, account: account, authorized: { true }))
        XCTAssertEqual(BearyTombstoneStore.pendingCleanup(account), [])
    }

    func testLiveSongCleanupContinuationRequiresSignedOrigin() throws {
        let account = testAccountId
        let id = UUID().uuidString
        let record = BearyPurgeSyncRecord(entryId: id, purgedAt: 777, deviceId: "fixture")
        XCTAssertEqual(BearyTombstoneStore.applyRemotePurges([record], accountId: account,
            retaining: [id], authorized: { true }), [id])
        if case .absent = BearyTombstoneStore.liveSongCleanupProof(id, account: account) {} else {
            XCTFail("A plain old receipt must not grant song deletion")
        }
        XCTAssertFalse(BearyTombstoneStore.rememberLiveSongCleanup(id, account: account,
            createdAt: 123, authorized: { false }))
        XCTAssertTrue(BearyTombstoneStore.rememberLiveSongCleanup(id, account: account,
            createdAt: 123, authorized: { true }))
        if case .verified(let date) = BearyTombstoneStore.liveSongCleanupProof(id, account: account) {
            XCTAssertEqual(date, 123)
        } else { XCTFail("Expected an authentic live witness") }
        let defaults = UserDefaults.standard
        let key = try XCTUnwrap(defaults.dictionaryRepresentation().keys.first {
            $0.hasSuffix(".cleanup.v1") && defaults.dictionary(forKey: $0)?[id] != nil
        })
        let signed = try XCTUnwrap(defaults.dictionary(forKey: key))
        XCTAssertEqual((signed[id] as? Data)?.count, 32, "Original receipt format is unchanged")
        var corrupt = signed
        let companion = "live-song|" + id
        corrupt[companion] = Data([0])
        defaults.set(corrupt, forKey: key)
        XCTAssertTrue(BearyTombstoneStore.pendingCleanup(account)?.contains(id) == true)
        if case .invalid = BearyTombstoneStore.liveSongCleanupProof(id, account: account) {} else {
            XCTFail("A damaged witness must not grant song deletion")
        }
        defaults.set(signed, forKey: key)
        XCTAssertTrue(BearyTombstoneStore.acknowledgeCleanup(id, account: account, authorized: { true }))
        XCTAssertNil(defaults.dictionary(forKey: key)?[companion])
        XCTAssertEqual(BearyTombstoneStore.pendingCleanup(account), [])
    }

    func testCleanupDoesNotRepairEvidenceOrReuseRetiredAdmission() throws {
        let account = testAccountId
        let id = UUID().uuidString
        var item = BearySyncTestHelpers.makeTrashItem(id: id, deletedAtMs: 1735689600000)
        item.entrySnapshot = purgeEntry(id)
        XCTAssertTrue(BearyTrashSyncStore.saveAll(accountId: account, items: [item]))
        XCTAssertTrue(BearyTrashSyncStore.registerTerminalPurge(accountId: account, expected: item, authorized: { true }))
        let defaults = UserDefaults.standard
        let proof = try XCTUnwrap(defaults.dictionaryRepresentation().keys.first {
            $0.hasSuffix(".cleanup.v1") && defaults.dictionary(forKey: $0)?[id] != nil
        })
        let key = String(proof.dropLast(".cleanup.v1".count))
        let backup = BearyAuxStoreGuard.lastGoodKey(forKey: key)
        let original = try XCTUnwrap(defaults.dictionary(forKey: key))
        defer { defaults.set(original, forKey: key); defaults.set(original, forKey: backup) }
        defaults.set("damaged", forKey: key)
        XCTAssertNil(BearyTombstoneStore.pendingCleanup(account))
        XCTAssertEqual(defaults.string(forKey: key), "damaged")
        defaults.set(original, forKey: key)
        defaults.removeObject(forKey: backup)
        XCTAssertNil(BearyTombstoneStore.pendingCleanup(account))
        XCTAssertNil(defaults.object(forKey: backup))
        defaults.set(original, forKey: backup)
        var checks = 0
        XCTAssertFalse(BearyTrashSyncStore.removeItem(accountId: account, entryId: id, purgePeer: false, authorized: {
            checks += 1
            return checks == 1
        }))
        XCTAssertGreaterThan(checks, 1)
        XCTAssertTrue(BearyTrashSyncStore.rawPurgeItems(accountId: account)?.contains { $0.id == id } == true)
        XCTAssertFalse(BearyTombstoneStore.acknowledgeCleanup(id, account: account, authorized: { false }))
        var revision = 1
        let request = BearyTombstonePropagation.CleanupAdmission.fixture(account, check: { revision == 1 })
        revision = 3
        XCTAssertFalse(BearyTombstonePropagation.resumeTerminalPurges(accountId: account, admission: request))
        XCTAssertFalse(BearyTombstonePropagation.resumeTerminalPurges(accountId: account, admission: nil))
        XCTAssertTrue(BearyTombstoneStore.pendingCleanup(account)?.contains(id) == true)
        XCTAssertTrue(BearyTombstonePropagation.resumeTerminalPurges(accountId: account, admission: .fixture(account, check: { true })))
    }

    func testCleanupWithoutAuthenticReceiptCannotDeleteOrphanAfterRefresh() throws {
        let account = testAccountId
        let id = UUID().uuidString
        var item = BearySyncTestHelpers.makeTrashItem(id: id, deletedAtMs: 1735689600000)
        item.entrySnapshot = purgeEntry(id)
        XCTAssertTrue(BearyTrashSyncStore.saveAll(accountId: account, items: [item]))
        XCTAssertTrue(BearyTrashSyncStore.registerTerminalPurge(accountId: account, expected: item, authorized: { true }))
        let dir = try XCTUnwrap(BearyDiaryAttachmentStore.entryDirectory(entryId: id, accountId: account))
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        XCTAssertTrue(BearyTrashSyncStore.finalizeTrash(accountId: account, seenIds: []))
        let defaults = UserDefaults.standard
        let key = try XCTUnwrap(defaults.dictionaryRepresentation().keys.first {
            $0.hasSuffix(".cleanup.v1") && defaults.dictionary(forKey: $0)?[id] != nil
        })
        let original = try XCTUnwrap(defaults.dictionary(forKey: key))
        defaults.set([id: Data(repeating: 0, count: 32)], forKey: key)
        XCTAssertFalse(BearyTombstonePropagation.resumeTerminalPurges(accountId: account, admission: .fixture(account, check: { true })))
        XCTAssertTrue(fm.fileExists(atPath: dir.path))
        defaults.set(original, forKey: key)
        XCTAssertTrue(BearyTombstonePropagation.resumeTerminalPurges(accountId: account, admission: .fixture(account, check: { true })))
        XCTAssertFalse(fm.fileExists(atPath: dir.path))
    }

    func testPairedLegacyTrashAndDiaryAdmissionRejectsConflictingOwner() throws {
        let id = UUID().uuidString
        let account = testAccountId
        var source = purgeEntry(id)
        let ck = try XCTUnwrap(BearyCloudKitRecord.record(for: source))
        let wire = try XCTUnwrap(BearyCloudKitRecord.entry(from: ck))
        XCTAssertNil(wire.authorId)
        let bound = try BearyEntrySyncStore.admittedReplica(wire, account: account)
        XCTAssertTrue(BearyEntrySyncStore.ownsPurgeRow(bound, id: id, account: account))
        var legacy = BearySyncTestHelpers.makeTrashItem(id: id, deletedAtMs: 1735689600000)
        legacy.createdAt = 1735689500000
        let encoded = try BearyJSON.encoder.encode(legacy)
        let old = try BearyJSON.decoder.decode(TrashItem.self, from: encoded)
        let item = try BearyEntrySyncStore.admittedTrash(old, account: account)
        XCTAssertTrue(BearyTrashSyncStore.ownsPurgeItem(item, account: account, peer: true))
        source.authorId = account + 1
        XCTAssertThrowsError(try BearyEntrySyncStore.admittedReplica(source, account: account))
        var conflict = legacy
        conflict.entrySnapshot = source
        XCTAssertTrue(BearyTrashSyncStore.saveAll(accountId: account, items: [conflict]))
        XCTAssertFalse(BearyTrashSyncStore.mergeTrashPage(accountId: account, items: [item]))
        XCTAssertFalse(BearyTrashSyncStore.saveAll(accountId: account, items: [item]))
        XCTAssertEqual(BearyTrashSyncStore.rawPurgeItems(accountId: account)?.first?.entrySnapshot?.authorId, account + 1)
    }

    private func purgeEntry(_ id: String) -> Entry {
        var entry = BearySyncTestHelpers.makeEntry(id: id, createdAtMs: 1735689600000)
        entry.authorId = testAccountId
        entry.isMine = true
        return entry
    }

    func testForeignShelfAndOrphanCannotAuthorizeSharedPurge() throws {
        let id = UUID().uuidString
        let account = testAccountId
        let other = try XCTUnwrap(BearyDiaryAttachmentStore.shelfRoot(account + 1)).appendingPathComponent(id)
        let dir = try XCTUnwrap(BearyDiaryAttachmentStore.entryDirectory(entryId: id, accountId: account))
        let fm = FileManager.default
        let bytes = Data("fixture".utf8)
        let remote = [BearyPurgeSyncRecord(entryId: id, purgedAt: 1735689600001, deviceId: "fixture")]
        for target in [other, dir] {
            try fm.createDirectory(at: target, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: target) }
            let file = target.appendingPathComponent(UUID().uuidString + ".pdf")
            try bytes.write(to: file)
            XCTAssertEqual(BearyTombstonePropagation.applyRemotePurgesConfirmed(
                remote, accountId: account, admission: .fixture(account, scope: .transport, check: { true }), current: { true }), [])
            XCTAssertFalse(BearyTombstoneStore.ids(.purge, accountId: account).contains(id))
            XCTAssertEqual(try Data(contentsOf: file), bytes)
        }
    }

    func testPeerPurgeUsesRawOwnerBeforeBarrierAndAgainAtWrite() throws {
        let account = testAccountId
        let id = UUID().uuidString
        let url = try XCTUnwrap(BearyEntrySyncStore.dayFileURL(accountId: account, dayKey: "2025-01-01"))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let remote = [BearyPurgeSyncRecord(entryId: id, purgedAt: 1735689600001, deviceId: "fixture")]
        var invalidations = 0
        func apply() -> Set<String>? {
            BearyTombstonePropagation.applyRemotePurgesConfirmed(remote, accountId: account, admission: .fixture(account, scope: .transport, check: { true }),
                willInvalidateDiary: { invalidations += 1 }, current: { true })
        }
        let cases: [(Int?, Bool?)] = [(account + 1, true), (-1, true), (nil, true), (account, false), (account, nil)]
        let mine = try BearyJSON.encoder.encode([purgeEntry(id)])
        try mine.write(to: url)
        let stale = try XCTUnwrap(BearyEntrySyncStore.strictPurgeOwners(accountId: account, matching: [id]))
        XCTAssertFalse(stale.removeSyncable([id], current: { false }))
        for (author, owns) in cases {
            var row = purgeEntry(id)
            row.authorId = author
            row.isMine = owns
            let bytes = try BearyJSON.encoder.encode([row])
            try bytes.write(to: url)
            XCTAssertFalse(stale.removeSyncable([id], current: { true }))
            let raw = try XCTUnwrap(BearyEntrySyncStore.strictPurgeOwners(accountId: account, matching: [id]))
            XCTAssertFalse(raw.removeSyncable([id], current: { true }))
            XCTAssertEqual(apply(), [])
            XCTAssertFalse(BearyTombstoneStore.ids(.purge, accountId: account).contains(id))
            XCTAssertEqual(try Data(contentsOf: url), bytes)
        }
        try mine.write(to: url)
        var item = BearySyncTestHelpers.makeTrashItem(id: id, deletedAtMs: 1735689600000)
        var foreign = purgeEntry(id)
        foreign.authorId = account + 1
        let snapshots: [Entry?] = [nil, foreign, purgeEntry(UUID().uuidString)]
        for snapshot in snapshots {
            item.entrySnapshot = snapshot
            XCTAssertTrue(BearyTrashSyncStore.saveAll(accountId: account, items: [item]))
            XCTAssertEqual(apply(), [])
            XCTAssertFalse(BearyTombstoneStore.ids(.purge, accountId: account).contains(id))
            XCTAssertEqual(try Data(contentsOf: url), mine)
            XCTAssertEqual(BearyTrashSyncStore.rawPurgeItems(accountId: account)?.first?.id, id)
        }
        // A refresh cannot rebind the preceding mismatched snapshot.
        item.entrySnapshot = purgeEntry(id)
        let trashURL = try XCTUnwrap(BearyTrashSyncStore.fileURL(accountId: account))
        let prior = try Data(contentsOf: trashURL)
        XCTAssertFalse(BearyTrashSyncStore.saveAll(accountId: account, items: [item]))
        XCTAssertEqual(try Data(contentsOf: trashURL), prior)
        XCTAssertEqual(apply(), [])
        XCTAssertFalse(BearyTombstoneStore.ids(.purge, accountId: account).contains(id))
        // Start the valid case with fresh synthetic trash, keeping the live day.
        BearyTrashSyncStore.purgeAccount(accountId: account)
        XCTAssertEqual(try Data(contentsOf: url), mine)
        XCTAssertTrue(BearyTrashSyncStore.saveAll(accountId: account, items: [item]))
        XCTAssertNil(BearyTombstonePropagation.applyRemotePurgesConfirmed(remote, accountId: account, admission: .fixture(account, scope: .transport, check: { true }), current: { false }))
        XCTAssertFalse(BearyTombstoneStore.ids(.purge, accountId: account).contains(id))
        XCTAssertEqual(invalidations, 0)
        XCTAssertEqual(apply(), [id])
        XCTAssertEqual(invalidations, 1)
        XCTAssertTrue(BearyEntrySyncStore.strictPurgeOwners(accountId: account, matching: [id])?.rows.isEmpty == true)
        XCTAssertTrue(BearyTrashSyncStore.rawPurgeItems(accountId: account)?.isEmpty == true)
        XCTAssertEqual(apply(), [])
        XCTAssertEqual(invalidations, 1, "A settled echo must not invalidate the next page")
    }

    func testStrictPurgeRejectsMixedDayAndRecoveryCopyBeforeTombstone() throws {
        let account = testAccountId
        let id = UUID().uuidString
        let other = UUID().uuidString
        let key = "2025-01-01"
        let rows = [id, other].map { purgeEntry($0) }
        let url = try XCTUnwrap(BearyEntrySyncStore.dayFileURL(accountId: account, dayKey: key))
        let backup = try XCTUnwrap(BearyEntrySyncStore.backupDir(accountId: account))
        let staging = try XCTUnwrap(BearyEntrySyncStore.stagingDir(accountId: account))
        let remote = [BearyPurgeSyncRecord(entryId: id, purgedAt: 1735689600001, deviceId: "fixture")]
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let valid = try BearyJSON.encoder.encode(rows)
        var mixed = Data(valid.dropLast())
        mixed.append(Data(",42]".utf8))
        try mixed.write(to: url)
        XCTAssertNil(BearyTombstonePropagation.applyRemotePurgesConfirmed(remote, accountId: account, admission: .fixture(account, scope: .transport, check: { true }), current: { true }))
        XCTAssertEqual(try Data(contentsOf: url), mixed)
        try valid.write(to: url)
        for dir in [backup, staging] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let copy = dir.appendingPathComponent(url.lastPathComponent)
            try valid.write(to: copy)
            XCTAssertNil(BearyTombstonePropagation.applyRemotePurgesConfirmed(remote, accountId: account, admission: .fixture(account, scope: .transport, check: { true }), current: { true }))
            try fm.removeItem(at: copy)
        }
        let invalid = url.deletingLastPathComponent().appendingPathComponent("2025-01-02.json")
        try fm.createDirectory(at: invalid, withIntermediateDirectories: true)
        XCTAssertNil(BearyTombstonePropagation.applyRemotePurgesConfirmed(remote, accountId: account, admission: .fixture(account, scope: .transport, check: { true }), current: { true }))
        XCTAssertFalse(BearyTombstoneStore.ids(.purge, accountId: account).contains(id))
        try fm.removeItem(at: invalid)
        XCTAssertNotNil(BearyTombstonePropagation.applyRemotePurgesConfirmed(remote, accountId: account, admission: .fixture(account, scope: .transport, check: { true }), current: { true }))
        let remaining = try XCTUnwrap(BearyEntrySyncStore.strictReceiptEntries(accountId: account, matching: [id, other]))
        XCTAssertEqual(remaining.compactMap { $0.id }, [other])
    }

    func testLibraryCloudKitNamespacePreservesLegacyPDFAndRejectsAlias() throws {
        typealias Store = BearyDiaryAttachmentStore
        typealias Mapping = BearyCloudKitRecord
        let entry = UUID().uuidString
        let account = testAccountId
        let hash = BearyCrypto.sha256Hex(Data("test".utf8))
        let id = Store.shelfID(entry, account, hash)
        let row = BearyAttachmentSyncRecord(attachmentId: id, entryId: entry, contentHash: hash,
            fileName: DiaryStamp(x: 0.3,y: 0.4,width: 0.32,angle: 0,z: 1).name,
            storedName: "stlib1.\(account).1.pdf", size: 4, mimeType: "application/pdf", updatedAt: 7, deleted: 0)
        XCTAssertEqual(Mapping.attachmentRecordName(attachmentId: entry), "attach-" + entry)
        XCTAssertFalse(Mapping.acceptsLibraryRow(row, account: account + 1))
        guard DiaryStamp.enabled else {
            XCTAssertNil(Mapping.record(forAttachment: row))
            return
        }
        let record = try XCTUnwrap(Mapping.record(forAttachment: row))
        XCTAssertEqual(record.recordID.recordName, "library-v1-" + id)
        XCTAssertEqual(Mapping.attachment(from: record), row)
        let alias = CKRecord(recordType: record.recordType, recordID: CKRecord.ID(recordName: "attach-" + id))
        Mapping.update(alias, withAttachment: row)
        XCTAssertThrowsError(try Mapping.scopedAttachment(alias, account: account + 1))
        let pdf = BearyAttachmentSyncRecord(attachmentId: UUID().uuidString, entryId: entry, contentHash: hash,
            fileName: "fixture.pdf", storedName: UUID().uuidString + ".pdf", size: 4,
            mimeType: "application/pdf", updatedAt: 7, deleted: 0)
        let batch = [record, try XCTUnwrap(Mapping.record(forAttachment: pdf))]
        XCTAssertEqual(try batch.compactMap { try Mapping.scopedAttachment($0, account: account + 1) }, [pdf])
        XCTAssertEqual(try batch.compactMap { try Mapping.scopedAttachment($0, account: account) }, [row, pdf])
        XCTAssertNil(Mapping.attachment(from: alias))
    }

    func testExpiryWithCorruptTombstoneKeepsTrashAndMedia() throws {
        var item = BearySyncTestHelpers.makeTrashItem(id: "purge-fixture", deletedAtMs: 1735689600000)
        item.entrySnapshot = purgeEntry(item.id)
        XCTAssertTrue(BearyTrashSyncStore.saveAll(accountId: testAccountId, items: [item]))
        let dir = try XCTUnwrap(BearyDiaryAttachmentStore.entryDirectory(entryId: item.id, accountId: testAccountId))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("synthetic.pdf")
        let media = Data("synthetic fixture".utf8)
        try media.writeAtomically(to: file)
        let key = "beary.tombstone.pending.-1"
        UserDefaults.standard.set("unreadable table", forKey: key)
        let result = try XCTUnwrap(BearyTombstonePropagation.purgeExpiredTrash(
            admission: .fixture(testAccountId, check: { true }),
            accountId: testAccountId, retentionDays: 30, deviceOnlyOnly: false,
            nowMs: 1735689600000 + 31 * 24 * 3600 * 1000))
        XCTAssertTrue(result.purged.isEmpty)
        XCTAssertEqual(BearyTrashSyncStore.completeExportItems(accountId: testAccountId)?.map { $0.id }, [item.id])
        XCTAssertEqual(try Data(contentsOf: file), media)
        XCTAssertEqual(UserDefaults.standard.string(forKey: key), "unreadable table")
    }

    func testTrashRemovalDistinguishesMissingAndCorruptPrimary() throws {
        XCTAssertTrue(BearyTrashSyncStore.removeItem(accountId: testAccountId, entryId: "ref"))
        let item = BearySyncTestHelpers.makeTrashItem(id: "ref", deletedAtMs: 1735689600000)
        XCTAssertFalse(BearyTombstonePropagation.writePurge(accountId: testAccountId, admission: .fixture(testAccountId, check: { true }), item: item))
        XCTAssertTrue(BearyTombstoneStore.ids(.purge, accountId: testAccountId).isEmpty)
        XCTAssertTrue(BearyTrashSyncStore.saveAll(accountId: testAccountId, items: [item]))
        let url = try XCTUnwrap(BearyTrashSyncStore.fileURL(accountId: testAccountId))
        let backup = try XCTUnwrap(BearyTrashSyncStore.backupFileURL(accountId: testAccountId))
        if FileManager.default.fileExists(atPath: backup.path) { try FileManager.default.removeItem(at: backup) }
        try FileManager.default.copyItem(at: url, to: backup)
        let old = try Data(contentsOf: backup)
        let damaged = Data("bad trash".utf8)
        try damaged.writeAtomically(to: url)
        XCTAssertFalse(BearyTrashSyncStore.removeItem(accountId: testAccountId, entryId: item.id))
        XCTAssertFalse(BearyTombstonePropagation.writePurge(accountId: testAccountId, admission: .fixture(testAccountId, check: { true }), item: item))
        XCTAssertEqual(try Data(contentsOf: url), damaged)
        XCTAssertEqual(try Data(contentsOf: backup), old)
        XCTAssertTrue(BearyTombstoneStore.ids(.purge, accountId: testAccountId).isEmpty)
        try FileManager.default.removeItem(at: url)
        XCTAssertFalse(BearyTrashSyncStore.removeItem(accountId: testAccountId, entryId: item.id))
    }

    func testTrashTransactionDoesNotReplaceFutureOrBackupOnlyBucket() throws {
        let item = BearySyncTestHelpers.makeTrashItem(id: "existing-trash", deletedAtMs: 1735689600000)
        let entry = BearySyncTestHelpers.makeEntry(id: "new-trash", createdAtMs: 1735689600000)
        XCTAssertTrue(BearyTrashSyncStore.saveAll(accountId: testAccountId, items: [item]))
        let url = try XCTUnwrap(BearyTrashSyncStore.fileURL(accountId: testAccountId))
        let backup = try XCTUnwrap(BearyTrashSyncStore.backupFileURL(accountId: testAccountId))
        let original = try Data(contentsOf: url)
        var future = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
        future["schemaVersion"] = BearyStoreSchema.currentVersion + 1
        let futureBytes = try JSONSerialization.data(withJSONObject: future)
        try futureBytes.writeAtomically(to: url)
        XCTAssertFalse(BearyTrashSyncStore.removeItem(accountId: testAccountId, entryId: "missing"))
        XCTAssertFalse(BearyTrashSyncStore.prependDeleted(accountId: testAccountId, entry: entry,
                                                           retentionDays: 30, createBucketIfMissing: true))
        XCTAssertEqual(try Data(contentsOf: url), futureBytes)
        try original.writeAtomically(to: backup)
        try FileManager.default.removeItem(at: url)
        XCTAssertFalse(BearyTrashSyncStore.prependDeleted(accountId: testAccountId, entry: entry,
                                                           retentionDays: 30, createBucketIfMissing: true))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(try Data(contentsOf: backup), original)
    }

    func testTombstoneStoreKindOverridesAndPurgeSticks() {
        BearyTombstoneStore.record(.delete, entryId: "e1", accountId: testAccountId)
        XCTAssertEqual(BearyTombstoneStore.ids(.delete, accountId: testAccountId), ["e1"])
        // 恢复覆盖删除、删除再覆盖恢复：同一篇只记最新意图。
        BearyTombstoneStore.record(.restore, entryId: "e1", accountId: testAccountId)
        XCTAssertTrue(BearyTombstoneStore.ids(.delete, accountId: testAccountId).isEmpty)
        XCTAssertEqual(BearyTombstoneStore.ids(.restore, accountId: testAccountId), ["e1"])
        // purge 覆盖一切且不被后续 delete／restore 覆盖、clear 不清。
        BearyTombstoneStore.record(.purge, entryId: "e1", accountId: testAccountId)
        BearyTombstoneStore.record(.restore, entryId: "e1", accountId: testAccountId)
        BearyTombstoneStore.clear(.purge, entryId: "e1", accountId: testAccountId)
        XCTAssertEqual(BearyTombstoneStore.ids(.purge, accountId: testAccountId), ["e1"])
    }

    func testMergeDayPageSkipsLocalTrashTombstone() {
        // 本地墓碑在桶：远端旧副本拉回合并时整篇跳过，不复活。
        let entry = BearySyncTestHelpers.makeEntry(id: "gone", createdAtMs: 1735689600000)
        XCTAssertTrue(BearyTrashSyncStore.saveAll(accountId: testAccountId, items: [
            TrashItem(id: "gone", content: "x", createdAt: 1735689600000, publishAt: 1735689600000,
                      deletedAt: 1735689601000, daysLeft: 30, entrySnapshot: entry),
        ]))
        XCTAssertTrue(BearyEntrySyncStore.mergeDayPage(accountId: testAccountId, grouped: [
            "2025-01-01": [entry],
        ]))
        XCTAssertEqual(BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-01")?.count ?? 0, 0)
    }

    func testMergeDayPageSkipsPurgeTombstoneAndTrashMergeSkipsPurged() {
        BearyTombstoneStore.record(.purge, entryId: "gone", accountId: testAccountId)
        let entry = BearySyncTestHelpers.makeEntry(id: "gone", createdAtMs: 1735689600000)
        XCTAssertTrue(BearyEntrySyncStore.mergeDayPage(accountId: testAccountId, grouped: [
            "2025-01-01": [entry],
        ]))
        XCTAssertEqual(BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-01")?.count ?? 0, 0)
        // 远端 trash 旧副本不回桶。
        XCTAssertTrue(BearyTrashSyncStore.mergeTrashPage(accountId: testAccountId, items: [
            TrashItem(id: "gone", content: "x", createdAt: 1735689600000, publishAt: 1735689600000,
                      deletedAt: 1735689601000, daysLeft: 30),
        ]))
        XCTAssertEqual(BearyTrashSyncStore.loadAll(accountId: testAccountId)?.count ?? 0, 0)
    }


    // MARK: - 语音哈希引用保值／删除传播（本地化批4支16）

    func testVoiceKeyPreservedWhenIncomingNotNewer() {
        var entry = BearySyncTestHelpers.makeEntry(id: "v1", createdAtMs: 1735689600000)
        entry.voiceKey = String(repeating: "a", count: 64)
        entry.voiceDuration = 12
        entry.voiceFileExtension = "m4a"
        entry.updatedAt = 1735689600000
        XCTAssertTrue(BearyEntrySyncStore.saveDay(
            accountId: testAccountId, dayKey: "2025-01-01", entries: [entry]))
        // 旧路入盘版没带 voiceKey 且不更新：引用沿用旧盘，不洗掉。
        var incoming = BearySyncTestHelpers.makeEntry(id: "v1", createdAtMs: 1735689600000)
        incoming.updatedAt = 1735689600000
        XCTAssertTrue(BearyEntrySyncStore.saveDay(
            accountId: testAccountId, dayKey: "2025-01-01", entries: [incoming]))
        let loaded = BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-01")?.first
        XCTAssertEqual(loaded?.voiceKey, String(repeating: "a", count: 64))
        XCTAssertEqual(loaded?.voiceDuration, 12)
        XCTAssertEqual(loaded?.voiceFileExtension, "m4a")
    }

    func testVoiceRemovalPropagatesAndDeletesLocalVoiceFile() {
        var entry = BearySyncTestHelpers.makeEntry(id: "v2", createdAtMs: 1735689600000)
        entry.voiceKey = String(repeating: "b", count: 64)
        entry.voiceDuration = 8
        entry.voiceFileExtension = "m4a"
        entry.updatedAt = 1735689600000
        XCTAssertTrue(BearyEntrySyncStore.saveDay(
            accountId: testAccountId, dayKey: "2025-01-01", entries: [entry]))
        // 本地语音库放一份该篇录音。
        let base = BearyPaths.appSupport!
        let voiceDir = base.appendingPathComponent("beary_voice_-1", isDirectory: true)
        try! FileManager.default.createDirectory(at: voiceDir, withIntermediateDirectories: true)
        let voiceFile = voiceDir.appendingPathComponent("v2.m4a")
        XCTAssertTrue(FileManager.default.createFile(atPath: voiceFile.path, contents: Data("x".utf8)))
        defer { try? FileManager.default.removeItem(at: voiceDir) }
        // 对端严格更新版已移除语音：引用清掉、本地文件随删。
        var incoming = BearySyncTestHelpers.makeEntry(id: "v2", createdAtMs: 1735689600000)
        incoming.updatedAt = 1735689600000 + 60000
        XCTAssertTrue(BearyEntrySyncStore.saveDay(
            accountId: testAccountId, dayKey: "2025-01-01", entries: [incoming]))
        let loaded = BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-01")?.first
        XCTAssertNil(loaded?.voiceKey)
        XCTAssertFalse(FileManager.default.fileExists(atPath: voiceFile.path))
    }

    func testLocalUnknownVoicePreservesCurrentPrimaryAndBytes() throws {
        let ms = 1735689600000
        let id = "local-voice-refill"
        var actual = BearySyncTestHelpers.makeEntry(id: id, createdAtMs: ms, updatedAtMs: ms + 1000)
        actual.voiceKey = String(repeating: "b", count: 64)
        actual.voiceDuration = 13
        actual.voiceFileExtension = "m4a"
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: "2025-01-01", entries: [actual]))
        let directory = try XCTUnwrap(BearyPaths.appSupport).appendingPathComponent("beary_voice_-1", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent(id + ".m4a")
        let bytes = Data("synthetic replacement recording bytes".utf8)
        try bytes.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        var stale = BearySyncTestHelpers.makeEntry(id: id, createdAtMs: ms, updatedAtMs: ms + 60000)
        stale.content = "synthetic changed body"
        let result = try XCTUnwrap(BearyEntrySyncStore.commitLocalVoicePreservation(
            accountId: testAccountId, proposal: stale))
        XCTAssertEqual(result.content, stale.content)
        XCTAssertEqual(result.voiceKey, actual.voiceKey)
        XCTAssertEqual(result.voiceDuration, actual.voiceDuration)
        XCTAssertEqual(result.voiceFileExtension, actual.voiceFileExtension)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }

    func testLocalUnknownVoiceKeepsLegacyAndOrdinaryEmptyMetadata() throws {
        let ms = 1735689600000
        let ids = ["local-voice-legacy", "local-voice-no-recording", "local-voice-partial"]
        var legacy = BearySyncTestHelpers.makeEntry(id: ids[0], createdAtMs: ms, updatedAtMs: ms)
        legacy.voiceKey = "legacy-recording-key"
        legacy.voiceDuration = 7
        legacy.voiceFileExtension = "wav"
        let empty = BearySyncTestHelpers.makeEntry(id: ids[1], createdAtMs: ms, updatedAtMs: ms)
        var partial = BearySyncTestHelpers.makeEntry(id: ids[2], createdAtMs: ms, updatedAtMs: ms)
        partial.voiceDuration = 9
        partial.voiceFileExtension = "mp3"
        let originals = [legacy, empty, partial]
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: "2025-01-01", entries: originals))
        for original in originals {
            var edited = BearySyncTestHelpers.makeEntry(id: try XCTUnwrap(original.id), createdAtMs: ms, updatedAtMs: ms + 60000)
            edited.content = "synthetic text"
            let result = try XCTUnwrap(BearyEntrySyncStore.commitLocalVoicePreservation(
                accountId: testAccountId, proposal: edited))
            XCTAssertEqual(result.content, edited.content)
            XCTAssertEqual(result.voiceKey, original.voiceKey)
            XCTAssertEqual(result.voiceDuration, original.voiceDuration)
            XCTAssertEqual(result.voiceFileExtension, original.voiceFileExtension)
        }
    }

    func testLocalUnknownVoiceRespectsUnrelatedExistingMediaOverlay() throws {
        let ms = 1735689600000
        let id = "local-voice-overlay"
        var original = BearySyncTestHelpers.makeEntry(id: id, createdAtMs: ms, updatedAtMs: ms)
        original.images = [String(repeating: "a", count: 64)]
        original.voiceKey = String(repeating: "c", count: 64)
        original.voiceDuration = 14
        original.voiceFileExtension = "m4a"
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: "2025-01-01", entries: [original]))
        var proposal = BearySyncTestHelpers.makeEntry(id: id, createdAtMs: ms, updatedAtMs: ms)
        proposal.content = "synthetic same revision overlay"
        let result = try XCTUnwrap(BearyEntrySyncStore.commitLocalVoicePreservation(
            accountId: testAccountId, proposal: proposal))
        XCTAssertEqual(result.content, proposal.content)
        XCTAssertEqual(result.images, original.images)
        XCTAssertEqual(result.voiceKey, original.voiceKey)
    }

    func testLocalUnknownVoiceRejectsUnreadablePrimaryWithoutFallbackWrite() throws {
        let ms = 1735689600000
        let id = "local-voice-unreadable"
        var original = BearySyncTestHelpers.makeEntry(id: id, createdAtMs: ms, updatedAtMs: ms)
        original.voiceKey = String(repeating: "d", count: 64)
        original.voiceDuration = 10
        original.voiceFileExtension = "mp3"
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: "2025-01-01", entries: [original]))
        let primary = try XCTUnwrap(BearyEntrySyncStore.dayFileURL(accountId: testAccountId, dayKey: "2025-01-01"))
        let invalid = Data("invalid synthetic primary".utf8)
        try invalid.write(to: primary)
        XCTAssertNil(BearyEntrySyncStore.commitLocalVoicePreservation(
            accountId: testAccountId, proposal: original))
        XCTAssertEqual(try Data(contentsOf: primary), invalid)
    }

    func testLocalUnknownVoiceKeepsExistingDateMoveBehavior() throws {
        let ms = 1735689600000
        let id = "local-voice-moved"
        var original = BearySyncTestHelpers.makeEntry(id: id, createdAtMs: ms, updatedAtMs: ms)
        original.voiceKey = String(repeating: "e", count: 64)
        original.voiceDuration = 6
        original.voiceFileExtension = "m4a"
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: "2025-01-01", entries: [original]))
        var moved = BearySyncTestHelpers.makeEntry(id: id, createdAtMs: 1735776000000, updatedAtMs: ms + 60000)
        moved.content = "synthetic moved body"
        // The new same-day helper cannot authorize a date migration.
        XCTAssertNil(BearyEntrySyncStore.commitLocalVoicePreservation(accountId: testAccountId, proposal: moved))
        XCTAssertEqual(BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-01")?.first?.voiceKey, original.voiceKey)
        // Composer's date-moved branch still uses exactly the previous
        // generic upsert. Its legacy recording semantics are not changed here.
        XCTAssertTrue(BearyEntrySyncStore.upsertEntry(accountId: testAccountId, entry: moved, removeFromOtherDays: true))
        XCTAssertEqual(BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-02")?.first?.content, moved.content)
        XCTAssertNil(BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-02")?.first?.voiceKey)
        XCTAssertFalse(BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-01")?.contains { $0.id == id } ?? false)
    }

    func testLegacyRemovalRecoveryDoesNotTreatOldOriginalAsStagedRecording() throws {
        let ms = 1735689600000
        let id = "18B1602D-85C1-4E25-A61A-222222222222"
        var old = BearySyncTestHelpers.makeEntry(id: id, createdAtMs: ms, updatedAtMs: ms)
        old.voiceKey = String(repeating: "a", count: 64)
        old.voiceDuration = 7
        old.voiceFileExtension = "m4a"
        var current = old
        current.voiceKey = String(repeating: "b", count: 64)
        current.voiceDuration = 12
        current.updatedAt = ms + 1000
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: "2025-01-01", entries: [current]))
        var checkpoint = BearyDraftStore.BearyEditCheckpoint(entryId: id, accountId: testAccountId,
            content: "synthetic old checkpoint text", title: nil, weather: nil, temperature: nil, locationName: nil,
            locationDistrict: nil, locationLatitude: nil, locationLongitude: nil, images: [], updatedAt: 1)
        checkpoint.voiceRemoved = true
        // Same original stem, even written with different case, is not an
        // independent staged replacement.
        checkpoint.voice = BearyDraftVoiceItem(voiceId: id.lowercased(), duration: 7, fileExtension: "m4a")
        XCTAssertTrue(checkpoint.needsUnknownVoiceRefill)
        XCTAssertNil(checkpoint.stagedVoiceAfterUnknownRefill)
        let directory = try XCTUnwrap(BearyPaths.appSupport).appendingPathComponent("beary_voice_-1", isDirectory: true)
        let file = directory.appendingPathComponent(id + ".m4a")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        // No refill/item is promoted from A; saving the checkpoint text
        // preserves the actual primary B even while B has no local file.
        old.content = checkpoint.content
        old.updatedAt = ms + 60000
        let saved = try XCTUnwrap(BearyEntrySyncStore.commitLocalVoicePreservation(
            accountId: testAccountId, proposal: old))
        XCTAssertEqual(saved.voiceKey, current.voiceKey)
        XCTAssertEqual(saved.voiceDuration, current.voiceDuration)
        XCTAssertEqual(saved.content, checkpoint.content)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testUnknownVoiceRefillCheckpointRoundTripKeepsStagedIdentityAndUncertainty() throws {
        let originalId = "18B1602D-85C1-4E25-A61A-333333333333"
        let stagedId = "18B1602D-85C1-4E25-A61A-444444444444"
        var checkpoint = BearyDraftStore.BearyEditCheckpoint(entryId: originalId, accountId: testAccountId,
            content: "synthetic resumed text", title: nil, weather: nil, temperature: nil, locationName: nil,
            locationDistrict: nil, locationLatitude: nil, locationLongitude: nil, images: [], updatedAt: 1)
        checkpoint.voiceRemoved = true
        checkpoint.voice = BearyDraftVoiceItem(voiceId: stagedId, duration: 5, fileExtension: "m4a")
        XCTAssertEqual(checkpoint.stagedVoiceAfterUnknownRefill?.voiceId, stagedId)
        // Recovery downgrades the destructive flag, yet retains uncertainty
        // through subsequent checkpoints (another process death).
        checkpoint.voiceRemoved = false
        checkpoint.voiceRefillUnknown = true
        let restored = try JSONDecoder().decode(BearyDraftStore.BearyEditCheckpoint.self, from: JSONEncoder().encode(checkpoint))
        XCTAssertFalse(restored.voiceRemoved)
        XCTAssertTrue(restored.needsUnknownVoiceRefill)
        XCTAssertEqual(restored.stagedVoiceAfterUnknownRefill?.voiceId, stagedId)
        // Cancelling the staged replacement leaves no new removal intent.
        checkpoint.voice = nil
        let cancelled = try JSONDecoder().decode(BearyDraftStore.BearyEditCheckpoint.self, from: JSONEncoder().encode(checkpoint))
        XCTAssertTrue(cancelled.needsUnknownVoiceRefill)
        XCTAssertFalse(cancelled.voiceRemoved)
        XCTAssertNil(cancelled.stagedVoiceAfterUnknownRefill)
        checkpoint.voice = BearyDraftVoiceItem(voiceId: "../unsafe", duration: 5, fileExtension: "m4a")
        XCTAssertNil(checkpoint.stagedVoiceAfterUnknownRefill)
    }

    func testKnownAbsentVoiceDateMoveDoesNotInspectUnrelatedBadDay() throws {
        let ms = 1735689600000
        let next = 1735776000000
        let id = "date-known-no-voice"
        let original = BearySyncTestHelpers.makeEntry(id: id, createdAtMs: ms, updatedAtMs: ms)
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: "2025-01-01", entries: [original]))
        let unrelated = try XCTUnwrap(BearyEntrySyncStore.dayFileURL(accountId: testAccountId, dayKey: "2025-02-01"))
        let bad = Data("synthetic unreadable unrelated primary".utf8)
        try bad.write(to: unrelated)
        defer { try? FileManager.default.removeItem(at: unrelated) }
        XCTAssertTrue(BearyEntrySyncStore.dateMoveHasConfirmedAbsentVoice(accountId: testAccountId,
            original: original, destinationMs: next, recoveredUnknown: false))
        var updated = original
        updated.createdAt = next
        updated.content = "synthetic moved no recording"
        XCTAssertTrue(BearyEntrySyncStore.upsertEntry(accountId: testAccountId, entry: updated, removeFromOtherDays: true))
        XCTAssertEqual(BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-02")?.first?.content, updated.content)
        XCTAssertEqual(try Data(contentsOf: unrelated), bad)
        // A retry after primary movement succeeded is still a known-absent
        // legacy route, without demanding one unique row across all days.
        XCTAssertTrue(BearyEntrySyncStore.dateMoveHasConfirmedAbsentVoice(accountId: testAccountId,
            original: original, destinationMs: next, recoveredUnknown: false))
    }

    func testUnknownVoiceDateMoveAdmissionDeniesStaleOriginalAndKeepsBytes() throws {
        let ms = 1735689600000
        let next = 1735776000000
        let id = "date-unknown-actual-voice"
        let original = BearySyncTestHelpers.makeEntry(id: id, createdAtMs: ms, updatedAtMs: ms)
        var current = original
        current.voiceKey = String(repeating: "b", count: 64)
        current.voiceDuration = 8
        current.voiceFileExtension = "m4a"
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: "2025-01-01", entries: [current]))
        let directory = try XCTUnwrap(BearyPaths.appSupport).appendingPathComponent("beary_voice_-1", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent(id + ".m4a")
        let bytes = Data("synthetic voice file".utf8)
        try bytes.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertFalse(BearyEntrySyncStore.dateMoveHasConfirmedAbsentVoice(accountId: testAccountId,
            original: original, destinationMs: next, recoveredUnknown: false))
        XCTAssertEqual(BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-01")?.first?.voiceKey, current.voiceKey)
        XCTAssertNil(BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-02"))
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }

    func testNoMetadataLegacyVoiceBlocksUnknownDateMoveWithoutReadingAudio() throws {
        let ms = 1735689600000
        let next = 1735776000000
        let id = "date-legacy-unreadable-duration"
        let original = BearySyncTestHelpers.makeEntry(id: id, createdAtMs: ms, updatedAtMs: ms)
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: "2025-01-01", entries: [original]))
        let directory = try XCTUnwrap(BearyVoiceFileNaming.directory)
        let existed = FileManager.default.fileExists(atPath: directory.path)
        XCTAssertTrue(BearyEntrySyncStore.dateMoveHasConfirmedAbsentVoice(accountId: testAccountId,
            original: original, destinationMs: next, recoveredUnknown: false))
        XCTAssertEqual(FileManager.default.fileExists(atPath: directory.path), existed)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent(id + ".M4A")
        defer { try? FileManager.default.removeItem(at: file) }
        let synthetic = Data("not decodable audio; legacy recording evidence".utf8)
        try synthetic.write(to: file)
        XCTAssertFalse(BearyEntrySyncStore.dateMoveHasConfirmedAbsentVoice(accountId: testAccountId,
            original: original, destinationMs: next, recoveredUnknown: false))
        XCTAssertEqual(try Data(contentsOf: file), synthetic)
        XCTAssertNil(BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-02"))
        try FileManager.default.removeItem(at: file)
        XCTAssertTrue(BearyEntrySyncStore.dateMoveHasConfirmedAbsentVoice(accountId: testAccountId,
            original: original, destinationMs: next, recoveredUnknown: false))
    }

    func testRecoveredUnknownDateMoveKeepsCheckpointAndKnownLegacyMoveAllowed() throws {
        let ms = 1735689600000
        let next = 1735776000000
        let id = "date-recovered-unknown"
        let original = BearySyncTestHelpers.makeEntry(id: id, createdAtMs: ms, updatedAtMs: ms)
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: "2025-01-01", entries: [original]))
        var checkpoint = BearyDraftStore.BearyEditCheckpoint(entryId: id, accountId: testAccountId,
            content: "synthetic text still retained", title: nil, weather: nil, temperature: nil, locationName: nil,
            locationDistrict: nil, locationLatitude: nil, locationLongitude: nil, images: [], updatedAt: 1)
        checkpoint.diaryDate = "2025-01-02"
        checkpoint.voiceRefillUnknown = true
        let restored = try JSONDecoder().decode(BearyDraftStore.BearyEditCheckpoint.self, from: JSONEncoder().encode(checkpoint))
        XCTAssertTrue(restored.needsUnknownVoiceRefill)
        XCTAssertFalse(BearyEntrySyncStore.dateMoveHasConfirmedAbsentVoice(accountId: testAccountId,
            original: original, destinationMs: next, recoveredUnknown: restored.needsUnknownVoiceRefill))
        XCTAssertEqual(restored.diaryDate, "2025-01-02")
        XCTAssertEqual(restored.content, checkpoint.content)
        XCTAssertTrue(BearyEntrySyncStore.dateMoveHasConfirmedAbsentVoice(accountId: testAccountId,
            original: original, destinationMs: next, recoveredUnknown: false))
        // A real selected recording remains on the legacy move path, not this
        // admission gate. Preserve even its older non-hash reference.
        var withRecording = original
        withRecording.voiceKey = "legacy-recording-key"
        withRecording.voiceDuration = 7
        withRecording.voiceFileExtension = "wav"
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: "2025-01-01", entries: [withRecording]))
        withRecording.createdAt = next
        XCTAssertTrue(BearyEntrySyncStore.upsertEntry(accountId: testAccountId, entry: withRecording, removeFromOtherDays: true))
        XCTAssertEqual(BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-02")?.first?.voiceKey, "legacy-recording-key")
    }

    func testUnknownDateMoveAdmissionRejectsRelevantBackupAndMissingPrimary() throws {
        let ms = 1735689600000
        let next = 1735776000000
        let id = "date-related-backup"
        let original = BearySyncTestHelpers.makeEntry(id: id, createdAtMs: ms, updatedAtMs: ms)
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: "2025-01-01", entries: [original]))
        let backup = try XCTUnwrap(BearyEntrySyncStore.backupDir(accountId: testAccountId))
        try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: true)
        let backupDay = backup.appendingPathComponent("2025-01-01.json")
        var historical = original
        historical.voiceKey = String(repeating: "d", count: 64)
        historical.voiceDuration = 5
        historical.voiceFileExtension = "mp3"
        let bytes = try XCTUnwrap(BearyStoreSchema.encodeArray([historical], encoder: BearyJSON.encoder))
        try bytes.write(to: backupDay)
        defer { try? FileManager.default.removeItem(at: backupDay) }
        XCTAssertFalse(BearyEntrySyncStore.dateMoveHasConfirmedAbsentVoice(accountId: testAccountId,
            original: original, destinationMs: next, recoveredUnknown: false))
        XCTAssertEqual(try Data(contentsOf: backupDay), bytes)
        try XCTUnwrap(BearyStoreSchema.encodeArray([original], encoder: BearyJSON.encoder)).write(to: backupDay)
        XCTAssertTrue(BearyEntrySyncStore.dateMoveHasConfirmedAbsentVoice(accountId: testAccountId,
            original: original, destinationMs: next, recoveredUnknown: false))
        let primary = try XCTUnwrap(BearyEntrySyncStore.dayFileURL(accountId: testAccountId, dayKey: "2025-01-01"))
        try FileManager.default.removeItem(at: primary)
        XCTAssertFalse(BearyEntrySyncStore.dateMoveHasConfirmedAbsentVoice(accountId: testAccountId,
            original: original, destinationMs: next, recoveredUnknown: false))
    }

    func testUnknownDateMoveAdmissionRejectsTargetVoiceAndTombstone() throws {
        let ms = 1735689600000
        let next = 1735776000000
        let id = "date-target-voice"
        let original = BearySyncTestHelpers.makeEntry(id: id, createdAtMs: ms, updatedAtMs: ms)
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: "2025-01-01", entries: [original]))
        var target = original
        target.createdAt = next
        target.voiceDuration = 3
        target.voiceFileExtension = "mp3"
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: "2025-01-02", entries: [target]))
        XCTAssertFalse(BearyEntrySyncStore.dateMoveHasConfirmedAbsentVoice(accountId: testAccountId,
            original: original, destinationMs: next, recoveredUnknown: false))
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: "2025-01-02", entries: []))
        BearyTombstoneStore.record(.delete, entryId: id, accountId: testAccountId)
        XCTAssertFalse(BearyEntrySyncStore.dateMoveHasConfirmedAbsentVoice(accountId: testAccountId,
            original: original, destinationMs: next, recoveredUnknown: false))
    }

    func testEntryVoiceFieldsSnakeCaseRoundTrip() {
        let json = """
        {"id":"v3","created_at":1735689600000,"voice_key":"abc","voice_duration":9,"voice_file_extension":"mp3"}
        """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let entry = try! decoder.decode(Entry.self, from: Data(json.utf8))
        XCTAssertEqual(entry.voiceKey, "abc")
        XCTAssertEqual(entry.voiceDuration, 9)
        XCTAssertEqual(entry.voiceFileExtension, "mp3")
    }

    // MARK: - outbox 持久脏表（本地化批2支5）

    func testOutboxRejectedFailureWriteRetainsOnlyInProcessRetryReceipt() {
        let item = BearySyncOutbox.Item(entryId: "synthetic-e1", op: .save, attempts: 0,
            nextRetryAtMs: 1000, lastError: nil, updatedAtMs: 1000)
        let rejected = BearySyncOutbox.prepareFailure(items: [item], error: "synthetic-throttle",
            nowMs: 2000, jitterUnit: 0.5, minimumDelaySeconds: 600) { candidate in
            XCTAssertEqual(candidate.first?.attempts, 1)
            XCTAssertEqual(candidate.first?.nextRetryAtMs, 602_000)
            return false
        }
        XCTAssertEqual(rejected.matchedIDs, ["synthetic-e1"])
        XCTAssertFalse(rejected.persisted)
        XCTAssertEqual(rejected.automaticRetryAtMs, 602_000)
        let blocked = BearySyncOutbox.prepareFailure(items: [item], error: "synthetic-full",
            nowMs: 2000, jitterUnit: 0.5, blockedReason: "storageFull:icloud") { _ in false }
        XCTAssertFalse(blocked.persisted)
        XCTAssertNil(blocked.automaticRetryAtMs)
        XCTAssertEqual(blocked.retryAtMs, Int.max)
        let absent = BearySyncOutbox.prepareFailure(items: [item], entryIds: ["absent"],
            error: "synthetic", nowMs: 2000, jitterUnit: 0.5) { _ in
            XCTFail("no matching entry must not write")
            return true
        }
        XCTAssertFalse(absent.persisted)
        XCTAssertNil(absent.automaticRetryAtMs)
        let persisted = BearySyncOutbox.prepareFailure(items: [item], error: "synthetic",
            nowMs: 2000, jitterUnit: 0.5) { _ in true }
        XCTAssertTrue(persisted.persisted)
        XCTAssertEqual(persisted.automaticRetryAtMs, 32_000)
    }

    func testOutboxDelegateRejectedReceiptKeepsRetryAfterErrorRoundTrip() {
        let classified = BearySyncFailure(kind: .throttled, retryAfterSeconds: 600,
            failedEntryIds: ["synthetic-e1"], alreadyRecordedInOutbox: false,
            delegateOutboxHandled: true, delegateRetryAtMs: 602_000)
        XCTAssertEqual(APIError.syncFailure(classified).syncFailure, classified)
    }

    func testOutboxUpsertPersistsAndPreservesAttemptsOnReseed() {
        XCTAssertTrue(BearySyncOutbox.upsert(accountId: testAccountId, entryId: "e1", op: .save, nowMs: 1000))
        _ = BearySyncOutbox.markFailure(accountId: testAccountId, error: "boom", nowMs: 2000, jitterUnit: 0.5)
        // 重读即重启恢复口径：attempts／退避时刻／lastError 都在。
        var items = BearySyncOutbox.load(accountId: testAccountId)
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.first?.attempts, 1)
        XCTAssertEqual(items.first?.nextRetryAtMs, 2000 + 30_000)
        XCTAssertEqual(items.first?.lastError, "boom")
        // 同 op 重复播种不清失败计数。
        _ = BearySyncOutbox.reconcile(accountId: testAccountId, saves: ["e1"], deletes: [], nowMs: 3000)
        items = BearySyncOutbox.load(accountId: testAccountId)
        XCTAssertEqual(items.first?.attempts, 1)
        XCTAssertEqual(items.first?.nextRetryAtMs, 32_000)
    }

    func testOutboxOpFlipResetsAndDeleteWinsReconcile() {
        _ = BearySyncOutbox.upsert(accountId: testAccountId, entryId: "e1", op: .save, nowMs: 1000)
        _ = BearySyncOutbox.markFailure(accountId: testAccountId, error: "boom", nowMs: 2000, jitterUnit: 0.5)
        // 同 id 同时在 saves 与 deletes：delete 胜且是新意图，清零立即可试。
        let items = BearySyncOutbox.reconcile(accountId: testAccountId, saves: ["e1"], deletes: ["e1"], nowMs: 5000)
        XCTAssertEqual(items.first?.op, .delete)
        XCTAssertEqual(items.first?.attempts, 0)
        XCTAssertEqual(items.first?.nextRetryAtMs, 5000)
        XCTAssertNil(items.first?.lastError)
    }

    func testOutboxBackoffExponentialJitterAndCap() {
        // jitterUnit 0.5 即倍率 1.0：30→60→120 秒指数翻倍。
        XCTAssertEqual(BearySyncOutbox.backoffSeconds(attempts: 1, jitterUnit: 0.5), 30)
        XCTAssertEqual(BearySyncOutbox.backoffSeconds(attempts: 2, jitterUnit: 0.5), 60)
        XCTAssertEqual(BearySyncOutbox.backoffSeconds(attempts: 3, jitterUnit: 0.5), 120)
        // jitter 两端 0.8／1.2 倍，封顶 30 分钟不被 jitter 顶破。
        XCTAssertEqual(BearySyncOutbox.backoffSeconds(attempts: 1, jitterUnit: 0), 24, accuracy: 0.001)
        XCTAssertEqual(BearySyncOutbox.backoffSeconds(attempts: 1, jitterUnit: 1), 36, accuracy: 0.001)
        XCTAssertEqual(BearySyncOutbox.backoffSeconds(attempts: 20, jitterUnit: 1), 30 * 60)
    }

    func testOutboxBackoffGateOnlyWhenAllItemsBackingOff() {
        _ = BearySyncOutbox.upsert(accountId: testAccountId, entryId: "e1", op: .save, nowMs: 1000)
        // 新登记未失败：到期可跑，门不拦。
        XCTAssertNil(BearySyncOutbox.backoffUntilMs(items: BearySyncOutbox.load(accountId: testAccountId), nowMs: 1000))
        _ = BearySyncOutbox.markFailure(accountId: testAccountId, error: "boom", nowMs: 1000, jitterUnit: 0.5)
        XCTAssertEqual(BearySyncOutbox.backoffUntilMs(items: BearySyncOutbox.load(accountId: testAccountId), nowMs: 2000), 31_000)
        // 到期后门开。
        XCTAssertNil(BearySyncOutbox.backoffUntilMs(items: BearySyncOutbox.load(accountId: testAccountId), nowMs: 31_000))
        // 退避中来新脏篇：新篇到期，整轮不被旧退避拖住。
        _ = BearySyncOutbox.upsert(accountId: testAccountId, entryId: "e2", op: .save, nowMs: 2000)
        XCTAssertNil(BearySyncOutbox.backoffUntilMs(items: BearySyncOutbox.load(accountId: testAccountId), nowMs: 2000))
    }

    func testOutboxThrottledMinimumDelayAndBlockedStorageFull() {
        _ = BearySyncOutbox.upsert(accountId: testAccountId, entryId: "e1", op: .save, nowMs: 1000)
        // 限流 retryAfter 600 秒压过本地 30 秒退避。
        let retryAt = BearySyncOutbox.markFailure(
            accountId: testAccountId, error: "throttled", nowMs: 1000,
            jitterUnit: 0.5, minimumDelaySeconds: 600)
        XCTAssertEqual(retryAt, 1000 + 600_000)
        XCTAssertEqual(BearySyncOutbox.load(accountId: testAccountId).first?.nextRetryAtMs,
                       1000 + 600_000)
        // 空间满停自动重试：同路门恒拦（Int.max 哨兵），
        // 另一条路照常跑，不被 iCloud 满饿死。
        let blockedAt = BearySyncOutbox.markFailure(
            accountId: testAccountId, error: "storage full", nowMs: 2000,
            jitterUnit: 0.5, blockedReason: "storageFull:icloud")
        XCTAssertEqual(blockedAt, Int.max)
        let items = BearySyncOutbox.load(accountId: testAccountId)
        XCTAssertEqual(items.first?.blockedReason, "storageFull:icloud")
        XCTAssertEqual(BearySyncOutbox.backoffUntilMs(
            items: items, nowMs: 999_999_999, roadKey: "icloud"), Int.max)
        XCTAssertNil(BearySyncOutbox.backoffUntilMs(
            items: items, nowMs: 3000, roadKey: "lan"))
        // 两条路各有一条 blocked：本路仍拦，不被另一条路
        // 的 blocked 顺序放行。
        _ = BearySyncOutbox.upsert(accountId: testAccountId, entryId: "e2", op: .save, nowMs: 2500)
        _ = BearySyncOutbox.markFailure(
            accountId: testAccountId, entryIds: ["e2"], error: "storage full",
            nowMs: 2500, jitterUnit: 0.5, blockedReason: "storageFull:lan")
        let mixed = BearySyncOutbox.load(accountId: testAccountId)
        XCTAssertEqual(BearySyncOutbox.backoffUntilMs(
            items: mixed, nowMs: 3000, roadKey: "icloud"), Int.max)
        XCTAssertEqual(BearySyncOutbox.backoffUntilMs(
            items: mixed, nowMs: 3000, roadKey: "lan"), Int.max)
        _ = BearySyncOutbox.clear(accountId: testAccountId, entryIds: ["e2"], op: .save)
        // 手动重试后失败原因变了：普通记账清 blocked。
        _ = BearySyncOutbox.markFailure(accountId: testAccountId, error: "boom",
                                        nowMs: 4000, jitterUnit: 0.5)
        XCTAssertNil(BearySyncOutbox.load(accountId: testAccountId).first?.blockedReason)
    }

    func testOutboxPartialFailureMarksOnlyFailedItems() {
        _ = BearySyncOutbox.upsert(accountId: testAccountId, entryId: "e1", op: .save, nowMs: 1000)
        _ = BearySyncOutbox.upsert(accountId: testAccountId, entryId: "e2", op: .save, nowMs: 1000)
        // 部分失败逐条落队列：只记 e1，e2 不受牵连、门不拦。
        _ = BearySyncOutbox.markFailure(
            accountId: testAccountId, entryIds: ["e1"], error: "partial",
            nowMs: 1000, jitterUnit: 0.5)
        let items = BearySyncOutbox.load(accountId: testAccountId)
        XCTAssertEqual(items.first(where: { $0.entryId == "e1" })?.attempts, 1)
        XCTAssertEqual(items.first(where: { $0.entryId == "e2" })?.attempts, 0)
        XCTAssertNil(BearySyncOutbox.backoffUntilMs(items: items, nowMs: 2000))
    }

    func testOutboxClearMatchesOpAndPurgeRemovesFile() {
        _ = BearySyncOutbox.upsert(accountId: testAccountId, entryId: "e1", op: .save, nowMs: 1000)
        _ = BearySyncOutbox.upsert(accountId: testAccountId, entryId: "e2", op: .delete, nowMs: 1000)
        // op 对不上不摘（save 成功不摘同 id 的 delete 登记）。
        XCTAssertFalse(BearySyncOutbox.clear(accountId: testAccountId, entryIds: ["e2"], op: .save))
        XCTAssertEqual(BearySyncOutbox.load(accountId: testAccountId).count, 2)
        XCTAssertFalse(BearySyncOutbox.clear(accountId: testAccountId, entryIds: ["e1"], op: .save))
        XCTAssertTrue(BearySyncOutbox.clear(accountId: testAccountId, entryIds: ["e2"], op: .delete))
        _ = BearySyncOutbox.upsert(accountId: testAccountId, entryId: "e3", op: .save, nowMs: 1000)
        BearySyncOutbox.purge(accountId: -1) // 单桶共用一份，清表只认 -1
        XCTAssertTrue(BearySyncOutbox.load(accountId: testAccountId).isEmpty)
    }

    // MARK: - 断网回落本地篇判定（本地化批2支6）

    func testFallbackToLocalPublishOnlyForNetworkWithTransportAndAccount() {
        // 配路断网：回落本地待同步篇。
        XCTAssertTrue(BearyGuestPublishPolicy.shouldFallbackToLocalPublish(
            isNetworkError: true, deviceOnly: false, localBucket: false,
            hasTransport: true, accountId: 42))
        // 非网络失败不回落（401／服务端拒绝等真问题不藏成已发布）。
        XCTAssertFalse(BearyGuestPublishPolicy.shouldFallbackToLocalPublish(
            isNetworkError: false, deviceOnly: false, localBucket: false,
            hasTransport: true, accountId: 42))
        // 只留本机／游客本地桶本就走本地发布，不经失败回落。
        XCTAssertFalse(BearyGuestPublishPolicy.shouldFallbackToLocalPublish(
            isNetworkError: true, deviceOnly: true, localBucket: false,
            hasTransport: true, accountId: 42))
        XCTAssertFalse(BearyGuestPublishPolicy.shouldFallbackToLocalPublish(
            isNetworkError: true, deviceOnly: false, localBucket: true,
            hasTransport: true, accountId: -1))
        // 无 transport 时 start 已直接本地待同步，不经失败回落。
        XCTAssertFalse(BearyGuestPublishPolicy.shouldFallbackToLocalPublish(
            isNetworkError: true, deviceOnly: false, localBucket: false,
            hasTransport: false, accountId: 42))
        // 无发起账号不落桶（防待同步篇误绑游客桶）。
        XCTAssertFalse(BearyGuestPublishPolicy.shouldFallbackToLocalPublish(
            isNetworkError: true, deviceOnly: false, localBucket: false,
            hasTransport: true, accountId: nil))
    }

    // MARK: - 本地化批3支9：离线翻页按游标切本地存档

    func testLocalArchivePageCursorTiebreakSeenAndFilter() {
        // 存档（完整）：同毫秒两篇靠 id 倒序分先后，另有暗格篇与异标签篇。
        var archived = BearySyncTestHelpers.makeEntry(id: "arch", createdAtMs: 4000)
        archived.archived = 1
        archived.tags = ["t"]
        var taggedOld = BearySyncTestHelpers.makeEntry(id: "old", createdAtMs: 1000)
        taggedOld.tags = ["t"]
        var taggedTieB = BearySyncTestHelpers.makeEntry(id: "tie-b", createdAtMs: 3000)
        taggedTieB.tags = ["t"]
        var taggedTieA = BearySyncTestHelpers.makeEntry(id: "tie-a", createdAtMs: 3000)
        taggedTieA.tags = ["t"]
        var otherTag = BearySyncTestHelpers.makeEntry(id: "other", createdAtMs: 2000)
        otherTag.tags = ["x"]
        XCTAssertTrue(BearyEntrySyncStore.commitFullSync(accountId: testAccountId, grouped: [
            "2025-01-01": [archived, taggedTieB, taggedTieA, otherTag, taggedOld],
        ]))
        // 游标落在 tie-b：严格更旧才入页——同毫秒 tie-a 入、tie-b 本身
        // 与更新的 arch 不入；标签过滤去掉 other，seen 去掉已显示的 old。
        let page = BearyEntrySyncStore.localArchivePage(
            accountId: testAccountId, beforeCreatedAt: 3000, beforeId: "tie-b",
            limit: 20, seenIds: ["old"],
            include: { !$0.isArchived && ($0.tags ?? []).contains("t") })
        XCTAssertEqual(page?.entries.map({ $0.id }), ["tie-a"])
        XCTAssertEqual(page?.exhaustedArchive, true)
        // limit 切页：游标在 arch 之后、不限标签只滤暗格，一页 2 条，
        // 后面还有匹配篇，完整存档也不算切到底。
        let first = BearyEntrySyncStore.localArchivePage(
            accountId: testAccountId, beforeCreatedAt: 5000, beforeId: "zzz",
            limit: 2, seenIds: [],
            include: { !$0.isArchived })
        XCTAssertEqual(first?.entries.map({ $0.id }), ["tie-b", "tie-a"])
        XCTAssertEqual(first?.exhaustedArchive, false)
        // 接着上一页尾条游标切下一页，正好切完完整存档。
        let second = BearyEntrySyncStore.localArchivePage(
            accountId: testAccountId, beforeCreatedAt: 3000, beforeId: "tie-a",
            limit: 2, seenIds: ["tie-b", "tie-a"],
            include: { !$0.isArchived })
        XCTAssertEqual(second?.entries.map({ $0.id }), ["other", "old"])
        XCTAssertEqual(second?.exhaustedArchive, true)
    }

    func testLocalArchivePagePartialArchiveNotExhaustedAndMissingArchiveNil() {
        // 无存档：回 nil，调用方走原失败态。
        XCTAssertNil(BearyEntrySyncStore.localArchivePage(
            accountId: testAccountId, beforeCreatedAt: 5000, beforeId: "zzz",
            limit: 20, seenIds: [], include: { _ in true }))
        // 半截盘（只写日文件、无完整标记）：可读日照样切页，
        // 但切完不算到底——服务端可能还有没同步下来的篇。
        writeDayFileRaw(dayKey: "2025-01-01",
            entries: [BearySyncTestHelpers.makeEntry(id: "p1", createdAtMs: 1000)])
        BearyEntrySyncStore.removeCompletion(accountId: testAccountId)
        let page = BearyEntrySyncStore.localArchivePage(
            accountId: testAccountId, beforeCreatedAt: 5000, beforeId: "zzz",
            limit: 20, seenIds: [], include: { _ in true })
        XCTAssertEqual(page?.entries.map({ $0.id }), ["p1"])
        XCTAssertEqual(page?.exhaustedArchive, false)
    }

    // MARK: - 编辑器改日期归档（专家48第二批第5条）

    func testUpsertEntryMoveDayRemovesOldDayCopy() {
        // 原篇在 2025-01-02，改日期挪到 2025-01-01：旧日文件
        // 不留副本，新日只有一份，排序／月历只认新日期。
        let original = BearySyncTestHelpers.makeEntry(
            id: "move1", createdAtMs: 1735776000000, updatedAtMs: 1000)
        XCTAssertTrue(BearyEntrySyncStore.upsertEntry(accountId: testAccountId, entry: original))
        XCTAssertEqual(BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-02")?.count, 1)
        var moved = original
        moved.createdAt = 1735689600000
        moved.updatedAt = 2000
        XCTAssertTrue(BearyEntrySyncStore.upsertEntry(
            accountId: testAccountId, entry: moved, removeFromOtherDays: true))
        XCTAssertEqual(BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-02")?.count, 0)
        XCTAssertEqual(BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-01")?.map { $0.id }, ["move1"])
    }

    func testLoadReadableEntriesDedupKeepsNewestUpdatedAt() {
        // 改日期后同步收尾前旧日副本暂留：读侧去重取 updatedAt
        // 新者（新日期），不按 createdAt 序取到旧副本。
        let stale = BearySyncTestHelpers.makeEntry(
            id: "dup1", createdAtMs: 1735776000000, updatedAtMs: 1000, content: "old day")
        let moved = BearySyncTestHelpers.makeEntry(
            id: "dup1", createdAtMs: 1735689600000, updatedAtMs: 2000, content: "new day")
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: "2025-01-02", entries: [stale]))
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: "2025-01-01", entries: [moved]))
        let loaded = BearyEntrySyncStore.loadReadableEntries(
            accountId: testAccountId, requireCompletionMarker: false)
        XCTAssertEqual(loaded?.count, 1)
        XCTAssertEqual(loaded?.first?.content, "new day")
        XCTAssertEqual(loaded?.first?.createdAt, 1735689600000)
    }

    // MARK: - 本地化批3支10：地图登录账号存档与游客桶合并

    func testMergingArchiveEntriesGuestLeftover() {
        let accountNew = BearySyncTestHelpers.makeEntry(id: "a2", createdAtMs: 3000, content: "account")
        let accountOld = BearySyncTestHelpers.makeEntry(id: "a1", createdAtMs: 1000)
        // -1 残留：同 id 旧版（账号版胜）、缺席篇（并入并按序排）、
        // 示例篇（不并）、无 id 篇（不并）。
        let guestDuplicate = BearySyncTestHelpers.makeEntry(id: "a2", createdAtMs: 3000, content: "guest")
        let guestLeftover = BearySyncTestHelpers.makeEntry(id: "g1", createdAtMs: 2000)
        let sample = BearySyncTestHelpers.makeEntry(id: "sample-2", createdAtMs: 4000)
        var noId = BearySyncTestHelpers.makeEntry(id: "x", createdAtMs: 5000)
        noId.id = nil
        let merged = BearyEntrySyncStore.mergingArchiveEntries(
            into: [accountNew, accountOld],
            guest: [sample, noId, guestDuplicate, guestLeftover])
        XCTAssertEqual(merged.map({ $0.id }), ["a2", "g1", "a1"])
        XCTAssertEqual(merged.first?.content, "account")
        // 无可并篇时原样返回（顺序不动）；空 primary 只收残留篇。
        let unchanged = BearyEntrySyncStore.mergingArchiveEntries(
            into: [accountNew, accountOld], guest: [guestDuplicate, sample])
        XCTAssertEqual(unchanged.map({ $0.id }), ["a2", "a1"])
        let guestOnly = BearyEntrySyncStore.mergingArchiveEntries(
            into: [], guest: [guestLeftover, sample])
        XCTAssertEqual(guestOnly.map({ $0.id }), ["g1"])
    }

    // MARK: - 到期判定（2026-12-20 严重1 共享谓词）

    func testExpiredLocalItemPredicate() {
        let dayMs = 24 * 3600 * 1000
        let deletedAt = 1735689600000
        var deviceOnly = TrashItem(id: "d1", content: nil, createdAt: nil, publishAt: nil, deletedAt: deletedAt, daysLeft: 30)
        deviceOnly.isDeviceOnly = true
        let ordinary = TrashItem(id: "o1", content: nil, createdAt: nil, publishAt: nil, deletedAt: deletedAt, daysLeft: 30)
        let noDate = TrashItem(id: "n1", content: nil, createdAt: nil, publishAt: nil, deletedAt: nil, daysLeft: 30)
        // 满 30 天整即到期（与倒计时还剩 0 天同界）。
        XCTAssertTrue(BearyTrashSyncStore.isExpiredLocalItem(
            deviceOnly, retentionDays: 30, deviceOnlyOnly: true,
            nowMs: deletedAt + 30 * dayMs))
        XCTAssertFalse(BearyTrashSyncStore.isExpiredLocalItem(
            deviceOnly, retentionDays: 30, deviceOnlyOnly: true,
            nowMs: deletedAt + 30 * dayMs - 1))
        // 登录桶只清只留本机/本地独有，普通篇不动；游客整桶清。
        var pending = ordinary
        pending.isLocalOrigin = true
        XCTAssertTrue(BearyTrashSyncStore.isExpiredLocalItem(
            pending, retentionDays: 30, deviceOnlyOnly: true,
            nowMs: deletedAt + 31 * dayMs))
        XCTAssertTrue(pending.isSyncable)
        XCTAssertFalse(BearyTrashSyncStore.isExpiredLocalItem(
            ordinary, retentionDays: 30, deviceOnlyOnly: true,
            nowMs: deletedAt + 31 * dayMs))
        XCTAssertTrue(BearyTrashSyncStore.isExpiredLocalItem(
            ordinary, retentionDays: 30, deviceOnlyOnly: false,
            nowMs: deletedAt + 31 * dayMs))
        // 降档保护与无 deletedAt 永不清。
        XCTAssertFalse(BearyTrashSyncStore.isExpiredLocalItem(
            deviceOnly, retentionDays: 30, deviceOnlyOnly: true,
            nowMs: deletedAt + 31 * dayMs, protectedIds: ["d1"]))
        XCTAssertFalse(BearyTrashSyncStore.isExpiredLocalItem(
            noDate, retentionDays: 30, deviceOnlyOnly: false,
            nowMs: deletedAt + 365 * dayMs))
    }


    // MARK: - D23：schema 版本与逐条容错

    func testSaveDayWritesSchemaVersionAndLegacyBareArrayStillLoads() throws {
        let entry = BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: 1735689600000)
        XCTAssertTrue(BearyEntrySyncStore.saveDay(
            accountId: testAccountId, dayKey: "2025-01-01", entries: [entry]))
        let url = try XCTUnwrap(BearyEntrySyncStore.dayFileURL(
            accountId: testAccountId, dayKey: "2025-01-01"))
        let written = try Data(contentsOf: url)
        XCTAssertEqual(BearyStoreSchema.version(in: written), BearyStoreSchema.currentVersion)
        // 无版本裸数组旧格式照常读。
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        try encoder.encode([entry]).writeAtomically(to: url)
        XCTAssertEqual(BearyEntrySyncStore.loadDay(
            accountId: testAccountId, dayKey: "2025-01-01")?.first?.id, "e1")
    }

    func testLoadDaySalvagesGoodEntriesAndQuarantinesBadItem() throws {
        let entry = BearySyncTestHelpers.makeEntry(id: "good", createdAtMs: 1735689600000)
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let goodObject = try JSONSerialization.jsonObject(with: encoder.encode(entry))
        let bad: [String: Any] = ["__notAnEntry": true, "created_at": "not-a-number"]
        let data = try JSONSerialization.data(withJSONObject: [goodObject, bad])
        let url = try XCTUnwrap(BearyEntrySyncStore.dayFileURL(
            accountId: testAccountId, dayKey: "2025-01-01"))
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.writeAtomically(to: url)
        // 一条坏记录不拖垮整天：好篇照常读，坏条原始 JSON 进隔离文件。
        XCTAssertEqual(BearyEntrySyncStore.loadDay(
            accountId: testAccountId, dayKey: "2025-01-01")?.map { $0.id }, ["good"])
        let names = try FileManager.default.contentsOfDirectory(
            atPath: url.deletingLastPathComponent().path)
        let quarantined = names.filter { $0.hasPrefix("2025-01-01.json.bad-") }
        XCTAssertEqual(quarantined.count, 1)
        let quarantineData = try Data(contentsOf:
            url.deletingLastPathComponent().appendingPathComponent(quarantined[0]))
        XCTAssertTrue(String(decoding: quarantineData, as: UTF8.self).contains("__notAnEntry"))
        // 重复读不重复隔离（内容寻址）。
        _ = BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-01")
        let namesAgain = try FileManager.default.contentsOfDirectory(
            atPath: url.deletingLastPathComponent().path)
        XCTAssertEqual(namesAgain.filter { $0.hasPrefix("2025-01-01.json.bad-") }.count, 1)
    }

    func testNewerSchemaDayFileIsReadOnly() throws {
        let entry = BearySyncTestHelpers.makeEntry(id: "future", createdAtMs: 1735689600000)
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let itemObject = try JSONSerialization.jsonObject(with: encoder.encode(entry))
        let envelope: [String: Any] = [
            "schemaVersion": BearyStoreSchema.currentVersion + 1,
            "items": [itemObject],
        ]
        let data = try JSONSerialization.data(withJSONObject: envelope)
        let url = try XCTUnwrap(BearyEntrySyncStore.dayFileURL(
            accountId: testAccountId, dayKey: "2025-01-01"))
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.writeAtomically(to: url)
        // 只读：内容照常读；覆盖写与整盘换盘都拒绝、原文件不变。
        XCTAssertEqual(BearyEntrySyncStore.loadDay(
            accountId: testAccountId, dayKey: "2025-01-01")?.first?.id, "future")
        XCTAssertTrue(BearyEntrySyncStore.writeCompletion(accountId: testAccountId, entryCount: 1))
        XCTAssertNil(BearyDiaryBookStore.completeExportEntries(accountId: testAccountId))
        XCTAssertFalse(BearyEntrySyncStore.saveDay(
            accountId: testAccountId, dayKey: "2025-01-01", entries: []))
        XCTAssertFalse(BearyEntrySyncStore.commitFullSync(
            accountId: testAccountId, grouped: ["2025-01-01": []]))
        XCTAssertFalse(BearyEntrySyncStore.finalizeDay(
            accountId: testAccountId, dayKey: "2025-01-01", entryIds: []))
        XCTAssertEqual(try Data(contentsOf: url), data)
    }

    func testNewerSchemaTrashFileIsReadOnly() throws {
        XCTAssertTrue(BearyTrashSyncStore.saveAll(
            accountId: testAccountId,
            items: [BearySyncTestHelpers.makeTrashItem(id: "t1", deletedAtMs: 1735689600000)]))
        let url = try XCTUnwrap(BearyTrashSyncStore.fileURL(accountId: testAccountId))
        let written = try Data(contentsOf: url)
        XCTAssertEqual(BearyStoreSchema.version(in: written), BearyStoreSchema.currentVersion)
        // 模拟新版写的回收站：版本 +1 后本版只读不写。
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: written) as? [String: Any])
        object["schemaVersion"] = BearyStoreSchema.currentVersion + 1
        let futureData = try JSONSerialization.data(withJSONObject: object)
        try futureData.writeAtomically(to: url)
        XCTAssertEqual(BearyTrashSyncStore.loadAll(accountId: testAccountId)?.first?.id, "t1")
        XCTAssertNil(BearyTrashSyncStore.completeExportItems(accountId: testAccountId))
        XCTAssertFalse(BearyTrashSyncStore.saveAll(accountId: testAccountId, items: []))
        XCTAssertEqual(try Data(contentsOf: url), futureData)
    }
}

// MARK: - D24 设备时钟快一年：入库钳制与保留期

final class BearyClockClampTests: XCTestCase {
    private let testAccountId = 987654322
    private let dayMs: Int64 = 24 * 60 * 60 * 1000

    override func setUp() {
        super.setUp()
        BearyClockClamp.resetForTests()
        BearySyncTestHelpers.purgeSyncStores(accountId: testAccountId)
        XCTAssertTrue(BearyBookmarkSyncStore.clearLocalBookmarkTables())
    }

    override func tearDown() {
        BearySyncTestHelpers.purgeSyncStores(accountId: testAccountId)
        XCTAssertTrue(BearyBookmarkSyncStore.clearLocalBookmarkTables())
        BearyClockClamp.resetForTests()
        super.tearDown()
    }

    func testFutureYearClampsToNowPlusToleranceAndRecordsOriginal() {
        let now: Int64 = 1_800_000_000_000
        let future = now + 365 * dayMs
        let clamped = BearyClockClamp.clampMs(
            future, kind: "entry", id: "e-future",
            field: "updatedAt", nowMs: now)
        XCTAssertEqual(clamped, now + BearyClockClamp.toleranceMs)
        XCTAssertEqual(
            BearyClockClamp.recordedOriginalMs(
                kind: "entry", id: "e-future", field: "updatedAt"),
            future)
    }

    func testSameOriginalReingestedDoesNotSlideForward() {
        let now: Int64 = 1_800_000_000_000
        let future = now + 365 * dayMs
        let first = BearyClockClamp.clampMs(
            future, kind: "entry", id: "e-sticky",
            field: "updatedAt", nowMs: now)
        // 三天后再拉到同一原始值：回首次钳后值，不随 now 滑动，
        // 容差过后的本机真实编辑才追得上。
        let again = BearyClockClamp.clampMs(
            future, kind: "entry", id: "e-sticky",
            field: "updatedAt", nowMs: now + 3 * dayMs)
        XCTAssertEqual(again, first)
        XCTAssertLessThan(again, now + 3 * dayMs)
        // 本机时间追近原始值、落入容差内时也不跳回原始值。
        let nearOriginal = BearyClockClamp.clampMs(
            future, kind: "entry", id: "e-sticky",
            field: "updatedAt", nowMs: future - dayMs / 2)
        XCTAssertEqual(nearOriginal, first)
    }

    func testWithinToleranceAndPastUnchanged() {
        let now: Int64 = 1_800_000_000_000
        XCTAssertEqual(
            BearyClockClamp.clampMs(
                now + dayMs - 1, kind: "entry", id: "e-soon",
                field: "createdAt", nowMs: now),
            now + dayMs - 1)
        XCTAssertEqual(
            BearyClockClamp.clampMs(
                now - 365 * dayMs, kind: "entry", id: "e-past",
                field: "createdAt", nowMs: now),
            now - 365 * dayMs)
        XCTAssertNil(BearyClockClamp.recordedOriginalMs(
            kind: "entry", id: "e-soon", field: "createdAt"))
    }

    func testRetentionStartTreatsFutureDeletedAtAsNow() {
        let now: Int64 = 1_800_000_000_000
        XCTAssertEqual(
            BearyClockClamp.retentionStartMs(
                deletedAtMs: now + 365 * dayMs, nowMs: now),
            now)
        XCTAssertEqual(
            BearyClockClamp.retentionStartMs(
                deletedAtMs: now - dayMs, nowMs: now),
            now - dayMs)
    }

    func testGroupByDayFutureEntryLandsInClampedDay() {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let futureMs = nowMs + 365 * dayMs
        let entry = BearySyncTestHelpers.makeEntry(
            id: "e-future-day", createdAtMs: Int(futureMs),
            updatedAtMs: Int(futureMs))
        let grouped = BearyEntrySyncStore.groupByDay([entry])
        XCTAssertEqual(grouped.skippedCount, 0)
        XCTAssertEqual(grouped.grouped.count, 1)
        let stored = grouped.grouped.values.first?.first
        XCTAssertNotNil(stored)
        XCTAssertLessThanOrEqual(
            Int64(stored?.createdAt ?? 0),
            nowMs + BearyClockClamp.toleranceMs + 60_000)
        let futureDayKey = BearyBeijingDay.dayKey(
            ofMs: Int(futureMs), tzName: entry.tzName)
        XCTAssertNotEqual(grouped.grouped.keys.first, futureDayKey)
    }

    func testFutureBookmarkDoesNotWinForever() {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let future = BearyBookmarkSyncRecord(
            entryId: "e-mark", bookmarkedAt: nowMs + 365 * dayMs,
            deleted: 0)
        XCTAssertTrue(BearyBookmarkSyncStore.applyRemote(
            [future], accountId: testAccountId))
        let stored = BearyBookmarkSyncStore.allRecords(
            accountId: testAccountId).first
        XCTAssertNotNil(stored)
        XCTAssertLessThanOrEqual(
            stored?.bookmarkedAt ?? 0,
            nowMs + BearyClockClamp.toleranceMs + 60_000)
        // 容差过后的真实取消收藏（时间戳大于钳后值）能胜出。
        let unmark = BearyBookmarkSyncRecord(
            entryId: "e-mark",
            bookmarkedAt: (stored?.bookmarkedAt ?? 0) + 1000,
            deleted: 1)
        XCTAssertTrue(BearyBookmarkSyncStore.applyRemote(
            [unmark], accountId: testAccountId))
        XCTAssertEqual(
            BearyBookmarkSyncStore.allRecords(
                accountId: testAccountId).first?.deleted, 1)
    }

    func testFutureTrashItemExpiresByClampedRetention() {
        let nowMs = Int(Date().timeIntervalSince1970 * 1000)
        let item = BearySyncTestHelpers.makeTrashItem(
            id: "t-future",
            deletedAtMs: nowMs + Int(365 * dayMs))
        XCTAssertTrue(BearyTrashSyncStore.saveAll(
            accountId: testAccountId, items: [item]))
        let stored = BearyTrashSyncStore.loadAll(
            accountId: testAccountId)?.first
        XCTAssertLessThanOrEqual(
            Int64(stored?.deletedAt ?? 0),
            Int64(nowMs) + BearyClockClamp.toleranceMs + 60_000)
        // 钳后删除时间 + 30 天保留期已过：本地清理能清掉，
        // 不再等未来一年。
        let kept = BearyTrashSyncStore.purgeExpiredLocalItems(
            accountId: testAccountId, retentionDays: 30,
            deviceOnlyOnly: false,
            nowMs: nowMs + Int(32 * dayMs))
        XCTAssertEqual(kept?.count, 0)
    }
}

/// Local only: exercise the actual shared admission helper, not Core Spotlight.
final class BearyPrivacySubmissionFenceTests: XCTestCase {
    func testSubmissionCannotUseInflightOrObsoletePublication() throws {
        let fence = BearyPeoplePublicationFence()
        let initial = try XCTUnwrap(fence.current())
        var calls = 0
        XCTAssertTrue(fence.performIfCurrent(initial) { calls += 1 })
        fence.begin()
        XCTAssertFalse(fence.performIfCurrent(initial) { calls += 1 })
        fence.end()
        XCTAssertFalse(fence.performIfCurrent(initial) { calls += 1 })
        let renewed = try XCTUnwrap(fence.current())
        XCTAssertTrue(fence.performIfCurrent(renewed) { calls += 1 })
        XCTAssertEqual(calls, 2)
    }
}

#if DEBUG
final class BearySampleInstallTests: XCTestCase {
    private typealias Store = BearyEntrySyncStore
    private let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    private var live: URL { root.appendingPathComponent("live") }
    private var backup: URL { root.appendingPathComponent("backup") }
    private var marker: URL { live.appendingPathComponent(Store.completionMarkerName) }
    private var first: URL { live.appendingPathComponent("2025-01-03.json") }
    private let fence = BearyPeoplePublicationFence()
    private let times = [1735862401000, 1735776001000, 1735689601000]
    private var samples: [Entry] {
        Entry.sampleEntryIds.sorted().enumerated().map { index, id in
            var row = BearySyncTestHelpers.makeEntry(id: id, createdAtMs: times[index])
            row.authorId = -1
            row.isMine = true
            row.visibility = "private"
            row.tzName = "UTC"
            return row
        }
    }

    override func setUpWithError() throws {
        try FileManager.ensureDirectory(at: live)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func snapshot() throws -> Store.RowSnapshot {
        Store.RowSnapshot(publication: try XCTUnwrap(fence.current()), trash: 0,
                          tombstones: BearyTombstoneStore.currentPeopleExposureRevision())
    }

    private func runSeed(_ input: [Entry]? = nil, force: Bool = false, blocked: Set<String> = [],
                         records: [String: BearyTombstoneStore.Kind] = [:], trash: [TrashItem] = [],
                         source: Store.RowSnapshot? = nil, authorize: (Int) -> Bool = { _ in true },
                         after: () -> Void = {}, notify: () -> Void = {},
                         beforeCreate: () -> Void = {}, beforeRevision: () -> Void = {}) throws -> Int? {
        let original = try (source ?? snapshot())
        return Store.testSamples(in: live, backup: backup, samples: input ?? samples, force: force,
            blocked: blocked, records: records, trash: trash, source: original,
            fence: fence, authorized: authorize, didInstall: after, notify: notify,
            beforeCreate: beforeCreate, beforeRevision: beforeRevision)
    }

    func testDAVEmptyArchiveUsesExistingFencedPublicationOnly() throws {
        func empty(allowed: Bool = true) throws -> Int? {
            Store.testSamples(in:live,backup:backup,samples:[],force:false,blocked:[],
                source:try snapshot(),fence:fence,authorized:{_ in allowed},didInstall:{},emptyOnly:true)
        }
        XCTAssertNil(try empty(allowed:false))
        XCTAssertFalse(FileManager.default.fileExists(atPath:marker.path))
        try FileManager.default.createDirectory(at:backup,withIntermediateDirectories:false)
        XCTAssertNil(try empty())
        try FileManager.default.removeItem(at:backup)
        let value = try XCTUnwrap(empty())
        XCTAssertEqual(value,fence.current())
        let proof = try Data(contentsOf:marker)
        XCTAssertEqual(Store.strictLocalCompletionMarker(from:proof)?.entryCount,0)
        XCTAssertEqual(try empty(),value)
        XCTAssertEqual(try Data(contentsOf:marker),proof)
    }

    func testFirstInstallAndNoOpReceiptWithMissingDirectory() throws {
        try FileManager.default.removeItem(at: live)
        let installed = try XCTUnwrap(runSeed())
        XCTAssertEqual(installed, fence.current())
        let bytes = try Data(contentsOf: marker)
        XCTAssertEqual(Store.strictLocalCompletionMarker(from: bytes)?.entryCount, 3)
        XCTAssertEqual(try runSeed(after: { XCTFail("must not rewrite") }), installed)
        XCTAssertEqual(try Data(contentsOf: marker), bytes)
    }

    func testInterruptedSeedReopensWithLockedEditAndIndependentDeletionEvidence() throws {
        var open = true
        XCTAssertNil(try runSeed(authorize: { _ in open }, after: { open = false }))
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.path))
        var edited = samples[0]
        edited.content = "offline edit"
        edited.faceLocked = 1
        edited.faceLockedAt = 93
        let bytes = try BearyJSON.encoder.encode([edited])
        try bytes.writeAtomically(to: first)
        let missing = try XCTUnwrap(samples[1].id)
        let item = BearySyncTestHelpers.makeTrashItem(id: missing, deletedAtMs: times[0] + 1)
        func reopen(_ records: [String: BearyTombstoneStore.Kind], _ trash: [TrashItem]) throws -> Int? {
            let fresh = BearyPeoplePublicationFence()
            let source = Store.RowSnapshot(publication: try XCTUnwrap(fresh.current()), trash: 0,
                tombstones: BearyTombstoneStore.currentPeopleExposureRevision())
            return Store.testSamples(in: live, backup: backup, samples: samples, force: false,
                blocked: [], records: records, trash: trash, source: source, fence: fresh,
                authorized: { _ in true }, didInstall: { XCTFail("unexpected reinstall") })
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: live.path).sorted()
        XCTAssertFalse(names.contains(Store.completionMarkerName))
        XCTAssertFalse(names.contains("2025-01-02.json"))
        for useTrash in [false, true] {
            XCTAssertNil(try reopen(useTrash ? [:] : [missing: .delete], useTrash ? [item] : []))
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: live.path).sorted(), names)
            XCTAssertEqual(try Data(contentsOf: first), bytes)
        }
        XCTAssertNotNil(try runSeed())
        let receipt = try Data(contentsOf: marker)
        XCTAssertEqual(Store.strictLocalCompletionMarker(from: receipt)?.entryCount, 3)
        XCTAssertNotNil(try reopen([:], []))
        XCTAssertEqual(try Data(contentsOf: marker), receipt)
        XCTAssertEqual(try Data(contentsOf: first), bytes)
    }

    func testInterruptedRetryKeepsExistingEditedLockedSampleEvenWithoutMarker() throws {
        var active = true
        XCTAssertNil(try runSeed(authorize: { _ in active }, after: { active = false }))
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        var changed = samples[0]
        changed.content = "changed after interruption"
        changed.faceLocked = 1
        changed.faceLockedAt = 91
        let edited = try BearyJSON.encoder.encode([changed])
        try edited.writeAtomically(to: first)
        XCTAssertNotNil(try runSeed())
        XCTAssertEqual(try Data(contentsOf: first), edited)
    }

    func testUnmarkedRealRowsBlockAutomaticSeedAndManualInsertPreservesBytesAndSort() throws {
        var rows = [Entry]()
        for shift in [1, -1, -2] {
            var row = BearySyncTestHelpers.makeEntry(id: "real-\(shift)", createdAtMs: times[0] + shift)
            row.tzName = "UTC"
            row.content = #"text, \"quoted\" [{]} \"#
            row.images = ["nested,1", "nested,2"]
            rows.append(row)
        }
        let raw = try rows.map { row -> Data in
            var value = try BearyJSON.encoder.encode(row)
            value.removeLast()
            value.append(Data(#","opaque":{"number":12345678901234567890123}}"#.utf8))
            return value
        }
        let original = Data(#"{"schemaVersion":1,"items":["#.utf8) + Data(raw.joined(separator: Data([44]))) + Data("]}".utf8)
        try original.writeAtomically(to: first)
        XCTAssertNil(try runSeed())
        XCTAssertNil(try runSeed(force: true))
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        XCTAssertEqual(try Data(contentsOf: first), original)
        try mark(2)
        XCTAssertNil(try runSeed(force: true))
        try mark(3)
        XCTAssertNotNil(try runSeed(force: true))
        let actual = try Data(contentsOf: first)
        for value in raw { XCTAssertNotNil(actual.range(of: value)) }
        let day = try XCTUnwrap(BearyStoreSchema.decodeArrayForCompleteExport(Entry.self, from: actual, decoder: BearyJSON.decoder))
        XCTAssertEqual(day.compactMap { $0.id }, ["real-1", "sample-1", "real--1", "real--2"])
        XCTAssertEqual(Store.strictLocalCompletionMarker(from: try Data(contentsOf: marker))?.entryCount, 6)
    }

    private func mark(_ count: Int, in directory: URL? = nil) throws {
        let value = Store.EntrySyncCompletion(accountId: -1, entryCount: count, syncedAtMs: 1)
        let bytes = try XCTUnwrap(BearyStoreSchema.encodeObject(value, encoder: JSONEncoder()))
        try bytes.writeAtomically(to: (directory ?? live).appendingPathComponent(Store.completionMarkerName))
    }

    private func real(_ id: String) -> Entry {
        var row = BearySyncTestHelpers.makeEntry(id: id, createdAtMs: times[0], updatedAtMs: times[0] + 1)
        row.tzName = "UTC"
        row.authorId = -1
        return row
    }

    private func putPrior(_ rows: [Entry]) throws {
        try FileManager.ensureDirectory(at: backup)
        try BearyJSON.encoder.encode(rows).writeAtomically(to: backup.appendingPathComponent(first.lastPathComponent))
    }

    func testSameDayMissingRealRowNeverCertifiedByEitherMarkerOrSamplePresence() throws {
        var edited = samples[0]
        edited.content = "keep exactly"
        let bytes = try BearyJSON.encoder.encode([edited])
        try bytes.writeAtomically(to: first)
        try putPrior([edited, real("B")])
        XCTAssertNil(try runSeed(force: true))
        XCTAssertNil(try runSeed())
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        try mark(1)
        let oldMarker = try Data(contentsOf: marker)
        XCTAssertNil(try runSeed(force: true))
        try mark(2, in: backup)
        XCTAssertNil(try runSeed(force: true))
        XCTAssertEqual(try Data(contentsOf: marker), oldMarker)
        XCTAssertEqual(try Data(contentsOf: first), bytes)
        try FileManager.default.removeItem(at: marker)
        XCTAssertNil(try runSeed(force: true))
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: live.path).count, 1)
    }

    func testSameDayOrdinaryABlocksUntilBIsIndependentlyRecovered() throws {
        let a = real("A"), b = real("B")
        let original = try BearyJSON.encoder.encode([a])
        try original.writeAtomically(to: first)
        try putPrior([a, b])
        XCTAssertNil(try runSeed(force: true))
        try mark(1)
        XCTAssertNil(try runSeed(force: true))
        XCTAssertEqual(try Data(contentsOf: first), original)
        try BearyJSON.encoder.encode([a, b]).writeAtomically(to: first)
        try mark(2)
        var count = 0
        XCTAssertNil(try runSeed(force: true, authorize: { _ in count == 0 }, after: { count += 1 }))
        XCTAssertEqual(count, 1)
        let day = try Data(contentsOf: first)
        XCTAssertNotNil(try runSeed(force: true))
        XCTAssertEqual(try Data(contentsOf: first), day)
        XCTAssertEqual(Store.strictLocalCompletionMarker(from: try Data(contentsOf: marker))?.entryCount, 5)
    }

    func testDeleteRequiresSnapshotOrPurgeAndRestoreVetoesEvenMatchingTrash() throws {
        let b = real("B")
        try putPrior([b])
        var item = BearySyncTestHelpers.makeTrashItem(id: "B", deletedAtMs: times[0] + 20)
        XCTAssertNil(try runSeed(force: true, records: ["B": .delete]))
        XCTAssertNil(try runSeed(trash: [item]))
        var snapshot = b
        snapshot.isMine = true
        var stale = snapshot
        stale.content = "different same revision"
        item.entrySnapshot = stale
        XCTAssertNil(try runSeed(trash: [item]))
        item.entrySnapshot = snapshot
        XCTAssertNil(try runSeed(records: ["B": .restore], trash: [item]))
        XCTAssertNil(try runSeed(trash: [item, item]))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: live.path).isEmpty)
        XCTAssertNotNil(try runSeed(trash: [item]))
        XCTAssertEqual(Store.strictLocalCompletionMarker(from: try Data(contentsOf: marker))?.entryCount, 3)
    }

    func testPurgedOrdinaryDayCanBeAbsentButSampleMayNeverResurrect() throws {
        try putPrior([real("B")])
        XCTAssertNil(try runSeed(force: true, records: ["B": .purge, "sample-1": .purge]))
        XCTAssertNotNil(try runSeed(force: true, records: ["B": .purge]))
        XCTAssertEqual(Store.strictLocalCompletionMarker(from: try Data(contentsOf: marker))?.entryCount, 3)
    }

    func testNewBackupBetweenDayAndMarkerStopsCertification() throws {
        var changed = false
        XCTAssertNil(try runSeed(force: true, after: {
            guard !changed else { return }
            changed = true
            do { try self.putPrior([self.real("B")]) } catch { XCTFail("fixture failed") }
        }))
        XCTAssertTrue(changed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        XCTAssertNil(try runSeed(force: true))
        XCTAssertNotNil(try runSeed(force: true, records: ["B": .purge]))
    }

    func testTimelineSyncRefreshSerializesBurstsAndRetiredTokensCannotReleaseNewRead() throws {
        var gate = Store.TimelineSyncRefreshGate()
        gate.noteSyncCompletion()
        XCTAssertNil(gate.request(blocked: true))
        XCTAssertTrue(gate.pending)
        let first = try XCTUnwrap(gate.request(blocked: false))
        XCTAssertFalse(gate.pending)
        for _ in 0..<5 {
            gate.noteSyncCompletion()
            XCTAssertNil(gate.request(blocked: false))
        }
        XCTAssertTrue(gate.pending)
        XCTAssertEqual(gate.active, first)
        XCTAssertTrue(gate.finish(first))
        let trailing = try XCTUnwrap(gate.request(blocked: false))
        XCTAssertNotEqual(trailing, first)
        XCTAssertFalse(gate.finish(first))
        XCTAssertEqual(gate.active, trailing)
        gate.retire()
        let fresh = try XCTUnwrap(gate.request(blocked: false))
        XCTAssertFalse(gate.finish(trailing))
        XCTAssertEqual(gate.active, fresh)
        XCTAssertFalse(gate.pending)
    }

    func testTimelineSyncSettleProbeBacksOffAndCannotStrandOrReviveRetiredWork() throws {
        var gate = Store.TimelineSyncRefreshGate()
        XCTAssertNil(gate.scheduleIdleRetry())
        XCTAssertNil(gate.request(blocked: true))
        for expected in [0.5, 1, 2, 2] {
            let probe = try XCTUnwrap(gate.scheduleIdleRetry())
            XCTAssertEqual(probe.delay, expected)
            XCTAssertNil(gate.scheduleIdleRetry())
            XCTAssertTrue(gate.fireIdleRetry(probe.token))
            XCTAssertFalse(gate.fireIdleRetry(probe.token))
            // A long press / internal batch outlives this check.
            XCTAssertNil(gate.request(blocked: true))
        }
        let beforeLeave = try XCTUnwrap(gate.scheduleIdleRetry())
        gate.cancelIdleRetry()
        XCTAssertTrue(gate.pending)
        let afterReturn = try XCTUnwrap(gate.scheduleIdleRetry())
        XCTAssertEqual(afterReturn.delay, 0.5)
        XCTAssertFalse(gate.fireIdleRetry(beforeLeave.token))
        let accepted = try XCTUnwrap(gate.request(blocked: false))
        XCTAssertFalse(gate.fireIdleRetry(afterReturn.token))
        XCTAssertNil(gate.scheduleIdleRetry())
        XCTAssertTrue(gate.finish(accepted))
        XCTAssertFalse(gate.pending)

        XCTAssertNil(gate.request(blocked: true))
        let oldOwner = try XCTUnwrap(gate.scheduleIdleRetry())
        gate.retire()
        XCTAssertFalse(gate.fireIdleRetry(oldOwner.token))
        XCTAssertFalse(gate.pending)
    }

    func testTimelineSyncUnstableArchiveResamplesAtMostOncePerNotification() throws {
        var gate = Store.TimelineSyncRefreshGate()
        gate.noteSyncCompletion()
        let first = try XCTUnwrap(gate.request(blocked: false))
        XCTAssertTrue(gate.finish(first))
        gate.deferUnstableReadOnce()
        XCTAssertTrue(gate.pending)
        let retry = try XCTUnwrap(gate.request(blocked: false))
        XCTAssertTrue(gate.finish(retry))
        gate.deferUnstableReadOnce()
        XCTAssertFalse(gate.pending)
        gate.noteSyncCompletion()
        gate.deferUnstableReadOnce()
        XCTAssertTrue(gate.pending)
        gate.retire()
        XCTAssertFalse(gate.pending)
        gate.deferUnstableReadOnce()
        XCTAssertFalse(gate.pending)
    }

    func testTimelineSyncViewportOccurrenceSurvivesInsertionsButRejectsAmbiguousCopies() throws {
        typealias Anchor = Store.TimelineSyncOccurrence
        typealias Section = Anchor.Section
        let old = [Section(dayKey: "pinned", ids: ["A"]),
                   Section(dayKey: "day", ids: ["A", "B"]),
                   Section(dayKey: "day", ids: ["A", "C"])]
        let anchor = try XCTUnwrap(Anchor.capture(section: 2, row: 0, in: old))
        let inserted = [Section(dayKey: "new", ids: ["D"]),
                        Section(dayKey: "pinned", ids: ["A"]),
                        Section(dayKey: "day", ids: ["A", "B"]),
                        Section(dayKey: "day", ids: ["E", "A", "C"])]
        let resolved = try XCTUnwrap(anchor.resolve(in: inserted))
        XCTAssertEqual(resolved.section, 3)
        XCTAssertEqual(resolved.row, 1)
        XCTAssertNil(anchor.resolve(in: [Section(dayKey: "day", ids: ["A", "C"])]))
        XCTAssertNil(anchor.resolve(in: [Section(dayKey: "day", ids: ["A"]),
                                         Section(dayKey: "day", ids: ["C"])]))
        XCTAssertNil(anchor.resolve(in: [Section(dayKey: "day", ids: ["A"]),
                                         Section(dayKey: "day", ids: ["A", "A"])]))
    }

    func testTimelineReadRetiresBothHandoffsAcrossSameIDClearOrSessionABA() throws {
        let key = BearyLocalClearDurableState.inflightKey
        let previous = UserDefaults.standard.object(forKey: key)
        defer {
            BearyLocalClearDurableState.markCompleted()
            if let previous { UserDefaults.standard.set(previous, forKey: key) }
        }
        BearyLocalClearDurableState.markCompleted()
        typealias Read = Store.TimelineRead
        func context(_ id: Int = -1, session: Int = 2, auth: Int = 3, load: UInt64 = 4,
                     firstPage: Int = 5, cache: UInt64 = 6, purge: Int = 7, cloud: Int = 8,
                     owner: UInt64 = 9) -> Read.Context {
            .init(owner: .init(accountId: id, sessionGeneration: session, authEpoch: auth), load: load,
                  firstPage: firstPage, cache: cache, purge: purge, cloudClear: cloud, rowOwner: owner)
        }
        let initial = try XCTUnwrap(Read(context()))
        XCTAssertTrue(initial.admits(context()))
        for changed in [context(1), context(session: 3), context(auth: 4), context(load: 5), context(firstPage: 6),
                        context(cache: 7), context(purge: 8), context(cloud: 9), context(owner: 10)] {
            XCTAssertFalse(initial.admits(changed))
        }
        BearyLocalClearDurableState.markUnresolved()
        XCTAssertNil(Read(context()))
        XCTAssertFalse(initial.admits(context()))
        BearyLocalClearDurableState.markCompleted()
        var newer = samples[0]
        newer.content = "same ID in new archive"
        let bytes = try BearyJSON.encoder.encode([newer])
        try bytes.writeAtomically(to: first)
        XCTAssertFalse(initial.admits(context()))
        XCTAssertNil(try runSeed(authorize: { _ in initial.admits(context()) }))
        let fresh = try XCTUnwrap(Read(context()))
        XCTAssertNotNil(try runSeed(authorize: { _ in fresh.admits(context()) }))
        XCTAssertEqual(try Data(contentsOf: first), bytes)
        BearyLocalClearDurableState.markUnresolved()
        BearyLocalClearDurableState.markFailed()
        XCTAssertFalse(fresh.admits(context()))
        let offline = try XCTUnwrap(Read(context(42)))
        XCTAssertTrue(offline.admits(context(42)))
    }

    func testMapsAndRefetchArePreservedButPartialSyncAndQuarantineCannotAuthorize() throws {
        let controls = ["lan_id_map.json", "webdav_id_map.json", "beary_publish_refetch.json"]
        let bytes = Data("opaque non-diary data".utf8)
        for name in controls { try bytes.writeAtomically(to: live.appendingPathComponent(name)) }
        for name in ["beary_sync_progress.json", "2025-01-03.json.bad-1.json",
                     "2025-01-03.json.corrupt-1", "unknown.json"] {
            let url = live.appendingPathComponent(name)
            try bytes.writeAtomically(to: url)
            XCTAssertNil(try runSeed(force: true))
            XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
            try FileManager.default.removeItem(at: url)
        }
        XCTAssertNotNil(try runSeed())
        for name in controls { XCTAssertEqual(try Data(contentsOf: live.appendingPathComponent(name)), bytes) }
    }

    func testNoNewLiveDirectoryOverPendingBackupRecovery() throws {
        try FileManager.default.moveItem(at: live, to: backup)
        XCTAssertNil(try runSeed(force: true))
        XCTAssertFalse(FileManager.default.fileExists(atPath: live.path))
        try FileManager.default.moveItem(at: backup, to: live)
        XCTAssertNotNil(try runSeed())
    }

    func testLiveMovedDuringAdmissionDoesNotMaskRecoveryWithEmptyDirectory() throws {
        var checks = 0
        XCTAssertNil(try runSeed(authorize: { _ in
            checks += 1
            if checks == 2 {
                self.fence.withPublication {
                    do { try FileManager.default.moveItem(at: self.live, to: self.backup) }
                    catch { XCTFail("fixture swap failed") }
                }
            }
            return true
        }))
        XCTAssertTrue(FileManager.default.fileExists(atPath: backup.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: live.path))
    }

    func testBadOrAmbiguousEvidenceCannotSeedOrHeal() throws {
        let duplicate = try BearyJSON.encoder.encode([samples[0], samples[0]])
        for data in [duplicate, Data("[42]".utf8), Data(#"{"schemaVersion":77,"items":[]}"#.utf8), Data()] {
            try data.writeAtomically(to: first)
            XCTAssertNil(try runSeed(force: true))
            XCTAssertEqual(try Data(contentsOf: first), data)
            XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        }
        try FileManager.ensureDirectory(at: backup)
        try FileManager.default.moveItem(at: first, to: backup.appendingPathComponent(first.lastPathComponent))
        XCTAssertNil(try runSeed())
        try BearyJSON.encoder.encode([samples[0]]).writeAtomically(to: backup.appendingPathComponent(first.lastPathComponent))
        XCTAssertNil(try runSeed(force: true))
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
    }

    func testNoPermissionFromTrashPurgeOrIdentityChange() throws {
        XCTAssertNil(try runSeed(force: true, blocked: ["sample-2"]))
        var input = samples
        input[1].authorId = 99
        XCTAssertNil(try runSeed(input))
        let captured = try snapshot()
        fence.withPublication {}
        XCTAssertNil(try runSeed(source: captured))
        XCTAssertNil(try runSeed(authorize: { _ in false }))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: live.path).isEmpty)
    }

    func testRetirementBetweenLastPermissionAndInstallCannotBeBorrowed() throws {
        var checks = 0
        XCTAssertNil(try runSeed(authorize: { _ in
            checks += 1
            self.fence.retirePreparedRow(ownerChanged: true)
            return true
        }))
        XCTAssertGreaterThan(checks, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
        XCTAssertNotNil(try runSeed())
    }

    func testAnotherWriterAfterInstallStopsRestWithoutRollback() throws {
        let newer = Data("later writer".utf8)
        XCTAssertNil(try runSeed(after: {
            self.fence.withPublication {
                do { try newer.writeAtomically(to: self.first) } catch { XCTFail("fixture replacement failed") }
            }
        }))
        XCTAssertEqual(try Data(contentsOf: first), newer)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: live.path).count, 1)
    }

    func testCompletedWriterBetweenPermissionAndInstallRejectsOldPublication() throws {
        try FileManager.default.removeItem(at: live)
        let captured = try snapshot()
        XCTAssertNil(try runSeed(source: captured, authorize: { _ in
            if FileManager.default.fileExists(atPath: self.live.path) { self.fence.withPublication {} }
            return true
        }))
        XCTAssertNotEqual(captured.publication, fence.current())
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
        XCTAssertNotNil(try runSeed())
    }

    func testConcurrentCreationDoesNotReplaceEvenWhenWriterHasNotReportedYet() throws {
        let newBytes = Data("new primary".utf8)
        try FileManager.default.removeItem(at: live)
        var entered = false
        XCTAssertNil(try runSeed(authorize: { _ in
            // Directory creation follows enumeration, so inject at the
            // final authorization after staging and before the kernel link.
            if !entered && FileManager.default.fileExists(atPath: self.live.path) {
                entered = true
                do { try newBytes.writeAtomically(to: self.first) } catch { XCTFail("fixture creation failed") }
            }
            return true
        }))
        XCTAssertTrue(entered)
        XCTAssertEqual(try Data(contentsOf: first), newBytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
    }

    private var revision: URL { live.appendingPathComponent(Store.revisionMarkerName) }

    func testBackupAppearingAfterLastAuthorizationCannotBeMaskedByMkdir() throws {
        try FileManager.default.removeItem(at: live)
        let row = try BearyJSON.encoder.encode([real("B")])
        var invoked = false
        XCTAssertNil(try runSeed(beforeCreate: {
            invoked = true
            self.fence.withPublication {
                do {
                    try FileManager.ensureDirectory(at: self.live)
                    try row.writeAtomically(to: self.first)
                    try FileManager.default.moveItem(at: self.live, to: self.backup)
                } catch { XCTFail("fixture swap failed") }
            }
        }))
        XCTAssertTrue(invoked)
        XCTAssertFalse(FileManager.default.fileExists(atPath: live.path))
        XCTAssertEqual(try Data(contentsOf: backup.appendingPathComponent(first.lastPathComponent)), row)
        XCTAssertNil(try runSeed(force: true))
    }

    func testUnreportedBackupOrEEXISTIsNotOurCreation() throws {
        try FileManager.default.removeItem(at: live)
        XCTAssertNil(try runSeed(beforeCreate: {
            do { try self.putPrior([self.real("B")]) } catch { XCTFail("fixture backup failed") }
        }))
        XCTAssertFalse(FileManager.default.fileExists(atPath: live.path))
        try FileManager.default.moveItem(at: backup, to: root.appendingPathComponent("saved"))
        XCTAssertNil(try runSeed(beforeCreate: {
            do { try FileManager.ensureDirectory(at: self.live) } catch { XCTFail("fixture mkdir failed") }
        }))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: live.path).isEmpty)
        XCTAssertNotNil(try runSeed())
    }

    func testLiveMovedAfterFirstRowDoesNotRecreateDirectoryForRevision() throws {
        var moved = false
        XCTAssertNil(try runSeed(after: {
            self.fence.withPublication {
                do {
                    try FileManager.default.moveItem(at: self.live, to: self.backup)
                    moved = true
                } catch { XCTFail("fixture rename failed") }
            }
        }, notify: { XCTFail("stale publication") }))
        XCTAssertTrue(moved)
        XCTAssertFalse(FileManager.default.fileExists(atPath: live.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: backup.path), [first.lastPathComponent])
        try FileManager.default.moveItem(at: backup, to: live)
        let installed = try Data(contentsOf: first)
        XCTAssertNotNil(try runSeed())
        XCTAssertEqual(try Data(contentsOf: first), installed)
    }

    func testMoveIntoBackupAfterRevisionAuthorizationLeavesRecoveryGapOpen() throws {
        var moved = false
        XCTAssertNil(try runSeed(notify: { XCTFail("retired") }, beforeRevision: {
            self.fence.withPublication {
                do {
                    try FileManager.default.moveItem(at: self.live, to: self.backup)
                    moved = true
                } catch { XCTFail("fixture swap failed") }
            }
        }))
        XCTAssertTrue(moved)
        XCTAssertFalse(FileManager.default.fileExists(atPath: live.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: backup.path), [first.lastPathComponent])
    }

    func testDirectoryABAAfterRevisionStagingWithSamePathsAndPublication() throws {
        let saved = root.appendingPathComponent("old")
        let replacement = try BearyJSON.encoder.encode([real("new")])
        XCTAssertNil(try runSeed(notify: { XCTFail("stale publication") }, beforeRevision: {
            do {
                try FileManager.default.moveItem(at: self.live, to: saved)
                try FileManager.ensureDirectory(at: self.live)
                try replacement.writeAtomically(to: self.first)
            } catch { XCTFail("fixture replacement failed") }
        }))
        XCTAssertEqual(try Data(contentsOf: first), replacement)
        for dir in [saved, live] {
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), [first.lastPathComponent])
        }
    }

    func testRevisionCASPreservesWinnerAndRejectsUnreadableOrFutureState() throws {
        for bad in ["?", #"{"schemaVersion":77,"revision":2}"#, #"{"revision":-1}"#] {
            let bytes = Data(bad.utf8)
            try bytes.writeAtomically(to: revision)
            XCTAssertNil(try runSeed())
            XCTAssertEqual(try Data(contentsOf: revision), bytes)
            XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
        }
        try Data(#"{"revision":10}"#.utf8).writeAtomically(to: revision)
        let winner = Data(#"{"revision":11}"#.utf8)
        XCTAssertNil(try runSeed(notify: { XCTFail("lost revision") }, beforeRevision: {
            do { try winner.writeAtomically(to: self.revision) } catch { XCTFail("fixture write failed") }
        }))
        XCTAssertEqual(try Data(contentsOf: revision), winner)
        let row = try Data(contentsOf: first)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        XCTAssertNotNil(try runSeed())
        XCTAssertEqual(try Data(contentsOf: first), row)
    }

    func testLastRevisionRefusalRetriesWithoutRewritingAnyDay() throws {
        var attempts = 0
        XCTAssertNil(try runSeed(beforeRevision: {
            attempts += 1
            if attempts == 3 { self.fence.retirePreparedRow() }
        }))
        XCTAssertEqual(attempts, 3)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        let old = try Data(contentsOf: revision)
        var installs = 0
        XCTAssertNotNil(try runSeed(after: { installs += 1 }))
        XCTAssertEqual(installs, 1)
        XCTAssertNotEqual(try Data(contentsOf: revision), old)
        XCTAssertEqual(Store.strictLocalCompletionMarker(from: try Data(contentsOf: marker))?.entryCount, 3)
    }

    func testReentrantChangeNotificationInvalidatesResult() throws {
        var calls = 0
        XCTAssertNil(try runSeed(notify: {
            calls += 1
            self.fence.withPublication {}
        }))
        XCTAssertEqual(calls, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: revision.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        XCTAssertNotNil(try runSeed())
    }

    func testDelayedSeedFlagCannotBorrowPostClearTicketOrFailedClearRetry() throws {
        typealias Clear = BearyLocalClearDurableState
        func onMain() throws {
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            let saved = UserDefaults.standard.object(forKey: Clear.inflightKey)
            defer {
                defaults.removePersistentDomain(forName: suite)
                Clear.markCompleted()
                if let saved { UserDefaults.standard.set(saved, forKey: Clear.inflightKey) }
            }
            Clear.markCompleted()
            let old = try XCTUnwrap(Clear.captureLocalMutation())
            XCTAssertNotNil(try runSeed())
            Clear.markUnresolved()
            XCTAssertFalse(Store.finishSampleSeed(old, defaults: defaults) { true })
            try FileManager.default.moveItem(at: live, to: root.appendingPathComponent("retired"))
            try FileManager.ensureDirectory(at: live)
            Clear.markCompleted()
            let fresh = try XCTUnwrap(Clear.captureLocalMutation())
            var edited = samples[0]
            edited.content = "new owner, same ID"
            let bytes = try BearyJSON.encoder.encode([edited])
            try bytes.writeAtomically(to: first)
            let proof = try XCTUnwrap(runSeed(authorize: { _ in Clear.acceptsLocalMutation(fresh) }))
            XCTAssertFalse(Store.finishSampleSeed(old, defaults: defaults) { true })
            XCTAssertFalse(Store.finishSampleSeed(fresh, defaults: defaults) { false })
            XCTAssertFalse(defaults.bool(forKey: Store.sampleSeededKey))
            XCTAssertTrue(Store.finishSampleSeed(fresh, defaults: defaults) { self.fence.current() == proof })
            XCTAssertEqual(try Data(contentsOf: first), bytes)
            XCTAssertTrue(defaults.bool(forKey: Store.sampleSeededKey))
            defaults.removeObject(forKey: Store.sampleSeededKey)
            XCTAssertFalse(Store.finishSampleSeed(fresh, defaults: defaults) {
                Clear.markUnresolved()
                return true
            })
            Clear.markFailed()
            XCTAssertFalse(Store.finishSampleSeed(fresh, defaults: defaults) { true })
            XCTAssertFalse(defaults.bool(forKey: Store.sampleSeededKey))
            let next = try XCTUnwrap(Clear.captureLocalMutation())
            XCTAssertTrue(Store.finishSampleSeed(next, defaults: defaults) { true })
        }
        if Thread.isMainThread { try onMain() } else { try DispatchQueue.main.sync { try onMain() } }
    }

    func testMarkerFailureHasNoSuccessAndRetryOnlyPublishesMarker() throws {
        var installs = 0
        XCTAssertNil(try runSeed(after: {
            installs += 1
            if installs == 3 {
                do { try FileManager.ensureDirectory(at: self.marker) } catch { XCTFail("fixture failure") }
            }
        }))
        XCTAssertEqual(installs, 3)
        try FileManager.default.removeItem(at: marker)
        XCTAssertNotNil(try runSeed(after: { installs += 1 }))
        XCTAssertEqual(installs, 4)
    }
}


final class BearyHistoricalMediaRowTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var file: URL { root.appendingPathComponent("2025-01-01.json") }
    private let fence = BearyPeoplePublicationFence()
    private let expectedDigest = String(repeating: "a", count: 64)
    private var original: Entry {
        var row = BearySyncTestHelpers.makeEntry(id: "fixture", createdAtMs: 1735689600000, content: "before")
        row.tzName = "UTC"
        row.isMine = true
        row.authorId = 77
        row.images = ["legacy"]
        row.imgDims = ["legacy": [3, 4]]
        row.liveVideos = ["legacy": "motion"]
        return row
    }

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    // The converter stub cannot release its mapping until the competing action finishes.
    private func race(_ action: () throws -> Void, authorized: () -> Bool = { true },
                      replacements: [String: String]? = nil) throws -> Entry? {
        let input = original
        var raw = try XCTUnwrap(JSONSerialization.jsonObject(with: BearyJSON.encoder.encode(input)) as? [String: Any])
        raw["future_field"] = "keep"
        try JSONSerialization.data(withJSONObject: [raw]).writeAtomically(to: file)
        let source = BearyEntrySyncStore.RowSnapshot(publication: try XCTUnwrap(fence.current()), trash: 0,
            tombstones: BearyTombstoneStore.currentPeopleExposureRevision())
        let started = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        let requested = replacements ?? ["legacy": expectedDigest]
        var output: [String: String]?
        let converter = DispatchWorkItem {
            started.signal()
            guard resume.wait(timeout: .now() + 5) == .success else { return }
            output = requested
        }
        DispatchQueue.global().async(execute: converter)
        guard started.wait(timeout: .now() + 5) == .success else {
            XCTFail("converter did not start")
            return nil
        }
        try action()
        resume.signal()
        guard converter.wait(timeout: .now() + 5) == .success else {
            XCTFail("converter did not finish")
            return nil
        }
        let mapping = try XCTUnwrap(output)
        let winner = try? Data(contentsOf: file)
        let result = BearyEntrySyncStore.testHistoricalMedia(in: root, original: input, replacements: mapping,
            source: source, fence: fence, authorized: authorized)
        if result == nil { XCTAssertEqual(try? Data(contentsOf: file), winner) }
        return result?.entry
    }

    func testBatchFieldRejectsNewVaultAndNeverRewritesOtherFields() throws {
        typealias Store = BearyEntrySyncStore
        var entry = original
        entry.updatedAt = 1735689600010
        entry.pinned = 1
        let source = Store.RowSnapshot(publication: try XCTUnwrap(fence.current()), trash: 0,
                                      tombstones: BearyTombstoneStore.currentPeopleExposureRevision())
        var vault = entry
        vault.archived = 1
        vault.updatedAt = 1735689600020
        let vaultBytes = try BearyJSON.encoder.encode([vault])
        try vaultBytes.writeAtomically(to: file)
        XCTAssertNil(Store.testBatchField(in: root, original: entry, field: .tags(["new"]),
                                          source: source, fence: fence, authorized: { true }))
        XCTAssertNil(Store.testBatchField(in: root, original: entry, field: .pin(0, nil),
                                          source: source, fence: fence, authorized: { true }))
        XCTAssertEqual(try Data(contentsOf: file), vaultBytes)
        var raw = try XCTUnwrap(JSONSerialization.jsonObject(with: BearyJSON.encoder.encode(entry)) as? [String: Any])
        raw["future_field"] = "keep"
        try JSONSerialization.data(withJSONObject: [raw]).writeAtomically(to: file)
        let tagged = try XCTUnwrap(Store.testBatchField(in: root, original: entry, field: .tags(["new"]),
                                                       source: source, fence: fence, authorized: { true }))
        XCTAssertEqual(tagged.entry.tags, ["new"])
        XCTAssertTrue(tagged.entry.isPinned)
        XCTAssertEqual(tagged.entry.content, entry.content)
        let objects = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [[String: Any]])
        XCTAssertEqual(objects.first?["future_field"] as? String, "keep")
        let undoSource = Store.RowSnapshot(publication: tagged.publication, trash: 0,
                                          tombstones: BearyTombstoneStore.currentPeopleExposureRevision())
        let undo = try XCTUnwrap(Store.testBatchField(in: root, original: tagged.entry, field: .tags(entry.tags),
                                                     source: undoSource, fence: fence, authorized: { true }))
        XCTAssertEqual(undo.entry.tags, entry.tags)
        XCTAssertTrue(undo.entry.isPinned)
    }

    func testConflictMediaCopyNeverClobbersAnExistingDestination() throws {
        let source = root.appendingPathComponent("source.pdf")
        let target = root.appendingPathComponent("copy.pdf")
        let bytes = Data("private test bytes".utf8)
        try bytes.write(to: source)
        let prepared = try XCTUnwrap(BearyEditorPreparedFile.prepare(source: source, target: target,
            allowReplacement: false, isCurrent: { true }))
        XCTAssertTrue(prepared.installConflictCopy())
        XCTAssertEqual(try Data(contentsOf: source), bytes)
        XCTAssertEqual(try Data(contentsOf: target), bytes)
        let retry = try XCTUnwrap(BearyEditorPreparedFile.prepare(source: source, target: target,
            allowReplacement: false, isCurrent: { true }))
        XCTAssertNil(retry.temporary)
        XCTAssertTrue(retry.installConflictCopy())
        let competing = Data("other version".utf8)
        try competing.writeAtomically(to: target)
        XCTAssertNil(BearyEditorPreparedFile.prepare(source: source, target: target,
            allowReplacement: false, isCurrent: { true }))
        XCTAssertEqual(try Data(contentsOf: target), competing)
        XCTAssertEqual(try Data(contentsOf: source), bytes)
    }

    func testConflictCopyRetainsMaximumPrivacyWithoutReplacingSource() throws {
        typealias Store = BearyEntrySyncStore
        var old = original
        old.faceLocked = 1
        old.pinned = 1
        var current = old
        current.faceLocked = 0
        current.archived = 1
        current.content = "newer"
        var proposal = old
        proposal.content = "editor version"
        let copy = try XCTUnwrap(Store.conflictCopyEntry(proposed: proposal, original: old, current: current, id: "copy-id"))
        XCTAssertEqual(copy.id, "copy-id")
        XCTAssertEqual(copy.content, proposal.content)
        XCTAssertEqual(copy.images, proposal.images)
        XCTAssertTrue(copy.isDeviceOnly)
        XCTAssertTrue(copy.isFaceLocked)
        XCTAssertTrue(copy.isArchived)
        XCTAssertFalse(copy.isPinned)
        XCTAssertEqual(current.content, "newer")
        XCTAssertNil(Store.conflictCopyEntry(proposed: proposal, original: old, current: current, id: old.id!))
        current.authorId = 99
        XCTAssertNil(Store.conflictCopyEntry(proposed: proposal, original: old, current: current, id: "copy-id"))
    }

    func testEditThreeWayMergePreservesNewBodyAndRejectsConflictingBody() throws {
        typealias Store = BearyEntrySyncStore
        var old = original
        old.updatedAt = 1735689600010
        var current = old
        current.content = "newer body"
        current.updatedAt = 1735689600020
        current.pinned = 1
        XCTAssertNotEqual(Store.editSourceStamp(old), Store.editSourceStamp(current))
        XCTAssertNotNil(Store.editSourceStamp(old))
        var proposed = old
        proposed.tags = ["editor tag"]
        let merged = try XCTUnwrap(Store.mergeEditProposal(original: old, proposal: proposed, current: current))
        XCTAssertEqual(merged.content, current.content)
        XCTAssertEqual(merged.tags, proposed.tags)
        XCTAssertTrue(merged.isPinned)
        XCTAssertGreaterThan(merged.updatedAt ?? 0, current.updatedAt ?? 0)
        proposed.content = "different editor text"
        XCTAssertNil(Store.mergeEditProposal(original: old, proposal: proposed, current: current))
        proposed.content = old.content
        current.archived = 1
        XCTAssertNil(Store.mergeEditProposal(original: old, proposal: proposed, current: current))
        current.archived = old.archived
        current.updatedAt = old.updatedAt
        XCTAssertNil(Store.mergeEditProposal(original: old, proposal: proposed, current: current))
    }

    func testHistoricalFetchReloadAfterResponseOrDeleteTombstone() throws {
        typealias Store = BearyEntrySyncStore
        let account = 987654388
        var input = original
        input.authorId = account
        let id = try XCTUnwrap(input.id)
        let tombs = BearyTombstoneStore.self
        guard tombs.strictBackupVoiceTombstones(accountId: account)?.isEmpty == true else {
            return XCTFail("fixture account not empty")
        }
        defer { tombs.clear(.delete, entryId: id, accountId: account) }
        let media = root.appendingPathComponent("media")
        try FileManager.ensureDirectory(at: media)
        let digest = "e24cdd196de6a689051d8a23fa31d62d4c57f00148d557a2710aa9b1f5b5d50a"
        let bytes = Data("offline payload".utf8)
        let cached = media.appendingPathComponent(digest)
        try bytes.write(to: cached)
        try BearyJSON.encoder.encode([input]).writeAtomically(to: file)
        let baseline = Store.RowSnapshot(publication: try XCTUnwrap(fence.current()), trash: 0,
            tombstones: tombs.currentPeopleExposureRevision())
        XCTAssertNotNil(Store.testHistoricalMedia(in: root, original: input, replacements: ["legacy": digest],
            source: baseline, fence: fence, authorized: { true }))
        let scope = BearyCloudKitSync.HistoricalMediaScope(accountId: account,
            ticket: try XCTUnwrap(BearyLocalClearDurableState.captureLocalMutation()), authorized: { true })
        for delete in [false, true] {
            try BearyJSON.encoder.encode([input]).writeAtomically(to: file)
            let source = Store.RowSnapshot(publication: try XCTUnwrap(fence.current()), trash: 0,
                tombstones: tombs.currentPeopleExposureRevision())
            let started = DispatchSemaphore(value: 0)
            let resume = DispatchSemaphore(value: 0)
            let worker = DispatchWorkItem {
                let result: URL? = scope.fetch {
                    started.signal()
                    return resume.wait(timeout: .now() + 5) == .success ? cached : nil
                }
                XCTAssertEqual(result, cached)
            }
            DispatchQueue.global().async(execute: worker)
            guard started.wait(timeout: .now() + 5) == .success else {
                resume.signal()
                return XCTFail("fetch timeout")
            }
            if delete {
                tombs.record(.delete, entryId: id, accountId: account)
            } else {
                XCTAssertNotNil(Store.testResponse(in: root, original: input, source: source, mine: "choice",
                    fence: fence, authorized: { true }, didInstall: {}))
            }
            let winner = try? Data(contentsOf: file)
            resume.signal()
            XCTAssertNotNil(winner)
            XCTAssertEqual(worker.wait(timeout: .now() + 5), .success)
            XCTAssertNil(Store.testHistoricalMedia(in: root, original: input, replacements: ["legacy": digest],
                source: source, fence: fence, authorized: { true }))
            XCTAssertEqual(try Data(contentsOf: file), winner)
            let rows = try BearyJSON.decoder.decode([Entry].self, from: Data(contentsOf: file))
            XCTAssertEqual(rows.first?.images, ["legacy"])
            if !delete { XCTAssertEqual(rows.first?.emotes?.first?.emote, "choice") }
            XCTAssertEqual(tombs.strictPeopleBlockedIds(accountId: account), delete ? Set([id]) : Set<String>())
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: media.path), [digest])
            XCTAssertEqual(try Data(contentsOf: cached), bytes)
            XCTAssertTrue(BearyCloudKitSync.verifyMediaFile(at: cached, expectedHash: digest))
        }
    }

    func testHistoricalBlockedFetchCannotInstallAfterClearOrRevocation() throws {
        let bytes = Data("synthetic-media".utf8)
        // No-host test process only. Exercise actual runtime ticket retirement,
        // never invoke the app clear worker or touch any media directory.
        typealias Clear = BearyLocalClearDurableState
        let saved = UserDefaults.standard.object(forKey: Clear.inflightKey)
        defer {
            Clear.markCompleted()
            if let saved { UserDefaults.standard.set(saved, forKey: Clear.inflightKey) }
        }
        let dest = root.appendingPathComponent("synthetic-cache")
        for event in ["clear", "owner", "revoke", "valid"] {
            let started = DispatchSemaphore(value: 0)
            let release = DispatchSemaphore(value: 0)
            var owner = 77
            var allowed = true
            let scope = BearyCloudKitSync.HistoricalMediaScope(
                accountId: owner, ticket: try XCTUnwrap(BearyLocalClearDurableState.captureLocalMutation()),
                authorized: { owner == 77 && allowed })
            let staged = root.appendingPathComponent(event)
            try bytes.write(to: staged)
            let worker = DispatchWorkItem {
                guard let payload = scope.fetch({
                    started.signal()
                    guard release.wait(timeout: .now() + 5) == .success else { return nil as URL? }
                    return staged
                }) else { return }
                _ = scope.install(staged: payload, destination: dest)
            }
            DispatchQueue.global().async(execute: worker)
            guard started.wait(timeout: .now() + 5) == .success else {
                XCTFail("fetch did not start")
                return
            }
            switch event {
            case "clear":
                Clear.markUnresolved()
                Clear.markCompleted()
                XCTAssertNotNil(Clear.captureLocalMutation())
                XCTAssertFalse(scope.install(staged: staged, destination: dest))
            case "owner": owner = 88
            case "revoke": allowed = false
            default: break
            }
            release.signal()
            XCTAssertEqual(worker.wait(timeout: .now() + 5), .success)
            if event == "valid" {
                XCTAssertEqual(try Data(contentsOf: dest), bytes)
            } else {
                XCTAssertFalse(FileManager.default.fileExists(atPath: dest.path))
            }
        }
    }

    func testHistoricalRevocationAfterFetchRejectsFinalInstall() throws {
        var allowed = true
        let scope = BearyCloudKitSync.HistoricalMediaScope(
            accountId: 77, ticket: try XCTUnwrap(BearyLocalClearDurableState.captureLocalMutation()),
            authorized: { allowed })
        let bytes = try XCTUnwrap(scope.fetch { Data("synthetic".utf8) })
        let staged = root.appendingPathComponent("staged")
        try bytes.write(to: staged)
        allowed = false
        XCTAssertFalse(scope.install(staged: staged, destination: file))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertNil(scope.fetch { XCTFail("unexpected fetch"); return bytes })
    }

    func testBlockedConversionDoesNotOverwriteEditLockOrSameVersionMedia() throws {
        for change in 0..<5 {
            var current = original
            switch change {
            case 0: current.content = "edited"
            case 1: current.faceLocked = 1
            case 2: current.images = ["replacement"]
            case 3: current.updatedAt = 1735689600123
            default: current.archived = 1
            }
            XCTAssertNil(try race({ try BearyJSON.encoder.encode([current]).writeAtomically(to: file) }))
        }
    }

    func testBlockedConversionDoesNotRecreateDeletion() throws {
        XCTAssertNil(try race({ try Data("[]".utf8).writeAtomically(to: file) }))
    }

    func testDeletedDayIsNotRecreated() throws {
        XCTAssertNil(try race({ try FileManager.default.removeItem(at: file) }))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testClearThenSameIDReinsertAndOwnerRetirement() throws {
        var clearTicket = 0
        XCTAssertNil(try race({
            clearTicket += 1
            try BearyJSON.encoder.encode([original]).writeAtomically(to: file)
        }, authorized: { clearTicket == 0 }))
        XCTAssertNil(try race({}, authorized: {
            self.fence.retirePreparedRow(ownerChanged: true)
            return true
        }))
    }

    func testBlockedConversionRejectsRetiredAuthorityAndInvalidMapping() throws {
        var generation = 1
        XCTAssertNil(try race({ generation += 1 }, authorized: { generation == 1 }))
        XCTAssertNil(try race({}, replacements: ["legacy": "not-a-hash"]))
        XCTAssertNil(try race({}, replacements: ["other": expectedDigest]))
    }

    func testUnchangedPrimaryMigratesOnlyMediaAndPreservesOpaqueFields() throws {
        let row = try XCTUnwrap(race({}))
        XCTAssertEqual(row.images, [expectedDigest])
        XCTAssertEqual(row.liveVideos, [expectedDigest: "motion"])
        XCTAssertEqual(row.imgDims, [expectedDigest: [3, 4]])
        XCTAssertEqual(row.localOrigin, true)
        XCTAssertEqual(row.content, "before")
        XCTAssertGreaterThan(row.updatedAt ?? 0, original.updatedAt ?? 0)
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [[String: Any]])
        XCTAssertEqual(raw.first?["future_field"] as? String, "keep")
    }
}

/// No account directory, user defaults, credential or media fixtures. Only
/// the tombstone store's in-memory revision and try-lock are shared.
final class BearyArchiveRowInstallTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var primary: URL { root.appendingPathComponent("2025-01-01.json") }
    private let fence = BearyPeoplePublicationFence()
    private var displayed: Entry {
        var entry = BearySyncTestHelpers.makeEntry(id: "synthetic-row", createdAtMs: 1735689600000)
        entry.tzName = "UTC"
        entry.isMine = true
        entry.authorId = 77
        entry.faceLocked = 1
        entry.faceLockedAt = 92
        entry.archived = 1
        entry.archivedAt = 93
        return entry
    }

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        var raw = displayed
        raw.isMine = false
        let sibling = BearySyncTestHelpers.makeEntry(id: "sibling", createdAtMs: 1735689600000)
        var items = try XCTUnwrap(JSONSerialization.jsonObject(with: BearyJSON.encoder.encode([raw, sibling])) as? [[String: Any]])
        items[0]["unknown"] = ["keep": 9]
        items[1]["unknown"] = "untouched"
        try JSONSerialization.data(withJSONObject: ["schemaVersion": 1, "items": items]).writeAtomically(to: primary)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func install(_ input: Entry? = nil, authorize: () -> Bool = { true },
                         didInstall: () -> Void = {}) throws -> BearyEntrySyncStore.RowReceipt? {
        let source = BearyEntrySyncStore.RowSnapshot(publication: try XCTUnwrap(fence.current()), trash: 0,
            tombstones: BearyTombstoneStore.currentPeopleExposureRevision())
        return BearyEntrySyncStore.testUnarchive(in: root, original: input ?? displayed, source: source,
            fence: fence, authorized: authorize, didInstall: didInstall)
    }

    func testVerifiedReadbackPreservesLockLegacyAuthorUnknownFieldsAndSibling() throws {
        let receipt = try XCTUnwrap(install())
        XCTAssertEqual(receipt.publication, fence.current())
        XCTAssertEqual(receipt.entry.archived, 0)
        XCTAssertNil(receipt.entry.archivedAt)
        XCTAssertEqual(receipt.entry.faceLockedAt, 92)
        XCTAssertTrue(receipt.entry.isFaceLocked)
        XCTAssertEqual(receipt.entry.authorId, 77)
        XCTAssertGreaterThan(try XCTUnwrap(receipt.entry.updatedAt), 1735689600000)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: primary)) as? [String: Any])
        let items = try XCTUnwrap(object["items"] as? [[String: Any]])
        XCTAssertEqual(items[0]["unknown"] as? [String: Int], ["keep": 9])
        XCTAssertEqual(items[0]["is_mine"] as? Bool, false)
        XCTAssertEqual(items[1]["unknown"] as? String, "untouched")
        XCTAssertNil(try install())
    }

    func testLastCheckInvalidationAndWriterABAThenRetry() throws {
        let bytes = try Data(contentsOf: primary)
        XCTAssertNil(try install(authorize: { false }))
        XCTAssertNil(try install(authorize: {
            self.fence.retirePreparedRow(ownerChanged: true)
            return true
        }))
        XCTAssertEqual(fence.rowOwnerGeneration, 1)
        XCTAssertNil(try install(authorize: {
            self.fence.retirePreparedRow()
            return true
        }))
        XCTAssertNil(try install(authorize: {
            self.fence.begin()
            self.fence.end()
            return true
        }))
        XCTAssertEqual(try Data(contentsOf: primary), bytes)
        XCTAssertNotNil(try install())
    }

    func testWriterEnteringDuringAuthorizationCannotBeOverwritten() throws {
        let entered = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        let fence = self.fence
        let file = primary
        let winner = Data("[]".utf8)
        let result = try install(authorize: {
            DispatchQueue.global().async {
                fence.begin()
                defer { fence.end(); finished.signal() }
                do { try winner.writeAtomically(to: file) } catch { XCTFail(String(describing: error)) }
                entered.signal()
                _ = resume.wait(timeout: .now() + 5)
            }
            XCTAssertEqual(entered.wait(timeout: .now() + 5), .success)
            return true
        })
        resume.signal()
        XCTAssertEqual(finished.wait(timeout: .now() + 5), .success)
        XCTAssertNil(result)
        XCTAssertEqual(try Data(contentsOf: primary), winner)
    }

    func testSameRevisionDifferentBodyOrLockAndDuplicateDayFailClosed() throws {
        let bytes = try Data(contentsOf: primary)
        var changed = displayed
        changed.content = "different body"
        XCTAssertNil(try install(changed))
        changed = displayed
        changed.faceLockedAt = 94
        XCTAssertNil(try install(changed))
        try bytes.writeAtomically(to: root.appendingPathComponent("2025-01-02.json"))
        XCTAssertNil(try install())
        XCTAssertEqual(try Data(contentsOf: primary), bytes)
    }

    func testNoRecoveryFromBackupFutureOrDamagedPrimary() throws {
        let bytes = try Data(contentsOf: primary)
        let backup = root.appendingPathComponent("synthetic.bak")
        try FileManager.default.moveItem(at: primary, to: backup)
        XCTAssertNil(try install())
        XCTAssertFalse(FileManager.default.fileExists(atPath: primary.path))
        for raw in ["{", "{\"schemaVersion\":99,\"items\":[]}", "[false]"] {
            let data = Data(raw.utf8)
            try data.writeAtomically(to: primary)
            XCTAssertNil(try install())
            XCTAssertEqual(try Data(contentsOf: primary), data)
        }
        XCTAssertEqual(try Data(contentsOf: backup), bytes)
    }

    func testPostInstallReceiptLossNeverRollsBackWinner() throws {
        let winner = Data("[]".utf8)
        XCTAssertNil(try install(didInstall: {
            do { try winner.writeAtomically(to: self.primary) } catch { XCTFail(String(describing: error)) }
        }))
        XCTAssertEqual(try Data(contentsOf: primary), winner)
    }

    private func unlockRow(_ input: Entry? = nil, authorize: () -> Bool = { true },
                           didInstall: () -> Void = {}) throws -> BearyEntrySyncStore.RowReceipt? {
        let source = BearyEntrySyncStore.RowSnapshot(publication: try XCTUnwrap(fence.current()), trash: 0,
            tombstones: BearyTombstoneStore.currentPeopleExposureRevision())
        return BearyEntrySyncStore.testUnlock(in: root, original: input ?? displayed, source: source,
            fence: fence, authorized: authorize, didInstall: didInstall)
    }

    func testUnlockRowConsumesOnlyLockAndBumpsVersion() throws {
        let receipt = try XCTUnwrap(unlockRow())
        XCTAssertEqual(fence.current(), receipt.publication)
        XCTAssertEqual(receipt.entry.faceLocked, 0)
        XCTAssertNil(receipt.entry.faceLockedAt)
        XCTAssertEqual(receipt.entry.archivedAt, 93)
        XCTAssertEqual(receipt.entry.authorId, 77)
        XCTAssertGreaterThan(try XCTUnwrap(receipt.entry.updatedAt), 1735689600000)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: primary)) as? [String: Any])
        let items = try XCTUnwrap(object["items"] as? [[String: Any]])
        XCTAssertEqual(items[0]["face_locked"] as? Int, 0)
        XCTAssertNil(items[0]["face_locked_at"])
        XCTAssertEqual(items[0]["updated_at"] as? Int, receipt.entry.updatedAt)
        XCTAssertEqual(items[0]["unknown"] as? [String: Int], ["keep": 9])
        XCTAssertEqual(items[0]["is_mine"] as? Bool, false)
        XCTAssertEqual(items[1]["unknown"] as? String, "untouched")
        XCTAssertNil(try unlockRow())
        XCTAssertNil(try unlockRow(receipt.entry))
    }

    func testUnlockRowPreservesLegacyViewerBitsButRejectsDisplayedPlaceholder() throws {
        var legacy = displayed
        legacy.placeholder = true
        legacy.isMine = false
        try BearyJSON.encoder.encode([legacy]).writeAtomically(to: primary)
        XCTAssertNil(try unlockRow(legacy))
        let receipt = try XCTUnwrap(unlockRow())
        XCTAssertNil(receipt.entry.placeholder)
        XCTAssertEqual(receipt.entry.isMine, true)
        let rows = try BearyJSON.decoder.decode([Entry].self, from: Data(contentsOf: primary))
        XCTAssertEqual(rows.first?.placeholder, true)
        XCTAssertEqual(rows.first?.isMine, false)
        XCTAssertEqual(rows.first?.faceLocked, 0)
    }

    func testUnlockRowOriginalIncludesAuthorContentVersionLockAndDay() throws {
        let before = try Data(contentsOf: primary)
        var changed = displayed
        changed.authorId = 78
        XCTAssertNil(try unlockRow(changed))
        changed = displayed
        changed.content = "replaced without a revision bump"
        XCTAssertNil(try unlockRow(changed))
        changed = displayed
        changed.updatedAt = 1735689600012
        XCTAssertNil(try unlockRow(changed))
        changed = displayed
        changed.faceLockedAt = 94
        XCTAssertNil(try unlockRow(changed))
        changed = displayed
        changed.createdAt = 1735776000000
        XCTAssertNil(try unlockRow(changed))
        try before.writeAtomically(to: root.appendingPathComponent("2025-01-02.json"))
        XCTAssertNil(try unlockRow())
        XCTAssertEqual(try Data(contentsOf: primary), before)
    }

    func testUnlockRowMissingUnreadableFutureOrAmbiguousNeverSeeds() throws {
        let before = try Data(contentsOf: primary)
        let backup = root.appendingPathComponent("synthetic.bak")
        try FileManager.default.moveItem(at: primary, to: backup)
        XCTAssertNil(try unlockRow())
        XCTAssertFalse(FileManager.default.fileExists(atPath: primary.path))
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: before) as? [String: Any])
        var items = try XCTUnwrap(object["items"] as? [[String: Any]])
        items[0]["faceLocked"] = 0
        object["items"] = items
        let ambiguous = try JSONSerialization.data(withJSONObject: object)
        for data in [Data("{".utf8), Data("{\"schemaVersion\":99,\"items\":[]}".utf8), ambiguous] {
            try data.writeAtomically(to: primary)
            XCTAssertNil(try unlockRow())
            XCTAssertEqual(try Data(contentsOf: primary), data)
        }
        XCTAssertEqual(try Data(contentsOf: backup), before)
    }

    func testUnlockRowFinalRetirementAndWriterABAAllowFreshRetry() throws {
        let before = try Data(contentsOf: primary)
        XCTAssertNil(try unlockRow(authorize: { false }))
        for ownerChanged in [false, true] {
            XCTAssertNil(try unlockRow(authorize: {
                self.fence.retirePreparedRow(ownerChanged: ownerChanged)
                return true
            }))
        }
        XCTAssertNil(try unlockRow(authorize: {
            self.fence.begin()
            self.fence.end()
            return true
        }))
        XCTAssertEqual(try Data(contentsOf: primary), before)
        XCTAssertNotNil(try unlockRow())
    }

    func testUnlockRowConcurrentWinnerDuringFinalAuthorization() throws {
        let entered = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        let fence = self.fence
        let file = primary
        var newer = displayed
        newer.faceLockedAt = 900
        let winner = try BearyJSON.encoder.encode([newer])
        let result = try unlockRow(authorize: {
            DispatchQueue.global().async {
                fence.begin()
                defer { fence.end(); finished.signal() }
                do { try winner.writeAtomically(to: file) } catch { XCTFail(String(describing: error)) }
                entered.signal()
                _ = resume.wait(timeout: .now() + 5)
            }
            XCTAssertEqual(entered.wait(timeout: .now() + 5), .success)
            return true
        })
        resume.signal()
        XCTAssertEqual(finished.wait(timeout: .now() + 5), .success)
        XCTAssertNil(result)
        XCTAssertEqual(try Data(contentsOf: primary), winner)
    }

    func testUnlockRowPostInstallWinnerNeverReceivesStaleReceipt() throws {
        var newer = displayed
        newer.faceLockedAt = 905
        let winner = try BearyJSON.encoder.encode([newer])
        XCTAssertNil(try unlockRow(didInstall: {
            do { try winner.writeAtomically(to: self.primary) } catch { XCTFail(String(describing: error)) }
        }))
        XCTAssertEqual(try Data(contentsOf: primary), winner)
    }
    private var sealedCallback: Entry {
        let source = displayed
        var binding = Entry()
        binding.id = source.id
        binding.createdAt = source.createdAt
        binding.tzName = source.tzName
        binding.faceLocked = source.faceLocked
        binding.faceLockedAt = source.faceLockedAt
        binding.authorId = source.authorId
        binding.isMine = source.isMine
        return binding
    }

    func testLockCardSelectsTappedDuplicateThenUsesRealUnlock() throws {
        var pinned = displayed
        pinned.content = "other occurrence"
        let proof = try XCTUnwrap(BearyEntrySyncStore.LockCardProof(displayed, binding: sealedCallback,
                                                                  row: 1, generation: 8))
        let rows = [pinned, displayed]
        XCTAssertNil(proof.resolve(rows, at: 0, generation: 8, callback: sealedCallback))
        XCTAssertNil(proof.resolve([displayed, pinned], at: 1, generation: 8, callback: sealedCallback))
        XCTAssertNil(proof.resolve([displayed], at: 1, generation: 8, callback: sealedCallback))
        XCTAssertNil(proof.resolve(rows, at: 1, generation: 9, callback: sealedCallback))
        XCTAssertNil(proof.resolve(rows, at: 1, generation: 8, callback: pinned))
        XCTAssertNotNil(proof.resolve(rows, at: 1, generation: 8, callback: displayed))
        let tapped = try XCTUnwrap(proof.resolve(rows, at: 1, generation: 8, callback: sealedCallback))
        XCTAssertTrue(BearyEntrySyncStore.sameDisplayedRow(tapped, displayed))
        let receipt = try XCTUnwrap(unlockRow(tapped))
        XCTAssertEqual(receipt.entry.faceLocked, 0)
        XCTAssertEqual(fence.current(), receipt.publication)
    }

    func testLockCardSameRevisionSameMillisecondCannotRebind() throws {
        var original = displayed
        original.updatedAt = 1735689600007
        original.liveVideos = ["image": "original"]
        let proof = try XCTUnwrap(BearyEntrySyncStore.LockCardProof(original, binding: sealedCallback,
                                                                  row: 0, generation: 1))
        var next = original
        next.content = "silently replaced"
        XCTAssertNil(proof.resolve([next], at: 0, generation: 1, callback: sealedCallback))
        next = original
        next.liveVideos?["image"] = "winner"
        XCTAssertNil(proof.resolve([next], at: 0, generation: 1, callback: sealedCallback))
        next = original
        next.createdAt = 1735776000000
        XCTAssertNil(proof.resolve([next], at: 0, generation: 1, callback: sealedCallback))
        next = original
        next.tzName = "America/Los_Angeles"
        XCTAssertNil(proof.resolve([next], at: 0, generation: 1, callback: sealedCallback))
        next = original
        next.updatedAt = 1735689600008
        XCTAssertNil(proof.resolve([next], at: 0, generation: 1, callback: sealedCallback))
        var stale = sealedCallback
        stale.authorId = 78
        XCTAssertNil(proof.resolve([original], at: 0, generation: 1, callback: stale))
        stale = sealedCallback
        stale.faceLockedAt = 93
        XCTAssertNil(proof.resolve([original], at: 0, generation: 1, callback: stale))
        XCTAssertNotNil(proof.resolve([original], at: 0, generation: 1, callback: sealedCallback))
    }

    func testLockCardNoProofOrChangedPrimaryCannotUnlock() throws {
        var invalid = displayed
        invalid.createdAt = nil
        XCTAssertNil(BearyEntrySyncStore.LockCardProof(invalid, binding: sealedCallback, row: 0, generation: 1))
        invalid = displayed
        invalid.locationLatitude = .nan
        XCTAssertNil(BearyEntrySyncStore.LockCardProof(invalid, binding: sealedCallback, row: 0, generation: 1))
        invalid = displayed
        invalid.placeholder = true
        XCTAssertNil(BearyEntrySyncStore.LockCardProof(invalid, binding: sealedCallback, row: 0, generation: 1))
        let proof = try XCTUnwrap(BearyEntrySyncStore.LockCardProof(displayed, binding: sealedCallback,
                                                                  row: 0, generation: 1))
        let tapped = try XCTUnwrap(proof.resolve([displayed], at: 0, generation: 1, callback: sealedCallback))
        var winner = displayed
        winner.content = "changed after opening menu"
        let bytes = try BearyJSON.encoder.encode([winner])
        try bytes.writeAtomically(to: primary)
        XCTAssertNil(try unlockRow(tapped))
        XCTAssertEqual(try Data(contentsOf: primary), bytes)
        let fresh = try XCTUnwrap(BearyEntrySyncStore.LockCardProof(winner, binding: sealedCallback,
                                                                  row: 0, generation: 2))
        let retry = try XCTUnwrap(fresh.resolve([winner], at: 0, generation: 2, callback: sealedCallback))
        XCTAssertEqual(try unlockRow(retry)?.entry.content, winner.content)
    }

}
#endif

#if DEBUG
final class BearyCommentSourceTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var primary: URL { root.appendingPathComponent("2025-01-01.json") }
    private var original: Entry {
        var entry = BearySyncTestHelpers.makeEntry(id: "fixture", createdAtMs: 1735689600000)
        entry.tzName = "UTC"
        entry.isMine = true
        entry.faceLocked = 1
        entry.faceLockedAt = 42
        return entry
    }

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        try BearyJSON.encoder.encode([original]).write(to: primary)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    func testSameIDChangedLockOrAuthor() throws {
        let before = try Data(contentsOf: primary)
        XCTAssertTrue(BearyEntrySyncStore.testCommentPrimary(original, in: root))
        var changed = original
        changed.faceLockedAt = 43
        XCTAssertFalse(BearyEntrySyncStore.testCommentPrimary(changed, in: root))
        changed = original
        changed.authorId = 99
        XCTAssertFalse(BearyEntrySyncStore.testCommentPrimary(changed, in: root))
        XCTAssertEqual(try Data(contentsOf: primary), before)
    }

    func testDuplicateWrongDayAndMissingPrimary() throws {
        let other = root.appendingPathComponent("2025-01-02.json")
        try FileManager.default.copyItem(at: primary, to: other)
        XCTAssertFalse(BearyEntrySyncStore.testCommentPrimary(original, in: root))
        try FileManager.default.removeItem(at: primary)
        XCTAssertFalse(BearyEntrySyncStore.testCommentPrimary(original, in: root))
        try Data([0xff]).write(to: primary)
        XCTAssertFalse(BearyEntrySyncStore.testCommentPrimary(original, in: root))
    }

    func testRevocationAndWriterRoundTrip() throws {
        let fence = BearyPeoplePublicationFence()
        let publication = try XCTUnwrap(fence.current())
        XCTAssertTrue(BearyEntrySyncStore.testCommentFence(fence, publication: publication) {})
        XCTAssertFalse(BearyEntrySyncStore.testCommentFence(fence, publication: publication) {
            fence.retirePreparedRow()
        })
        XCTAssertFalse(BearyEntrySyncStore.testCommentFence(fence, publication: publication) {
            fence.begin()
            fence.end()
        })
    }
}

extension BearyArchiveRowInstallTests {
    private func respond(_ input: Entry, mine: String?, authorize: () -> Bool = { true },
                         didInstall: () -> Void = {}) throws -> BearyEntrySyncStore.RowReceipt? {
        let source = BearyEntrySyncStore.RowSnapshot(publication: try XCTUnwrap(fence.current()), trash: 0,
            tombstones: BearyTombstoneStore.currentPeopleExposureRevision())
        return BearyEntrySyncStore.testResponse(in: root, original: input, source: source, mine: mine,
            fence: fence, authorized: authorize, didInstall: didInstall)
    }

    func testResponseReplacesOnlyMineAndCanToggleAgainFromReceipt() throws {
        var envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: primary)) as? [String: Any])
        var rows = try XCTUnwrap(envelope["items"] as? [[String: Any]])
        rows[0]["emotes"] = [
            ["emote": "other", "count": 4, "mine": false, "unknown": "retain"],
            ["emote": "first", "count": 1, "mine": true],
            ["emote": "second", "count": 1, "mine": true]
        ] as [[String: Any]]
        envelope["items"] = rows
        try JSONSerialization.data(withJSONObject: envelope).writeAtomically(to: primary)
        var original = displayed
        original.emotes = [EmoteCount(emote: "other", count: 4, mine: false),
                           EmoteCount(emote: "first", count: 1, mine: true),
                           EmoteCount(emote: "second", count: 1, mine: true)]
        let saved = try XCTUnwrap(respond(original, mine: "choice"))
        XCTAssertEqual(saved.publication, fence.current())
        XCTAssertEqual(saved.entry.emotes?.compactMap { $0.emote }, ["other", "choice"])
        XCTAssertEqual(saved.entry.emotes?.last?.mine, true)
        XCTAssertEqual(saved.entry.faceLockedAt, 92)
        XCTAssertEqual(saved.entry.archivedAt, 93)
        XCTAssertEqual(saved.entry.authorId, 77)
        XCTAssertNil(try respond(original, mine: nil))
        let removed = try XCTUnwrap(respond(saved.entry, mine: nil))
        XCTAssertGreaterThan(try XCTUnwrap(removed.entry.updatedAt), try XCTUnwrap(saved.entry.updatedAt))
        XCTAssertEqual(removed.entry.emotes?.compactMap { $0.emote }, ["other"])
        let result = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: primary)) as? [String: Any])
        let items = try XCTUnwrap(result["items"] as? [[String: Any]])
        let retained = try XCTUnwrap(items[0]["emotes"] as? [[String: Any]])
        XCTAssertEqual(retained.first?["unknown"] as? String, "retain")
        XCTAssertEqual(items[0]["is_mine"] as? Bool, false)
        XCTAssertEqual(items[0]["unknown"] as? [String: Int], ["keep": 9])
        XCTAssertEqual(items[1]["unknown"] as? String, "untouched")
    }

    // Both operations share the installer. An exact receipt is the only
    // valid next original; the stale pre-unlock row cannot restore a lock
    // or silently overwrite the other operation's committed response.
    func testResponseAndPermanentUnlockConsumeOneOriginalInEitherOrder() throws {
        let before = try Data(contentsOf: primary)
        let first = try XCTUnwrap(respond(displayed, mine: "first"))
        XCTAssertNil(try unlockRow())
        let unlocked = try XCTUnwrap(unlockRow(first.entry))
        XCTAssertFalse(unlocked.entry.isFaceLocked)
        XCTAssertEqual(unlocked.entry.emotes?.first?.emote, "first")
        XCTAssertEqual(unlocked.entry.archivedAt, 93)
        XCTAssertNil(try respond(first.entry, mine: "stale"))
        let removed = try XCTUnwrap(respond(unlocked.entry, mine: nil))
        XCTAssertFalse(removed.entry.isFaceLocked)
        XCTAssertEqual(removed.entry.emotes?.count, 0)
        XCTAssertEqual(removed.entry.archivedAt, 93)

        try before.writeAtomically(to: primary)
        let unlockFirst = try XCTUnwrap(unlockRow())
        XCTAssertNil(try respond(displayed, mine: "stale"))
        let nextResponse = try XCTUnwrap(respond(unlockFirst.entry, mine: "new"))
        XCTAssertFalse(nextResponse.entry.isFaceLocked)
        XCTAssertEqual(nextResponse.entry.emotes?.first?.emote, "new")
        XCTAssertEqual(nextResponse.entry.archivedAt, 93)
        XCTAssertEqual(nextResponse.entry.authorId, 77)
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: primary)) as? [String: Any])
        let items = try XCTUnwrap(raw["items"] as? [[String: Any]])
        XCTAssertEqual(items[0]["unknown"] as? [String: Int], ["keep": 9])
        XCTAssertEqual(items[1]["unknown"] as? String, "untouched")
    }

    func testResponseRejectsStaleLockOrSameRevisionEditAndNeverSeedsMissingRow() throws {
        let bytes = try Data(contentsOf: primary)
        var stale = displayed
        stale.faceLockedAt = 123
        XCTAssertNil(try respond(stale, mine: "a"))
        stale = displayed
        stale.content = "same time but edited"
        XCTAssertNil(try respond(stale, mine: "a"))
        XCTAssertNil(try respond(displayed, mine: ""))
        XCTAssertEqual(try Data(contentsOf: primary), bytes)
        let previous = root.appendingPathComponent("previous.bak")
        try FileManager.default.moveItem(at: primary, to: previous)
        XCTAssertNil(try respond(displayed, mine: "a"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: primary.path))
        XCTAssertEqual(try Data(contentsOf: previous), bytes)
    }

    func testResponseCloseOrOwnerRetirementBetweenAuthorizationAndRename() throws {
        let bytes = try Data(contentsOf: primary)
        XCTAssertNil(try respond(displayed, mine: "a", authorize: { false }))
        for changeOwner in [false, true] {
            let signal = DispatchSemaphore(value: 0)
            let publication = self.fence
            XCTAssertNil(try respond(displayed, mine: "a", authorize: {
                DispatchQueue.global().async {
                    publication.retirePreparedRow(ownerChanged: changeOwner)
                    signal.signal()
                }
                XCTAssertEqual(signal.wait(timeout: .now() + 5), .success)
                return true
            }))
        }
        XCTAssertEqual(try Data(contentsOf: primary), bytes)
        XCTAssertNotNil(try respond(displayed, mine: "retry"))
    }

    func testResponseNewerWriteBeforeRenameOrDuringReadbackWins() throws {
        let winner = Data("[]".utf8)
        let original = try Data(contentsOf: primary)
        func replace() {
            fence.begin()
            defer { fence.end() }
            do { try winner.writeAtomically(to: primary) } catch { XCTFail(String(describing: error)) }
        }
        XCTAssertNil(try respond(displayed, mine: "a", authorize: { replace(); return true }))
        XCTAssertEqual(try Data(contentsOf: primary), winner)
        try original.writeAtomically(to: primary)
        XCTAssertNil(try respond(displayed, mine: "b", didInstall: replace))
        XCTAssertEqual(try Data(contentsOf: primary), winner)
    }
}
#endif

final class BearyPaperPinProjectionTests: XCTestCase {
    func testCommittedPinRequiresCurrentOwnerIntentRowAndAuthority() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let json = #"{"id":"old","created_at":1704067200000,"pinned":1}"#
        var row = try decoder.decode(Entry.self, from: Data(json.utf8))
        let owner = BearyBookmarkProjection.Owner(accountId: 7, sessionGeneration: 2, authEpoch: 3)
        let next = BearyBookmarkProjection.Owner(accountId: 7, sessionGeneration: 3, authEpoch: 4)
        let pin = BearyEntrySyncStore.PaperPinReceipt(owner: owner, id: "old", pinned: true, version: UUID())
        let undo = BearyEntrySyncStore.PaperPinReceipt(owner: owner, id: "old", pinned: false, version: UUID())
        XCTAssertTrue(pin.accepts(owner: owner, version: pin.version, entry: row, authorized: true))
        XCTAssertFalse(pin.accepts(owner: owner, version: pin.version, entry: row, authorized: false))
        XCTAssertFalse(pin.accepts(owner: next, version: pin.version, entry: row, authorized: true))
        XCTAssertFalse(pin.accepts(owner: owner, version: nil, entry: row, authorized: true))
        XCTAssertFalse(pin.accepts(owner: owner, version: undo.version, entry: row, authorized: true))
        XCTAssertTrue(pin.matchesVisibleCell(id: "old", pinned: true, visible: true, motion: true))
        XCTAssertFalse(pin.matchesVisibleCell(id: "recycled", pinned: true, visible: true, motion: true))
        XCTAssertFalse(pin.matchesVisibleCell(id: "old", pinned: true, visible: false, motion: true))
        XCTAssertFalse(pin.matchesVisibleCell(id: "old", pinned: true, visible: true, motion: false))
        row.pinned = 0
        XCTAssertFalse(pin.accepts(owner: owner, version: pin.version, entry: row, authorized: true))
        XCTAssertTrue(undo.accepts(owner: owner, version: undo.version, entry: row, authorized: true))
        row.faceLocked = 1
        XCTAssertFalse(undo.accepts(owner: owner, version: undo.version, entry: row, authorized: true))
    }

    func testUnloadedPinAndStrictIdentity() {
        let json = #"[{"id":"old","created_at":1704067200000,"tz_name":"UTC","pinned":1,"face_locked":1}]"#
        var ids = Set<String>()
        func inspect(_ raw: String, blocked: Set<String> = [], trash: Set<String> = []) -> Bool? {
            BearyEntrySyncStore.paperDayContainsPin(Data(raw.utf8), key: "2024-01-01",
                ids: &ids, blocked: blocked, trash: trash)
        }
        XCTAssertEqual(inspect(json), true)
        XCTAssertNil(inspect(json))
        ids.removeAll()
        XCTAssertEqual(inspect(json, blocked: ["old"]), false)
        ids.removeAll()
        XCTAssertEqual(inspect(json, trash: ["old"]), false)
        ids.removeAll()
        XCTAssertEqual(inspect(json.replacingOccurrences(of: "face_locked", with: "archived")), false)
        ids.removeAll()
        XCTAssertNil(inspect(json.replacingOccurrences(of: "1704067200000", with: "0")))
        ids.removeAll()
        XCTAssertNil(inspect(json.replacingOccurrences(of: "1704067200000", with: "1704153600000")))
        ids.removeAll()
        XCTAssertNil(inspect(json.replacingOccurrences(of: "old", with: " ")))
        XCTAssertNil(inspect("["))
    }
}

final class BearyTagMarkerTests: XCTestCase {
    func testBackgroundRevisionRejectsReplacementCorruptionAndRemoval() {
        let done = expectation(description: "isolated tag marker")
        DispatchQueue.global().async {
            defer { done.fulfill() }
            do {
                typealias Marker = BearyEntrySyncStore.TagMarkerIdentity
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: dir) }
                let url = dir.appendingPathComponent("revision.marker")
                let legacy = try XCTUnwrap(Marker.capture(url))
                XCTAssertEqual(legacy.verifiedRevision(url), 0)
                let data = Data(#"{"revision":42}"#.utf8)
                try data.write(to: url, options: .atomic)
                XCTAssertNil(legacy.verifiedRevision(url))
                let first = try XCTUnwrap(Marker.capture(url))
                XCTAssertEqual(first.verifiedRevision(url), 42)
                try data.write(to: url, options: .atomic)
                XCTAssertNil(first.verifiedRevision(url))
                let second = try XCTUnwrap(Marker.capture(url))
                try Data("broken".utf8).write(to: url, options: .atomic)
                XCTAssertNil(second.verifiedRevision(url))
                XCTAssertNil(Marker.capture(url)?.verifiedRevision(url))
                try FileManager.default.removeItem(at: url)
                XCTAssertNil(second.verifiedRevision(url))
            } catch { XCTFail(String(describing: error)) }
        }
        wait(for: [done], timeout: 5)
    }
}
