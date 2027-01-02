import XCTest
import Darwin
import UIKit
import CoreImage
import AVFoundation
import SQLite3

// ===== 第一阶段单测：路由解析 + 模型解码 + Scope =====
// 注意：测试 target 不带宿主 App，直接把 BearyAPI.swift 与 BearyNavigator.swift 编进测试包，
// 因此这里不 import App、不走 @testable；跑法见 workflow 的 test 任务。
// 审计三轮第 18 项另把 BearyDraftFiles.swift、BearyEntrySync.swift、BearyDiaryPin.swift
// 编进测试包（pbxproj 同款做法），替身说明见文件末尾“第 18 项”一节。

private func bearyDecoder() -> JSONDecoder {
    let d = JSONDecoder()
    d.keyDecodingStrategy = .convertFromSnakeCase
    return d
}

final class BearyProfilePhotoIdentityTests: XCTestCase {
    private let january = 1_704_067_200_000
    private let march = 1_709_251_200_000

    private func row(_ id: String?, _ time: Int?, keys: [String] = ["same"],
                     zone: String = "UTC") throws -> Entry {
        var entry = try bearyDecoder().decode(Entry.self, from: Data("{}".utf8))
        entry.id = id
        entry.createdAt = time
        entry.images = keys
        entry.tzName = zone
        return entry
    }

    private func snapshot(_ entries: [Entry]) -> BearyProfilePhotoSnapshot {
        BearyProfilePhotoSnapshot(BearyProfilePhotoItem.items(in: entries))
    }

    func testPinnedWallOrderAndSectionOrderAreIndependent() throws {
        // Input order after the normal pinned-first sort.
        let wall = try BearyProfilePhotoItem.items(in: [row("pinned", january), row("new", march)])
        let grid = BearyProfilePhotoSnapshot(wall)
        XCTAssertEqual(BearyProfilePhotoPages(wall).entryIds, ["pinned", "new"])
        XCTAssertEqual(grid.pages.entryIds, ["new", "pinned"])
        let index = try XCTUnwrap(grid.flatIndex(section: 0, item: 0))
        XCTAssertEqual(grid.items[index].id, wall[1].id)
        XCTAssertEqual(grid.pages.index(of: wall[0].id), 1)
        XCTAssertEqual(grid.position(of: 1)?.section, 1)
        XCTAssertNil(grid.flatIndex(section: 1, item: 1))
        XCTAssertNil(grid.position(of: -1))
    }

    func testOriginalMonthBoundaryAndUnknownTail() throws {
        let grid = try snapshot([row("missing", nil), row("west", march, zone: "Etc/GMT+12"),
                                 row("east", march, zone: "Pacific/Kiritimati"), row("zero", 0)])
        XCTAssertEqual(grid.sections.map(\.key), ["2024-03", "2024-02", ""])
        XCTAssertEqual(grid.pages.entryIds, ["east", "west", "missing", "zero"])
        for index in grid.items.indices {
            let path = try XCTUnwrap(grid.position(of: index))
            XCTAssertEqual(grid.flatIndex(section: path.section, item: path.item), index)
        }
    }

    func testDistinctOwnersOfSameBytesAndRepeatedOccurrence() throws {
        var a = try row("a", march, keys: ["same", "", "other", "same"])
        var b = try row("b", march)
        a.liveVideos = ["same": "movie-a"]
        b.liveVideos = ["same": "movie-b"]
        let old = snapshot([a, b]).pages
        let repeated = old.ids[2]
        XCTAssertEqual(repeated.occurrence, 1)
        XCTAssertEqual(old.liveKeys, ["movie-a", nil, "movie-a", "movie-b"])
        let moved = snapshot([b, a]).pages
        XCTAssertEqual(moved.index(of: repeated), 3)
        XCTAssertFalse(moved.matches(old.ids[3], at: 3))
        XCTAssertTrue(moved.matches(old.ids[3], at: 0))
        a.images = ["same"]
        XCTAssertNil(snapshot([b, a]).pages.index(of: repeated))
        XCTAssertNil(snapshot([a]).pages.index(of: old.ids[3]))
        let items = BearyProfilePhotoItem.items(in: [b])
        XCTAssertNil(BearyProfilePhotoPages(items + items).index(of: old.ids[3]))
    }

    func testOnlyStableSectionAndIdentityPrefixCanBatchInsert() throws {
        let mar = try row("m", march)
        let jan = try row("j", january)
        let x = try row("x", january)
        let old = snapshot([mar, jan])
        XCTAssertTrue(snapshot([mar, jan, x]).canInsertTail(after: old))
        XCTAssertFalse(snapshot([mar, x, jan]).canInsertTail(after: old))
        XCTAssertFalse(try snapshot([mar, jan, row("z", nil)]).canInsertTail(after: old))
        XCTAssertFalse(try snapshot([mar, jan, row("z", march)]).canInsertTail(after: old))
        XCTAssertFalse(snapshot([mar, x]).canInsertTail(after: old))
        var newMovie = jan
        newMovie.liveVideos = ["same": "different-movie"]
        XCTAssertFalse(snapshot([mar, newMovie]).canInsertTail(after: old))
        var movedMonth = jan
        movedMonth.createdAt = march
        XCTAssertFalse(snapshot([mar, movedMonth]).canInsertTail(after: old))
    }

    func testDismissReadsOnlyTheCurrentPermittedOccurrence() throws {
        var selected = try row("second", march, keys: ["same", "same"])
        let other = try row("first", march, keys: ["same", "same"])
        let id = snapshot([other, selected]).pages.ids[3]
        selected.content = "fresh"
        XCTAssertEqual(id.resolve(request: 2, current: 2, sourceIsCurrent: true) { selected }?.content, "fresh")
        XCTAssertNil(id.resolve(request: 2, current: 2, sourceIsCurrent: true) { other })
        XCTAssertNil(id.resolve(request: 2, current: 2, sourceIsCurrent: true) { nil })
        for (current, permitted) in [(3, true), (2, false)] {
            XCTAssertNil(id.resolve(request: 2, current: current, sourceIsCurrent: permitted) {
                XCTFail("Retired source was consulted")
                return selected
            })
        }
        selected.faceLocked = 1
        XCTAssertNil(id.resolve(request: 2, current: 2, sourceIsCurrent: true) { selected })
        selected.faceLocked = 0
        selected.images = ["same"]
        XCTAssertNil(id.resolve(request: 2, current: 2, sourceIsCurrent: true) { selected })
    }

    func testNewerSnapshotCannotOverrideLocalPrivacyOrAmbiguity() throws {
        let merged = try row("m", march)
        var local = merged
        func visible(_ rows: [Entry]) -> [String?] {
            snapshot(BearyProfilePhotoItem.sourceRows([merged], local: rows)).pages.entryIds
        }
        XCTAssertEqual(visible([local]), ["m"])
        XCTAssertTrue(visible([local, local]).isEmpty)
        local.archived = 1
        XCTAssertTrue(visible([local]).isEmpty)
        local.archived = 0
        local.faceLocked = 1
        XCTAssertTrue(visible([local]).isEmpty)
        local.faceLocked = 0
        local.images = ["replaced"]
        XCTAssertTrue(visible([local]).isEmpty)
    }

    func testPageOverlapCannotReintroduceAConflictingRow() throws {
        let a = try row("a", march)
        let b = try row("b", january)
        var rows = [a]
        BearyProfilePhotoItem.appendPage([a, b, b], to: &rows)
        XCTAssertEqual(snapshot(rows).pages.entryIds, ["a", "b"])
        var locked = b
        locked.faceLocked = 1
        BearyProfilePhotoItem.appendPage([locked, b], to: &rows)
        XCTAssertEqual(snapshot(rows).pages.entryIds, ["a"])
        BearyProfilePhotoItem.appendPage([try row("a", march, keys: ["new"])], to: &rows)
        XCTAssertTrue(snapshot(rows).items.isEmpty)
    }

    // These fixtures run only in the unhosted BearyCoreTests application
    // support directory. Use its existing single-bucket fixture cleanup.
    private func photoStore(_ account: Int = 987_654_379) -> Int {
        BearySyncTestHelpers.purgeSyncStores(accountId: account)
        BearyTombstoneStore.clearAll(accountId: account)
        addTeardownBlock {
            BearyTombstoneStore.clearAll(accountId: account)
            BearySyncTestHelpers.purgeSyncStores(accountId: account)
        }
        return account
    }

    private func proof(_ account: Int) throws -> BearyProfilePhotoProof? {
        let rows = try XCTUnwrap(BearyEntrySyncStore.RowSnapshot.capture())
        return BearyProfilePhotoProof.read(accountId: account, rows: rows)
    }

    func testAnnualPrivateReadUsesRawIndexAndNeverBorrowsLockedOrUnknownEntry() throws {
        let account = photoStore()
        let day = "2024-03-01"
        let ordinary = try row("a", march, keys: ["same", "", "other", "same"])
        var locked = try row("locked", march, keys: ["same"])
        locked.faceLocked = 1
        XCTAssertTrue(BearyEntrySyncStore.commitFullSync(accountId: account, grouped: [day: [ordinary, locked]]))
        let source = try XCTUnwrap(BearyEntrySyncStore.RowSnapshot.capture())
        let proof = try XCTUnwrap(BearyProfilePhotoProof.read(accountId: account, rows: source, annual: true))
        func permits(_ id: String, _ key: String, _ index: Int) -> Bool {
            proof.permitsAnnualPhoto(.init(entryId: id, imageKey: key, imageIndex: index))
        }
        XCTAssertTrue(permits("a", "same", 0))
        XCTAssertTrue(permits("a", "same", 3))
        XCTAssertFalse(permits("a", "same", 1))
        XCTAssertFalse(permits("a", "same", 2))
        XCTAssertFalse(permits("a", "same", 4))
        XCTAssertFalse(permits("locked", "same", 0))
        XCTAssertFalse(permits("unknown", "same", 0))
        var newlyLocked = ordinary
        newlyLocked.faceLocked = 1
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: account, dayKey: day, entries: [newlyLocked, locked]))
        XCTAssertFalse(source.current())
        let changedSource = try XCTUnwrap(BearyEntrySyncStore.RowSnapshot.capture())
        let changed = try XCTUnwrap(BearyProfilePhotoProof.read(accountId: account, rows: changedSource, annual: true))
        XCTAssertFalse(changed.permitsAnnualPhoto(.init(entryId: "a", imageKey: "same", imageIndex: 0)))
    }

    func testUnreadablePrimaryAndReadableBackupCannotAuthorizePhotos() throws {
        let account = photoStore()
        let day = "2024-03-01"
        var a = try row("a", march)
        a.content = "synthetic previous body"
        XCTAssertTrue(BearyEntrySyncStore.commitFullSync(accountId: account, grouped: [day: [a]]))
        let primary = try XCTUnwrap(BearyEntrySyncStore.dayFileURL(accountId: account, dayKey: day))
        let backup = try XCTUnwrap(BearyEntrySyncStore.backupDir(accountId: account))
        try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: true)
        try Data(contentsOf: primary).write(to: backup.appendingPathComponent(day + ".json"), options: .atomic)
        try Data("{".utf8).write(to: primary, options: .atomic)
        let recovered = try XCTUnwrap(BearyEntrySyncStore.loadAllEntries(accountId: account)?.first)
        XCTAssertEqual(recovered.content, a.content)
        XCTAssertEqual(snapshot([recovered]).pages.entryIds, ["a"])
        XCTAssertNil(try proof(account))
        try FileManager.default.removeItem(at: primary)
        XCTAssertNil(try proof(account)?.entry(recovered))
    }

    func testRawPrimaryDuplicateBothOrdersBeforeVisibilityAndAcrossDays() throws {
        let account = photoStore()
        let day = "2024-03-01"
        var a = try row("a", march)
        a.updatedAt = march
        let b = try row("b", march)
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: account, dayKey: day, entries: [a, b]))
        let primary = try XCTUnwrap(BearyEntrySyncStore.dayFileURL(accountId: account, dayKey: day))
        func write(_ rows: [Entry], to file: URL) throws {
            let data = try XCTUnwrap(BearyStoreSchema.encodeArray(rows, encoder: BearyJSON.encoder))
            try data.write(to: file, options: .atomic)
        }
        var locked = a
        locked.updatedAt = january
        locked.faceLocked = 1
        var hidden = a
        hidden.archived = 1
        hidden.images = nil
        for other in [locked, hidden, a] {
            for rows in [[a, other, b], [other, a, b], [a, other, a, b]] {
                try write(rows, to: primary)
                let current = try XCTUnwrap(proof(account))
                XCTAssertNil(current.entry(a))
                XCTAssertEqual(current.entry(b)?.id, "b")
            }
        }
        try write([a, b], to: primary)
        let second = try XCTUnwrap(BearyEntrySyncStore.dayFileURL(accountId: account, dayKey: "2024-01-01"))
        locked.createdAt = january
        try write([locked], to: second)
        XCTAssertNil(try proof(account)?.entry(a))
    }

    func testStableNewSourceHonorsActualTrashDeletePurgeAndRestore() throws {
        let account = photoStore()
        let a = try row("a", march)
        let b = try row("b", march)
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: account, dayKey: "2024-03-01", entries: [a, b]))
        let original = try XCTUnwrap(BearyEntrySyncStore.RowSnapshot.capture())
        let before = try XCTUnwrap(BearyProfilePhotoProof.read(accountId: account, rows: original))
        XCTAssertEqual(before.entry(a)?.id, "a")
        let trash = BearySyncTestHelpers.makeTrashItem(id: "a", deletedAtMs: march)
        XCTAssertTrue(BearyTrashSyncStore.saveAll(accountId: account, items: [trash]))
        XCTAssertFalse(original.current())
        XCTAssertNil(BearyProfilePhotoProof.read(accountId: account, rows: original))
        let trashed = try XCTUnwrap(proof(account))
        XCTAssertNil(trashed.entry(a))
        XCTAssertEqual(trashed.entry(b)?.id, "b")
        XCTAssertTrue(BearyTrashSyncStore.saveAll(accountId: account, items: []))
        let fresh = try XCTUnwrap(BearyEntrySyncStore.RowSnapshot.capture())
        BearyTombstoneStore.record(.delete, entryId: "a", accountId: account)
        XCTAssertFalse(fresh.current())
        XCTAssertNil(try proof(account)?.entry(a))
        BearyTombstoneStore.record(.restore, entryId: "a", accountId: account)
        XCTAssertEqual(try proof(account)?.entry(a)?.id, "a")
        BearyTombstoneStore.record(.purge, entryId: "a", accountId: account)
        let purged = try XCTUnwrap(proof(account))
        XCTAssertNil(purged.entry(a))
        XCTAssertEqual(purged.entry(b)?.id, "b")
        let file = try XCTUnwrap(BearyTrashSyncStore.fileURL(accountId: account))
        try Data("bad".utf8).write(to: file, options: .atomic)
        XCTAssertNil(try proof(account))
    }

    func testWithoutCompletionMarkerGuestOfflineAndNormalReadOnlyCurrentPrimary() throws {
        let account = photoStore(-1)
        var a = try row("a", march, keys: ["same", "same"])
        a.deviceOnly = true
        a.content = "current"
        a.isMine = false
        a.liveVideos = ["same": "local"]
        var b = try row("b", march)
        b.localOrigin = true
        let c = try row("c", march)
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: account, dayKey: "2024-03-01", entries: [a, b, c]))
        BearyEntrySyncStore.removeCompletion(accountId: account)
        let current = try XCTUnwrap(proof(account))
        var cached = a
        cached.content = "snapshot"
        let selected = snapshot([a]).pages.ids[1]
        let opened = selected.resolve(request: 3, current: 3, sourceIsCurrent: true) { current.entry(cached) }
        XCTAssertEqual(opened?.content, "current")
        XCTAssertEqual(opened?.isMine, true)
        XCTAssertEqual(snapshot([a, b, c].compactMap(current.entry)).pages.entryIds, ["a", "a", "b", "c"])
        cached.liveVideos = nil
        XCTAssertNil(current.entry(cached))
        cached = a
        cached.images = ["same"]
        XCTAssertNil(current.entry(cached))
        cached = a
        cached.faceLocked = 1
        XCTAssertNil(current.entry(cached))
    }

    func testDelayedDismissAndReloadAreRetiredByRealClearAndNewOwner() throws {
        let account = photoStore()
        let a = try row("a", march)
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: account, dayKey: "2024-03-01", entries: [a]))
        let rows = try XCTUnwrap(BearyEntrySyncStore.RowSnapshot.capture())
        let clear = try XCTUnwrap(BearyLocalClearDurableState.captureLocalMutation())
        let original = try XCTUnwrap(BearyProfilePhotoProof.read(accountId: account, rows: rows))
        let owner = BearyBookmarkProjection.Owner(accountId: account, sessionGeneration: 9, authEpoch: 6)
        let id = snapshot([a]).pages.ids[0]
        var consulted = 0
        func finish(_ current: BearyBookmarkProjection.Owner) -> Entry? {
            let accepted = owner == current && !BearyLocalClearDurableState.hasUnresolved
                && BearyLocalClearDurableState.acceptsLocalMutation(clear) && rows.current()
            return id.resolve(request: 5, current: 5, sourceIsCurrent: accepted) {
                consulted += 1
                return original.entry(a)
            }
        }
        XCTAssertNotNil(finish(owner))
        XCTAssertNil(finish(.init(accountId: account + 1, sessionGeneration: 9, authEpoch: 6)))
        XCTAssertNil(finish(.init(accountId: account, sessionGeneration: 11, authEpoch: 6)))
        XCTAssertNil(finish(.init(accountId: account, sessionGeneration: 9, authEpoch: 7)))
        BearyLocalClearDurableState.markUnresolved()
        XCTAssertNil(finish(owner))
        BearyEntrySyncStore.purgeAccount(accountId: account)
        BearyLocalClearDurableState.markCompleted()
        XCTAssertFalse(BearyLocalClearDurableState.acceptsLocalMutation(clear))
        XCTAssertNil(finish(owner))
        XCTAssertNil(BearyProfilePhotoProof.read(accountId: account, rows: rows))
        XCTAssertNil(try proof(account)?.entry(a))
        XCTAssertEqual(consulted, 1)
    }

    func testVisibilityIsRecheckedEvenWithIdenticalImageKeys() throws {
        var a = try row("a", march)
        let b = try row("b", march)
        let selected = snapshot([a, b]).items[0].id
        XCTAssertEqual(snapshot([a, b]).pages.index(of: selected), 0)
        a.faceLocked = 1
        XCTAssertNil(snapshot([a, b]).pages.index(of: selected))
        a.faceLocked = 0
        a.archived = 1
        XCTAssertNil(snapshot([a, b]).pages.index(of: selected))
        XCTAssertNil(snapshot([b]).pages.index(of: selected))
        XCTAssertEqual(snapshot([a, b]).pages.entryIds, ["b"])
        XCTAssertTrue(try snapshot([row(nil, march), row("", march), b, b]).items.isEmpty)
        XCTAssertTrue(try BearyProfilePhotoItem.items(in: [row("a", march)],
                                                     checking: [a, row("a", march)]).isEmpty)
    }
}

final class BearyBatchRowBindingTests: XCTestCase {
    private final class InvalidationOwner: BearyBatchRowInvalidationOwner {
        var onRefresh: (() -> Void)?
        func scheduleAccessibilityEntryRefresh() { onRefresh?() }
    }

    @MainActor
    func testTableInvalidationNotifiesWeakOwnerAfterDetach() throws {
        let cell = UITableViewCell(), stackRow = UIView()
        var owner: InvalidationOwner? = InvalidationOwner()
        weak var weakOwner = owner
        let tableBinding = BearyBatchRowBinding.bind(cell, entryID: "A", owner: try XCTUnwrap(owner))
        let stackBinding = BearyBatchRowBinding.bind(stackRow, entryID: "B", owner: try XCTUnwrap(owner))
        let actionView = cell.contentView
        actionView.accessibilityTraits = .header
        tableBinding.update(actionView, name: "Select", selected: true, value: "picked") { true }
        var notifications = 0
        owner?.onRefresh = {
            notifications += 1
            XCTAssertNil(tableBinding.row)
            XCTAssertEqual(actionView.accessibilityTraits, .header)
            XCTAssertTrue(actionView.accessibilityCustomActions?.isEmpty ?? true)
        }

        BearyBatchRowBinding.invalidate(stackRow)
        XCTAssertNil(stackBinding.row)
        XCTAssertEqual(notifications, 0)
        BearyBatchRowBinding.invalidate(cell)
        XCTAssertEqual(notifications, 1)
        BearyBatchRowBinding.invalidate(cell)
        XCTAssertEqual(notifications, 1)

        let fresh = BearyBatchRowBinding.bind(cell, entryID: "C", owner: try XCTUnwrap(owner))
        owner = nil
        XCTAssertNil(weakOwner)
        BearyBatchRowBinding.invalidate(cell)
        XCTAssertNil(fresh.row)
        XCTAssertEqual(notifications, 1)
    }


    @MainActor
    func testPinnedAndDatedRowsOwnIndependentChecksDuringInterruptedExit() throws {
        let owner = NSObject(), pinned = UIView(), dated = UIView()
        let first = BearyBatchRowBinding.bind(pinned, entryID: "A", owner: owner)
        let second = BearyBatchRowBinding.bind(dated, entryID: "A", owner: owner)
        let a = try XCTUnwrap(first.showCheck { UIView() })
        let b = try XCTUnwrap(second.showCheck { UIView() })
        XCTAssertTrue(a !== b && a.superview === pinned && b.superview === dated)
        let old = try XCTUnwrap(first.beginFade())
        XCTAssertTrue(first.showCheck { UIView() } === a)
        let latest = try XCTUnwrap(first.beginFade())
        first.finishFade(old)
        XCTAssertTrue(a.superview === pinned)
        first.finishFade(latest)
        XCTAssertNil(a.superview)
        XCTAssertTrue(b.superview === dated)
    }

    @MainActor
    func testReuseAndSameIDReconfigureRetirePendingFadeImmediately() throws {
        let row = UIView(), owner = NSObject()
        for next in ["B", "A"] {
            let old = BearyBatchRowBinding.bind(row, entryID: "A", owner: owner)
            let previous = try XCTUnwrap(old.showCheck { UIView() })
            let fade = try XCTUnwrap(old.beginFade())
            BearyBatchRowBinding.invalidate(row)
            XCTAssertNil(previous.superview)
            let fresh = BearyBatchRowBinding.bind(row, entryID: next, owner: owner)
            let current = try XCTUnwrap(fresh.showCheck { UIView() })
            old.finishFade(fade)
            XCTAssertTrue(current.superview === row)
            XCTAssertEqual(row.subviews.count, 1)
        }
    }

    @MainActor
    func testActionIdentityAndValuesCannotCrossRebinding() throws {
        let row = UIView(), owner = NSObject()
        let a = BearyBatchRowBinding.bind(row, entryID: "A", owner: owner)
        row.accessibilityTraits = .header
        row.accessibilityValue = "original"
        a.update(row, name: "Select", selected: true, value: "picked") { true }
        let old = try XCTUnwrap(row.accessibilityCustomActions?.first)
        XCTAssertEqual(old.actionHandler?(old), true)
        BearyBatchRowBinding.invalidate(row)
        XCTAssertEqual(row.accessibilityTraits, .header)
        XCTAssertEqual(row.accessibilityValue, "original")
        let b = BearyBatchRowBinding.bind(row, entryID: "B", owner: owner)
        row.accessibilityValue = "new"
        b.update(row, name: "Select", selected: false, value: "unpicked") { true }
        XCTAssertEqual(old.actionHandler?(old), false)
        a.clearActions()
        XCTAssertEqual(row.accessibilityValue, "unpicked")
        let replacement = UIAccessibilityCustomAction(name: "Select") { _ in false }
        row.accessibilityCustomActions = [replacement]
        row.accessibilityValue = "changed"
        row.accessibilityTraits = .link
        b.clearActions()
        XCTAssertTrue(row.accessibilityCustomActions?.first === replacement)
        XCTAssertEqual(row.accessibilityValue, "changed")
        XCTAssertEqual(row.accessibilityTraits, .link)
    }
}

final class BearyRouteTests: XCTestCase {
    func testParsePages() {
        XCTAssertEqual(BearyRoute.parse(url: URL(string: "https://teddyhn.com/beary")!), .home)
        XCTAssertEqual(BearyRoute.parse(url: URL(string: "https://teddyhn.com/beary/")!), .home)
        XCTAssertNil(BearyRoute.parse(url: URL(string: "https://teddyhn.com/beary/notifications")!))
        XCTAssertEqual(BearyRoute.parse(url: URL(string: "https://teddyhn.com/beary/timeline")!), .timeline)
        XCTAssertEqual(BearyRoute.parse(url: URL(string: "https://teddyhn.com/beary/profile")!), .profile)
        XCTAssertEqual(BearyRoute.parse(url: URL(string: "https://teddyhn.com/beary/search")!), .search)
    }

    func testParseDeepLinks() {
        XCTAssertEqual(BearyRoute.parse(url: URL(string: "https://teddyhn.com/beary/d/b_abc123")!), .entry("b_abc123"))
        XCTAssertNil(BearyRoute.parse(url: URL(string: "https://teddyhn.com/beary/@lele")!))
        XCTAssertNil(BearyRoute.parse(url: URL(string: "https://teddyhn.com/beary/u/27")!))
    }

    func testParseRejects() {
        XCTAssertNil(BearyRoute.parse(url: URL(string: "https://teddyhn.com/beary/d/")!))
        XCTAssertNil(BearyRoute.parse(url: URL(string: "https://teddyhn.com/beary/@")!))
        XCTAssertNil(BearyRoute.parse(url: URL(string: "https://teddyhn.com/beary/u/abc")!))
        XCTAssertNil(BearyRoute.parse(url: URL(string: "https://teddyhn.com/beary/unknown")!))
        XCTAssertNil(BearyRoute.parse(url: URL(string: "https://example.com/beary")!))
    }

    func testWebURLs() {
        XCTAssertNil(BearyRoute.entry("b_x").webURL)
    }

    func testParseRejectsNonHttpsScheme() {
        XCTAssertNil(BearyRoute.parse(url: URL(string: "http://teddyhn.com/beary/trash")!))
        XCTAssertNil(BearyRoute.parse(url: URL(string: "ftp://teddyhn.com/beary/d/b_abc123")!))
    }
    func testHandoffActivityRequiresExactIdentifierAndIsNotPublicURL() {
        let type = BearyHandoffDraftTarget.activityType
        XCTAssertEqual(BearyHandoffDraftTarget.draftId(activityType: type, userInfo: ["draftId": "draft-a_1"]), "draft-a_1")
        for bad in ["", "../secret", "x/y", "x?key", "正文", String(repeating: "x", count: 129)] {
            XCTAssertNil(BearyHandoffDraftTarget.draftId(activityType: type, userInfo: ["draftId": bad]))
        }
        XCTAssertNil(BearyHandoffDraftTarget.draftId(activityType: type, userInfo: ["draftId": 4]))
        XCTAssertNil(BearyHandoffDraftTarget.draftId(activityType: "other", userInfo: ["draftId": "draft-a"]))
        XCTAssertNil(BearyRoute.parse(url: URL(string: "beary://handoffDraft/draft-a")!))
        let target = BearyHandoffDraftTarget(draftId: "draft-a", accountId: 1,
            sessionGeneration: 2, authEpoch: 3, purgeGeneration: 4, clearEpoch: 5)
        XCTAssertNil(BearyRoute.handoffDraft(target).webURL)
    }

    func testHandoffFirstCredentialResolutionIsExactlyOnePairedTransition() {
        let scope = BearyHandoffOwnerResolution(token: "synthetic", authEpoch: 1, generation: 2, clearEpoch: 3)
        XCTAssertTrue(scope.admits(currentToken: "synthetic", auth: 2, session: 3, clear: 3, confirmedFirstOwner: true))
        XCTAssertFalse(scope.admits(currentToken: "synthetic", auth: 2, session: 3, clear: 3, confirmedFirstOwner: false))
        XCTAssertFalse(scope.admits(currentToken: "replacement", auth: 2, session: 3, clear: 3, confirmedFirstOwner: true))
        XCTAssertFalse(scope.admits(currentToken: "synthetic", auth: 3, session: 4, clear: 3, confirmedFirstOwner: true))
        XCTAssertFalse(scope.admits(currentToken: "synthetic", auth: 2, session: 3, clear: 4, confirmedFirstOwner: true))
    }

    func testHandoffClearTicketRetirementDoesNotReauthorizeOldTarget() {
        let key = BearyLocalClearDurableState.inflightKey
        let previous = UserDefaults.standard.object(forKey: key)
        defer {
            BearyLocalClearDurableState.markCompleted()
            if let previous { UserDefaults.standard.set(previous, forKey: key) }
        }
        BearyLocalClearDurableState.markCompleted()
        let before = BearyHandoffOwnerResolution(token: "synthetic", authEpoch: 1, generation: 2, clearEpoch: 3)
        XCTAssertTrue(before.admits(currentToken: "synthetic", auth: 1, session: 2, clear: 3, confirmedFirstOwner: false))
        BearyLocalClearDurableState.markUnresolved()
        XCTAssertFalse(before.admits(currentToken: "synthetic", auth: 1, session: 2, clear: 3, confirmedFirstOwner: false))
        BearyLocalClearDurableState.markFailed()
        XCTAssertFalse(before.admits(currentToken: "synthetic", auth: 1, session: 2, clear: 3, confirmedFirstOwner: false))
        let fresh = BearyHandoffOwnerResolution(token: "synthetic", authEpoch: 1, generation: 2, clearEpoch: 3)
        XCTAssertTrue(fresh.admits(currentToken: "synthetic", auth: 1, session: 2, clear: 3, confirmedFirstOwner: false))
    }

    func testQueuedHandoffIsDiscardedOnOwnerChange() {
        let target = BearyHandoffDraftTarget(draftId: "draft-a", accountId: 1,
            sessionGeneration: 2, authEpoch: 3, purgeGeneration: 4, clearEpoch: 5)
        var queue = BearyReminderRouteQueue<BearyRoute>()
        XCTAssertTrue(queue.append(.handoffDraft(target), owner: target.routeOwner))
        XCTAssertEqual(queue.firstReadyRoute, .handoffDraft(target))
        let changed = BearyReminderRouteQueue<BearyRoute>.Owner(accountId: 1, sessionGeneration: 3, authEpoch: 3)
        XCTAssertNil(queue.popReady(owner: changed))
        XCTAssertTrue(queue.isEmpty)
    }

}

final class BearyDecodingTests: XCTestCase {
    func testFullEntry() throws {
        let json = """
        {"id":"b_test1","author_id":27,"author_name":"乐乐","author_avatar":"/beary/api/users/27/avatar?v=3",
        "author_cover":null,"author_plus":1,"content":"今天写的第一篇",
        "images":["img1.jpg"],"img_dims":{"img1.jpg":[1200,900]},"weather":"sunny",
        "quote_id":null,"quote":null,"created_at":1761000000000,"publish_at":1761604800000,
        "edit_deadline":1761000900000,"is_public":true,"is_locked":true,"is_mine":false,
        "bookmarked_by_me":false,"recipient_id":null,
        "recipient_name":null,"emotes":[{"emote":"love","count":2,"mine":true}]}
        """
        let e = try bearyDecoder().decode(Entry.self, from: Data(json.utf8))
        XCTAssertEqual(e.id, "b_test1")
        XCTAssertEqual(e.authorId, 27)
        XCTAssertEqual(e.images, ["img1.jpg"])
        XCTAssertEqual(e.imgDims?["img1.jpg"], [1200, 900])
        XCTAssertEqual(e.emotes?.first?.emote, "love")
        XCTAssertEqual(e.emotes?.first?.mine, true)
    }

    func testSlimSearchEntry() throws {
        // 搜索返回的瘦条目只有 9 个字段，解码不能因为缺字段而失败
        let json = """
        {"id":"b_s1","content":"带猫的一天","images":[],"created_at":1761000000000,
        "author_id":1,"author_name":"Teddy","author_avatar":null}
        """
        let e = try bearyDecoder().decode(Entry.self, from: Data(json.utf8))
        XCTAssertEqual(e.id, "b_s1")
        XCTAssertNil(e.publishAt)
    }

    func testArchivedEntryDecodes() throws {
        // 归档字段（2026-12-07）：服务端下发 archived 0/1 与 archived_at（毫秒）；
        // 旧回包缺字段时按未归档算（isArchived 只认显式 1）。
        let archivedJSON = """
        {"id":"b_a1","content":"已归档的一篇","created_at":1761000000000,
        "author_id":1,"author_name":"Teddy","archived":1,"archived_at":1761000100000}
        """
        let archived = try bearyDecoder().decode(Entry.self, from: Data(archivedJSON.utf8))
        XCTAssertEqual(archived.archived, 1)
        XCTAssertEqual(archived.archivedAt, 1761000100000)
        XCTAssertTrue(archived.isArchived)
        let plainJSON = """
        {"id":"b_a2","content":"没归档的一篇","created_at":1761000000000,
        "author_id":1,"author_name":"Teddy"}
        """
        let plain = try bearyDecoder().decode(Entry.self, from: Data(plainJSON.utf8))
        XCTAssertNil(plain.archived)
        XCTAssertFalse(plain.isArchived)
    }

    func testEntryListDecodes() throws {
        let listJSON = """
        {"entries":[],"mailbox_count":2,"trash_count":0,"tl_counts":{"total":10,"priv":1,"pub":9,"next_pub":1762000000000},"delivered_total":null}
        """
        let list = try bearyDecoder().decode(EntryList.self, from: Data(listJSON.utf8))
        XCTAssertEqual(list.entries?.count, 0)
        XCTAssertEqual(list.mailboxCount, 2)
        XCTAssertEqual(list.tlCounts?.pub, 9)
        XCTAssertEqual(list.tlCounts?.nextPub, 1762000000000)
    }

    func testSearchAndMe() throws {
        let sJSON = """
        {"users":[{"id":27,"display_name":"乐乐","handle":"lele","avatar_url":"/beary/api/users/27/avatar?v=3","cover_url":null}],
        "entries":[],"mine":null}
        """
        let s = try bearyDecoder().decode(SearchResult.self, from: Data(sJSON.utf8))
        XCTAssertEqual(s.users?.first?.handle, "lele")
        XCTAssertNil(s.mine)

        let meJSON = """
        {"user":{"id":1,"email":"hi@teddyhn.com","display_name":"Teddy","handle":"teddy",
        "avatar":null,"cover_ver":0,"created_at":1759000000000,"plus":true,
        "plus_until":1801324799000,"plus_free":false,"is_admin":true}}
        """
        let me = try bearyDecoder().decode(MeResponse.self, from: Data(meJSON.utf8))
        XCTAssertEqual(me.user?.handle, "teddy")
        XCTAssertEqual(me.user?.isAdmin, true)
        XCTAssertEqual(me.user?.plusUntil, 1801324799000)
    }
}

// ===== 第十轮 03：TrashItem 编码—解码往返 =====
// saveAll 经 convertToSnakeCase 编码写 trash.json，loadAll 经
// convertFromSnakeCase 解码读回；旧版 encode 漏了 title 与 imageKeys，
// 往返即丢——回收站标题退化、彻底删除后图片缓存精确逐出失效。
final class BearyTrashItemTests: XCTestCase {
    func testRoundTripKeepsTitleAndImageKeys() throws {
        let json = """
        {"id":"b_trash1","content":"今天写的第一篇","title":"带猫的一天",
        "images":["1/abc.jpg","1/def.jpg"],"created_at":1761000000000,
        "publish_at":1761604800000,"published":1,"visibility":"public",
        "deleted_at":1761700000000,"days_left":29}
        """
        let decoded = try bearyDecoder().decode(TrashItem.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.title, "带猫的一天")
        XCTAssertEqual(decoded.imageKeys, ["1/abc.jpg", "1/def.jpg"])

        // 与 BearyJSON.encoder 同口径：convertToSnakeCase
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let data = try encoder.encode(decoded)
        let raw = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(raw.contains("\"title\""))
        XCTAssertTrue(raw.contains("\"images\""))

        let roundTripped = try bearyDecoder().decode(TrashItem.self, from: data)
        XCTAssertEqual(roundTripped.id, "b_trash1")
        XCTAssertEqual(roundTripped.title, "带猫的一天")
        XCTAssertEqual(roundTripped.imageKeys, ["1/abc.jpg", "1/def.jpg"])
        XCTAssertEqual(roundTripped.content, "今天写的第一篇")
        XCTAssertEqual(roundTripped.daysLeft, 29)
    }

    func testOldCacheWithoutTitleAndImagesStillDecodes() throws {
        // 旧版 trash.json 缺 title 与 images 两键，仍须能解码（按 nil 读）
        let json = """
        {"id":"b_old1","content":"旧缓存的一篇","created_at":1761000000000,
        "deleted_at":1761700000000,"days_left":12}
        """
        let decoded = try bearyDecoder().decode(TrashItem.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.id, "b_old1")
        XCTAssertNil(decoded.title)
        XCTAssertNil(decoded.imageKeys)
        XCTAssertEqual(decoded.daysLeft, 12)
    }

    // 质保三轮 T3-C1：本地构造（prependDeleted 入桶）须带齐 title/imageKeys/
    // visibility/published 四字段；旧版只传 6 字段，同步完成前标题退化、图片逐出失效。
    func testLocalInitKeepsTrashFields() throws {
        let item = TrashItem(id: "b_local1", content: "本地删的一篇",
                             createdAt: 1761000000000, publishAt: 1761604800000,
                             deletedAt: 1761700000000, daysLeft: 30,
                             published: 1, visibility: "public",
                             title: "带猫的一天", imageKeys: ["1/abc.jpg", "1/def.jpg"])
        XCTAssertEqual(item.title, "带猫的一天")
        XCTAssertEqual(item.imageKeys, ["1/abc.jpg", "1/def.jpg"])
        XCTAssertEqual(item.visibility, "public")
        XCTAssertEqual(item.published, 1)

        // 与 BearyJSON.encoder 同口径：convertToSnakeCase
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let data = try encoder.encode(item)
        let roundTripped = try bearyDecoder().decode(TrashItem.self, from: data)
        XCTAssertEqual(roundTripped.title, "带猫的一天")
        XCTAssertEqual(roundTripped.imageKeys, ["1/abc.jpg", "1/def.jpg"])
        XCTAssertEqual(roundTripped.visibility, "public")
        XCTAssertEqual(roundTripped.published, 1)
    }

    func testFaceLockedMaskRoundTripsAndOldCacheDefaultsFalse() throws {
        // 上锁遮罩是纯本地标记：往返不丢；旧 trash.json 缺键按 false 读。
        let item = TrashItem(id: "b_locked1", content: "正文", createdAt: 1761000000000,
                             publishAt: nil, deletedAt: 1761700000000, daysLeft: 30,
                             title: "标题", isFaceLocked: true)
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let roundTripped = try bearyDecoder().decode(TrashItem.self, from: encoder.encode(item))
        XCTAssertTrue(roundTripped.isFaceLocked)
        let old = try bearyDecoder().decode(TrashItem.self, from: Data("{\"id\":\"b_old2\"}".utf8))
        XCTAssertFalse(old.isFaceLocked)
        XCTAssertFalse(old.isVaulted)
    }
}

final class BearyScopeTests: XCTestCase {
    func testScopeValues() {
        XCTAssertEqual(BearyAPI.Scope.timeline.rawValue, "timeline")
        XCTAssertEqual(BearyAPI.Scope.mine.rawValue, "mine")
        XCTAssertEqual(BearyAPI.Scope.author(27).authorId, 27)
        XCTAssertNil(BearyAPI.Scope.timeline.authorId)
        XCTAssertEqual(BearyAPI.Scope.tag("日记").rawValue, "tag")
        XCTAssertEqual(BearyAPI.Scope.tag("日记").tagValue, "日记")
    }
}

// ===== 批 E 日记位置：模型解码（只验服务端透传字段的解码；展示脱敏与地图聚合
// 在 BearyLocation.swift，不编进本测试包，见 BearyLocationDisplay / BearyLocationMap）=====
final class BearyLocationDecodingTests: XCTestCase {
    func testEntryLocationFields() throws {
        let json = """
        {"id":"b_loc1","author_id":1,"content":"今天在这家店坐了一下午。",
        "location_name":"某某路 123 号 · 示例咖啡馆","location_district":"鄞州区",
        "created_at":1761000000000,"is_public":true}
        """
        let e = try bearyDecoder().decode(Entry.self, from: Data(json.utf8))
        XCTAssertEqual(e.locationName, "某某路 123 号 · 示例咖啡馆")
        XCTAssertEqual(e.locationDistrict, "鄞州区")
    }

    func testEntryLocationFieldsMissing() throws {
        // 老日记/服务端未透传时两字段缺省为 nil，展示层按无位置处理，不崩解码。
        let json = """
        {"id":"b_loc2","author_id":1,"content":"没有位置的日记。",
        "created_at":1761000000000,"is_public":false}
        """
        let e = try bearyDecoder().decode(Entry.self, from: Data(json.utf8))
        XCTAssertNil(e.locationName)
        XCTAssertNil(e.locationDistrict)
    }
}


// ===== 秒开-网络层：API 专用会话配置 =====
// 只断言配置本身（连接复用口径 + 账号无关缓存关闭 + 共享 cookie 桶），
// 不发真实网络；BearyAPI.swift 本就编进测试包，BearyNetwork 配置
// 不依赖 NativeCommon，故测试目标无需新增文件。
final class BearyNetworkTests: XCTestCase {
    func testDedicatedSessionConfig() {
        let session = BearyAPI.makeDedicatedSession()
        XCTAssertEqual(session.configuration.httpMaximumConnectionsPerHost, 6)
        XCTAssertNil(session.configuration.urlCache)
        XCTAssertTrue(session.configuration.httpCookieStorage === HTTPCookieStorage.shared)
        XCTAssertTrue(session.configuration.httpShouldSetCookies)
    }
}

// ===== 第 7 轮 #7：会话列表 A→B→A 快切，旧请求回包过期判定 =====
// 只比账号 ID 的旧口径下，A→B→A 后旧 A 请求回包时账号 ID 再次相等，
// 会通过校验、把过期会话写回新列表；本测试用可控的代次推进复现：
// 不发真实网络，只推进 (账号 ID, authEpoch) 这一对判定输入——
// 旧请求发起时捕获 (A, 5)，切到 B 再切回 A 后当前为 (A, 7)，
// 账号 ID 相同但代次已变，判定必须为过期。
final class BearyAccountLoadStalenessTests: XCTestCase {
    func testSameAccountSameEpochIsFresh() {
        XCTAssertFalse(BearyAPI.isStaleAccountLoad(requestAccountId: 1, requestEpoch: 5, currentAccountId: 1, currentEpoch: 5))
    }

    func testAccountChangedIsStale() {
        XCTAssertTrue(BearyAPI.isStaleAccountLoad(requestAccountId: 1, requestEpoch: 5, currentAccountId: 2, currentEpoch: 6))
    }

    func testABABackToAWithAdvancedEpochIsStale() {
        // 复现：A 发起加载 (A, epoch 5) 后切到 B (epoch 6)，再切回 A (epoch 7)；
        // 旧 A 请求此时回包——账号 ID 再次相等（旧口径会放行），代次不等必须丢弃。
        let requestAccountId = 1
        let requestEpoch = 5
        let currentAccountId = 1
        let currentEpoch = 7
        XCTAssertEqual(currentAccountId, requestAccountId, "旧口径只比账号 ID：此时相等，会误放行旧回包")
        XCTAssertTrue(BearyAPI.isStaleAccountLoad(requestAccountId: requestAccountId, requestEpoch: requestEpoch, currentAccountId: currentAccountId, currentEpoch: currentEpoch))
    }

    func testLoggedOutIsStale() {
        XCTAssertTrue(BearyAPI.isStaleAccountLoad(requestAccountId: 1, requestEpoch: 5, currentAccountId: nil, currentEpoch: 6))
    }
}

/// Exact production /me flight scope and registry with only synthetic
/// in-memory identifiers. No SessionManager singleton, Keychain or network.
final class BearyMeAuthorityScopeTests: XCTestCase {
    private func scope(_ token: String?, epoch: Int = 1, generation: Int = 1,
                       sequence: Int = 1, seed: Bool = false) -> BearyMeRequestScope {
        BearyMeRequestScope(token: token, epoch: epoch, generation: generation,
                            sequence: sequence, usesScreenshotSeed: seed)
    }

    func testOldDelayedFlightCannotTakeReplacementWaiters() {
        var flights = BearyMeFlightRegistry<String>()
        let a = scope("fixture-A")
        // Just-installed B cookie still has A's old epoch and generation.
        let bBeforeAuthorityChange = scope("fixture-B")
        XCTAssertTrue(flights.replace(with: .init(scope: a, previousUserId: 101,
                                                   expiresAtMs: nil, waiters: ["A1"])).isEmpty)
        XCTAssertTrue(flights.append("A2", matching: a))
        XCTAssertTrue(flights.append(nil, matching: a))
        XCTAssertFalse(flights.append("B-wrong", matching: bBeforeAuthorityChange))
        let b = scope("fixture-B", epoch: 2, generation: 2, sequence: 3)
        XCTAssertEqual(flights.replace(with: .init(scope: b, previousUserId: 101,
                                                   expiresAtMs: nil, waiters: ["B1"])), ["A1", "A2"])
        XCTAssertNil(flights.take(matching: a))
        XCTAssertTrue(flights.append("B2", matching: b))
        XCTAssertEqual(flights.take(matching: b)?.waiters, ["B1", "B2"])
        XCTAssertNil(flights.active)
        XCTAssertNil(flights.take(matching: a))
    }

    func testObservationAdvancesOnlyOnActualTokenChangeAndRejectsABA() {
        var observation = BearyMeCredentialObservation(token: "fixture-A")
        XCTAssertFalse(observation.update("fixture-A"))
        XCTAssertTrue(observation.update("fixture-B"))
        XCTAssertFalse(observation.update("fixture-B"))
        XCTAssertTrue(observation.update("fixture-A"))
        XCTAssertTrue(observation.update(nil))
        XCTAssertFalse(observation.update(nil))
        let a = scope("fixture-A")
        XCTAssertNotEqual(a, scope("fixture-A", epoch: 3, generation: 3, sequence: 3))
        XCTAssertNotEqual(a, scope("fixture-A", epoch: 2))
        XCTAssertNotEqual(a, scope("fixture-A", generation: 2))
        XCTAssertNotEqual(a, scope("fixture-A", sequence: 2))
        XCTAssertNotEqual(a, scope("fixture-A", seed: true))
        XCTAssertTrue(a.matches(token: "fixture-A", epoch: 1, generation: 1,
                                sequence: 1, usesScreenshotSeed: false))
        XCTAssertFalse(a.matches(token: "fixture-B", epoch: 1, generation: 1,
                                 sequence: 1, usesScreenshotSeed: false))
    }

    func testIsolatedResponseProvesOnlyOriginalCredentialAndOwner() {
        let a = scope("fixture-A")
        let proof = a.confirmedCredential(for: 101)
        XCTAssertEqual(proof?.accountId, 101)
        XCTAssertEqual(proof?.token, "fixture-A")
        XCTAssertEqual(proof?.matches(accountId: 101, token: "fixture-A"), true)
        XCTAssertEqual(proof?.matches(accountId: 101, token: "fixture-B"), false)
        XCTAssertEqual(proof?.matches(accountId: 202, token: "fixture-A"), false)
        XCTAssertNil(a.confirmedCredential(for: nil))
        XCTAssertNil(a.confirmedCredential(for: 0))
        XCTAssertNil(a.confirmedCredential(for: -1))
        XCTAssertFalse(scope("").canResolveAuthenticatedUser)
        let anonymous = scope(nil)
        XCTAssertFalse(anonymous.canResolveAuthenticatedUser)
        XCTAssertNil(anonymous.confirmedCredential(for: 101))
        let debug = scope(nil, seed: true)
        XCTAssertTrue(debug.canResolveAuthenticatedUser)
        XCTAssertNil(debug.confirmedCredential(for: 101))
        XCTAssertNil(scope("fixture-A", seed: true).confirmedCredential(for: 101))
        let b = scope("fixture-B", epoch: 2, generation: 2, sequence: 3)
        XCTAssertEqual(b.confirmedCredential(for: 101)?.token, "fixture-B")
    }

    func testOnlyGenuineCurrentOwner401WithMissingCookieExpiresLocalSessionOnce() {
        func expires(old: String? = "fixture-A", next: String? = nil,
                     requested: Int? = 101, current: Int? = 101,
                     triggerCurrent: Bool = true, unauthorized: Bool = true) -> Bool {
            BearyMeCredentialObservation.shouldExpireLostSession(
                previousToken: old, nextToken: next, requestAccountId: requested,
                localAccountId: current, triggerStillCurrent: triggerCurrent, unauthorized: unauthorized)
        }
        XCTAssertTrue(expires())
        XCTAssertFalse(expires(next: "fixture-B"))
        XCTAssertFalse(expires(next: "fixture-A"))
        XCTAssertFalse(expires(old: nil))
        XCTAssertFalse(expires(current: 202))
        XCTAssertFalse(expires(current: nil))
        XCTAssertFalse(expires(requested: nil, current: nil))
        XCTAssertFalse(expires(triggerCurrent: false))
        XCTAssertFalse(expires(unauthorized: false))
        XCTAssertTrue(BearyMeCredentialObservation.shouldAdvanceEpochOnExpiry(
            wasExpired: false, authorityAlreadyInvalidated: false))
        XCTAssertFalse(BearyMeCredentialObservation.shouldAdvanceEpochOnExpiry(
            wasExpired: false, authorityAlreadyInvalidated: true))
        XCTAssertFalse(BearyMeCredentialObservation.shouldAdvanceEpochOnExpiry(
            wasExpired: true, authorityAlreadyInvalidated: false))
    }

    func testAuthorityRefreshPreservesOfflineScreenshotSeedWithoutCredentialProof() {
        let oldSimulation = BearyDevPreviewState.networkSimulation
        let oldSeed = BearyDevPreviewState.screenshotSeedMeJSON
        defer {
            BearyDevPreviewState.networkSimulation = oldSimulation
            BearyDevPreviewState.screenshotSeedMeJSON = oldSeed
        }
        BearyDevPreviewState.networkSimulation = .offline
        BearyDevPreviewState.screenshotSeedMeJSON = #"{"user":{"id":90001,"display_name":"synthetic screenshot"}}"#
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let api = BearyAPI(session: session)
        let seeded = scope("fixture-not-a-real-token", seed: true)
        var received = false
        api.fetchMeForAuthority(seeded) { result in
            guard case .success(let user?) = result else { XCTFail("Offline screenshot seed lost"); return }
            XCTAssertEqual(user.id, 90001)
            XCTAssertNil(seeded.confirmedCredential(for: user.id))
            received = true
        }
        XCTAssertTrue(received)
        // A normal scope may not borrow the seeded JSON even with offline
        // mode active. The isolated request rejects it without networking.
        api.fetchMeForAuthority(scope(nil)) { result in
            guard case .failure(.network) = result else { XCTFail("Non-seed must remain offline"); return }
        }
        BearyDevPreviewState.screenshotSeedMeJSON = nil
        api.fetchMeForAuthority(seeded) { result in
            guard case .failure(.cancelled) = result else { XCTFail("Removed seed must cancel"); return }
        }
    }

    func testOriginalMeDecoderStillHandlesSyntheticSuccessExpiryAndErrors() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let api = BearyAPI(session: session)
        // Only call the existing pure response decoder; no session task.
        api.handleMeResponse(data: Data(#"{"user":{"id":101}}"#.utf8), status: 200, error: nil) { result in
            guard case .success(let user?) = result else { XCTFail("Normal proof response"); return }
            XCTAssertEqual(user.id, 101)
        }
        api.handleMeResponse(data: nil, status: 401, error: nil) { result in
            guard case .success(nil) = result else { XCTFail("Plain 401 should be nil"); return }
        }
        api.handleMeResponse(data: Data(#"{"reason":"revoked","message":"fixture"}"#.utf8),
                             status: 401, error: nil) { result in
            guard case .failure(.authFailure(let reason, _)) = result else { XCTFail("401 reason"); return }
            XCTAssertEqual(reason, "revoked")
        }
        api.handleMeResponse(data: nil, status: 0, error: URLError(.notConnectedToInternet)) { result in
            guard case .failure(.network) = result else { XCTFail("Network error"); return }
        }
        api.handleMeResponse(data: Data("invalid fixture".utf8), status: 200, error: nil) { result in
            guard case .failure(.decoding) = result else { XCTFail("Decode error"); return }
        }
    }

}

/// JSON export must use the typed diary timestamp unit, including
/// historical positive milliseconds below one trillion.
final class BearyDiaryJSONExportDateTests: XCTestCase {
    func testKnownMillisecondsRemainExactBeforeAndAfter2001() {
        let fixtures: [(Int, String)] = [
            (1, "1970-01-01T00:00:00.001Z"),
            (631_152_000_123, "1990-01-01T00:00:00.123Z"),
            (999_999_999_999, "2001-09-09T01:46:39.999Z"),
            (1_000_000_000_000, "2001-09-09T01:46:40.000Z"),
            (1_735_689_600_456, "2025-01-01T00:00:00.456Z")
        ]
        for (milliseconds, expected) in fixtures {
            XCTAssertEqual(BearyFormatters.diaryISO8601String(milliseconds: milliseconds), expected)
        }
        XCTAssertNil(BearyFormatters.diaryISO8601String(milliseconds: nil))
        XCTAssertNil(BearyFormatters.diaryISO8601String(milliseconds: 0))
    }
}

// ===== 审计三轮第 18 项：损坏与恢复路径回归测试（PR #1037 / #1034 / #1039 / #1043 / #1045）=====
// 覆盖：草稿损坏保护（#1037）、回收站编解码往返（#1034）、离线同步写盘失败
// （#1039）、导出缺失游标（#1043）、切号后置顶状态（#1045）。
// 测试 target 不带宿主 App：为编进被测生产文件，本 PR 把 BearyDraftFiles.swift、
// BearyEntrySync.swift、BearyDiaryPin.swift 加进 BearyCoreTests target（与
// BearyAPI.swift 同款做法，见 project.pbxproj）；其余生产文件不动。
// 上述三文件在 App target 内依赖的 SessionManager / DiagFile 不进测试
// target，原因：SessionManager 是登录中枢（signOut 时清十余个缓存与页面类型），
// 整文件编进测试包会把近全 App 拖进来；DiagFile 在 SceneDelegate.swift 内，
// 同样整文件进包即近全 App。故本节给这两个符号各立一个最小测试替身，
// 只镜像被测文件实际用到的 API 口径：
//   - SessionManager.shared.currentUser（MeUser?，可写；生产侧为 private(set)，
//     测试直接赋值模拟切号——替身口径与生产不一致时，被测文件随替身一起
//     编译失败，不会静默通过）；
//   - DiagFile.mark(_:)（空实现；被测路径只在有残留旧图时记诊断日志）。
// 2026-12-09 置顶改最多 3 篇：BearyDiaryPin 的替换确认（confirmReplacement）
// 已删，BearyConfirmSheet 替身随之撤掉（生产侧不再依赖它）。
// BearyBeijingDay 已是独立文件且已编进测试包（第四轮审计 17），不用替身。
// 2026-11-10 变基适配（主线已变，被测口径以现行主线为准）：#933 把 saveDay /
// commitFullSync / TrashSyncStore.saveAll 由 Result 改成 Bool；#941 起回收站
// 写盘代际先记后写（失败也 +1）；#1069 全量提交改 staging 换盘，旧日文件留
// 空数组不删除；#1079 备份失败不再落回 corruptStore，改走 partialSaveFailed；
// #1046 置顶替换确认改走 BearyConfirmSheet.show。原注 #1037 / #1039 / #1045
// 未合入（分别被 #1079、#941、#975 覆盖），此处测的是现行主线的同款行为。
// 替身行为不参与任何断言；生产侧改了这些 API 的签名，被测文件在测试包内
// 编译即失败（大声失败，非静默通过）。
// 未覆盖（诚实说明）：
//   - #1043 的 fetchScopePage 是 BearySettingsViewController 的 private 方法，
//     整页编进测试包不现实；此处只 pin 住它两道 guard 依赖的模型契约
//     （缺 entries 键解成 nil、末条缺 createdAt 解成 nil），保证 guard
//     不被未来的解码改动悄悄架空；
//   - #1039 的 syncedAccountIdThisLaunch / trashSyncedAccountIdThisLaunch
//     只在联网全量同步的成功分支里置位，无网测不到；此处测作为其门控的
//     store 层 Bool 契约（失败即 false、旧快照保留；回收站代际先记后写，
//     失败也 +1，见 #941）。
// 所有落盘测试都用测试专用账号 id（987xxx），只读写测试运行器自己沙箱的
// Application Support，不碰用户真实数据目录；用完即删。

// MARK: - 第 18 项测试替身（test doubles，见节首说明）

/// 生产 SessionManager（SessionManager.swift，不进测试 target）的最小口径：
/// 只含 BearyEntrySync / BearyDiaryPin / BearyDraftFiles / BearyDraftSync /
/// BearySharedEntryLoader 用到的 shared + currentUser + localAccountId +
/// hasPriorSession + identityResolved。localAccountId 须与生产值（-1）一致，
/// 否则本地桶迁移／同步守卫的测试走错桶。
/// 登录/切号/持久化等行为不在此替身内；测试直接置 currentUser 模拟切号。
final class SessionManager {
    static let shared = SessionManager()
    static let localAccountId = -1
    private(set) var mcpSessionRevision = UUID()
    struct CleanupProof {
        let account: Int
        let installed: String?
        var confirmed: BearyMeConfirmedCredential? = nil
        var restored: (accountId: Int, token: String)? = nil
        var unknown = false
        var expired = false
        var networkOnly = false
        var confirmedEmptyVault = false
    }
    var cleanupProof: CleanupProof? { didSet { mcpSessionRevision = UUID() } }
    func confirmsCleanupOwner(_ id: Int, revision: UUID, scope: BearyTombstonePropagation.CleanupScope) -> Bool {
        guard revision == mcpSessionRevision, let proof = cleanupProof, proof.account == id,
              !proof.expired else { return false }
        if id == Self.localAccountId {
            return !proof.unknown && proof.confirmedEmptyVault && isConfirmedLocalGuest && proof.installed == nil &&
                proof.confirmed == nil && proof.restored == nil
        }
        guard currentUser?.id == id else { return false }
        return scope.accepts(id, installed: proof.installed, confirmed: proof.confirmed,
                             restored: proof.restored, resolved: identityResolved,
                             unknown: proof.unknown, expired: proof.expired, networkOnly: proof.networkOnly)
    }
    var currentUser: MeUser? {
        didSet { if oldValue?.id != currentUser?.id { mcpSessionRevision = UUID() } }
    }
    var currentSessionGeneration: Int = 0
    var currentAuthEpoch: Int { BearyAPI.shared.authEpoch }
    // Explicit synthetic owner proof, not a claim that assigning currentUser
    // is equivalent to a real authenticated/restored credential in the app.
    var handoffConfirmedAccountId: Int?
    func handoffLocalOwner() -> Int? {
        if isConfirmedLocalGuest && identityResolved { return Self.localAccountId }
        guard let id = currentUser?.id, handoffConfirmedAccountId == id else { return nil }
        return id
    }
    /// 生产口径为钥匙串有存量账号；替身恒 false（从未登录游客），
    /// 地图游客读 -1 桶的守卫在测试里按游客口径走。
    var hasPriorSession = false { didSet { if oldValue != hasPriorSession { mcpSessionRevision = UUID() } } }
    /// The book-sync owner fence uses the production confirmed-guest
    /// predicate, not identityResolved alone. Tests can model a cached
    /// credential without granting a guest write.
    var hasCachedSession = false { didSet { if oldValue != hasCachedSession { mcpSessionRevision = UUID() } } }
    var isConfirmedLocalGuest: Bool {
        currentUser == nil && !hasPriorSession && !hasCachedSession
    }
    /// 生产口径：身份已确认（登录成功／确认游客等）才 true，冷启动
    /// 未回包 false，展示读口此时回 nil 不冒充游客。替身默认 true
    /// （已确认游客，与用例置 currentUser=nil 模拟游客同口径）；
    /// 需要未确认态的用例直接置 false，置完须自行复位。
    var identityResolved = true { didSet { if oldValue != identityResolved { mcpSessionRevision = UUID() } } }
}

/// 生产 BearyPlusGate（BearyPlusGate.swift，不进测试 target）的最小口径：
/// BearyDiaryPin.isAtPinLimit 接统一门后需要 canUsePlusFeature。替身恒回
/// false（免费档），置顶上限测试按免费档口径断言。
/// freePinLimit 与生产 BearyPlusGate 限额表同值，改限额两处同步。
enum BearyPlusGate {
    static let freePinLimit = 3
    static func canUsePlusFeature(user: MeUser?) -> Bool { false }
}

/// 生产 DiagFile.mark（SceneDelegate.swift，不进测试 target）：被测路径只在
/// 有残留旧图时记一条诊断日志；替身空实现，不参与断言。
enum DiagFile {
    static func mark(_ stage: String) {}
}

// MARK: - 第 18 项测试辅助

private func bearyTestEntry(id: String, createdAt: Int?, title: String? = nil, images: [String]? = nil, visibility: String? = nil, pinned: Int? = nil) throws -> Entry {
    var dict: [String: Any] = ["id": id, "content": "正文 \(id)", "is_public": true]
    if let created = createdAt { dict["created_at"] = created }
    if let t = title { dict["title"] = t }
    if let imgs = images { dict["images"] = imgs }
    if let v = visibility { dict["visibility"] = v }
    if let p = pinned { dict["pinned"] = p }
    return try bearyDecoder().decode(Entry.self, from: JSONSerialization.data(withJSONObject: dict))
}

private func bearyTestUser(id: Int) throws -> MeUser {
    let me = try bearyDecoder().decode(MeResponse.self, from: Data("{\"user\":{\"id\":\(id)}}".utf8))
    return try XCTUnwrap(me.user)
}

final class BearyRetiredTimelinePageTests: XCTestCase {
    func testOrderedArchivePagePreservesCursorTiesVisibilityAndLookahead() throws {
        let current = try bearyTestEntry(id: "z", createdAt: 300)
        let sameTime = try bearyTestEntry(id: "a", createdAt: 300)
        var archived = try bearyTestEntry(id: "hidden", createdAt: 250)
        archived.archived = 1
        let alreadyShown = try bearyTestEntry(id: "known", createdAt: 220)
        let older = try bearyTestEntry(id: "older", createdAt: 200)
        let last = try bearyTestEntry(id: "last", createdAt: 100)
        let undated = try bearyTestEntry(id: "undated", createdAt: nil)
        let archive = [current, sameTime, archived, alreadyShown, older, last, undated]
        let first = BearyEntrySyncStore.retiredTimelinePage(orderedArchive: archive,
            beforeCreatedAt: 300, beforeId: "z", limit: 2, seenIds: ["z", "known"])
        XCTAssertEqual(first.entries.compactMap(\.id), ["a", "older"])
        XCTAssertFalse(first.exhaustedArchive)
        let tail = BearyEntrySyncStore.retiredTimelinePage(orderedArchive: archive,
            beforeCreatedAt: 200, beforeId: "older", limit: 2, seenIds: ["z", "a", "known", "older"])
        XCTAssertEqual(tail.entries.compactMap(\.id), ["last"])
        XCTAssertTrue(tail.exhaustedArchive)
    }
}

final class BearyCleanupBindingTests: XCTestCase {
    func testRestoredBindingOnlyAuthorizesLocalCleanup() throws {
        typealias Admission = BearyTombstonePropagation.CleanupAdmission
        let session = SessionManager.shared
        let old = (session.currentUser, session.identityResolved, session.cleanupProof)
        defer {
            session.currentUser = old.0
            session.identityResolved = old.1
            session.cleanupProof = old.2
        }
        let id = 987654321
        session.currentUser = try bearyTestUser(id: id)
        session.identityResolved = false
        session.cleanupProof = nil
        XCTAssertNil(Admission.capture(id))
        let binding = SessionManager.CleanupProof(account: id, installed: "mock", restored: (id, "mock"))
        session.cleanupProof = binding
        let local = try XCTUnwrap(Admission.capture(id))
        XCTAssertNil(Admission.capture(id, scope: .transport))
        session.currentUser = try bearyTestUser(id: id + 1)
        XCTAssertNil(Admission.capture(id))
        session.currentUser = try bearyTestUser(id: id)
        XCTAssertFalse(local.valid(id))
        let renewed = try XCTUnwrap(Admission.capture(id))
        typealias Scope = BearyTombstonePropagation.CleanupScope
        let error = APIError.network(URLError(.notConnectedToInternet))
        var offline = binding
        offline.unknown = true
        offline.networkOnly = Scope.boundNetworkFailure(error, owner: id, requestToken: "mock",
            confirmed: nil, restored: binding.restored)
        session.cleanupProof = offline
        XCTAssertFalse(renewed.valid(id))
        XCTAssertNotNil(Admission.capture(id))
        XCTAssertNil(Admission.capture(id, scope: .transport))
        XCTAssertFalse(Scope.boundNetworkFailure(error, owner: id, requestToken: "other",
            confirmed: nil, restored: binding.restored))
        XCTAssertFalse(Scope.boundNetworkFailure(error, owner: id, requestToken: "mock",
            confirmed: nil, restored: nil))
        XCTAssertFalse(Scope.boundNetworkFailure(.unauthorized, owner: id, requestToken: "mock",
            confirmed: nil, restored: binding.restored))
        session.cleanupProof?.expired = true
        XCTAssertNil(Admission.capture(id))
        session.cleanupProof = .init(account: id, installed: "changed", restored: (id, "mock"),
                                     unknown: true, networkOnly: true)
        XCTAssertNil(Admission.capture(id))
        session.cleanupProof = nil
        session.cleanupProof = binding
        XCTAssertFalse(renewed.valid(id))
        for invalid in [
            SessionManager.CleanupProof(account: id, installed: nil, restored: (id, "mock")),
            .init(account: id, installed: "other", restored: (id, "mock")),
            .init(account: id, installed: "mock", restored: (id + 1, "mock")),
            .init(account: id, installed: "mock", restored: (id, "mock"), unknown: true),
            .init(account: id, installed: "mock", restored: (id, "mock"), expired: true)
        ] {
            session.cleanupProof = invalid
            XCTAssertNil(Admission.capture(id))
        }
        session.identityResolved = true
        session.cleanupProof = binding
        XCTAssertNil(Admission.capture(id, scope: .transport))
        session.cleanupProof?.confirmed = BearyMeConfirmedCredential(accountId: id, token: "other")
        XCTAssertNil(Admission.capture(id))
        session.cleanupProof?.confirmed = BearyMeConfirmedCredential(accountId: id, token: "mock")
        let remote = try XCTUnwrap(Admission.capture(id, scope: .transport))
        let verified = session.cleanupProof?.confirmed
        let failed = Scope.boundNetworkFailure(error, owner: id, requestToken: "mock",
                                                confirmed: verified, restored: nil)
        session.cleanupProof = .init(account: id, installed: "mock", confirmed: verified,
                                     unknown: true, networkOnly: failed)
        XCTAssertFalse(remote.valid(id))
        XCTAssertNotNil(Admission.capture(id))
        XCTAssertNil(Admission.capture(id, scope: .transport))
    }
}

// MARK: - 第 18 项用例 1：草稿损坏保护（#1037）

final class BearyDraftBackupTests: XCTestCase {
    private let draftTestUid = -1

    private var baseURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
    }

    private var storeURL: URL {
        baseURL.appendingPathComponent("beary_draft_v3_\(draftTestUid).json")
    }

    private var backupURLs: [URL] {
        let all = (try? FileManager.default.contentsOfDirectory(at: baseURL, includingPropertiesForKeys: nil)) ?? []
        return all.filter { $0.lastPathComponent.hasPrefix("beary_draft_v3_\(draftTestUid).json.corrupt-") }
    }

    private func cleanupDraftTestFiles() {
        // 先恢复目录权限（失败测试里改过），再删文件——删目录内文件要写权限。
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: baseURL.path)
        try? FileManager.default.removeItem(at: storeURL)
        for url in backupURLs { try? FileManager.default.removeItem(at: url) }
    }

    private func writeCorruptDraftStore() throws -> Data {
        // 用生产类型本身编码“好草稿”（与 saveAll 同款 JSONEncoder），再混一条
        // 坏数据拼成损坏库——文件里的好草稿保证是 BearyDraft 能解出的形状；
        // 写完当场自检：首条必须解出 BearyDraft，否则测试搭的库本身就不触发
        // “逐条恢复”分支（自检失败会在此报错，而不是在 loadAllResult 处误报）。
        let goodDraft = BearyDraft(draftId: "d_good", content: "good draft body", images: [], clientReq: "req-1", updatedAt: 1762000000, quoteImages: [], quoteDeleted: false)
        let goodObject = try JSONSerialization.jsonObject(with: JSONEncoder().encode(goodDraft))
        let bad: [String: Any] = ["__notADraft": true]
        let data = try JSONSerialization.data(withJSONObject: [goodObject, bad])
        try data.write(to: storeURL, options: .atomic)
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: storeURL)) as? [Any])
        XCTAssertEqual(raw.count, 2)
        let goodData = try JSONSerialization.data(withJSONObject: raw[0])
        let probe = try JSONDecoder().decode(BearyDraft.self, from: goodData)
        XCTAssertEqual(probe.draftId, "d_good")
        return data
    }

    func testPartialRecoveryAbortsWhenBackupFails() throws {
        let previousAccount = BearyDraftStore.currentAccountId
        defer { cleanupDraftTestFiles(); _ = BearyDraftStore.setAccount(previousAccount) }
        cleanupDraftTestFiles()
        _ = BearyDraftStore.setAccount(draftTestUid)
        let original = try writeCorruptDraftStore()
        // 备份写不进目录：备份失败（读权限还在，读库本身不受影响）。
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: baseURL.path)
        let result = BearyDraftStore.loadAllResult()
        guard case .failure(let error) = result else {
            XCTFail("expected failure when backup fails, got \(result)")
            return
        }
        // #1079（r19-A1）：备份失败不再落回 corruptStore，改走 partialSaveFailed，
        // 好草稿随失败带回（backupURL 为 nil，备份没建成）。
        guard case .partialSaveFailed(let drafts, let kept, let skipped, let backupURL) = error else {
            XCTFail("expected partialSaveFailed, got \(error)")
            return
        }
        XCTAssertNil(backupURL)
        XCTAssertEqual(kept, 1)
        XCTAssertEqual(skipped, 1)
        XCTAssertEqual(drafts.count, 1)
        XCTAssertEqual(drafts.first?.draftId, "d_good")
        XCTAssertNotNil(BearyDraftStore.lastLoadError)
        // 原文件不动：好草稿没被回写丢掉，坏条目仍在原文件里等下次恢复。
        XCTAssertEqual(try Data(contentsOf: storeURL), original)
        XCTAssertTrue(backupURLs.isEmpty)
        // 兼容口径：失败时 loadAll() 返回 []，但 lastLoadError 置标记。
        XCTAssertTrue(BearyDraftStore.loadAll().isEmpty)
        XCTAssertNotNil(BearyDraftStore.lastLoadError)
    }

    func testPartialRecoverySucceedsWhenBackupWorks() throws {
        let previousAccount = BearyDraftStore.currentAccountId
        defer { cleanupDraftTestFiles(); _ = BearyDraftStore.setAccount(previousAccount) }
        cleanupDraftTestFiles()
        _ = BearyDraftStore.setAccount(draftTestUid)
        let original = try writeCorruptDraftStore()
        let result = BearyDraftStore.loadAllResult()
        guard case .success(let drafts) = result else {
            XCTFail("expected success when backup works, got \(result)")
            return
        }
        XCTAssertEqual(drafts.count, 1)
        XCTAssertEqual(drafts.first?.draftId, "d_good")
        XCTAssertEqual(drafts.first?.content, "good draft body")
        XCTAssertNil(BearyDraftStore.lastLoadError)
        // 好数据已回写（坏条目出库），原损坏内容只留在备份里。
        guard let backup = backupURLs.first else {
            XCTFail("expected one backup file after recovery")
            return
        }
        XCTAssertEqual(backupURLs.count, 1)
        XCTAssertEqual(try Data(contentsOf: backup), original)
        let rewritten = try XCTUnwrap(BearyStoreSchema.decodeArrayStrict(BearyDraft.self, from: Data(contentsOf: storeURL), decoder: JSONDecoder()))
        XCTAssertEqual(rewritten.count, 1)
        XCTAssertEqual(rewritten.first?.draftId, "d_good")
    }

    // 151 反馈：游客首启身份未确认（accountId nil）时草稿保存恒失败。
    // 单桶口径下 nil 归一本地桶，保存与回读都必须成功。
    func testSaveDraftWithNilAccountUsesLocalBucket() {
        let previousAccount = BearyDraftStore.currentAccountId
        defer { cleanupDraftTestFiles(); _ = BearyDraftStore.setAccount(previousAccount) }
        cleanupDraftTestFiles()
        BearyDraftStore.currentAccountId = nil
        let draft = BearyDraft(draftId: "d_guest", content: "", images: [], clientReq: "req-guest", updatedAt: 1762000000, locationName: "竹根", quoteImages: [], quoteDeleted: false)
        XCTAssertTrue(BearyDraftStore.save(draft, forAccount: nil))
        XCTAssertEqual(BearyDraftStore.loadAll(forAccount: nil).first?.draftId, "d_guest")
        XCTAssertNotNil(BearyDraftImageStore.directory(forAccount: nil))
    }
}

// MARK: - 第 18 项用例 2：回收站编解码往返（#1034）

final class BearyTrashRoundtripTests: XCTestCase {
    private func trashRoundtrip(_ item: TrashItem) throws -> TrashItem {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(TrashItem.self, from: encoder.encode(item))
    }

    func testTrashItemRoundtripKeepsTitleAndImageKeys() throws {
        let item = TrashItem(id: "b_t1", content: "正文", createdAt: 1761000000000, publishAt: nil, deletedAt: 1762000000000, daysLeft: 30, published: nil, visibility: "public", title: "标题", imageKeys: ["k1", "k2"])
        let back = try trashRoundtrip(item)
        XCTAssertEqual(back.id, "b_t1")
        XCTAssertEqual(back.content, "正文")
        XCTAssertEqual(back.visibility, "public")
        XCTAssertEqual(back.title, "标题")
        XCTAssertEqual(back.imageKeys, ["k1", "k2"])
        XCTAssertEqual(back.daysLeft, 30)
    }

    func testTrashItemDecodesServerShape() throws {
        // 服务端 trash 行：图片 keys 在 "images" 键下（CodingKeys 配对）。
        let json = """
        {"id":"b_t2","content":"正文","created_at":1761000000000,"deleted_at":1762000000000,
        "days_left":30,"visibility":"friends","title":"标题","images":["k1","k2","k3"]}
        """
        let item = try bearyDecoder().decode(TrashItem.self, from: Data(json.utf8))
        XCTAssertEqual(item.title, "标题")
        XCTAssertEqual(item.imageKeys, ["k1", "k2", "k3"])
        XCTAssertEqual(item.visibility, "friends")
    }

    func testTrashItemNilFieldsStayNil() throws {
        // 旧缓存行无标题/图片：编解码不凭空补值。
        let item = TrashItem(id: "b_t3", content: nil, createdAt: nil, publishAt: nil, deletedAt: 1, daysLeft: 30)
        let back = try trashRoundtrip(item)
        XCTAssertNil(back.title)
        XCTAssertNil(back.imageKeys)
        XCTAssertNil(back.visibility)
    }

    func testPrependDeletedCarriesTitleImageKeysVisibility() throws {
        // #1034 全链路：删帖进桶 → 落盘 → 重读，标题/图片 keys/可见性都在。
        let uid = 987003
        let dir = try XCTUnwrap(BearyTrashSyncStore.accountDir(accountId: uid))
        defer { try? FileManager.default.removeItem(at: dir) }
        try? FileManager.default.removeItem(at: dir)
        let oldItem = TrashItem(id: "b_old", content: "旧篇", createdAt: 1761000000000, publishAt: nil, deletedAt: 1761000001000, daysLeft: 29, published: nil, visibility: "private", title: "旧标题", imageKeys: ["k0"])
        XCTAssertTrue(BearyTrashSyncStore.saveAll(accountId: uid, items: [oldItem]), "seed bucket")
        let entry = try bearyTestEntry(id: "b_pre1", createdAt: 1761000000000, title: "待删标题", images: ["k1", "k2"], visibility: "friends")
        BearyTrashSyncStore.prependDeleted(accountId: uid, entry: entry, retentionDays: 30)
        let items = try XCTUnwrap(BearyTrashSyncStore.loadAll(accountId: uid))
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items.first?.id, "b_pre1")
        XCTAssertEqual(items.first?.title, "待删标题")
        XCTAssertEqual(items.first?.imageKeys, ["k1", "k2"])
        XCTAssertEqual(items.first?.visibility, "friends")
        XCTAssertEqual(items.first?.daysLeft, 30)
        XCTAssertNotNil(items.first?.deletedAt)
        XCTAssertEqual(items.last?.id, "b_old")
    }

    func testPurgeExpiredLocalItems() throws {
        // 本地过期清理：超保留期清、未超留、deletedAt 缺失留；
        // deviceOnlyOnly 时服务端条目不动（登录桶口径）。
        let uid = 987013
        let dir = try XCTUnwrap(BearyTrashSyncStore.accountDir(accountId: uid))
        defer { try? FileManager.default.removeItem(at: dir) }
        try? FileManager.default.removeItem(at: dir)
        let nowMs = 1762000000000
        let dayMs = 24 * 3600 * 1000
        let expiredGuest = TrashItem(id: "b_exp", content: "expired", createdAt: nil, publishAt: nil, deletedAt: nowMs - 31 * dayMs, daysLeft: 0)
        let fresh = TrashItem(id: "b_fresh", content: "fresh", createdAt: nil, publishAt: nil, deletedAt: nowMs - 29 * dayMs, daysLeft: 1)
        let noDeletedAt = TrashItem(id: "b_nodate", content: "nodate", createdAt: nil, publishAt: nil, deletedAt: nil, daysLeft: nil)
        let expiredServer = TrashItem(id: "b_srv", content: "server", createdAt: nil, publishAt: nil, deletedAt: nowMs - 31 * dayMs, daysLeft: 0)
        let expiredDeviceOnly = TrashItem(id: "b_dev", content: "device", createdAt: nil, publishAt: nil, deletedAt: nowMs - 31 * dayMs, daysLeft: 0, isDeviceOnly: true)
        XCTAssertTrue(BearyTrashSyncStore.saveAll(accountId: uid, items: [expiredGuest, fresh, noDeletedAt, expiredServer, expiredDeviceOnly]), "seed bucket")
        // 登录桶口径：只清只留本机过期条目，服务端过期条目留待服务端真删。
        let keptLogin = try XCTUnwrap(BearyTrashSyncStore.purgeExpiredLocalItems(accountId: uid, retentionDays: 30, deviceOnlyOnly: true, nowMs: nowMs))
        XCTAssertEqual(Set(keptLogin.map { $0.id }), ["b_exp", "b_fresh", "b_nodate", "b_srv"])
        // 游客桶口径：整桶按 30 天清；90 天保留期下 31 天前的条目不清。
        let keptPlus = try XCTUnwrap(BearyTrashSyncStore.purgeExpiredLocalItems(accountId: uid, retentionDays: 90, deviceOnlyOnly: false, nowMs: nowMs))
        XCTAssertEqual(Set(keptPlus.map { $0.id }), ["b_exp", "b_fresh", "b_nodate", "b_srv"])
        let keptGuest = try XCTUnwrap(BearyTrashSyncStore.purgeExpiredLocalItems(accountId: uid, retentionDays: 30, deviceOnlyOnly: false, nowMs: nowMs))
        XCTAssertEqual(Set(keptGuest.map { $0.id }), ["b_fresh", "b_nodate"])
        // 落盘已清（重读一致），无桶回 nil。
        XCTAssertEqual(Set((BearyTrashSyncStore.loadAll(accountId: uid) ?? []).map { $0.id }), ["b_fresh", "b_nodate"])
        try? FileManager.default.removeItem(at: dir)
        XCTAssertNil(BearyTrashSyncStore.purgeExpiredLocalItems(accountId: 987014, retentionDays: 30, deviceOnlyOnly: false, nowMs: nowMs))
    }
}

// MARK: - 第 18 项用例 3：离线同步写盘失败（#1039）

final class BearySyncWriteResultTests: XCTestCase {
    func testSaveDayFailureKeepsOldSnapshot() throws {
        let uid = 987042
        let dir = try XCTUnwrap(BearyEntrySyncStore.accountDir(accountId: uid))
        let dayURL = try XCTUnwrap(BearyEntrySyncStore.dayFileURL(accountId: uid, dayKey: "2026-10-21"))
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path); try? FileManager.default.removeItem(at: dir) }
        try? FileManager.default.removeItem(at: dir)
        let oldEntry = try bearyTestEntry(id: "b_old", createdAt: 1761000000000)
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: uid, dayKey: "2026-10-21", entries: [oldEntry]), "seed old day file")
        let oldData = try Data(contentsOf: dayURL)
        // 目录只读：原子写建不出临时文件 → failure，旧日文件原样保留。
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        let newEntry = try bearyTestEntry(id: "b_new", createdAt: 1761000000000)
        XCTAssertFalse(BearyEntrySyncStore.saveDay(accountId: uid, dayKey: "2026-10-21", entries: [newEntry]), "read-only directory")
        XCTAssertEqual(try Data(contentsOf: dayURL), oldData)
        XCTAssertEqual(BearyEntrySyncStore.loadDay(accountId: uid, dayKey: "2026-10-21")?.map { $0.id }, ["b_old"])
    }

    func testCommitFullSyncSuccessEmptiesStaleDays() throws {
        let uid = 987022
        let dir = try XCTUnwrap(BearyEntrySyncStore.accountDir(accountId: uid))
        defer { try? FileManager.default.removeItem(at: dir) }
        try? FileManager.default.removeItem(at: dir)
        let staleURL = dir.appendingPathComponent("2026-10-20.json")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("[]".utf8).write(to: staleURL)
        let entry = try bearyTestEntry(id: "b_c1", createdAt: 1761000000000)
        XCTAssertTrue(BearyEntrySyncStore.commitFullSync(accountId: uid, grouped: ["2026-10-21": [entry]]), "commit")
        // #1069 staging 换盘：旧日文件不删除，留空数组占位（loadDay 读到 []）。
        XCTAssertTrue(FileManager.default.fileExists(atPath: staleURL.path))
        XCTAssertEqual(BearyEntrySyncStore.loadDay(accountId: uid, dayKey: "2026-10-20")?.count, 0)
        XCTAssertEqual(BearyEntrySyncStore.loadDay(accountId: uid, dayKey: "2026-10-21")?.map { $0.id }, ["b_c1"])
    }

    func testCommitFullSyncRecoversWhenLiveDirBlockedByFile() throws {
        let uid = 987032
        let dir = try XCTUnwrap(BearyEntrySyncStore.accountDir(accountId: uid))
        let backup = try XCTUnwrap(BearyEntrySyncStore.backupDir(accountId: uid))
        let staging = try XCTUnwrap(BearyEntrySyncStore.stagingDir(accountId: uid))
        defer {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.removeItem(at: backup)
            try? FileManager.default.removeItem(at: staging)
        }
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.removeItem(at: backup)
        try? FileManager.default.removeItem(at: staging)
        _ = FileManager.default.createFile(atPath: dir.path, contents: Data("block".utf8))
        let entry = try bearyTestEntry(id: "b_c2", createdAt: 1761000000000)
        // #1069 staging 换盘：活盘路径被文件占住也不失败——换盘时旧文件搬进 .bak，新日照常落盘。
        XCTAssertTrue(BearyEntrySyncStore.commitFullSync(accountId: uid, grouped: ["2026-10-21": [entry]]), "live dir blocked by file recovers via swap")
        XCTAssertEqual(BearyEntrySyncStore.loadDay(accountId: uid, dayKey: "2026-10-21")?.map { $0.id }, ["b_c2"])
        XCTAssertEqual(try? Data(contentsOf: backup), Data("block".utf8))
    }

    func testTrashSaveAllFailureKeepsOldSnapshotAndBumpsGeneration() throws {
        let uid = 987013
        let dir = try XCTUnwrap(BearyTrashSyncStore.accountDir(accountId: uid))
        let fileURL = try XCTUnwrap(BearyTrashSyncStore.fileURL(accountId: uid))
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path); try? FileManager.default.removeItem(at: dir) }
        try? FileManager.default.removeItem(at: dir)
        let oldItem = TrashItem(id: "b_old", content: "旧快照", createdAt: 1761000000000, publishAt: nil, deletedAt: 1762000000000, daysLeft: 30, published: nil, visibility: "public", title: "旧标题", imageKeys: ["k9"])
        XCTAssertTrue(BearyTrashSyncStore.saveAll(accountId: uid, items: [oldItem]), "seed old snapshot")
        let oldData = try Data(contentsOf: fileURL)
        let generationBefore = BearyTrashSyncStore.currentWriteSequence()
        // 目录只读：写失败、旧 trash.json 原样保留；写盘代际先记后写（#941），失败也 +1。
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        XCTAssertFalse(BearyTrashSyncStore.saveAll(accountId: uid, items: []), "read-only directory")
        XCTAssertEqual(try Data(contentsOf: fileURL), oldData)
        XCTAssertEqual(BearyTrashSyncStore.currentWriteSequence(), generationBefore + 1)
        XCTAssertEqual(BearyTrashSyncStore.loadAll(accountId: uid)?.map { $0.id }, ["b_old"])
    }

    func testTrashSaveAllSuccessBumpsGeneration() throws {
        let uid = 987023
        let dir = try XCTUnwrap(BearyTrashSyncStore.accountDir(accountId: uid))
        defer { try? FileManager.default.removeItem(at: dir) }
        try? FileManager.default.removeItem(at: dir)
        let generationBefore = BearyTrashSyncStore.currentWriteSequence()
        XCTAssertTrue(BearyTrashSyncStore.saveAll(accountId: uid, items: []), "save empty bucket")
        XCTAssertEqual(BearyTrashSyncStore.currentWriteSequence(), generationBefore + 1)
        XCTAssertEqual(BearyTrashSyncStore.loadAll(accountId: uid)?.count, 0)
    }
}

// MARK: - 第 18 项用例 4：导出缺失游标（#1043，模型契约层）

final class BearyExportCursorTests: XCTestCase {
    func testEntryListWithoutEntriesKeyDecodesToNilNotEmpty() throws {
        // #1043 第一道 guard 认的是“键缺失”：缺 entries 键必须解成 nil，
        // 不能默认成 []——否则“空页”与“回包结构异常”无法区分，guard 恒不触发。
        let list = try bearyDecoder().decode(EntryList.self, from: Data("{\"mailbox_count\":0,\"trash_count\":0}".utf8))
        XCTAssertNil(list.entries)
    }

    func testEntryListWithEmptyEntriesIsEmptyPage() throws {
        // 对照：entries 键在、数组为空，是合法空页（与缺失不同）。
        let list = try bearyDecoder().decode(EntryList.self, from: Data("{\"entries\":[]}".utf8))
        XCTAssertEqual(list.entries?.count, 0)
    }

    func testEntryWithoutCreatedAtDecodesToNil() throws {
        let entry = try bearyTestEntry(id: "b_nocursor", createdAt: nil)
        XCTAssertNil(entry.createdAt)
    }

    func testFullPageWithLastEntryMissingCreatedAt() throws {
        // 满 50 条且末条缺 createdAt：正是 #1043 第二道 guard 匹配的形状——
        // 末条无游标，无法续翻，不得按完整页收尾。
        var dicts: [[String: Any]] = []
        for i in 0..<50 {
            var d: [String: Any] = ["id": "b_p\(i)", "content": "第\(i)篇", "created_at": 1761000000000 + i * 1000, "is_public": true]
            if i == 49 { d.removeValue(forKey: "created_at") }
            dicts.append(d)
        }
        let entries = try bearyDecoder().decode([Entry].self, from: JSONSerialization.data(withJSONObject: dicts))
        XCTAssertEqual(entries.count, 50)
        XCTAssertNotNil(entries.first?.createdAt)
        XCTAssertNil(entries.last?.createdAt)
    }
}

// MARK: - 第 18 项用例 5：切号后置顶状态（#1045）

final class BearyDiaryPinAccountTests: XCTestCase {
    private func setUser(_ id: Int?) throws {
        SessionManager.shared.currentUser = try id.map { try bearyTestUser(id: $0) }
    }

    private func clearPin(for userId: Int) throws {
        try setUser(userId)
        BearyDiaryPin.currentPinnedEntryIds = []
    }

    func testPinnedMemorySharedAcrossAccounts() throws {
        // 单桶：置顶记忆不认账号，切号/游客同一份。
        defer { try? clearPin(for: 1); SessionManager.shared.currentUser = nil }
        try setUser(1)
        BearyDiaryPin.currentPinnedEntryIds = ["b_pinA"]
        try setUser(27)
        XCTAssertEqual(BearyDiaryPin.currentPinnedEntryIds, ["b_pinA"])
        SessionManager.shared.currentUser = nil
        XCTAssertEqual(BearyDiaryPin.currentPinnedEntryIds, ["b_pinA"])
        BearyDiaryPin.noteEntries([try bearyTestEntry(id: "b_pinB", createdAt: 1761000000000, pinned: 1)])
        XCTAssertEqual(Set(BearyDiaryPin.currentPinnedEntryIds), ["b_pinA", "b_pinB"])
        BearyDiaryPin.notePinResult(entryId: "b_pinB", pinned: false)
        XCTAssertEqual(BearyDiaryPin.currentPinnedEntryIds, ["b_pinA"])
    }

    func testPinOwnershipSingleBucketIgnoresLoginState() throws {
        // 单桶：本地桶篇（authorId == -1）登录后仍是本人，
        // 不因登录反被判非本人；旧正号 + isMine 归一同样本人；
        // 他人正号无 isMine 仍非本人。
        defer { SessionManager.shared.currentUser = nil }
        try setUser(27)
        var local = try bearyTestEntry(id: "b_local", createdAt: 1761000000000)
        local.authorId = -1
        XCTAssertTrue(BearyDiaryPin.isOwn(local))
        var legacy = try bearyTestEntry(id: "b_legacy", createdAt: 1761000000000)
        legacy.authorId = 424242
        legacy.isMine = true
        XCTAssertTrue(BearyDiaryPin.isOwn(legacy))
        var other = try bearyTestEntry(id: "b_other", createdAt: 1761000000000)
        other.authorId = 424242
        other.isMine = false
        XCTAssertFalse(BearyDiaryPin.isOwn(other))
    }

    func testPinLimitCountsListAndMemoryTogether() throws {
        defer { try? clearPin(for: 1); SessionManager.shared.currentUser = nil }
        try setUser(1)
        // 列表里 2 篇置顶＋记忆里 1 篇（当前列表未含）＝ 3 篇，已满。
        BearyDiaryPin.currentPinnedEntryIds = ["b_mem"]
        let entries = [
            try bearyTestEntry(id: "b_a", createdAt: 1761000000000, pinned: 1),
            try bearyTestEntry(id: "b_b", createdAt: 1761000000000, pinned: 1),
            try bearyTestEntry(id: "b_c", createdAt: 1761000000000),
        ]
        XCTAssertEqual(BearyDiaryPin.pinnedCount(excluding: "b_c", in: entries), 3)
        XCTAssertTrue(BearyDiaryPin.isAtPinLimit(excluding: "b_c", in: entries))
        // 目标篇本身已置顶不计入：对已置顶篇取消置顶不限。
        XCTAssertFalse(BearyDiaryPin.isAtPinLimit(excluding: "b_a", in: entries))
        // 记忆清掉后只剩列表里 2 篇，未满。
        BearyDiaryPin.currentPinnedEntryIds = []
        XCTAssertEqual(BearyDiaryPin.pinnedCount(excluding: "b_c", in: entries), 2)
        XCTAssertFalse(BearyDiaryPin.isAtPinLimit(excluding: "b_c", in: entries))
        // 列表里出现的不置顶篇会把记忆里的同 id 清掉（另一台设备取消后不占名额）。
        BearyDiaryPin.currentPinnedEntryIds = ["b_a"]
        BearyDiaryPin.noteEntries([try bearyTestEntry(id: "b_a", createdAt: 1761000000000)])
        XCTAssertTrue(BearyDiaryPin.currentPinnedEntryIds.isEmpty)
    }
}

// MARK: - T3：搜索摘要优先命中词附近的句子
final class BearySearchPresentationIntentTests: XCTestCase {
    private let owner = BearySearchPresentationIntent.Owner(accountId: 42, sessionGeneration: 3, authEpoch: 7)

    func testPendingFirstSearchSurvivesTwoLeaveNotificationsAndResumesOnlyOnce() {
        var state = BearySearchPresentationIntent()
        let ticket = state.begin(owner: owner, query: "fixture", sequence: 1)
        state.leave()
        state.leave()
        XCTAssertEqual(state.finish(ticket, owner: owner, sequence: 2), .obsolete)
        XCTAssertEqual(state.resume(owner: owner, currentQuery: "fixture", composing: false), .query("fixture"))
        XCTAssertEqual(state.resume(owner: owner, currentQuery: "fixture", composing: false), .none)
    }

    func testDebounceEmptyIntentAndCommittedResultDoNotLoseCurrentState() {
        var state = BearySearchPresentationIntent()
        _ = state.begin(owner: owner, query: "", sequence: 2)
        state.leave()
        XCTAssertEqual(state.resume(owner: owner, currentQuery: "", composing: false), .query(""))
        let committed = state.begin(owner: owner, query: "new", sequence: 3)
        XCTAssertEqual(state.finish(committed, owner: owner, sequence: 3), .accepted)
        state.leave()
        XCTAssertEqual(state.resume(owner: owner, currentQuery: "new", composing: false), .none)
    }

    func testDifferentOwnerEpochQueryAndComposingCannotResumeOldIntent() {
        let variants = [
            BearySearchPresentationIntent.Owner(accountId: 43, sessionGeneration: 3, authEpoch: 7),
            BearySearchPresentationIntent.Owner(accountId: 42, sessionGeneration: 4, authEpoch: 7),
            BearySearchPresentationIntent.Owner(accountId: 42, sessionGeneration: 3, authEpoch: 8),
        ]
        for nextOwner in variants {
            var state = BearySearchPresentationIntent()
            let ticket = state.begin(owner: owner, query: "fixture", sequence: 4)
            XCTAssertEqual(state.finish(ticket, owner: nextOwner, sequence: 4), .discarded)
            XCTAssertNil(state.pending)
            state.leave()
            XCTAssertEqual(state.resume(owner: nextOwner, currentQuery: "fixture", composing: false), .none)
            let interrupted = state.begin(owner: owner, query: "fixture", sequence: 5)
            state.leave()
            XCTAssertEqual(state.finish(interrupted, owner: nextOwner, sequence: 6), .obsolete)
            XCTAssertEqual(state.resume(owner: nextOwner, currentQuery: "fixture", composing: false), .discarded)
        }
        var state = BearySearchPresentationIntent()
        _ = state.begin(owner: owner, query: "old", sequence: 5)
        state.leave()
        XCTAssertEqual(state.resume(owner: owner, currentQuery: "new", composing: false), .discarded)
        _ = state.begin(owner: owner, query: "fixture", sequence: 6)
        state.leave()
        XCTAssertEqual(state.resume(owner: owner, currentQuery: "fixture", composing: true), .discarded)
    }

    func testVisibleDebounceOwnerChangeConsumesOnlyItsOwnTicket() {
        var state = BearySearchPresentationIntent()
        let changed = BearySearchPresentationIntent.Owner(
            accountId: owner.accountId, sessionGeneration: owner.sessionGeneration, authEpoch: owner.authEpoch + 1)
        let old = state.begin(owner: owner, query: "same", sequence: 1)
        let new = state.begin(owner: changed, query: "new", sequence: 2)
        XCTAssertEqual(state.validateDebounce(old, owner: changed, sequence: 2,
                                              currentQuery: "new", composing: false), .obsolete)
        XCTAssertEqual(state.pending, new)
        XCTAssertEqual(state.validateDebounce(new, owner: changed, sequence: 2,
                                              currentQuery: "new", composing: false), .accepted)
        XCTAssertEqual(state.pending, new)
        let stale = state.begin(owner: owner, query: "same", sequence: 3)
        XCTAssertEqual(state.validateDebounce(stale, owner: changed, sequence: 3,
                                              currentQuery: "same", composing: false), .discarded)
        XCTAssertNil(state.pending)
        XCTAssertEqual(state.finish(stale, owner: changed, sequence: 3), .obsolete)
        state.leave()
        XCTAssertEqual(state.resume(owner: changed, currentQuery: "same", composing: false), .none)
    }

    func testGlobalIndexInvalidationConsumesOnlyTheMatchingOwnedTicket() {
        var state = BearySearchPresentationIntent()
        let old = state.begin(owner: owner, query: "old", sequence: 1, indexGeneration: 10)
        let new = state.begin(owner: owner, query: "new", sequence: 2, indexGeneration: 11)
        XCTAssertEqual(state.finish(old, owner: owner, sequence: 2, indexGeneration: 12), .obsolete)
        XCTAssertEqual(state.pending, new)
        XCTAssertEqual(state.finish(new, owner: owner, sequence: 2, indexGeneration: 12), .invalidated)
        XCTAssertNil(state.pending)
        let fresh = state.begin(owner: owner, query: "fresh", sequence: 3, indexGeneration: 13)
        XCTAssertEqual(state.finish(fresh, owner: owner, sequence: 3, indexGeneration: 13), .accepted)
    }

    func testExplicitSearchClearRetiresPendingAndInterruptedInsteadOfReturningQuery() {
        var state = BearySearchPresentationIntent()
        let pending = state.begin(owner: owner, query: "fixture", sequence: 1, indexGeneration: 4)
        state.reset() // explicit clear, not ordinary back preserving intent
        state.leave()
        XCTAssertEqual(state.finish(pending, owner: owner, sequence: 2, indexGeneration: 4), .obsolete)
        XCTAssertEqual(state.resume(owner: owner, currentQuery: "", composing: false), .none)
        let fresh = state.begin(owner: owner, query: "fresh", sequence: 3, indexGeneration: 5)
        XCTAssertEqual(state.finish(pending, owner: owner, sequence: 3, indexGeneration: 5), .obsolete)
        XCTAssertEqual(state.pending, fresh)
    }

    func testLateCompletionCannotConsumeNewTicketOrRestoreAfterReset() {
        var state = BearySearchPresentationIntent()
        let old = state.begin(owner: owner, query: "a", sequence: 1)
        let new = state.begin(owner: owner, query: "b", sequence: 2)
        XCTAssertEqual(state.finish(old, owner: owner, sequence: 2), .obsolete)
        XCTAssertEqual(state.pending, new)
        state.leave()
        state.reset()
        XCTAssertEqual(state.resume(owner: owner, currentQuery: "b", composing: false), .none)
    }
}

final class BearySearchIndexGenerationTests: XCTestCase {
    func testStaleSceneLeaveTypingAndDoubleDisappearanceCannotCancelFreshLease() {
        let index = BearySearchIndexGeneration()
        let sceneA = index.advance()
        let sceneB = index.advance()
        XCTAssertFalse(index.compareAndCancel(expectedGeneration: sceneA))
        XCTAssertEqual(index.current(), sceneB)
        XCTAssertTrue(index.compareAndCancel(expectedGeneration: sceneB))
        let afterB = index.current()
        XCTAssertFalse(index.compareAndCancel(expectedGeneration: sceneB))
        XCTAssertEqual(index.current(), afterB)
        let returned = index.advance()
        XCTAssertFalse(index.compareAndCancel(expectedGeneration: sceneB))
        XCTAssertEqual(index.current(), returned)
    }

    func testConcurrentReplacementAndOldCancellationCannotRevokeReplacement() {
        // Both interleavings: stale cancellation before or after replacement.
        for _ in 0..<25 {
            let index = BearySearchIndexGeneration()
            let old = index.advance()
            let newBox = SearchLeaseTestBox()
            DispatchQueue.concurrentPerform(iterations: 2) { step in
                if step == 0 { newBox.set(index.advance()) }
                else { _ = index.compareAndCancel(expectedGeneration: old) }
            }
            XCTAssertEqual(index.current(), newBox.value())
        }
    }

    private final class SearchLeaseTestBox {
        private let lock = NSLock()
        private var newValue = 0
        func set(_ value: Int) { lock.lock(); defer { lock.unlock() }; newValue = value }
        func value() -> Int { lock.lock(); defer { lock.unlock() }; return newValue }
    }
}

final class BearySearchPaginationIntentTests: XCTestCase {
    private let owner = BearySearchPresentationIntent.Owner(accountId: 42, sessionGeneration: 3, authEpoch: 7)

    private func first(_ owner: BearySearchPaginationIntent.Owner, query: String = "one",
                       seq: Int = 1) -> BearySearchPaginationIntent.ResultTicket {
        BearySearchPresentationIntent.Ticket(owner: owner, query: query, sequence: seq, indexGeneration: seq)
    }

    func testGlobalIndexGenerationCannotBeBorrowedAndReturnLeaseIsExplicit() throws {
        var state = BearySearchPaginationIntent()
        state.commitFirst(first(owner))
        XCTAssertNil(state.begin(owner: owner, query: "one", sequence: 1, indexGeneration: 2, offset: 20))
        state.renewAfterReturn(owner: owner, query: "one") { XCTFail("not a return"); return 2 }
        XCTAssertEqual(state.indexLease, 1)
        state.leave()
        let aba = BearySearchPresentationIntent.Owner(accountId: owner.accountId,
            sessionGeneration: owner.sessionGeneration + 1, authEpoch: owner.authEpoch)
        state.renewAfterReturn(owner: aba, query: "one") { XCTFail("not the owner"); return 2 }
        state.renewAfterReturn(owner: owner, query: "other") { XCTFail("not the query"); return 2 }
        XCTAssertNil(state.indexLease)
        state.renewAfterReturn(owner: owner, query: "one") { 3 }
        state.renewAfterReturn(owner: owner, query: "one") { XCTFail("already renewed"); return 4 }
        XCTAssertEqual(state.indexLease, 3)
        let ticket = try XCTUnwrap(state.begin(owner: owner, query: "one", sequence: 3, indexGeneration: 3, offset: 20))
        XCTAssertEqual(state.finish(ticket, owner: owner, query: "one", sequence: 3, indexGeneration: 4, offset: 20), .invalidated)
        XCTAssertNil(state.pending)
        XCTAssertNil(state.begin(owner: owner, query: "one", sequence: 3, indexGeneration: 4, offset: 20))
    }

    func testRenderedOwnerAndQueryAreNeverRecapturedForOldRows() throws {
        var state = BearySearchPaginationIntent()
        state.commitFirst(first(owner))
        XCTAssertNil(state.begin(owner: owner, query: "two", sequence: 2, indexGeneration: 2, offset: 20))
        let next = BearySearchPresentationIntent.Owner(accountId: 43, sessionGeneration: 4, authEpoch: 8)
        XCTAssertNil(state.begin(owner: next, query: "one", sequence: 2, indexGeneration: 2, offset: 20))
        let old = try XCTUnwrap(state.begin(owner: owner, query: "one", sequence: 1, indexGeneration: 1, offset: 20))
        let aba = BearySearchPresentationIntent.Owner(accountId: 42, sessionGeneration: 5, authEpoch: 9)
        XCTAssertEqual(state.finish(old, owner: aba, query: "one", sequence: 1, indexGeneration: 1, offset: 20), .ownerChanged)
        XCTAssertNil(state.result)
    }

    func testDoubleLeaveCannotLoseContinuationOrLetOldCallbackClearNewRequest() throws {
        var state = BearySearchPaginationIntent()
        state.commitFirst(first(owner))
        let old = try XCTUnwrap(state.begin(owner: owner, query: "one", sequence: 1, indexGeneration: 1, offset: 20))
        state.leave()
        state.leave()
        XCTAssertNil(state.begin(owner: owner, query: "one", sequence: 3, indexGeneration: 3, offset: 20))
        state.renewAfterReturn(owner: owner, query: "one") { 3 }
        XCTAssertTrue(state.consumeInterrupted(owner: owner, query: "one"))
        XCTAssertFalse(state.consumeInterrupted(owner: owner, query: "one"))
        let resumed = try XCTUnwrap(state.begin(owner: owner, query: "one", sequence: 3, indexGeneration: 3, offset: 20))
        XCTAssertEqual(state.finish(old, owner: owner, query: "one", sequence: 3, indexGeneration: 3, offset: 20), .obsolete)
        XCTAssertEqual(state.pending, resumed)
        XCTAssertEqual(state.finish(resumed, owner: owner, query: "one", sequence: 3, indexGeneration: 3, offset: 20), .accepted)
    }

    func testExplicitSearchClearDoesNotResumeOldPaginationOnReturn() throws {
        var state = BearySearchPaginationIntent()
        state.commitFirst(first(owner))
        let page = try XCTUnwrap(state.begin(owner: owner, query: "one", sequence: 1, indexGeneration: 1, offset: 20))
        state.reset()
        state.leave()
        state.renewAfterReturn(owner: owner, query: "") { XCTFail("cleared result must not renew"); return 3 }
        XCTAssertNil(state.result)
        XCTAssertNil(state.indexLease)
        XCTAssertFalse(state.consumeInterrupted(owner: owner, query: "one"))
        XCTAssertEqual(state.finish(page, owner: owner, query: "", sequence: 2, indexGeneration: 1, offset: 20), .obsolete)
    }

    func testPendingPageCannotConsumeNewFirstPageOrBadIndexGeneration() throws {
        var state = BearySearchPaginationIntent()
        state.commitFirst(first(owner))
        let old = try XCTUnwrap(state.begin(owner: owner, query: "one", sequence: 1, indexGeneration: 1, offset: 20))
        state.reset()
        state.commitFirst(first(owner, query: "two", seq: 2))
        let page = try XCTUnwrap(state.begin(owner: owner, query: "two", sequence: 2, indexGeneration: 2, offset: 20))
        XCTAssertEqual(state.finish(old, owner: owner, query: "two", sequence: 2, indexGeneration: 2, offset: 20), .obsolete)
        XCTAssertEqual(state.pending, page)
        XCTAssertEqual(state.finish(page, owner: owner, query: "two", sequence: 2, indexGeneration: 3, offset: 20), .invalidated)
        XCTAssertNil(state.pending)
    }
}

final class BearySearchBodyTests: XCTestCase {
    func testRepairProbeReadsTranscriptOnlyAfterBodyMiss() {
        var reads = 0
        func load() -> String {
            reads += 1
            return "voice"
        }
        XCTAssertTrue(BearySearchBody.matches("BODY", content: "body", transcript: load()))
        XCTAssertEqual(reads, 0)
        XCTAssertTrue(BearySearchBody.matches("voice", content: "", transcript: load()))
        XCTAssertTrue(BearySearchBody.matches("dy\nvo", content: "body", transcript: load()))
        XCTAssertFalse(BearySearchBody.matches("dyvo", content: "body", transcript: load()))
        XCTAssertEqual(reads, 3)
        XCTAssertFalse(BearySearchBody.matches("body\n", content: "body", transcript: ""))
    }
}

final class BearySearchSnippetTests: XCTestCase {

    func testStripTrailingPartialCoversEveryCutPosition() {
        // 记号 12 字里任一截断口都不留半截；完整记号与非记号前缀不动。
        XCTAssertEqual(BearyInlineToken.stripTrailingPartial("啊[moo"), "啊")
        XCTAssertEqual(BearyInlineToken.stripTrailingPartial("啊[m"), "啊")
        XCTAssertEqual(BearyInlineToken.stripTrailingPartial("啊[mood:"), "啊")
        XCTAssertEqual(BearyInlineToken.stripTrailingPartial("啊[mood:happy"), "啊")
        XCTAssertEqual(BearyInlineToken.stripTrailingPartial("啊[gif:"), "啊")
        XCTAssertEqual(BearyInlineToken.stripTrailingPartial("啊[gif:ab"), "啊")
        XCTAssertEqual(BearyInlineToken.stripTrailingPartial("啊["), "啊")
        XCTAssertEqual(BearyInlineToken.stripTrailingPartial("啊[mood:happy]"), "啊[mood:happy]")
        XCTAssertEqual(BearyInlineToken.stripTrailingPartial("啊[go"), "啊[go")
        XCTAssertEqual(BearyInlineToken.stripTrailingPartial("今天很开心"), "今天很开心")
    }

    func testHitInLaterSentenceStartsAtThatSentence() {
        let text = "今天天气很好。我去公园散步，看到一只小猫在晒太阳。晚上回家写日记。"
        let snippet = BearySearchSnippet.snippet(for: text, query: "小猫")
        XCTAssertTrue(snippet.contains("小猫"))
        XCTAssertFalse(snippet.contains("今天天气很好"))
        XCTAssertTrue(snippet.hasPrefix("…"))
        XCTAssertTrue(snippet.hasSuffix("…"))
    }

    func testHitInFirstSentenceHasNoLeadingEllipsis() {
        let text = "小猫在晒太阳。今天天气很好。"
        let snippet = BearySearchSnippet.snippet(for: text, query: "小猫")
        XCTAssertTrue(snippet.hasPrefix("小猫"))
        XCTAssertTrue(snippet.contains("小猫"))
    }

    func testHitInLastSentenceHasNoTrailingEllipsis() {
        let text = "第一句。第二句提到关键词结束"
        let snippet = BearySearchSnippet.snippet(for: text, query: "关键词")
        XCTAssertEqual(snippet, "…第二句提到关键词结束")
    }

    func testFallbackUsesWhitespaceAndPreservesInlineTokens() {
        let text = "First\u{3002}Next [mood:happy]🌱"
        XCTAssertEqual(BearySearchSnippet.snippet(for: text, query: "absent\tNEXT"), "…Next [mood:happy]🌱")
        XCTAssertEqual(BearySearchSnippet.snippet(for: text, query: "absent"), text)
        XCTAssertEqual(BearyInlineToken.accessibilityText("[mood:happy][gif:a2][moo") {
            $0 == "happy" ? "joy" : nil
        }, "joy")
    }

    func testFallbackPreservesUnicodeWhitespaceAndEarliestTerm() {
        let text = "先写另一句。Next [mood:happy]🌱 Finally。最后一句"
        let next = BearySearchSnippet.snippet(for: text, query: "NEXT")
        XCTAssertTrue(next.contains("Next"))
        for separator in ["\t", "\r\n", "\u{0085}", "\u{00A0}", "\u{2003}", "\u{2028}", "\u{202F}", "\u{3000}"] {
            XCTAssertEqual(BearySearchSnippet.snippet(for: text, query: "absent" + separator + "NEXT"), next)
        }
        // Earlier term wins even if query order is reversed.
        XCTAssertEqual(BearySearchSnippet.snippet(for: text, query: "最后一句\u{3000}NEXT"), next)
        // A combining mark immediately after a separator remains in the
        // token; it must not be discarded or recased by the fast path.
        let combined = "First。e\u{0301}上海🌱"
        XCTAssertEqual(BearySearchSnippet.snippet(for: combined, query: "未命中\u{00A0}e\u{0301}"),
                       BearySearchSnippet.snippet(for: combined, query: "e\u{0301}"))
    }

    func testMatchingInsideComposedCharacterKeepsWholeGrapheme() {
        // Imported/decomposed text plus a pasted combining mark can match
        // inside the first Character. Swift Character iteration must not crash.
        let text = "e\u{0301}文。"
        XCTAssertEqual(BearySearchSnippet.snippet(for: text, query: "NEXT \u{0301}文"), text)
        XCTAssertEqual(BearySearchSnippet.snippet(for: text, query: "\u{0301}文", limit: 90, context: 42), text)
        // A hit after a long prefix or inside a ZWJ emoji remains a whole glyph,
        // not a broken continuation/slice; check both normal and quote search.
        let prefixed = String(repeating: "前", count: 3000) + "。e\u{0301}文。尾"
        let result = BearySearchSnippet.snippet(for: prefixed, query: "NEXT \u{0301}文")
        if prefixed.range(of: "\u{0301}文", options: [.caseInsensitive]) != nil {
            XCTAssertTrue(result.contains("e\u{0301}文"))
        } else {
            XCTAssertEqual(result, BearySearchSnippet.snippet(for: prefixed, query: "不存在"))
        }
        let emoji = "第一句。👩‍👧‍👦一家人。"
        XCTAssertTrue(BearySearchSnippet.snippet(for: emoji, query: "👧", limit: 90, context: 42).contains("👩‍👧‍👦"))
    }

    func testCachedTokenRegexPreservesUTF16RangesCapturesAndCuts() throws {
        let text = "🌱e\u{0301}[mood:happy]中[gif:a2][mood:UP][gif:a-2][moo"
        let ns = text as NSString
        let ranges = BearyInlineToken.utf16Ranges(in: text)
        XCTAssertEqual(ranges, [ns.range(of: "[mood:happy]"), ns.range(of: "[gif:a2]")])
        let matches = try XCTUnwrap(BearyInlineToken.tokenRegex).matches(
            in: text, options: [], range: NSRange(location: 0, length: ns.length))
        XCTAssertEqual(matches.map(\.range), ranges)
        XCTAssertEqual(matches.count, 2)
        guard matches.count == 2 else { return }
        XCTAssertEqual(ns.substring(with: matches[0].range(at: 1)), "happy")
        XCTAssertEqual(matches[0].range(at: 2).location, NSNotFound)
        XCTAssertEqual(matches[1].range(at: 1).location, NSNotFound)
        XCTAssertEqual(ns.substring(with: matches[1].range(at: 2)), "a2")
        XCTAssertEqual(BearyInlineToken.accessibilityText(text) { $0 == "happy" ? "喜" : nil },
                       "🌱e\u{0301}喜中[mood:UP][gif:a-2]")
        XCTAssertEqual(BearyInlineToken.stripTrailingPartial("🌱e\u{0301}[moo"), "🌱e\u{0301}")
    }

    func testNoHitFallsBackToPrefix() {
        let text = String(repeating: "啊", count: 150)
        let snippet = BearySearchSnippet.snippet(for: text, query: "不存在")
        XCTAssertEqual(snippet.count, 121)
        XCTAssertTrue(snippet.hasSuffix("…"))
    }

    func testShortTextWithoutHitIsUnchanged() {
        XCTAssertEqual(BearySearchSnippet.snippet(for: "今天很开心", query: "难过"), "今天很开心")
    }

    func testEmptyQueryFallsBackToPrefix() {
        let text = String(repeating: "啊", count: 150)
        XCTAssertEqual(BearySearchSnippet.snippet(for: text, query: "  ").count, 121)
    }

    func testTokenCountsAsOneVisibleChar() {
        // [mood:happy] 占 12 字 raw、只算 1 可见字：窗口 120 可见字预算内应整段保留。
        let text = String(repeating: "啊", count: 119) + "[mood:happy]" + "关键词" + String(repeating: "啊", count: 50)
        let snippet = BearySearchSnippet.snippet(for: text, query: "关键词")
        XCTAssertTrue(snippet.contains("[mood:happy]"))
        XCTAssertTrue(snippet.contains("关键词"))
    }

    func testTokenIsNeverSplitByPrefixCut() {
        // 旧口径按 raw 120 字切会在 "[mood:happy]" 中间断开、露出半截原文；
        // 记号只算 1 可见字，整段保留。
        let text = String(repeating: "啊", count: 115) + "[mood:happy]" + String(repeating: "啊", count: 30)
        let snippet = BearySearchSnippet.snippet(for: text, query: "不存在")
        XCTAssertEqual(snippet, String(repeating: "啊", count: 115) + "[mood:happy]" + String(repeating: "啊", count: 4) + "…")
    }

    func testCutAtTokenBoundaryDropsWholeToken() {
        // 120 字处正好是记号起点：整段记号不取，不留半截。
        let text = String(repeating: "啊", count: 120) + "[mood:happy]" + String(repeating: "啊", count: 20)
        let snippet = BearySearchSnippet.snippet(for: text, query: "不存在")
        XCTAssertEqual(snippet, String(repeating: "啊", count: 120) + "…")
        XCTAssertFalse(snippet.contains("mood"))
    }

    func testMultiWordQueryFallsBackToFirstHitToken() {
        let text = "今天天气很好，适合出门。"
        let snippet = BearySearchSnippet.snippet(for: text, query: "北京 天气")
        XCTAssertTrue(snippet.contains("天气"))
    }

    func testHitDeepInLongTextUsesWindowOnly() {
        // 命中在长文深处：摘要只取命中附近窗口，两端省略号、长度有界。
        let text = String(repeating: "啊", count: 5000) + "。这里有关键词出现。" + String(repeating: "哦", count: 5000)
        let snippet = BearySearchSnippet.snippet(for: text, query: "关键词")
        XCTAssertTrue(snippet.contains("关键词"))
        XCTAssertTrue(snippet.hasPrefix("…"))
        XCTAssertTrue(snippet.hasSuffix("…"))
        XCTAssertLessThanOrEqual(snippet.count, 122)
        XCTAssertFalse(snippet.contains(String(repeating: "啊", count: 100)))
    }

    func testWindowCollapsesWhitespaceAroundHit() {
        let text = String(repeating: "啊", count: 300) + "\n\n  关键词\n\t在这里  \n" + String(repeating: "哦", count: 300)
        let snippet = BearySearchSnippet.snippet(for: text, query: "关键词")
        XCTAssertTrue(snippet.contains("关键词 在这里"))
        XCTAssertFalse(snippet.contains("\n"))
    }

    func testLongTextWithoutHitPrefixIsBounded() {
        let text = String(repeating: "啊", count: 5000)
        let snippet = BearySearchSnippet.snippet(for: text, query: "不存在")
        XCTAssertEqual(snippet.count, 121)
        XCTAssertTrue(snippet.hasSuffix("…"))
    }

    func testEntryDecodesServerSnippet() throws {
        let json = "{\"id\":\"b_snip1\",\"content\":\"今天天气很好。我去公园散步。\",\"snippet\":\"…公园散步…\",\"created_at\":1761000000000}"
        let entry = try bearyDecoder().decode(Entry.self, from: Data(json.utf8))
        XCTAssertEqual(entry.snippet, "…公园散步…")
    }
}

// ===== Password login (demo accounts): contract response decoding =====
// POST /api/account/login-password returns the same VerifyResponse shape as
// /api/account/verify: {ok, is_new} on success, and a generic
// message on failure. The server never returns a password hash, and the
// client never invents a demo email: the fixture below uses a placeholder.
final class BearyLoginPasswordResponseTests: XCTestCase {
    func testSuccessBodyDecodes() throws {
        let json = #"{"ok":true,"is_new":false,"user":{"id":27,"email":"user@example.com","display_name":"User"}}"#
        let resp = try bearyDecoder().decode(VerifyResponse.self, from: Data(json.utf8))
        XCTAssertEqual(resp.ok, true)
        XCTAssertEqual(resp.isNew, false)
    }

    func testGenericFailureBodyDecodes() throws {
        let json = #"{"ok":false,"message":"Incorrect email or password"}"#
        let resp = try bearyDecoder().decode(VerifyResponse.self, from: Data(json.utf8))
        XCTAssertEqual(resp.ok, false)
        XCTAssertEqual(resp.message, "Incorrect email or password")
    }
}

// ===== A-P0-2：全局 GET 去重 + 短 TTL 缓存 =====
// 桩协议数真实网络请求数：连续两次进同一列表，第二次须 0 新增请求
// （命中 TTL）；并发同 key 只发 1 个请求；forceRefresh 强制穿透；
// 开关关时恢复每次都发请求。BearyAPI 注入桩会话，不碰真网。
private final class BearyGetDedupStubProtocol: URLProtocol {
    static var requestCount = 0
    static var responseJSON = "{\"friends\":[]}"
    static var countLock = NSLock()

    override class func canInit(with request: URLRequest) -> Bool { return true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { return request }

    override func startLoading() {
        BearyGetDedupStubProtocol.countLock.lock()
        BearyGetDedupStubProtocol.requestCount += 1
        BearyGetDedupStubProtocol.countLock.unlock()
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(BearyGetDedupStubProtocol.responseJSON.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class BearyGetDedupCacheTests: XCTestCase {
    private func stubAPI() -> BearyAPI {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [BearyGetDedupStubProtocol.self]
        return BearyAPI(session: URLSession(configuration: config))
    }

    private func resetStubCount() {
        BearyGetDedupStubProtocol.countLock.lock()
        BearyGetDedupStubProtocol.requestCount = 0
        BearyGetDedupStubProtocol.countLock.unlock()
    }

    private func stubCount() -> Int {
        BearyGetDedupStubProtocol.countLock.lock()
        defer { BearyGetDedupStubProtocol.countLock.unlock() }
        return BearyGetDedupStubProtocol.requestCount
    }

    override func setUp() {
        super.setUp()
        resetStubCount()
        BearyAPI.getDedupCacheEnabled = true
    }

    override func tearDown() {
        BearyAPI.getDedupCacheEnabled = true
        super.tearDown()
    }

    func testDedupKeyDistinguishesAccountEpochQueryAndType() {
        let base = BearyAPI.getDedupKey(path: "/beary/api/friends/list", query: [:], accountId: 1, epoch: 5, responseTypeName: "FriendListResponse")
        XCTAssertEqual(base, BearyAPI.getDedupKey(path: "/beary/api/friends/list", query: [:], accountId: 1, epoch: 5, responseTypeName: "FriendListResponse"))
        XCTAssertNotEqual(base, BearyAPI.getDedupKey(path: "/beary/api/friends/list", query: [:], accountId: 2, epoch: 5, responseTypeName: "FriendListResponse"))
        XCTAssertNotEqual(base, BearyAPI.getDedupKey(path: "/beary/api/friends/list", query: [:], accountId: 1, epoch: 6, responseTypeName: "FriendListResponse"))
        XCTAssertNotEqual(base, BearyAPI.getDedupKey(path: "/beary/api/friends/list", query: ["user_id": "7"], accountId: 1, epoch: 5, responseTypeName: "FriendListResponse"))
        XCTAssertNotEqual(base, BearyAPI.getDedupKey(path: "/beary/api/friends/list", query: [:], accountId: 1, epoch: 5, responseTypeName: "OtherResponse"))
        XCTAssertNotEqual(base, BearyAPI.getDedupKey(path: "/beary/api/friends/following", query: [:], accountId: 1, epoch: 5, responseTypeName: "FriendListResponse"))
    }

    func testDedupKeyIgnoresQueryOrder() {
        let first = BearyAPI.getDedupKey(path: "/p", query: ["a": "1", "b": "2"], accountId: 1, epoch: 5, responseTypeName: "T")
        let second = BearyAPI.getDedupKey(path: "/p", query: ["b": "2", "a": "1"], accountId: 1, epoch: 5, responseTypeName: "T")
        XCTAssertEqual(first, second)
    }

    func testTTLIsWithinDocumentedRange() {
        XCTAssertTrue(BearyAPI.getCacheTTL >= 30 && BearyAPI.getCacheTTL <= 60)
    }

    func testSecondSequentialRequestHitsTTLCache() {
        let api = stubAPI()
        let firstDone = expectation(description: "first")
        let secondDone = expectation(description: "second")
        api.request("/beary/api/entries", cacheTTL: BearyAPI.getCacheTTL) { (result: Result<EntryList, APIError>) in
            if case .success = result { firstDone.fulfill() }
        }
        wait(for: [firstDone], timeout: 5)
        XCTAssertEqual(stubCount(), 1)
        api.request("/beary/api/entries", cacheTTL: BearyAPI.getCacheTTL) { (result: Result<EntryList, APIError>) in
            if case .success = result { secondDone.fulfill() }
        }
        wait(for: [secondDone], timeout: 5)
        XCTAssertEqual(stubCount(), 1)
    }

    func testConcurrentSameKeySendsOneRequest() {
        let api = stubAPI()
        let firstDone = expectation(description: "first")
        let secondDone = expectation(description: "second")
        api.request("/beary/api/entries", cacheTTL: BearyAPI.getCacheTTL) { (result: Result<EntryList, APIError>) in
            if case .success = result { firstDone.fulfill() }
        }
        api.request("/beary/api/entries", cacheTTL: BearyAPI.getCacheTTL) { (result: Result<EntryList, APIError>) in
            if case .success = result { secondDone.fulfill() }
        }
        wait(for: [firstDone, secondDone], timeout: 5)
        XCTAssertEqual(stubCount(), 1)
    }

    func testForceRefreshBypassesCache() {
        let api = stubAPI()
        let firstDone = expectation(description: "first")
        let refreshDone = expectation(description: "refresh")
        api.request("/beary/api/entries", cacheTTL: BearyAPI.getCacheTTL) { (result: Result<EntryList, APIError>) in
            if case .success = result { firstDone.fulfill() }
        }
        wait(for: [firstDone], timeout: 5)
        XCTAssertEqual(stubCount(), 1)
        api.request("/beary/api/entries", cacheTTL: BearyAPI.getCacheTTL, forceRefresh: true) { (result: Result<EntryList, APIError>) in
            if case .success = result { refreshDone.fulfill() }
        }
        wait(for: [refreshDone], timeout: 5)
        XCTAssertEqual(stubCount(), 2)
    }

    func testFlagOffDisablesDedupAndCache() {
        BearyAPI.getDedupCacheEnabled = false
        let api = stubAPI()
        let firstDone = expectation(description: "first")
        let secondDone = expectation(description: "second")
        api.request("/beary/api/entries", cacheTTL: BearyAPI.getCacheTTL) { (result: Result<EntryList, APIError>) in
            if case .success = result { firstDone.fulfill() }
        }
        wait(for: [firstDone], timeout: 5)
        api.request("/beary/api/entries", cacheTTL: BearyAPI.getCacheTTL) { (result: Result<EntryList, APIError>) in
            if case .success = result { secondDone.fulfill() }
        }
        wait(for: [secondDone], timeout: 5)
        XCTAssertEqual(stubCount(), 2)
    }
}

/// 片1 游客发布去登录门：策略层单测（快照归一／编辑器门／
/// 本地分流／条目字段／server key 删除与取字节／预上传门／
/// 写盘失败不假成功）。发布中心与
/// 编辑器不在测试 target 内，判定全收在纯策略类型里测。
final class BearyGuestPublishPolicyTests: XCTestCase {

    func testCommitCompletionOnlyAcknowledgesAllRequiredWrites() {
        var primaryIds = Set<String>()
        var canAssign = false
        var completionCount = 0
        func attempt() -> Bool {
            BearyCommitCompletion.run(primary: {
                primaryIds.insert("same-entry")
                return true
            }, sidecars: [{ canAssign }, {
                completionCount += 1
                return true
            }])
        }
        XCTAssertFalse(attempt())
        XCTAssertEqual(completionCount, 0)
        canAssign = true
        XCTAssertTrue(attempt())
        XCTAssertEqual(primaryIds, ["same-entry"])
        XCTAssertEqual(completionCount, 1)
        XCTAssertFalse(BearyCommitCompletion.run(primary: { false }, sidecars: [{ XCTFail("not committed"); return true }]))
    }

    func testGuestSnapshotIdentityNormalizesToLocalBucket() {
        let identity = BearyGuestPublishPolicy.snapshotIdentity(isLoggedIn: false, currentAccountId: -1)
        XCTAssertTrue(identity.localBucket)
        XCTAssertNil(identity.originAccountId)
        XCTAssertEqual(identity.accountId, -1)
        // 冷启动草稿分桶未定（currentAccountId 为 nil）也显式 -1。
        let cold = BearyGuestPublishPolicy.snapshotIdentity(isLoggedIn: false, currentAccountId: nil)
        XCTAssertEqual(cold.accountId, -1)
        XCTAssertNil(cold.originAccountId)
    }

    func testLoggedInSnapshotIdentityKeepsAccount() {
        let identity = BearyGuestPublishPolicy.snapshotIdentity(isLoggedIn: true, currentAccountId: 27)
        XCTAssertFalse(identity.localBucket)
        XCTAssertEqual(identity.originAccountId, 27)
        XCTAssertEqual(identity.accountId, 27)
    }

    func testEditorGateGuestNewEntryProceedsLocally() {
        XCTAssertEqual(
            BearyGuestPublishPolicy.editorGate(isLoggedIn: false, authUnknown: false, isEditMode: false, deviceOnly: false, isGuestLocalEdit: false),
            .proceed)
    }

    func testEditorGateAuthUnknownProceedsLocally() {
        // 纯本地定版：身份未确认也先本地落盘，不挡写（批1）。
        // 编辑模式同口径：可能是已登录用户离线改自己的篇，不挡。
        XCTAssertEqual(
            BearyGuestPublishPolicy.editorGate(isLoggedIn: false, authUnknown: true, isEditMode: false, deviceOnly: false, isGuestLocalEdit: false),
            .proceed)
        XCTAssertEqual(
            BearyGuestPublishPolicy.editorGate(isLoggedIn: false, authUnknown: true, isEditMode: true, deviceOnly: false, isGuestLocalEdit: false),
            .proceed)
    }

    func testEditorGateGuestEditOfAccountEntryRequiresLogin() {
        XCTAssertEqual(
            BearyGuestPublishPolicy.editorGate(isLoggedIn: false, authUnknown: false, isEditMode: true, deviceOnly: false, isGuestLocalEdit: false),
            .blockRequireLogin)
        // 游客本地篇编辑与只留本机照旧放行。
        XCTAssertEqual(
            BearyGuestPublishPolicy.editorGate(isLoggedIn: false, authUnknown: false, isEditMode: true, deviceOnly: false, isGuestLocalEdit: true),
            .proceed)
        XCTAssertEqual(
            BearyGuestPublishPolicy.editorGate(isLoggedIn: false, authUnknown: true, isEditMode: false, deviceOnly: true, isGuestLocalEdit: false),
            .proceed)
        XCTAssertEqual(
            BearyGuestPublishPolicy.editorGate(isLoggedIn: true, authUnknown: false, isEditMode: false, deviceOnly: false, isGuestLocalEdit: false),
            .proceed)
    }

    func testLocalPublishRoutingIsDeviceOnlyOrLocalBucket() {
        XCTAssertTrue(BearyGuestPublishPolicy.usesLocalPublish(deviceOnly: true, localBucket: false))
        XCTAssertTrue(BearyGuestPublishPolicy.usesLocalPublish(deviceOnly: false, localBucket: true))
        XCTAssertTrue(BearyGuestPublishPolicy.usesLocalPublish(deviceOnly: true, localBucket: true))
        XCTAssertFalse(BearyGuestPublishPolicy.usesLocalPublish(deviceOnly: false, localBucket: false))
        // 待同步（片3）：只有登录态非只留本机且无同步路才成立；
        // 只留本机／游客桶／有路任一成立都不算待同步。
        XCTAssertTrue(BearyGuestPublishPolicy.usesPendingSyncPublish(deviceOnly: false, localBucket: false, hasTransport: false))
        XCTAssertFalse(BearyGuestPublishPolicy.usesPendingSyncPublish(deviceOnly: false, localBucket: false, hasTransport: true))
        XCTAssertFalse(BearyGuestPublishPolicy.usesPendingSyncPublish(deviceOnly: true, localBucket: false, hasTransport: false))
        XCTAssertFalse(BearyGuestPublishPolicy.usesPendingSyncPublish(deviceOnly: false, localBucket: true, hasTransport: false))
    }

    func testEntryFieldsGuestNotMarkedDeviceOnly() {
        XCTAssertNil(BearyGuestPublishPolicy.entryDeviceOnly(deviceOnly: false))
        XCTAssertEqual(BearyGuestPublishPolicy.entryDeviceOnly(deviceOnly: true), true)
        XCTAssertEqual(BearyGuestPublishPolicy.entryAuthorId(accountId: -1), -1)
        XCTAssertEqual(BearyGuestPublishPolicy.entryAuthorId(accountId: nil), -1)
        XCTAssertEqual(BearyGuestPublishPolicy.entryAuthorId(accountId: 27), 27)
    }

    func testLocalPublishNeverDeletesServerKeys() {
        // 本地化批3 E：本地发布不触服务器，任何桶/会话都不删旧 key。
        XCTAssertFalse(BearyGuestPublishPolicy.shouldDeleteServerKeys(localBucket: true, hasSession: false))
        XCTAssertFalse(BearyGuestPublishPolicy.shouldDeleteServerKeys(localBucket: true, hasSession: true))
        XCTAssertFalse(BearyGuestPublishPolicy.shouldDeleteServerKeys(localBucket: false, hasSession: true))
        XCTAssertFalse(BearyGuestPublishPolicy.shouldDeleteServerKeys(localBucket: false, hasSession: false))
        XCTAssertFalse(BearyGuestPublishPolicy.shouldFetchKeyOnlyMedia(localBucket: true))
        XCTAssertTrue(BearyGuestPublishPolicy.shouldFetchKeyOnlyMedia(localBucket: false))
    }

    func testGuestDoesNotPreuploadMedia() {
        // 媒体迁移片4：新建／编辑一律不预上传。
        XCTAssertFalse(BearyGuestPublishPolicy.shouldPreuploadMedia(isLoggedIn: false, deviceOnly: false))
        XCTAssertFalse(BearyGuestPublishPolicy.shouldPreuploadMedia(isLoggedIn: true, deviceOnly: true))
        XCTAssertFalse(BearyGuestPublishPolicy.shouldPreuploadMedia(isLoggedIn: true, deviceOnly: false))
    }

    func testUpsertFailureDoesNotReportSuccess() {
        XCTAssertFalse(BearyGuestPublishPolicy.shouldSucceedLocalPublish(upsertSucceeded: false))
        XCTAssertTrue(BearyGuestPublishPolicy.shouldSucceedLocalPublish(upsertSucceeded: true))
    }

    // 编辑保存先落本机；待同步标记决定普通同步接管。
    func testEditSaveMediaPolicy() {
        // 待同步标记：非只留本机／非游客的编辑置位，防同步
        // 收尾误删；只留本机／游客不置位。
        XCTAssertTrue(BearyGuestPublishPolicy.shouldMarkEditPendingSync(deviceOnly: false, guestLocalEdit: false))
        XCTAssertFalse(BearyGuestPublishPolicy.shouldMarkEditPendingSync(deviceOnly: true, guestLocalEdit: false))
        XCTAssertFalse(BearyGuestPublishPolicy.shouldMarkEditPendingSync(deviceOnly: false, guestLocalEdit: true))
    }

}


final class BearyDiaryImportDesensitizeTests: XCTestCase {
    func testNumericDatesKeepLegacySecondsAndAdmitHistoricalMilliseconds() throws {
        typealias Parser = BearyDiaryImportDesensitize
        let examples: [(Double, Double)] = [
            (946_684_800_000, 946_684_800), // 2000 milliseconds
            (1_000_000_000_000, 1_000_000_000),
            (1_700_000_000, 1_700_000_000), // existing valid seconds
            (1_700_000_000_000, 1_700_000_000),
            (4_102_444_800, 4_102_444_800), // preserve existing seconds upper edge
            (4_102_444_801, 4_102_444.801),
            (4_102_444_800_000, 4_102_444_800),
        ]
        for (input, expected) in examples {
            XCTAssertEqual(try XCTUnwrap(Parser.numericImportDate(input)).timeIntervalSince1970, expected, accuracy: 0.001)
        }
        for invalid in [0.0, 1, -1, 999_999_999, Double.nan, Double.infinity, 4_102_444_800_001] {
            XCTAssertNil(Parser.numericImportDate(invalid))
        }
        XCTAssertNil(Parser.numericImportDate(NSNumber(value: true)))
        XCTAssertNil(Parser.numericImportDate(NSNumber(value: false)))
    }

    func testJSONTimeZoneAliasesMatchManualAndGenericImportPolicy() throws {
        typealias Parser = BearyDiaryImportDesensitize
        let fallback = try XCTUnwrap(TimeZone(identifier: "UTC"))
        for key in ["timeZone", "timezone", "tz", "tzName", "tz_name"] {
            XCTAssertEqual(Parser.jsonTimeZoneName([key: "Asia/Shanghai"], fallback: fallback), "Asia/Shanghai")
        }
        XCTAssertEqual(Parser.jsonTimeZoneName(["timeZone": "invalid", "tz_name": "Asia/Shanghai"], fallback: fallback), "Asia/Shanghai")
        XCTAssertEqual(Parser.jsonTimeZoneName(["timeZone": "UTC", "tz_name": "Asia/Shanghai"], fallback: fallback), "UTC")
        XCTAssertEqual(Parser.jsonTimeZoneName(["tz_name": "invalid"], fallback: fallback), fallback.identifier)
    }

    func testAutomaticSegmentationNeverAcceptsTruncatedInput() throws {
        typealias Parser = BearyDiaryImportDesensitize
        let lines = ["2025-01-01", "private fixture body", "", "2025-01-02", "fixture"]
        let complete = try XCTUnwrap(Parser.completeAutomaticInput(lines: lines))
        XCTAssertFalse(complete.wasTruncated)
        XCTAssertEqual(complete.sentLines.count, lines.count)
        XCTAssertFalse(complete.sentLines.joined().contains("private fixture"))
        XCTAssertNil(Parser.completeAutomaticInput(lines: Array(repeating: "", count: 1_334)))
        XCTAssertNil(Parser.completeAutomaticInput(lines: Array(repeating: "fixture body", count: 1000)))
        let old = Parser.desensitize(lines: Array(repeating: "fixture body", count: 1000))
        XCTAssertTrue(old.wasTruncated)
        XCTAssertLessThan(old.sentLines.count, old.lineCount)
        XCTAssertLessThanOrEqual(try XCTUnwrap(String(data: JSONSerialization.data(withJSONObject: old.structure), encoding: .utf8)).count, 4000)
    }

    func testBatchDatesPreservePerRowZonesAndFallbackOrder() throws {
        let dates = BearyDiaryImportDesensitize.DateParser()
        let utc = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let east = try XCTUnwrap(TimeZone(secondsFromGMT: 8 * 3600))
        for zone in [utc, utc, east, east, utc] {
            for raw in ["2025-01-02 03:04", "2025-01-02T03:04:00", "2025-01-02",
                        "2025/01/02 03:04", "2025/01/02", "2025-01-02T03:04:00.123Z", "invalid"] {
                XCTAssertEqual(dates.parse(raw, timeZone: zone),
                               BearyDiaryImportDesensitize.parseImportDate(raw, timeZone: zone))
            }
        }
        let first = try XCTUnwrap(dates.parse("2025/01/02 03:04", timeZone: utc))
        let second = try XCTUnwrap(dates.parse("2025/01/02 03:04", timeZone: east))
        XCTAssertEqual(first.timeIntervalSince(second), 28800)
        XCTAssertNil(dates.parse("invalid", timeZone: utc))
    }

    func testMaskedLinesKeepOnlyStructure() {
        let result = BearyDiaryImportDesensitize.desensitize(lines: [
            "2026/12/9",
            "时间：21:33",
            "心情：开心",
            "地点：宁波",
            "#旅行",
            "### 看海",
            "> 引用原文",
            "今天去了海边",
            "",
        ])
        XCTAssertEqual(result.desensitizedLines, [
            "2026/12/9",
            "时间：21:33",
            "心情：[正文]",
            "地点：[正文]",
            "#[正文]",
            "### [正文]",
            "> [正文]",
            "[正文]",
            "",
        ])
        XCTAssertEqual(result.lineCount, 9)
        let joined = result.sentLines.joined(separator: "\n")
        for leaked in ["开心", "宁波", "旅行", "看海", "引用原文", "海边"] {
            XCTAssertFalse(joined.contains(leaked), "脱敏后不应含原文：\(leaked)")
        }
    }

    /// 序列化完整出网载荷后断言不含原文：秘密用 ASCII 标记，
    /// 防 JSON 转义把中文秘密藏成 \\uXXXX 造成假绿。
    private func serializedPayload(_ payload: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        return try XCTUnwrap(String(data: data, encoding: .utf8))
    }

    func testTextPayloadDoesNotLeakSecrets() throws {
        let desensitized = BearyDiaryImportDesensitize.desensitize(lines: [
            "### 2026/12/9 SECRET_TITLE",
            "时间：21:33",
            "心情：SECRET_MOOD",
            "地点：SECRET_PLACE",
            "#SECRET_TAG",
            "> SECRET_QUOTE",
            "SECRET_BODY 13800138000",
            "deviceOnly: SECRET_LOCAL_ONLY",
            "",
        ])
        let payload = BearyDiaryImportDesensitize.requestPayload(
            fileKind: "md", mode: "segment",
            structure: desensitized.structure, samples: desensitized.samples)
        let serialized = try serializedPayload(payload)
        for leaked in ["SECRET_TITLE", "SECRET_MOOD", "SECRET_PLACE", "SECRET_TAG",
                       "SECRET_QUOTE", "SECRET_BODY", "SECRET_LOCAL_ONLY", "13800138000"] {
            XCTAssertFalse(serialized.contains(leaked), "出网载荷不应含原文：\(leaked)")
        }
        // 日期／时间是切篇必需的结构值，按现行口径原样留。
        XCTAssertTrue(serialized.contains("21:33"))
        XCTAssertEqual(payload["mode"] as? String, "segment")
        let samples = payload["samples"] as? [String] ?? []
        XCTAssertLessThanOrEqual(samples.count, 3)
        XCTAssertTrue(samples.allSatisfy { $0.count <= 200 })
    }

    func testCSVPayloadDoesNotLeakSecrets() throws {
        let columns = ["date", "title", "content", "123456789012345678", "PRIVATE_HEADER_7788"]
        let rows = [columns] + (0..<5).map { index in
            ["2026-12-09", "SECRET_TITLE_\(index)", "SECRET_BODY_\(index)", "13800001234", "123456789012345678"]
        }
        let sample = try XCTUnwrap(BearyDiaryImportDesensitize.csvMappingSample(columns: columns, rows: rows))
        let payload = BearyDiaryImportDesensitize.requestPayload(
            fileKind: "csv", mode: nil,
            structure: sample.structure, samples: sample.samples)
        let serialized = try serializedPayload(payload)
        for secret in ["SECRET_TITLE", "SECRET_BODY", "13800001234", "123456789012345678", "PRIVATE_HEADER_7788", "2026-12-09"] {
            XCTAssertFalse(serialized.contains(secret))
        }
        XCTAssertTrue(serialized.contains("field_1_date=[date]"))
        XCTAssertTrue(serialized.contains("field_4=[number]"))
        XCTAssertTrue(serialized.contains("[text "))
        XCTAssertNil(payload["mode"])
        XCTAssertEqual((payload["samples"] as? [String])?.count, 3)
        XCTAssertEqual(sample.plan.originalField(for: "field_3_body"), "content")
        XCTAssertEqual(sample.plan.originalField(for: "field_5"), "PRIVATE_HEADER_7788")
        XCTAssertNil(sample.plan.originalField(for: "PRIVATE_HEADER_7788"))
        XCTAssertNil(sample.plan.originalField(for: "field_999"))
    }

    func testHeaderlessCSVDoesNotProduceAnOutboundSample() {
        let first = ["2026-12-09", "SECRET_BODY", "13800001234", "123456789012345678"]
        let rows = [first, ["2026-12-10", "SECRET_NEXT", "13800005678", "987654321098765432"]]
        XCTAssertNil(BearyDiaryImportDesensitize.csvMappingSample(columns: first, rows: rows))
        // Ambiguous duplicated column names also require local manual mapping.
        XCTAssertNil(BearyDiaryImportDesensitize.csvMappingSample(columns: ["date", "body", "body"],
            rows: [["date", "body", "body"], ["2026-12-09", "A", "B"]]))
    }

    func testJSONPayloadDoesNotLeakSecrets() throws {
        let fixture = """
        [{"date":"2026-12-09","title":"SECRET_TITLE","content":"SECRET_BODY",
          "private_phone":13800001234,"id":123456789012345678,"deviceOnly":true,
          "tags":["SECRET_TAG"],"meta":{"SECRET_NESTED_KEY":"SECRET_NOTE"},
          "SECRET_TOP_KEY":"987654321098765432"}]
        """
        let items = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(fixture.utf8)) as? [[String: Any]])
        let sample = try XCTUnwrap(BearyDiaryImportDesensitize.jsonMappingSample(
            keys: Array(items[0].keys).sorted(), items: items))
        let payload = BearyDiaryImportDesensitize.requestPayload(
            fileKind: "json", mode: nil, structure: sample.structure, samples: sample.samples)
        let serialized = try serializedPayload(payload)
        for secret in ["SECRET_TITLE", "SECRET_BODY", "SECRET_TAG", "SECRET_NOTE",
                       "SECRET_NESTED_KEY", "SECRET_TOP_KEY", "private_phone", "deviceOnly",
                       "13800001234", "123456789012345678", "987654321098765432", "2026-12-09"] {
            XCTAssertFalse(serialized.contains(secret))
        }
        XCTAssertTrue(serialized.contains("[number]"))
        XCTAssertTrue(serialized.contains("[boolean]"))
        XCTAssertTrue(serialized.contains("[list 1]"))
        XCTAssertTrue(serialized.contains("[object 1]"))
        for (name, alias) in zip(sample.plan.names, sample.plan.aliases) {
            XCTAssertEqual(sample.plan.originalField(for: alias), name)
        }
    }

    func testSampleValueCaliber() throws {
        XCTAssertEqual(BearyDiaryImportDesensitize.sampleValue("2026-12-09"), "[date]")
        XCTAssertEqual(BearyDiaryImportDesensitize.sampleValue("42"), "[number]")
        XCTAssertEqual(BearyDiaryImportDesensitize.sampleValue("13800001234"), "[number]")
        XCTAssertEqual(BearyDiaryImportDesensitize.sampleValue("SECRET"), "[text 6 chars]")
        XCTAssertEqual(BearyDiaryImportDesensitize.sampleValue("  "), "[empty]")
        XCTAssertEqual(BearyDiaryImportDesensitize.sampleValue(nil), "[empty]")
        XCTAssertEqual(BearyDiaryImportDesensitize.sampleValue(["SECRET"]), "[list 1]")
        XCTAssertEqual(BearyDiaryImportDesensitize.sampleValue(["SECRET_KEY": "SECRET"]), "[object 1]")
        let parsed = try XCTUnwrap(JSONSerialization.jsonObject(
            with: Data(#"{"flag":true,"n":7}"#.utf8)) as? [String: Any])
        XCTAssertEqual(BearyDiaryImportDesensitize.sampleValue(parsed["flag"]), "[boolean]")
        XCTAssertEqual(BearyDiaryImportDesensitize.sampleValue(parsed["n"]), "[number]")
    }

    func testPayloadClippingCaps() {
        let names = ["date", "body"] + (0..<148).map { "col\($0)" }
        let sample = BearyDiaryImportDesensitize.csvMappingSample(columns: names, rows: [names])
        let payload = BearyDiaryImportDesensitize.requestPayload(
            fileKind: String(repeating: "k", count: 100), mode: nil,
            structure: sample?.structure ?? [:],
            samples: (0..<5).map { _ in String(repeating: "s", count: 300) })
        XCTAssertEqual((payload["fileKind"] as? String)?.count, 64)
        XCTAssertEqual(((payload["structure"] as? [String: Any])?["columns"] as? [String])?.count, 100)
        let samples = payload["samples"] as? [String] ?? []
        XCTAssertEqual(samples.count, 3)
        XCTAssertTrue(samples.allSatisfy { $0.count == 200 })
    }

    func testDateAndTimeLinesDoNotLeakTrailingBody() {
        // 日期／时间行只留结构 token：行尾正文与无 token 的
        // 前缀行都不得原样发给服务端（专家审计 15 主要 4 变体）。
        let result = BearyDiaryImportDesensitize.desensitize(lines: [
            "2026/12/9 看海的秘密",
            "date: 2026-12-09 秘密标题",
            "时间：21:33 秘密备注",
            "time: 秘密内容",
            "2026年12月9日 秘密正文",
            "正文里提到 2026/12/9 也不算结构行",
            "time: SECRET_BEFORE_TIME 9:30",
            "\u{65F6}\u{95F4}\u{FF1A}SECRET_BEFORE_TIME 9:30",
            "time: 9:30 SECRET_AFTER_TIME",
            "9:30 SECRET_AFTER_TIME",
            "date: SECRET_BEFORE_DATE 2026-12-09",
        ])
        XCTAssertEqual(result.desensitizedLines, [
            "2026/12/9",
            "date: 2026-12-09",
            "时间：21:33",
            "[正文]",
            "2026年12月9日",
            "[正文]",
            "[正文]",
            "[正文]",
            "time:9:30",
            "9:30",
            "[正文]",
        ])
        XCTAssertFalse(result.samples.joined().contains("SECRET"))
        let joined = result.sentLines.joined(separator: "\n")
        XCTAssertFalse(joined.contains("秘密"))
    }

    func testMixedDateFormatsNeverExposeTextBetweenTokens() {
        let result = BearyDiaryImportDesensitize.desensitize(lines: [
            "2026.12.09 PRIVATE_BETWEEN 2026-12-10",
            "date: 2026.12.09 PRIVATE_BETWEEN 2026/12/10",
            "### 20261209 PRIVATE_BETWEEN 2026-12-10",
        ])
        XCTAssertEqual(result.desensitizedLines, ["2026.12.09", "date: 2026.12.09", "### [正文]"])
        XCTAssertFalse(result.samples.joined().contains("PRIVATE_BETWEEN"))
        XCTAssertFalse(result.sentLines.joined().contains("PRIVATE_BETWEEN"))
    }

    func testDuplicateHeaderCannotResolveSelectedField() {
        typealias Privacy = BearyDiaryImportDesensitize
        XCTAssertFalse(Privacy.selectedFieldsAreUnique(["date", "body"], among: ["date", "body", "body"]))
        XCTAssertFalse(Privacy.selectedFieldsAreUnique(["date", "date"], among: ["date", "body"]))
        XCTAssertFalse(Privacy.selectedFieldsAreUnique(["date", "missing"], among: ["date", "body"]))
        XCTAssertTrue(Privacy.selectedFieldsAreUnique(["date", "body"], among: ["date", "body", "title", "title"]))
    }

    func testAliasMappingRejectsMalformedAndOverlappingRoles() throws {
        let plan = try XCTUnwrap(BearyDiaryImportDesensitize.FieldAliasPlan(names: ["date", "body", "title"]))
        let date = plan.aliases[0], body = plan.aliases[1], title = plan.aliases[2]
        XCTAssertEqual(plan.decodeMapping(["dateField": date, "bodyField": body, "titleField": title]),
                       ["dateField": "date", "bodyField": "body", "titleField": "title"])
        XCTAssertNil(plan.decodeMapping(["dateField": date, "bodyField": date]))
        XCTAssertNil(plan.decodeMapping(["dateField": "field_999", "bodyField": body]))
        XCTAssertNil(plan.decodeMapping(["dateField": date, "bodyField": body, "titleField": "unknown"]))
        XCTAssertNil(plan.decodeMapping(["dateField": date, "bodyField": body, "titleField": body]))
        XCTAssertNil(plan.decodeMapping(["dateField": date, "bodyField": body, "titleField": 42]))
        XCTAssertEqual(plan.decodeMapping(["dateField": date, "bodyField": body, "titleField": NSNull()]),
                       ["dateField": "date", "bodyField": "body"])
    }

    func testLongBodyTruncatesStructureAndSamplesStayMasked() {
        let lines = (0..<1000).map { "第\($0)行秘密正文内容填充填充填充" }
        let result = BearyDiaryImportDesensitize.desensitize(lines: lines)
        XCTAssertEqual(result.lineCount, 1000)
        XCTAssertEqual(result.desensitizedLines.count, 1000)
        XCTAssertTrue(result.wasTruncated)
        XCTAssertFalse(result.sentLines.joined().contains("秘密"))
        XCTAssertFalse(result.samples.joined().contains("秘密"))
    }
}


final class BearyInvalidValueHelperTests: XCTestCase {
    func testNonBlank() {
        XCTAssertNil("  \n ".nonBlank)
        XCTAssertEqual("  a  ".nonBlank, "a")
        let missing: String? = nil
        XCTAssertNil(missing.nonBlank)
        XCTAssertEqual(Optional(" x ").nonBlank, "x")
    }

    func testNormalizedTags() {
        XCTAssertEqual([" #Life ", "life", "", "#", "  "].normalizedTags, ["Life"])
        XCTAssertNil(String(repeating: "a", count: 21).normalizedTag)
        XCTAssertEqual(("#" + String(repeating: "a", count: 20)).normalizedTag, String(repeating: "a", count: 20))
    }

    func testDiaryTagDisplayTitleUsesExactlyOneLeadingHashAndPreservesQueryName() {
        for raw in ["Life", "#Life", " ##Life "] {
            XCTAssertEqual(raw.diaryTagDisplayTitle, "#Life")
            XCTAssertEqual(raw.diaryTagDisplayTitle.map { String($0.dropFirst()) }, raw.normalizedTag)
        }
        XCTAssertEqual("C#".diaryTagDisplayTitle, "#C#")
        XCTAssertEqual("#🍂".diaryTagDisplayTitle, "#🍂")
        XCTAssertEqual(("#" + String(repeating: "a", count: 20)).diaryTagDisplayTitle,
                       "#" + String(repeating: "a", count: 20))
        for invalid in ["", "#", " ## ", String(repeating: "a", count: 21)] {
            XCTAssertNil(invalid.diaryTagDisplayTitle)
        }
        let tags = [" ##Life ", "life", "#", "C#", "🍂"].normalizedTags
        XCTAssertEqual(tags, ["Life", "C#", "🍂"])
        XCTAssertEqual(tags.compactMap { $0.diaryTagDisplayTitle }, ["#Life", "#C#", "#🍂"])
    }

    func testSaturatingArithmetic() {
        XCTAssertEqual(Int.max.saturatingAdd(1), Int.max)
        XCTAssertEqual(Int.min.saturatingSubtract(1), Int.min)
        XCTAssertEqual(3.saturatingAdd(2), 5)
    }

    func testSafeTimeConversion() {
        XCTAssertEqual(Double.nan.clampedMsFromSeconds, 0)
        XCTAssertEqual((-5.0).clampedMsFromSeconds, 0)
        XCTAssertEqual(1e30.clampedMsFromSeconds, 4_102_444_800_000)
        XCTAssertNil(Double.infinity.safeInt64)
        XCTAssertNil(Int64(-1).normalizedMsFromSecondsIfNeeded)
        XCTAssertEqual(Int64(1_700_000_000).normalizedMsFromSecondsIfNeeded, 1_700_000_000_000)
    }
}

/// 第18项语言解析：默认跟系统、中文取中文、其余兜底英文；
/// 强制档优先于系统。
final class BearyLanguageResolverTests: XCTestCase {
    private final class RefusingDefaults: UserDefaults {
        var refuse = false
        override func set(_ value: Any?, forKey defaultName: String) {
            if !refuse { super.set(value, forKey: defaultName) }
        }
    }

    func testLanguageSwitchRetriesWidgetWithoutRebroadcastingOrStampingRejectedPhoneWrite() throws {
        let appID = UUID().uuidString
        let groupID = UUID().uuidString
        let phone = try XCTUnwrap(RefusingDefaults(suiteName: appID))
        let widget = try XCTUnwrap(RefusingDefaults(suiteName: groupID))
        defer {
            phone.removePersistentDomain(forName: appID)
            widget.removePersistentDomain(forName: groupID)
        }
        let key = BearyLanguageResolver.defaultsKey
        phone.set("zh-Hans", forKey: key)
        widget.set("zh-Hans", forKey: key)
        var events: [String] = []
        func chooseEnglish() -> Bool {
            BearyAppLanguage.setMode(.english, phone: phone, widget: widget,
                reload: { events.append("reload") }, didChange: { events.append("change") })
        }
        phone.refuse = true
        XCTAssertFalse(chooseEnglish())
        XCTAssertEqual(phone.string(forKey: key), "zh-Hans")
        XCTAssertEqual(widget.string(forKey: key), "zh-Hans")
        XCTAssertTrue(events.isEmpty)

        phone.refuse = false
        widget.refuse = true
        XCTAssertTrue(chooseEnglish())
        XCTAssertEqual(phone.string(forKey: key), "en")
        XCTAssertEqual(widget.string(forKey: key), "zh-Hans")
        XCTAssertEqual(events, ["change"])

        widget.refuse = false
        XCTAssertTrue(chooseEnglish())
        XCTAssertTrue(chooseEnglish())
        XCTAssertEqual(widget.string(forKey: key), "en")
        XCTAssertEqual(events, ["change", "reload"])
        let reopened = try XCTUnwrap(UserDefaults(suiteName: groupID))
        XCTAssertEqual(BearyLanguageResolver.selection(defaults: reopened, preferredLanguages: ["zh-Hans"]).languageIdentifier, "en")
    }

    func testSystemChineseAndEnglish() {
        XCTAssertEqual(BearyLanguageResolver.languageIdentifier(
            modeRawValue: nil, preferredLanguages: ["zh-Hans-CN"]), "zh-Hans")
        XCTAssertEqual(BearyLanguageResolver.languageIdentifier(
            modeRawValue: "system", preferredLanguages: ["zh-Hant-TW"]), "zh-Hans")
        XCTAssertEqual(BearyLanguageResolver.languageIdentifier(
            modeRawValue: nil, preferredLanguages: ["en-US"]), "en")
    }

    func testSystemOtherLanguageFallsBackToEnglish() {
        XCTAssertEqual(BearyLanguageResolver.languageIdentifier(
            modeRawValue: nil, preferredLanguages: ["fr-FR"]), "en")
        XCTAssertEqual(BearyLanguageResolver.languageIdentifier(
            modeRawValue: nil, preferredLanguages: []), "en")
    }

    func testForcedModeWins() {
        XCTAssertEqual(BearyLanguageResolver.languageIdentifier(
            modeRawValue: "zh-Hans", preferredLanguages: ["en-US"]), "zh-Hans")
        XCTAssertEqual(BearyLanguageResolver.languageIdentifier(
            modeRawValue: "en", preferredLanguages: ["zh-Hans-CN"]), "en")
    }


    func testCivilMonthDayUsesSelectedLanguageAndRegionWithoutChangingDate() {
        let us = BearyLanguageResolver.selection(modeRawValue: "en", preferredLanguages: ["zh-Hans"], regionCode: "US")
        let uk = BearyLanguageResolver.selection(modeRawValue: "en", preferredLanguages: ["zh-Hans"], regionCode: "GB")
        let zh = BearyLanguageResolver.selection(modeRawValue: "zh-Hans", preferredLanguages: ["en"], regionCode: "GB")
        XCTAssertEqual(BearyLanguageResolver.monthDayText(month: 3, day: 4, selection: us), "March 4")
        XCTAssertEqual(BearyLanguageResolver.monthDayText(month: 3, day: 4, selection: uk), "4 March")
        XCTAssertEqual(BearyLanguageResolver.monthDayText(month: 3, day: 4, selection: zh), "3月4日")
        XCTAssertNotNil(BearyLanguageResolver.monthDayText(month: 2, day: 29, selection: uk))
        XCTAssertNil(BearyLanguageResolver.monthDayText(year: 2023, month: 2, day: 29, selection: uk))
        XCTAssertNil(BearyLanguageResolver.monthDayText(month: 13, day: 1, selection: uk))
    }

    func testOnlyFirstSystemLanguageSelectsCatalogWithIndependentRegion() {
        let cases: [(String?, [String], String?, String, String)] = [
            (nil, ["zh-Hans-CN", "en-US"], "US", "zh-Hans", "US"),
            ("system", ["zh-Hant-TW", "en-US"], "TW", "zh-Hans", "TW"),
            ("system", ["en-GB", "zh-Hans-CN"], "AU", "en", "AU"),
            ("system", ["fr-FR", "zh-Hans-CN", "en-US"], "FR", "en", "FR"),
            (nil, ["ja-JP", "zh-Hant-TW"], "JP", "en", "JP"),
            ("system", [], nil, "en", "US"),
            ("obsolete-mode", ["de-DE", "zh-Hans-CN"], "DE", "en", "DE"),
            ("zh-Hans", ["en-US"], "GB", "zh-Hans", "CN"),
            ("en", ["zh-Hant-TW"], "GB", "en", "GB")
        ]
        for (mode, languages, region, expectedLanguage, expectedRegion) in cases {
            let selection = BearyLanguageResolver.selection(modeRawValue: mode,
                preferredLanguages: languages, regionCode: region)
            XCTAssertEqual(selection.languageIdentifier, expectedLanguage)
            XCTAssertEqual(selection.regionIdentifier, expectedRegion)
            XCTAssertEqual(selection.locale.languageCode, expectedLanguage == "zh-Hans" ? "zh" : "en")
            XCTAssertEqual(selection.locale.regionCode, expectedRegion)
        }
    }

    func testAppAndWidgetModeAdaptersResolveFreshPreferences() throws {
        let appSuite = "beary.synthetic.language.app.\(UUID().uuidString)"
        let widgetSuite = "beary.synthetic.language.widget.\(UUID().uuidString)"
        let app = try XCTUnwrap(UserDefaults(suiteName: appSuite))
        let widget = try XCTUnwrap(UserDefaults(suiteName: widgetSuite))
        defer {
            app.removePersistentDomain(forName: appSuite)
            widget.removePersistentDomain(forName: widgetSuite)
        }
        func resolve(_ defaults: UserDefaults, _ languages: [String]) -> BearyLanguageResolver.Selection {
            BearyLanguageResolver.selection(defaults: defaults, preferredLanguages: languages, regionCode: "GB")
        }
        func setMode(_ mode: String) {
            for defaults in [app, widget] { defaults.set(mode, forKey: BearyLanguageResolver.defaultsKey) }
        }
        let unsupportedFirst = ["fr-FR", "zh-Hans-CN"]
        setMode("system")
        XCTAssertEqual(resolve(app, unsupportedFirst), resolve(widget, unsupportedFirst))
        XCTAssertEqual(resolve(widget, unsupportedFirst).languageIdentifier, "en")
        setMode("zh-Hans")
        XCTAssertEqual(resolve(app, unsupportedFirst), resolve(widget, unsupportedFirst))
        XCTAssertEqual(resolve(widget, unsupportedFirst).regionIdentifier, "CN")
        setMode("en")
        XCTAssertEqual(resolve(app, ["zh-Hant-TW"]), resolve(widget, ["zh-Hant-TW"]))
        XCTAssertEqual(resolve(app, ["zh-Hant-TW"]).languageIdentifier, "en")
        setMode("system")
        XCTAssertEqual(resolve(widget, ["zh-Hant-TW"]).languageIdentifier, "zh-Hans")
        XCTAssertEqual(resolve(widget, ["en-US", "zh-Hans-CN"]).languageIdentifier, "en")
        XCTAssertEqual(resolve(app, ["en-US", "zh-Hans-CN"]), resolve(widget, ["en-US", "zh-Hans-CN"]))
    }

    func testExplicitCatalogLookupAndSourceFallback() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "Beary-language-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func makeCatalogs(includeEnglish: Bool, includeChinese: Bool = true) throws -> BearyLanguageResolver.Catalogs {
            let bundleURL = root.appendingPathComponent("\(UUID().uuidString).bundle", isDirectory: true)
            try FileManager.default.createDirectory(at: bundleURL, withIntermediateDirectories: true)
            let plist: [String: Any] = ["CFBundleIdentifier": "com.beary.synthetic.\(UUID().uuidString)",
                "CFBundleName": "LanguageFixture", "CFBundlePackageType": "BNDL",
                "CFBundleDevelopmentRegion": "en"]
            let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try plistData.write(to: bundleURL.appendingPathComponent("Info.plist"))
            let resources = [
                ("en", #""common" = "synthetic-en";"#),
                ("zh-Hans", #""common" = "synthetic-zh"; "source-only" = "synthetic-source";"#),
                ("Base", #""base-only" = "synthetic-base";"#),
                ("fr", #""common" = "synthetic-fr"; "secondary-only" = "wrong-language";"#)
            ]
            for (language, content) in resources
                where (includeEnglish || language != "en") && (includeChinese || language != "zh-Hans") {
                let resource = bundleURL.appendingPathComponent("\(language).lproj", isDirectory: true)
                try FileManager.default.createDirectory(at: resource, withIntermediateDirectories: true)
                try Data(content.utf8).write(to: resource.appendingPathComponent("Localizable.strings"))
                if language == "Base" {
                    try Data(#""table-key" = "base-table"; "base-table-only" = "base-table-only-value";"#.utf8).write(to: resource.appendingPathComponent("Fixture.strings"))
                } else if language == "zh-Hans" {
                    try Data(#""table-key" = "source-table";"#.utf8).write(to: resource.appendingPathComponent("Fixture.strings"))
                } else if language == "fr" {
                    try Data(#""secondary-table-key" = "wrong-table-language";"#.utf8).write(to: resource.appendingPathComponent("Fixture.strings"))
                }
            }
            return BearyLanguageResolver.Catalogs(root: try XCTUnwrap(Bundle(url: bundleURL)))
        }
        let catalogs = try makeCatalogs(includeEnglish: true)
        let english = BearyLanguageResolver.selection(modeRawValue: "system",
            preferredLanguages: ["fr-FR", "zh-Hans-CN"], regionCode: "FR")
        let chinese = BearyLanguageResolver.selection(modeRawValue: "system",
            preferredLanguages: ["zh-Hant-TW", "en-US"], regionCode: "TW")
        XCTAssertEqual(catalogs.localizedString(forKey: "common", table: nil, selection: english), "synthetic-en")
        XCTAssertEqual(catalogs.localizedString(forKey: "common", table: nil, selection: chinese), "synthetic-zh")
        XCTAssertEqual(catalogs.localizedString(forKey: "source-only", table: nil, selection: english), "synthetic-source")
        XCTAssertEqual(catalogs.localizedString(forKey: "base-only", table: nil, selection: english), "synthetic-base")
        XCTAssertEqual(catalogs.localizedString(forKey: "table-key", table: "Fixture", selection: english), "source-table")
        XCTAssertEqual(catalogs.localizedString(forKey: "base-table-only", table: "Fixture", selection: english), "base-table-only-value")
        // These are final override returns, not a nil which could ask Bundle
        // to negotiate again. A secondary catalog contains the key on disk.
        XCTAssertEqual(catalogs.localizedString(forKey: "secondary-only", table: nil, selection: english), "secondary-only")
        XCTAssertEqual(catalogs.localizedString(forKey: "secondary-table-key", value: "explicit default",
            table: "Fixture", selection: english), "explicit default")
        XCTAssertEqual(catalogs.localizedString(forKey: "missing", value: nil, table: nil, selection: english), "missing")
        XCTAssertEqual(catalogs.localizedString(forKey: "missing", value: "", table: nil, selection: english), "missing")
        XCTAssertEqual(catalogs.localizedString(forKey: "missing", value: "caller value", table: "MissingTable",
            selection: english), "caller value")
        let missingEnglish = try makeCatalogs(includeEnglish: false)
        XCTAssertEqual(missingEnglish.localizedString(forKey: "common", table: nil, selection: english), "synthetic-zh")
        XCTAssertEqual(missingEnglish.localizedString(forKey: "secondary-only", value: "safe default",
            table: nil, selection: english), "safe default")
        let missingBoth = try makeCatalogs(includeEnglish: false, includeChinese: false)
        XCTAssertEqual(missingBoth.localizedString(forKey: "table-key", table: "Fixture", selection: english), "base-table")
        XCTAssertEqual(missingBoth.localizedString(forKey: "common", value: nil, table: nil, selection: english), "common")
        XCTAssertEqual(missingBoth.localizedString(forKey: "common", value: "explicit", table: nil, selection: english), "explicit")
    }
}

final class BearyDiagnosticRecordingGateTests: XCTestCase {
    // The suite runs on loaded hosted machines. Use the same bounded
    // transaction budget as the local disk/sync fixtures, not the UI's
    // short callback budget. Explicit queue fences separate scheduling
    // delay from a missed production gate transition.
    private let fixtureDeadline: TimeInterval = 30

    private func awaitFixture(_ events: [XCTestExpectation],
                              file: StaticString = #filePath, line: UInt = #line) -> Bool {
        let result = XCTWaiter.wait(for: events, timeout: fixtureDeadline)
        guard result == .completed else {
            XCTFail("Diagnostic fixture did not complete: \(events.map(\.description)), \(result)", file: file, line: line)
            return false
        }
        return true
    }

    private func fence(_ queues: [DispatchQueue],
                       file: StaticString = #filePath, line: UInt = #line) -> Bool {
        let events = queues.enumerated().map { index, queue -> XCTestExpectation in
            let done = XCTestExpectation(description: "diagnostic fixture queue \(index) drained")
            queue.async { done.fulfill() }
            return done
        }
        return awaitFixture(events, file: file, line: line)
    }

    func testPendingOffDrainsAdmittedWriteAndRejectsOldTicketsAfterReopen() throws {
        let writerQueue = DispatchQueue(label: "beary.diag.fixture.writer", qos: .userInitiated)
        let settingQueue = DispatchQueue(label: "beary.diag.fixture.setting", qos: .userInitiated)
        guard fence([writerQueue, settingQueue]) else { return }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let release = DispatchSemaphore(value: 0)
        defer {
            // If a wait fails, unblock the admitted writer and drain it
            // before the setting queue. Never delete a fixture that may
            // still be used by a late callback.
            release.signal()
            if fence([writerQueue]), fence([settingQueue]) {
                try? FileManager.default.removeItem(at: root)
            }
        }
        let log = root.appendingPathComponent("synthetic.log")
        let gate = BearyDiagnosticRecordingGate(enabled: true, settingQueue: settingQueue, persist: { requested in
            if !requested {
                XCTAssertEqual(try? String(contentsOf: log, encoding: .utf8), "admitted before off")
            }
            return requested
        })
        let original = try XCTUnwrap(gate.capture())
        let active = XCTestExpectation(description: "writer admitted")
        let writerFinished = XCTestExpectation(description: "writer returned")
        let writerBudget = fixtureDeadline
        writerQueue.async {
            XCTAssertTrue(gate.withWrite(original) {
                active.fulfill()
                guard release.wait(timeout: .now() + writerBudget) == .success else {
                    XCTFail("Admitted writer was not explicitly released")
                    return
                }
                do {
                    try Data("admitted before off".utf8).write(to: log)
                } catch {
                    XCTFail("isolated fixture write failed")
                }
            })
            writerFinished.fulfill()
        }
        guard awaitFixture([active]) else { return }
        let off = XCTestExpectation(description: "committed off after original writer")
        let offAdmitted = gate.setEnabled(false) { actual in
            XCTAssertFalse(actual)
            off.fulfill()
        }
        XCTAssertTrue(offAdmitted)
        guard offAdmitted else { return }
        XCTAssertTrue(gate.settingState.enabled, "pending is not yet a committed setting")
        XCTAssertTrue(gate.settingState.changing)
        XCTAssertNil(gate.capture())
        XCTAssertFalse(gate.setEnabled(true) { _ in XCTFail("duplicate transition admitted") })
        XCTAssertFalse(gate.withWrite(original) { XCTFail("stale queued event wrote") })
        release.signal()
        guard awaitFixture([writerFinished, off]),
              fence([writerQueue, settingQueue]) else { return }
        XCTAssertFalse(gate.committedEnabled)
        XCTAssertFalse(gate.settingState.changing)
        XCTAssertNil(gate.capture())
        XCTAssertEqual(try String(contentsOf: log, encoding: .utf8), "admitted before off")

        let on = XCTestExpectation(description: "reopened")
        let onAdmitted = gate.setEnabled(true) { actual in
            XCTAssertTrue(actual)
            on.fulfill()
        }
        XCTAssertTrue(onAdmitted)
        guard onAdmitted, awaitFixture([on]), fence([settingQueue]) else { return }
        let fresh = try XCTUnwrap(gate.capture())
        XCTAssertNotEqual(fresh, original)
        XCTAssertFalse(gate.withWrite(original) { XCTFail("off/on ABA admitted stale event") })
        XCTAssertTrue(gate.withWrite(fresh) {
            do {
                try Data("fresh event".utf8).write(to: log)
            } catch {
                XCTFail("fresh event write failed")
            }
        })
        XCTAssertEqual(try String(contentsOf: log, encoding: .utf8), "fresh event")
    }

    func testFailedSettingRestoresActualValueButNeverRestoresOldEpoch() throws {
        let settingQueue = DispatchQueue(label: "beary.diag.fixture.failed-setting", qos: .userInitiated)
        guard fence([settingQueue]) else { return }
        let gate = BearyDiagnosticRecordingGate(enabled: true, settingQueue: settingQueue, persist: { _ in true })
        let stale = try XCTUnwrap(gate.capture())
        // The admitted operation fails locally; the drain still must leave.
        XCTAssertTrue(gate.withWrite(stale) {
            do {
                throw CocoaError(.fileWriteUnknown)
            } catch {
                // Synthetic write failure, not a swallowed real diagnostic.
            }
        })
        let failed = XCTestExpectation(description: "persister reports actual on instead of requested off")
        let admitted = gate.setEnabled(false) { actual in
            XCTAssertTrue(actual)
            failed.fulfill()
        }
        XCTAssertTrue(admitted)
        guard admitted, awaitFixture([failed]), fence([settingQueue]) else { return }
        XCTAssertTrue(gate.committedEnabled)
        XCTAssertFalse(gate.settingState.changing)
        let current = try XCTUnwrap(gate.capture())
        XCTAssertNotEqual(current, stale)
        XCTAssertFalse(gate.withWrite(stale) { XCTFail("failed toggle reused permission") })
        XCTAssertTrue(gate.withWrite(current) {})
    }
}

final class BearyAppLogSanitizeTests: XCTestCase {
    func testApiPathIdsBecomePlaceholder() {
        XCTAssertEqual(
            BearyAppLog.sanitizedLine("2026-12-21 23:00:00 api GET /beary/api/entries/abc123def -> 200"),
            "2026-12-21 23:00:00 api GET /beary/api/entries/{id} -> 200")
        XCTAssertEqual(
            BearyAppLog.sanitizedLine("2026-12-21 23:00:00 api POST /beary/api/entries/42/pin -> 404"),
            "2026-12-21 23:00:00 api POST /beary/api/entries/{id}/pin -> 404")
        XCTAssertEqual(
            BearyAppLog.sanitizedLine("2026-12-21 23:00:00 api GET /api/account/me -> 401"),
            "2026-12-21 23:00:00 api GET /api/account/me -> 401")
    }

    func testHandleAndQueryDoNotLeak() {
        let line = BearyAppLog.sanitizedLine(
            "2026-12-21 23:00:00 api GET /beary/api/search?q=秘密 -> 200")
        XCTAssertEqual(line, "2026-12-21 23:00:00 api GET /beary/api/search -> 200")
        XCTAssertFalse(line.contains("秘密"))
    }

    func testEventTokens() {
        XCTAssertEqual(
            BearyAppLog.sanitizedLine("2026-12-21 23:00:00 app launch"),
            "2026-12-21 23:00:00 app launch")
        XCTAssertEqual(
            BearyAppLog.sanitizedLine("2026-12-21 23:00:00 snapshot skip token mismatch userId=12345"),
            "2026-12-21 23:00:00 snapshot skip token mismatch userId={value}")
        XCTAssertEqual(
            BearyAppLog.sanitizedLine("2026-12-21 23:00:00 weird /Users/x/file.log a@b.com"),
            "2026-12-21 23:00:00 weird {x} {x}")
    }

    func testMalformedLineAndTailCap() {
        XCTAssertEqual(BearyAppLog.sanitizedLine("garbage with secret"), "{line}")
        let many = (0..<600).map { _ in "2026-12-21 23:00:00 app launch" }
            .joined(separator: "\n")
        XCTAssertEqual(BearyAppLog.sanitizedLines(from: many).count,
                       BearyAppLog.sanitizedTailMaxLines)
    }
}

// ===== 全仓等宽数字（2026-12-22 Li 定）=====
// 判据用实际量宽不用 descriptor：字体不支持特性时 descriptor 里
// 照样有设置、数字仍比例宽，查 descriptor 会假绿。

final class BearyTabularDigitsTests: XCTestCase {
    private func digitWidths(_ font: UIFont) -> [CGFloat] {
        "0123456789".map {
            (String($0) as NSString).size(withAttributes: [.font: font]).width
        }
    }

    private func assertTabular(_ font: UIFont, _ label: String) {
        let widths = digitWidths(font)
        XCTAssertEqual(widths.max()! - widths.min()!, 0, accuracy: 0.01,
                       "\(label) digits not tabular: \(widths)")
    }

    func testTabularDirect() {
        assertTabular(BearyDynamicType.tabular(UIFont.systemFont(ofSize: 17)), "tabular") // beary-lint: allow
        assertTabular(BearyDynamicType.tabular(UIFont.boldSystemFont(ofSize: 17)), "tabular bold") // beary-lint: allow
    }

    func testScaledAndCappedExits() {
        assertTabular(BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 17)), "scaledFont") // beary-lint: allow
        assertTabular(BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 17), textStyle: .body), // beary-lint: allow
                      "scaledFont textStyle")
        assertTabular(BearyDynamicType.cappedFont(for: UIFont.systemFont(ofSize: 17)), "cappedFont") // beary-lint: allow
        // 触顶路径：上限压到 10，必走 withSize 截断返回。
        assertTabular(BearyDynamicType.cappedFont(for: UIFont.systemFont(ofSize: 34), // beary-lint: allow
                                                  maximumPointSize: 10),
                      "cappedFont capped")
        assertTabular(BearyDynamicType.annualScaledFont(for: UIFont.systemFont(ofSize: 28)), // beary-lint: allow
                      "annualScaledFont")
    }

    func testSemanticEntries() {
        assertTabular(BearyDynamicType.diaryBodyFont(), "diaryBodyFont")
        assertTabular(BearyDynamicType.captionFont(), "captionFont")
        assertTabular(BearyDynamicType.numberFont(), "numberFont")
        assertTabular(BearyDynamicType.plusPlanPriceFont(), "plusPlanPriceFont")
        assertTabular(BearyDynamicType.statValueFont(), "statValueFont")
    }

    func testSerifAndBoldedExits() {
        assertTabular(BearyDynamicType.serifDesign(for: UIFont.systemFont(ofSize: 24, weight: .heavy)), // beary-lint: allow
                      "serifDesign")
        assertTabular(BearyDynamicType.boldedFont(for: UIFont.systemFont(ofSize: 17)), "boldedFont") // beary-lint: allow
    }
}


/// Actual shared row metric kernel plus synthetic font sizes. No real diary is read.
final class BearyAdaptiveRowHeightTests: XCTestCase {
    func testQuoteSearchCapsuleMinimumAndAccessibilityHeight() {
        let small = UIFont.systemFont(ofSize: 16) // beary-lint: allow (synthetic standard-font fixture)
        let large = UIFont.systemFont(ofSize: 42) // beary-lint: allow (synthetic accessibility-font fixture)
        let smallHeight = BearySheetSizing.adaptiveRowHeight(
            lineHeights: [small.lineHeight], spacing: 0, verticalInset: 8, minimumHeight: 44) // beary-lint: allow (synthetic metric fixture)
        let largeHeight = BearySheetSizing.adaptiveRowHeight(
            lineHeights: [large.lineHeight], spacing: 0, verticalInset: 8, minimumHeight: 44) // beary-lint: allow (synthetic metric fixture)
        XCTAssertEqual(smallHeight, 44)
        XCTAssertGreaterThanOrEqual(largeHeight, large.lineHeight + 16)
        XCTAssertGreaterThan(largeHeight, smallHeight)
    }

    func testSnapshotRowAndSixRowSheetStayConsistent() {
        let standardHeight = BearySheetSizing.adaptiveRowHeight(
            lineHeights: [20, 16], spacing: 3, verticalInset: 11, minimumHeight: 64) // beary-lint: allow (synthetic legacy snapshot geometry fixture)
        let accessibilityHeight = BearySheetSizing.adaptiveRowHeight(
            lineHeights: [56, 40], spacing: 3, verticalInset: 11, minimumHeight: 64) // beary-lint: allow (synthetic legacy snapshot geometry fixture)
        XCTAssertEqual(standardHeight, 64)
        XCTAssertEqual(accessibilityHeight, 121)
        XCTAssertEqual(CGFloat(min(9, 6)) * accessibilityHeight, 726)
        XCTAssertEqual(CGFloat(min(1, 6)) * accessibilityHeight, 121)
    }
}

final class BearyPickerPreviewBudgetTests: XCTestCase {
    func testSyntheticPixelCapIgnoresPointScaleAndRotation() throws {
        func image(width: Int) -> UIImage {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            return UIGraphicsImageRenderer(size: CGSize(width: CGFloat(width), height: 2), format: format).image { context in
                context.cgContext.setFillColor(UIColor.black.cgColor)
                context.cgContext.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: 2))
            }
        }
        let exact = image(width: 1600)
        let oversized = try XCTUnwrap(image(width: 1601).cgImage)
        XCTAssertTrue(BearyPickerPreviewBudget.accepts(exact))
        XCTAssertFalse(BearyPickerPreviewBudget.accepts(UIImage(cgImage: oversized, scale: 3, orientation: .right)))
    }

    func testPreparedJPEGDecodeIsIndependentAndRejectsOversizeOrCorrupt() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        let original = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 20), format: format).image { context in
            context.cgContext.setFillColor(UIColor.red.cgColor)
            context.cgContext.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
        }
        let originalCG = try XCTUnwrap(original.cgImage)
        let rotated = UIImage(cgImage: originalCG, scale: 3, orientation: .right)
        let bytes = try XCTUnwrap(rotated.jpegData(compressionQuality: 0.92))
        let preview = try XCTUnwrap(BearyPickerPreviewBudget.decodePreparedJPEG(bytes))
        let previewCG = try XCTUnwrap(preview.cgImage)
        XCTAssertFalse(previewCG === originalCG)
        XCTAssertEqual(preview.scale, 1)
        XCTAssertEqual(preview.imageOrientation, .up)
        XCTAssertEqual(previewCG.width, 60)
        XCTAssertEqual(previewCG.height, 120)
        XCTAssertNil(BearyPickerPreviewBudget.decodePreparedJPEG(Data([0, 1, 2])))
        let cropped = try XCTUnwrap(originalCG.cropping(to: CGRect(x: 0, y: 0, width: 30, height: 30)))
        let croppedJPEG = try XCTUnwrap(UIImage(cgImage: cropped).jpegData(compressionQuality: 0.92))
        let croppedPreview = try XCTUnwrap(BearyPickerPreviewBudget.decodePreparedJPEG(croppedJPEG)?.cgImage)
        XCTAssertFalse(croppedPreview === cropped)
    }

    func testNonCGInputProducesIndependentRasterPreviewOrFailsWithoutBindingSource() throws {
        let ci = CIImage(color: CIColor(red: 0, green: 1, blue: 0)).cropped(to: CGRect(x: 0, y: 0, width: 32, height: 16))
        let nonCG = UIImage(ciImage: ci)
        XCTAssertNil(nonCG.cgImage)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let raster = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 16), format: format).image { _ in
            nonCG.draw(in: CGRect(x: 0, y: 0, width: 32, height: 16))
        }
        let compressed = try XCTUnwrap(raster.jpegData(compressionQuality: 0.92))
        let preview = try XCTUnwrap(BearyPickerPreviewBudget.decodePreparedJPEG(compressed))
        XCTAssertNotNil(preview.cgImage)
        XCTAssertNil(preview.ciImage)
        XCTAssertTrue(BearyPickerPreviewBudget.accepts(preview))
    }

    func testPreparedPairUsesExistingThumbWhenFullDecodeFailsAndDoesNotMutateFiles() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let full = dir.appendingPathComponent("full.jpg")
        let thumb = dir.appendingPathComponent("thumb.jpg")
        let invalid = Data([0, 1, 2])
        try invalid.write(to: full)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let source = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 12), format: format).image { ctx in
            ctx.cgContext.setFillColor(UIColor.red.cgColor)
            ctx.cgContext.fill(CGRect(x: 0, y: 0, width: 24, height: 12))
        }
        let thumbBytes = try XCTUnwrap(source.jpegData(compressionQuality: 0.8))
        try thumbBytes.write(to: thumb)
        let image = try XCTUnwrap(BearyPickerPreviewBudget.decodePreparedPair(full: full, thumb: thumb))
        XCTAssertEqual(image.cgImage?.width, 24)
        XCTAssertEqual(try Data(contentsOf: full), invalid)
        XCTAssertEqual(try Data(contentsOf: thumb), thumbBytes)
        try invalid.write(to: thumb)
        XCTAssertNil(BearyPickerPreviewBudget.decodePreparedPair(full: full, thumb: thumb))
    }

    func testLocalPreviewOwnerDoesNotRequireCloudResolutionAndActualClearBlocks() {
        let anonymous = BearyImageReorderScope(documentGeneration: 1, ownerAccountId: nil, currentAccountId: -1, authEpoch: 2)
        let offlineOwner = BearyImageReorderScope(documentGeneration: 1, ownerAccountId: 5, currentAccountId: 5, authEpoch: 2)
        let changed = BearyImageReorderScope(documentGeneration: 1, ownerAccountId: 5, currentAccountId: 6, authEpoch: 2)
        XCTAssertEqual(BearyPickerPreviewScope.localOwner(document: anonymous, localAccountId: -1, clearRunning: false), -1)
        XCTAssertEqual(BearyPickerPreviewScope.localOwner(document: offlineOwner, localAccountId: -1, clearRunning: false), 5)
        XCTAssertNil(BearyPickerPreviewScope.localOwner(document: changed, localAccountId: -1, clearRunning: false))
        XCTAssertNil(BearyPickerPreviewScope.localOwner(document: offlineOwner, localAccountId: -1, clearRunning: true))
        // The failed-clear retry marker is deliberately not an admission input.
        XCTAssertEqual(BearyPickerPreviewScope.localOwner(document: offlineOwner, localAccountId: -1, clearRunning: false), 5)
    }

    func testAlbumPresentationTicketCannotRebindAfterClearOrSessionChange() throws {
        let document = BearyImageReorderScope(documentGeneration: 1, ownerAccountId: -1, currentAccountId: -1, authEpoch: 2)
        let key = BearyLocalClearDurableState.inflightKey
        let prior = UserDefaults.standard.object(forKey: key)
        defer {
            BearyLocalClearDurableState.markCompleted()
            if let prior { UserDefaults.standard.set(prior, forKey: key) }
        }
        BearyLocalClearDurableState.markCompleted()
        let oldTicket = try XCTUnwrap(BearyLocalClearDurableState.captureLocalMutation())
        let old = BearyPickerPreviewScope(document: document, sessionGeneration: 3, verifiedOwner: -1, localMutationTicket: oldTicket)
        BearyLocalClearDurableState.markUnresolved()
        XCTAssertNil(BearyLocalClearDurableState.captureLocalMutation())
        BearyLocalClearDurableState.markFailed()
        let freshTicket = try XCTUnwrap(BearyLocalClearDurableState.captureLocalMutation())
        let fresh = BearyPickerPreviewScope(document: document, sessionGeneration: 3, verifiedOwner: -1, localMutationTicket: freshTicket)
        let changedSession = BearyPickerPreviewScope(document: document, sessionGeneration: 6, verifiedOwner: -1, localMutationTicket: freshTicket)
        XCTAssertFalse(BearyDraftStore.performAdmittedAsyncMutation(ticket: old.localMutationTicket) {
            XCTFail("Retired album must not write still, video, original or discard files")
            return true
        })
        XCTAssertTrue(BearyDraftStore.performAdmittedAsyncMutation(ticket: fresh.localMutationTicket) { true })
        let picker = NSObject()
        let presentation = BearyVideoPickerPresentation(documentGeneration: 1, ownerAccountId: -1,
            currentAccountId: -1, authEpoch: 2, localPreviewScope: old)
        var binding = BearyVideoPickerBinding()
        binding.bind(controller: ObjectIdentifier(picker), scope: presentation)
        let returned = binding.take(controller: ObjectIdentifier(picker))
        XCTAssertEqual(returned?.localPreviewScope, old)
        XCTAssertNil(binding.take(controller: ObjectIdentifier(picker)))
        var current = presentation
        current.localPreviewScope = nil // actual clear is running
        XCTAssertNotEqual(returned, current)
        current.localPreviewScope = fresh // clear finished, unresolved marker may remain
        XCTAssertNotEqual(returned, current)
        XCTAssertFalse(old.permits(current: fresh, itemStillPresent: true, untouched: true))
        current.localPreviewScope = changedSession
        XCTAssertNotEqual(returned, current)
        // A new intentional local pick after the failed clear uses the new ticket.
        current.localPreviewScope = fresh
        binding.bind(controller: ObjectIdentifier(picker), scope: current)
        XCTAssertEqual(binding.take(controller: ObjectIdentifier(picker)), current)
        XCTAssertTrue(fresh.permits(current: fresh, itemStillPresent: true, untouched: true))
        // Existing file-picker callers are not redefined by the album ticket.
        let filePicker = BearyVideoPickerPresentation(documentGeneration: 1, ownerAccountId: -1, currentAccountId: -1, authEpoch: 2)
        XCTAssertNil(filePicker.localPreviewScope)
    }

    func testPreviewScopeRejectsDocumentSessionClearOwnerAndCropChanges() throws {
        let ticket = try XCTUnwrap(BearyLocalClearDurableState.captureLocalMutation())
        func scope(document: Int = 1, owner: Int = 5, auth: Int = 7, session: Int = 8) -> BearyPickerPreviewScope {
            BearyPickerPreviewScope(document: BearyImageReorderScope(documentGeneration: document,
                ownerAccountId: owner, currentAccountId: owner, authEpoch: auth),
                sessionGeneration: session, verifiedOwner: owner, localMutationTicket: ticket)
        }
        let original = scope()
        XCTAssertTrue(original.permits(current: original, itemStillPresent: true, untouched: true))
        for changed in [scope(document: 2), scope(owner: 6), scope(auth: 10), scope(session: 11)] {
            XCTAssertFalse(original.permits(current: changed, itemStillPresent: true, untouched: true))
        }
        XCTAssertFalse(original.permits(current: nil, itemStillPresent: true, untouched: true))
        XCTAssertFalse(original.permits(current: original, itemStillPresent: false, untouched: true))
        XCTAssertFalse(original.permits(current: original, itemStillPresent: true, untouched: false))
    }

}

final class BearyResourceWriteSinkTests: XCTestCase {
    private func tempFile() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    func testCompleteStreamRequiresExactBytesAndSettlesOnce() throws {
        let url = tempFile()
        defer { try? FileManager.default.removeItem(at: url) }
        let sink = try XCTUnwrap(BearyResourceWriteSink(url: url, maxBytes: nil))
        sink.append(Data([1, 2]))
        sink.append(Data([3]))
        guard case .data(let data)? = sink.finish(resourceSucceeded: true) else {
            return XCTFail("verified complete stream expected")
        }
        XCTAssertEqual(data, Data([1, 2, 3]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertNil(sink.finish(resourceSucceeded: true))
    }

    func testWriteFailureBeforeRequestRegistrationCancelsOnce() throws {
        let url = tempFile()
        defer { try? FileManager.default.removeItem(at: url) }
        let sink = try XCTUnwrap(BearyResourceWriteSink(url: url, maxBytes: nil,
            writeChunk: { _, _ in throw CocoaError(.fileWriteOutOfSpace) }))
        var cancellations = 0
        sink.append(Data([1, 2]))
        sink.setCancellation { cancellations += 1 }
        sink.setCancellation { cancellations += 1 }
        sink.append(Data([3]))
        XCTAssertEqual(cancellations, 1)
        guard case .readFailed? = sink.finish(resourceSucceeded: true) else {
            return XCTFail("failed write must not publish bytes")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testShortWriteAndCloseFailureNeverReturnPartialData() throws {
        let shortURL = tempFile()
        let closeURL = tempFile()
        defer { try? FileManager.default.removeItem(at: shortURL); try? FileManager.default.removeItem(at: closeURL) }
        let short = try XCTUnwrap(BearyResourceWriteSink(url: shortURL, maxBytes: nil,
            writeChunk: { handle, chunk in try handle.write(contentsOf: Data(chunk.prefix(1))) }))
        short.append(Data([1, 2, 3]))
        guard case .readFailed? = short.finish(resourceSucceeded: true) else {
            return XCTFail("short write must fail even if the resource reported success")
        }
        let close = try XCTUnwrap(BearyResourceWriteSink(url: closeURL, maxBytes: nil,
            closeHandle: { _ in throw CocoaError(.fileWriteUnknown) }))
        close.append(Data([1]))
        guard case .readFailed? = close.finish(resourceSucceeded: true) else {
            return XCTFail("failed close must not publish bytes")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: shortURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: closeURL.path))
    }

    func testLimitBeforeWriteAndPhotoKitErrorDiscardTemp() throws {
        let limitedURL = tempFile()
        let failedURL = tempFile()
        defer { try? FileManager.default.removeItem(at: limitedURL); try? FileManager.default.removeItem(at: failedURL) }
        let limited = try XCTUnwrap(BearyResourceWriteSink(url: limitedURL, maxBytes: 2))
        var cancellations = 0
        limited.setCancellation { cancellations += 1 }
        limited.append(Data([1, 2]))
        limited.append(Data([3]))
        XCTAssertEqual(FileManager.default.fileSize(at: limitedURL), 2)
        XCTAssertEqual(cancellations, 1)
        guard case .oversize? = limited.finish(resourceSucceeded: false) else {
            return XCTFail("limit must preserve oversize reason after cancellation")
        }
        let failed = try XCTUnwrap(BearyResourceWriteSink(url: failedURL, maxBytes: nil))
        failed.append(Data([1, 2]))
        guard case .readFailed? = failed.finish(resourceSucceeded: false) else {
            return XCTFail("resource error must not publish bytes")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: limitedURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: failedURL.path))
    }
}

final class BearyMentionIndexTests: XCTestCase {
    private func row(_ id: String, _ body: String, owner: Int = 7, date: Int = 1) -> Entry {
        var entry = BearySyncTestHelpers.makeEntry(id: id, createdAtMs: date, updatedAtMs: date)
        entry.authorId = owner
        entry.content = body
        return entry
    }

    func testOnlyExplicitEditorTokensAndExactNames() {
        XCTAssertEqual(BearyMentionIndex.names(in: "x@y.net @A @Alex @禾禾，\n@禾禾 @é @e\u{301}"),
                       ["A", "Alex", "禾禾", "é"])
        XCTAssertTrue(BearyMentionIndex.names(in: "Alex @@A @ @a@b @a.b @\u{FFFC} @a/b @123").isEmpty)
        XCTAssertTrue(BearyMentionIndex.names(in: "@" + String(repeating: "a", count: 21)).isEmpty)
        var newer = row("new", "@禾禾 @禾禾", date: 2)
        newer.title = "@禾禾 @禾"
        let index = BearyMentionIndex(entries: [newer, row("old", "@禾禾 禾")], owner: 7)
        XCTAssertEqual(index.byName["禾"]?.entries.compactMap(\.id), ["new"])
        XCTAssertEqual(index.byName["禾禾"]?.entries.compactMap(\.id), ["new", "old"])
    }

    func testOnlyNewestVersionMustBeUnambiguousForPhone() {
        let old = row("one", "old", date: 1)
        var other = old
        other.faceLocked = 1
        let new = row("one", "new", date: 2)
        var locked = new
        locked.faceLocked = 1
        for rows in [[old, other, new], [new, old, other], [other, new, old]] {
            XCTAssertEqual(BearyPeopleExposurePolicy.visibleEntries(rows).compactMap(\.content), ["new"])
            XCTAssertTrue(Entry.mapEntries(in: rows, blockedIds: []).isEmpty)
            XCTAssertTrue(BearyPeopleExposurePolicy.visibleEntries(rows, blockedIds: ["one"]).isEmpty)
            XCTAssertTrue(BearyPeopleExposurePolicy.visibleEntries(rows + [locked]).isEmpty)
        }
        XCTAssertTrue(BearyPeopleExposurePolicy.visibleEntries([locked, old]).isEmpty)
        var unstamped = old
        unstamped.updatedAt = nil
        var zeroStamp = old
        zeroStamp.updatedAt = 0
        XCTAssertTrue(BearyPeopleExposurePolicy.visibleEntries([unstamped, zeroStamp]).isEmpty)
        XCTAssertEqual(BearyPeopleExposurePolicy.visibleEntries([unstamped, zeroStamp, new]).compactMap(\.content), ["new"])
    }

    func testLatestLockTiesTrashForeignAndLostEvidence() {
        var locked = row("a", "@Locked", date: 2)
        locked.faceLocked = 1
        var vault = row("b", "@Vault")
        vault.archived = 1
        var other = row("c", "@Other")
        other.isMine = false
        let raw = [row("a", "@Old"), locked, vault, other, row("d", "@Foreign", owner: 8),
                   row("e", "@Trash"), row("f", "@Tie"), row("f", "@Tie"), row("g", "@Gone"),
                   row("g", "removed", date: 2)]
        let rows = BearyPeopleExposurePolicy.visibleEntries(raw, blockedIds: ["e"])
        XCTAssertTrue(BearyMentionIndex(entries: rows, owner: 7).byName.isEmpty)
    }

    func testDismissUndoManualPrecedenceAndGuestIsolation() throws {
        let guest = BearyMentionIndex(entries: [row("g", "@禾", owner: -1)], owner: -1)
        let id = try XCTUnwrap(guest.byName["禾"]?.id)
        XCTAssertNotEqual(id, BearyMentionIndex.key("禾", owner: 7))
        XCTAssertTrue(guest.candidates(manualNames: ["禾"], dismissed: []).isEmpty)
        XCTAssertTrue(guest.candidates(manualNames: [], dismissed: [id]).isEmpty)
        XCTAssertEqual(guest.candidates(manualNames: [], dismissed: []).first?.id, id)
        XCTAssertEqual(BearyMentionIndex.key("é", owner: 7), BearyMentionIndex.key("e\u{301}", owner: 7))
    }
}

final class BearyPeopleOwnerDirectoryTests: XCTestCase {
    private typealias Directory = BearyPeopleDirectory

    private func save(_ candidate: Directory, over old: Directory, in defaults: UserDefaults) -> Bool {
        candidate.install(replacing: old, defaults: defaults, admitted: { true }) { defaults.set($0, forKey: $1) }
    }

    func testExplicitBirthdayDoesNotMigrateOrSuppressForeignNames() throws {
        let suite = UUID().uuidString
        let db = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { db.removePersistentDomain(forName: suite) }
        let legacy = try JSONEncoder().encode([BearyPerson(id: "old", name: "禾", reminderOn: false, createdAt: 0)])
        db.set(legacy, forKey: "beary.people.v1")
        var ids = Set<String>()
        for owner in [7, 8, -1] {
            let old = try XCTUnwrap(Directory.read(owner, defaults: db))
            XCTAssertTrue(old.visible.isEmpty)
            var row = BearySyncTestHelpers.makeEntry(id: "synthetic", createdAtMs: 1, updatedAtMs: 2)
            row.authorId = owner
            row.isMine = true
            row.content = "@禾"
            let evidence = BearyMentionIndex(entries: [row], owner: owner)
            XCTAssertEqual(evidence.candidates(manualNames: Set(old.visible.map(\.name)), dismissed: old.dismissed).count, 1)
            var next = old
            let person = try XCTUnwrap(next.add("禾", now: 1))
            XCTAssertTrue(ids.insert(person.id).inserted)
            XCTAssertEqual(next.add("禾", now: 2), person)
            XCTAssertEqual(next.people.count, 1)
            if owner == 7 { next.people[0].birthdayMonth = 5; next.people[0].birthdayDay = 1 }
            XCTAssertTrue(save(next, over: old, in: db))
            XCTAssertEqual(Directory.read(owner, defaults: db)?.visible.first?.birthdayMonth, owner == 7 ? 5 : nil)
        }
        XCTAssertEqual(db.data(forKey: "beary.people.v1"), legacy)
        let foreign = Directory(owner: 8)
        db.set(db.data(forKey: Directory(owner: 7).key), forKey: foreign.key)
        XCTAssertNil(Directory.read(8, defaults: db))
        XCTAssertTrue(Directory.clearOwners(defaults: db))
        for owner in [7, 8, -1] { XCTAssertEqual(Directory.read(owner, defaults: db), Directory(owner: owner)) }
        XCTAssertEqual(db.data(forKey: "beary.people.v1"), legacy)
    }

    func testHideUndoRejectionCorruptionAndStaleReceipt() throws {
        let suite = UUID().uuidString
        let db = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { db.removePersistentDomain(forName: suite) }
        let empty = Directory(owner: 7)
        var manual = empty
        let person = try XCTUnwrap(manual.add("禾", now: 1))
        XCTAssertTrue(save(manual, over: empty, in: db))
        var hidden = manual
        XCTAssertTrue(hidden.hide(person))
        XCTAssertFalse(hidden.install(replacing: manual, defaults: db, admitted: { false }) { _, _ in XCTFail() })
        XCTAssertFalse(hidden.install(replacing: manual, defaults: db, admitted: { true }) { _, _ in })
        XCTAssertEqual(Directory.read(7, defaults: db), manual)
        XCTAssertTrue(save(hidden, over: manual, in: db))
        XCTAssertTrue(hidden.visible.isEmpty)
        XCTAssertTrue(hidden.dismissed.contains(BearyMentionIndex.key(person.name, owner: 7)))
        XCTAssertTrue(save(manual, over: hidden, in: db))
        XCTAssertFalse(save(empty, over: hidden, in: db))
        XCTAssertEqual(Directory.read(7, defaults: db)?.visible, [person])
        var replacement = hidden
        XCTAssertNotEqual(replacement.add(person.name, now: 2)?.id, person.id)
        db.set("broken", forKey: manual.key)
        XCTAssertFalse(save(hidden, over: manual, in: db))
        XCTAssertEqual(db.string(forKey: manual.key), "broken")
    }
}

final class BearyPeopleExposurePolicyTests: XCTestCase {
    private func entry(_ id: String, updated: Int, images: [String]) -> Entry {
        var value = BearySyncTestHelpers.makeEntry(id: id, createdAtMs: 1, updatedAtMs: updated)
        value.images = images
        return value
    }

    func testLockedArchivedPlaceholderDeletedAndRemovedImagesNeverProject() {
        let visible = entry("visible", updated: 4, images: ["current"])
        var locked = entry("locked", updated: 4, images: ["locked-key"])
        locked.faceLocked = 1
        var archived = entry("archived", updated: 4, images: ["archived-key"])
        archived.archived = 1
        var placeholder = entry("placeholder", updated: 4, images: ["placeholder-key"])
        placeholder.placeholder = true
        let raw = [visible, locked, archived, placeholder, entry("sample-1", updated: 4, images: ["sample-key"])]
        let eligible = BearyPeopleExposurePolicy.visibleEntries(raw)
        let allowed = BearyPeopleExposurePolicy.allowedRefs(entries: eligible)
        let current = BearyFacePhotoRef(entryId: "visible", imageKey: "current")
        let stale = [
            BearyFacePhotoRef(entryId: "visible", imageKey: "old-photo"),
            BearyFacePhotoRef(entryId: "locked", imageKey: "locked-key"),
            BearyFacePhotoRef(entryId: "archived", imageKey: "archived-key"),
            BearyFacePhotoRef(entryId: "placeholder", imageKey: "placeholder-key"),
            BearyFacePhotoRef(entryId: "deleted", imageKey: "current"),
            BearyFacePhotoRef(entryId: "sample-1", imageKey: "sample-key")
        ]
        let mixed = BearyFaceGroup(id: "mixed", personId: "person", photos: [current] + stale,
                                   featureData: Data([1]), ignored: false)
        let concealed = BearyFaceGroup(id: "hidden", personId: nil, photos: stale,
                                       featureData: nil, ignored: false)
        let projected = BearyPeopleExposurePolicy.visibleGroups([mixed, concealed], allowed: allowed)
        XCTAssertEqual(allowed, [current])
        XCTAssertEqual(projected.map { $0.id }, ["mixed"])
        XCTAssertEqual(projected.first?.photos, [current])
        XCTAssertNil(projected.first?.featureData)
        XCTAssertEqual(mixed.photos.count, 7)
        XCTAssertEqual(mixed.featureData, Data([1]))
    }

    func testNewerLockAndAmbiguousDuplicatesFailClosed() {
        let old = entry("entry", updated: 1, images: ["old"])
        var newer = entry("entry", updated: 2, images: ["old"])
        newer.faceLocked = 1
        let tieA = entry("tie", updated: 2, images: ["a"])
        let tieB = entry("tie", updated: 2, images: ["b"])
        XCTAssertTrue(BearyPeopleExposurePolicy.visibleEntries([old, newer, tieA, tieB]).isEmpty)
        newer.faceLocked = 0
        newer.images = ["new"]
        let allowed = BearyPeopleExposurePolicy.allowedRefs(
            entries: BearyPeopleExposurePolicy.visibleEntries([old, newer]))
        XCTAssertEqual(allowed, [BearyFacePhotoRef(entryId: "entry", imageKey: "new")])
        let authorized = BearyFaceGroup(id: "safe", personId: nil,
            photos: [BearyFacePhotoRef(entryId: "entry", imageKey: "new")], featureData: Data([2]), ignored: false,
            featureSource: BearyFacePhotoRef(entryId: "entry", imageKey: "new"))
        XCTAssertEqual(BearyPeopleExposurePolicy.visibleGroups([authorized], allowed: allowed).first?.featureData, Data([2]))
    }
}

final class BearyPeopleTombstoneAndFeatureProofTests: XCTestCase {
    func testResidualTrashAndPurgeRowsDoNotAuthorizeFaceReferences() {
        var live = BearySyncTestHelpers.makeEntry(id: "live", createdAtMs: 1, updatedAtMs: 2)
        live.images = ["live-photo"]
        var trashed = BearySyncTestHelpers.makeEntry(id: "trash", createdAtMs: 1, updatedAtMs: 2)
        trashed.images = ["trash-photo"]
        var purged = BearySyncTestHelpers.makeEntry(id: "purge", createdAtMs: 1, updatedAtMs: 2)
        purged.images = ["purge-photo"]
        let eligible = BearyPeopleExposurePolicy.visibleEntries([live, trashed, purged], blockedIds: ["trash", "purge"])
        XCTAssertEqual(eligible.compactMap { $0.id }, ["live"])
        XCTAssertEqual(BearyPeopleExposurePolicy.allowedRefs(entries: eligible),
                       [BearyFacePhotoRef(entryId: "live", imageKey: "live-photo")])
    }

    func testLegacyUnknownFeatureAndSplitNeverMatchWrongSource() throws {
        let source = BearyFacePhotoRef(entryId: "hidden", imageKey: "source")
        let other = BearyFacePhotoRef(entryId: "visible", imageKey: "other")
        let old = BearyFaceGroup(id: "old", personId: "person", photos: [other],
                                 featureData: Data([1]), ignored: false)
        let legacy = try JSONDecoder().decode(BearyFaceGroup.self, from: JSONEncoder().encode(old))
        XCTAssertNil(legacy.featureSource)
        XCTAssertFalse(BearyPeopleExposurePolicy.canMatchFeature(legacy, allowed: [other]))
        let verified = BearyFaceGroup(id: "verified", personId: "person", photos: [source, other],
            featureData: Data([1]), ignored: false, featureSource: source)
        XCTAssertFalse(BearyPeopleExposurePolicy.canMatchFeature(verified, allowed: [other]))
        let wrong = BearyPeopleExposurePolicy.splitGroup(verified, photo: other, id: "wrong")
        XCTAssertNil(wrong.featureData)
        XCTAssertNil(wrong.featureSource)
        XCTAssertEqual(wrong.personId, "person")
        let correct = BearyPeopleExposurePolicy.splitGroup(verified, photo: source, id: "correct")
        XCTAssertEqual(correct.featureSource, source)
        XCTAssertTrue(BearyPeopleExposurePolicy.canMatchFeature(correct, allowed: [source]))
        XCTAssertFalse(BearyPeopleExposurePolicy.canMatchFeature(correct, allowed: [other]))
    }

    func testStrictTombstoneProofNeverHealsUnreadableOrBackupOnlyTable() throws {
        let suite = "beary-people-proof-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let primary = "beary.tombstone.pending.-1"
        let backup = BearyAuxStoreGuard.lastGoodKey(forKey: primary)
        XCTAssertEqual(BearyTombstoneStore.strictPeopleBlockedIds(accountId: -1, defaults: defaults), [])
        defaults.set(["delete": "delete", "purge": "purge", "restore": "restore"], forKey: primary)
        XCTAssertEqual(BearyTombstoneStore.strictPeopleBlockedIds(accountId: -1, defaults: defaults), ["delete", "purge"])
        defaults.set(["delete": "delete"], forKey: backup)
        XCTAssertNil(BearyTombstoneStore.strictPeopleBlockedIds(accountId: -1, defaults: defaults))
        defaults.removeObject(forKey: primary)
        XCTAssertNil(BearyTombstoneStore.strictPeopleBlockedIds(accountId: -1, defaults: defaults))
        XCTAssertNil(defaults.object(forKey: primary))
        defaults.set(7, forKey: primary)
        XCTAssertNil(BearyTombstoneStore.strictPeopleBlockedIds(accountId: -1, defaults: defaults))
        XCTAssertEqual(defaults.integer(forKey: primary), 7)
        // A healed primary may equal last-good but an unresolved quarantined
        // original is still possible deletion evidence.
        let table = ["restore": "restore"]
        defaults.set(table, forKey: primary)
        defaults.set(table, forKey: backup)
        defaults.set("corrupt", forKey: primary + ".corrupt-synthetic")
        XCTAssertNil(BearyTombstoneStore.strictPeopleBlockedIds(accountId: -1, defaults: defaults))
        XCTAssertEqual(defaults.object(forKey: primary) as? [String: String], table)
    }
}

final class BearyPeopleModuleVisibilityTests: XCTestCase {
    func testPeoplePublicationRejectsPendingForeignAndExpiredRestoreTokens() {
        let intent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let gate = BearyRestoreAdmission(url: intent)
        let token = UUID()
        XCTAssertTrue(gate.permitsPublication(nil))
        XCTAssertFalse(gate.permitsPublication(token))
        XCTAssertTrue(gate.enter(token))
        XCTAssertFalse(gate.permitsPublication(nil))
        XCTAssertFalse(gate.permitsPublication(UUID()))
        XCTAssertTrue(gate.permitsPublication(token))
        gate.leave(token)
        XCTAssertFalse(gate.permitsPublication(token))
        XCTAssertTrue(gate.permitsPublication(nil))
        let pending = BearyRestoreAdmission(url: nil)
        XCTAssertFalse(pending.permitsPublication(nil))
        XCTAssertFalse(pending.permitsPublication(token))
    }

    func testEmptyPeopleModuleHidesAndNonEmptyStaysVisible() throws {
        let appDir = URL(fileURLWithPath: #file)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("App")
        let peopleSource = try String(
            contentsOf: appDir.appendingPathComponent("BearyPeople.swift"), encoding: .utf8)
            .replacingOccurrences(of: "\\s+", with: "", options: .regularExpression)
        let layoutSource = try String(
            contentsOf: appDir.appendingPathComponent("BearyProfileViewControllerLayout.swift"),
            encoding: .utf8)
            .replacingOccurrences(of: "\\s+", with: "", options: .regularExpression)
        let profileText = try String(
            contentsOf: appDir.appendingPathComponent("BearyProfileViewController.swift"),
            encoding: .utf8)
        let profileSource = profileText
            .replacingOccurrences(of: "\\s+", with: "", options: .regularExpression)

        XCTAssertTrue(peopleSource.contains(
            "staticfuncisVisible(people:[BearyPerson],groups:[BearyFaceGroup])->Bool"))
        XCTAssertTrue(peopleSource.contains("if!people.isEmpty{returntrue}"))
        XCTAssertTrue(peopleSource.contains(
            "returngroups.contains{$0.personId==nil&&!$0.ignored}"))
        // R2 creates a hidden shelf and makes the empty decision only after
        // a generation-bound background projection has been verified.
        XCTAssertTrue(peopleSource.contains(
            "guardletproof,letstamp,stamp.scope==proof.scope,stamp.isCurrentForPresentation()else{returnnil}"))
        XCTAssertTrue(peopleSource.contains(")->UIView?"))
        XCTAssertFalse(peopleSource.contains("people.module.empty"))
        XCTAssertTrue(peopleSource.contains("people.module.unnamed_format"))
        XCTAssertTrue(peopleSource.contains("people.title"))
        let shelfStart = try XCTUnwrap(peopleSource.range(of: "privatefinalclassBearyReviewPeopleShelf:UIView"))
        let shelfEnd = try XCTUnwrap(peopleSource.range(of: "privatefinalclassBearyPersonPaperDeck:", range: shelfStart.upperBound..<peopleSource.endIndex))
        let shelf = String(peopleSource[shelfStart.lowerBound..<shelfEnd.lowerBound])
        let hidden = try XCTUnwrap(shelf.range(of: "isHidden=trueaccessibilityElementsHidden=true"))
        let worker = try XCTUnwrap(shelf.range(of: "BearyPeopleStore.presentationQueue.async"))
        let visible = try XCTUnwrap(shelf.range(of: "guardBearyPeopleModule.isVisible(people:people,groups:groups)else{return}"))
        let main = try XCTUnwrap(shelf.range(of: "DispatchQueue.main.async"))
        let publish = try XCTUnwrap(shelf.range(of: "self.accessibilityElementsHidden=falseself.isHidden=false"))
        XCTAssertLessThan(hidden.lowerBound, worker.lowerBound)
        XCTAssertLessThan(worker.lowerBound, visible.lowerBound)
        XCTAssertLessThan(visible.lowerBound, main.lowerBound)
        XCTAssertLessThan(main.lowerBound, publish.lowerBound)
        XCTAssertTrue(shelf.contains("ifletprojection,!scan.accepts(projection.generation,projection.revision){return}"))
        XCTAssertTrue(shelf.contains("self.stamp==stamp,stamp.isFullyCurrent(),BearyPeopleStore.displayedPeople(in:proof)==peopleelse{return}"))
        XCTAssertTrue(shelf.contains("guardstamp.isCurrentForPresentation()else{self.clearExpiredRows();return}"))
        XCTAssertTrue(shelf.contains("guardstamp?.isCurrentForPresentation()!=trueelse{return}isHidden=trueaccessibilityElementsHidden=true"))
        XCTAssertTrue(shelf.contains("rows.forEach{$0.revokePhotos();$0.removeFromSuperview()}"))

        XCTAssertTrue(layoutSource.contains("letpeopleView:UIView?"))
        XCTAssertTrue(layoutSource.contains("ifletpeopleView,!peopleView.isHidden,peopleView.frame.height>0{"))
        XCTAssertTrue(layoutSource.contains("retain(peopleView)totalHeight=peopleView.frame.maxY"))
        XCTAssertFalse(layoutSource.contains("letpeopleView:UIView="))
        XCTAssertTrue(layoutSource.contains("cachedPeopleModuleSignature==peopleSignature,peopleStamp?.isCurrentForPresentation()==true"))
        XCTAssertTrue(layoutSource.contains("guardletself,self.cachedPeopleModuleView===shelfelse{return}self.refreshFooter()"))

        // Exposure refresh updates both projections, the footer, and the
        // visible-page scanner without depending on a currently visible shelf.
        func compact(_ file: String) throws -> String {
            try String(contentsOf: appDir.appendingPathComponent(file + ".swift"), encoding: .utf8)
                .replacingOccurrences(of: "\\s+", with: "", options: .regularExpression)
        }
        func section(_ source: String, _ start: String, _ end: String) throws -> String {
            let a = try XCTUnwrap(source.range(of: start))
            let b = try XCTUnwrap(source.range(of: end, range: a.upperBound..<source.endIndex))
            return String(source[a.lowerBound..<b.lowerBound])
        }
        let week = try compact("BearyProfileViewControllerWeek")
        let leaves = try compact("BearyProfileViewControllerLeaves")
        let resign = try section(week, "funcreviewWillResignActive()", "funcreviewExposure()")
        XCTAssertTrue(resign.contains("reviewActivationHandled=falsereviewForegroundLayoutDeferred=false"))
        XCTAssertTrue(resign.contains("reviewInactiveSource=photoSourceIsCurrent?photoSource:nilwithdrawReviewWeek()"))
        XCTAssertTrue(week.contains("#selector(reviewWillResignActive),name:UIApplication.willResignActiveNotification"))
        XCTAssertTrue(week.contains("reviewDayTimer?.invalidate()reviewDayTimer=nilreviewWeekRequest&+=1reviewWeek=nilreviewMoment.clear()"))
        XCTAssertTrue(week.contains("guardletself,self.reviewWeekRequest==requestelse{return}"))
        XCTAssertTrue(week.contains("self.reviewPhotoRevision==generation,ticket.isCurrent,self.reviewExposure()?.scope==exposure.scope"))
        XCTAssertEqual((profileSource + week + leaves).components(separatedBy: "name:UIApplication.didBecomeActiveNotification,object:nil)").count - 1, 2) // removal + registration
        XCTAssertTrue(profileSource.contains("#selector(reviewDidBecomeActive),name:UIApplication.didBecomeActiveNotification"))
        XCTAssertTrue(profileSource.contains("#selector(handlePeopleExposureChanged),name:.bearyPeopleExposureDidChange"))
        XCTAssertTrue(profileSource.contains("#selector(handlePeopleExposureChanged),name:.bearyPeopleGroupsDidChange"))
        XCTAssertTrue(profileSource.contains("varreviewActivationHandled=falsevarreviewForegroundLayoutDeferred=false"))
        XCTAssertTrue(profileSource.contains("weakvarreviewInactiveSource:BearyProfilePhotoSource?"))
        XCTAssertTrue(profileSource.contains("funcretireReviewProjection(){statsSnapshotWrite?.cancel()reviewInactiveSource=nil"))
        XCTAssertTrue(profileSource.contains("varphotoSource:BearyProfilePhotoSource?{didSet{retireReviewProjection()}"))
        let inactive = try section(profileSource, "funchandlePeopleExposureChanged(", "if!reviewActivationHandled")
        XCTAssertTrue(inactive.contains("guardisViewLoadedelse{return}letexposureChanged=notification.name==.bearyPeopleExposureDidChange"))
        XCTAssertEqual(inactive.components(separatedBy: "refreshFooter()").count - 1, 1)
        XCTAssertTrue(inactive.contains("ifUIApplication.shared.applicationState!=.active"))
        XCTAssertTrue(inactive.contains("withdrawReviewWeek()clearRandomPersonMemory()ifexposureChanged{withdrawReviewLeaves()}reviewForegroundLayoutDeferred=true"))
        XCTAssertTrue(inactive.contains("guardcanDeferReviewLayoutelse{refreshFooter()return}"))
        XCTAssertTrue(inactive.contains("BearyPeopleStore.requestExposure()return}"))
        let gate = try section(profileSource, "varcanDeferReviewLayout:Bool", "funchandlePeopleExposureChanged(")
        XCTAssertTrue(gate.contains("letwindow=viewIfLoaded?.window,letscene=window.windowScene"))
        XCTAssertTrue(gate.contains("scene.activationState==.foregroundInactive||scene.activationState==.background"))
        XCTAssertTrue(gate.contains("letdelegate=scene.delegateas?SceneDelegate,delegate.window===window,delegate.ownsHandoffRoute"))
        XCTAssertTrue(gate.contains("BearyAppLockScene.hasInstalledShield(on:window)"))
        XCTAssertTrue(gate.contains("letsource=reviewInactiveSource,source===photoSource,photoSourceIsCurrentelse{returnfalse}"))
        let events = try section(profileSource, "if!reviewActivationHandled", "funcreviewDidBecomeActive()")
        XCTAssertTrue(events.contains("reviewForegroundLayoutDeferred=truereviewDidBecomeActive()return"))
        XCTAssertTrue(events.contains("ifexposureChanged{reconcileReviewLeaves(layout:false)}"))
        XCTAssertTrue(events.contains("refreshReviewWeek()refreshRandomPersonMemory()refreshFooter()startPeopleRecognitionIfNeeded()"))
        let activation = try section(profileSource, "funcreviewDidBecomeActive()", "funcstartPeopleRecognitionIfNeeded()")
        XCTAssertTrue(activation.contains("guardUIApplication.shared.applicationState==.active,!reviewActivationHandledelse{return}"))
        XCTAssertTrue(activation.contains("reviewActivationHandled=truereviewInactiveSource=nilletdeferred=reviewForegroundLayoutDeferredreviewForegroundLayoutDeferred=false"))
        // A transient inactive interval may cross midnight without sending
        // willEnterForeground. Preserve the exact call order including the
        // visible-page rollover check, without making comments part of the contract.
        let activationCode = try section(profileText, "func reviewDidBecomeActive()", "func startPeopleRecognitionIfNeeded()")
            .components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined()
            .replacingOccurrences(of: "\\s+", with: "", options: .regularExpression)
        XCTAssertTrue(activationCode.contains("reconcileReviewLeaves(layout:!deferred)refreshReviewWeek()ifyearReviewPageActive{checkBeijingDayRollover()}refreshRandomPersonMemory()ifdeferred{refreshFooter()}startPeopleRecognitionIfNeeded()"))
        XCTAssertTrue(leaves.contains("defer{iflayout{refreshFooter()}}guardletlive=liveLeafExposureelse{withdrawReviewLeaves()return}"))
        XCTAssertFalse(leaves.contains(".bearyPeopleExposureDidChange"))
        XCTAssertTrue(profileSource.contains("source.isCurrent,source.proof!=nil,yearReviewCurrentSourceOwner()==source.owner"))
        XCTAssertTrue(profileSource.contains("modulesServerCorpus.isEmpty||serverPhotoSource?.isCurrent==true"))
        let photos = try compact("BearyProfileViewControllerPhotos")
        XCTAssertTrue(photos.contains("funcphotoAuthorityChanged(){guard!photoSourceIsCurrentelse{return}withdrawProfilePhotos()"))
        XCTAssertTrue(photos.contains("funcwithdrawProfilePhotos(){photoSource=nilhidePhotoSurfaces()"))
        let authority = try compact("BearyProfilePhotosViewControllerPermissions")
        let ownerGate = try section(authority, "varownerIsCurrent:Bool", "varisCurrent:Bool")
        XCTAssertTrue(ownerGate.contains("owner==BearyBookmarkStore.currentOwner()"))
        XCTAssertTrue(ownerGate.contains("!BearyLocalClearDurableState.hasUnresolved&&BearyLocalClearDurableState.acceptsLocalMutation(clear)"))
        XCTAssertTrue(authority.contains("varisCurrent:Bool{ownerIsCurrent&&rows?.current()==true}"))
        let rows = try compact("BearyEntrySyncStore")
        let rowProof = try section(rows, "structRowSnapshot{", "staticfuncmatchesCommentSource(")
        XCTAssertTrue(rowProof.contains("funccurrent(atinstalled:Int?=nil,journal:BearyRestoreJournal?=nil)->Bool{BearyTrashSyncStore.currentWriteSequence()==trash&&BearyTombstoneStore.currentPeopleExposureRevision()==tombstones&&BearyPeoplePublicationFence.shared.restorePublication(journal)==(installed??publication)}"))
        XCTAssertTrue(rows.contains("funcrestorePublication(_journal:BearyRestoreJournal?)->Int?{lock.withLock{guardBearyPaths.restoreAdmission.permitsPublication(journal?.publicationToken),writers==0else{returnnil}returngeneration}}"))
        let colors = try compact("BearyColors")
        XCTAssertTrue(colors.contains("funcpermitsPublication(_token:UUID?)->Bool{lock.withLock{!pending&&active==token&&!deniesDAV()}}"))
        XCTAssertTrue(profileSource.contains("funchandleLocalDataDidClear(){clearStatsForSourceChange()modulesGeneration+=1modulesCorpus=[]"))
        let snapshot = try compact("BearyProfileViewControllerSnapshot")
        XCTAssertTrue(snapshot.contains("funchandleProfileUserChanged(){guardisViewLoadedelse{return}clearStatsForSourceChange()"))
        let lock = try compact("BearyAppLockScene")
        let uncover = try section(lock, "letoriginal=window.subviews.first", "original.removeFromSuperview()")
        XCTAssertTrue(uncover.contains("letoriginal=window.subviews.first{$0isShield}resolveLock()"))
        XCTAssertTrue(uncover.contains("resolveLock()guardself.window===window,connection==id,letoriginal,original.superview===windowelse{return}"))
        XCTAssertTrue(uncover.contains("ifwindow.subviews.last===original,Self.hasInstalledShield(on:window){beforeUncover()}"))
        XCTAssertTrue(uncover.contains("beforeUncover()}guardself.window===window,connection==id,original.superview===windowelse{return}"))
        XCTAssertTrue(lock.contains("letconnection=scene.connectionenterForeground(on:window,beforeUncover:beforeUncover)"))
        XCTAssertTrue(lock.contains("beforeUncover:{guardownsConnection?()==trueelse{return}beforeUncover()"))
        let scenes = try compact("SceneDelegate")
        XCTAssertTrue(scenes.contains("shared.activate(on:window){[generation=sceneObservationGeneration]inself.drainReviewBeforeUncover(on:window,scene:scene,generation:generation)"))
        XCTAssertTrue(scenes.contains("shared.enterForeground(on:window){[generation=sceneObservationGeneration]inself.drainReviewBeforeUncover(on:window,scene:scene,generation:generation)"))
        let route = try section(scenes, "funcdrainReviewBeforeUncover(", "funcsceneDidBecomeActive(")
        XCTAssertTrue(route.contains("self.window===window,observedScene===scene,window.windowScene===scene,isCurrentSceneObservation(generation),letconnection=sceneConnection"))
        XCTAssertTrue(route.contains("chrome.currentPage==.meelse{return}chrome.profileVC?.drainReviewBeforeUncover(on:window,connection:connection)"))
        XCTAssertFalse(route.contains("ensureProfileVC"))
        let page = try section(profileSource, "funcisCurrentReview(", "funcdrainReviewBeforeUncover(")
        XCTAssertTrue(page.contains("chrome.currentPage==.me,chrome.profileVC===self,parent===chrome"))
        XCTAssertTrue(page.contains("chrome.presentedViewController==nil,presentedViewController==nil,reviewDaySheet==nil"))
        XCTAssertTrue(page.contains("chrome.splitDetailVC==nil,chrome.splitComposerVC==nil"))
        XCTAssertTrue(page.contains("yearReviewPageActive,isOwnProfile,viewIfLoaded?.window===window,!view.isHidden"))
        XCTAssertTrue(resign.contains("ifhadSheet{reviewInactiveSource=nil}"))
        XCTAssertTrue(gate.contains("BearyAppLockScene.hasInstalledShield(on:window),isCurrentReview(on:window)"))
        XCTAssertTrue(inactive.contains("reviewDeferredShield=nilguardcanDeferReviewLayoutelse{refreshFooter()return}"))
        XCTAssertTrue(inactive.contains("reviewDeferredShield=window?.subviews.lastreviewDeferredConnection=(window?.windowScene?.delegateas?SceneDelegate)?.reviewConnection"))
        XCTAssertTrue(profileSource.contains("funcretireReviewProjection(){statsSnapshotWrite?.cancel()reviewInactiveSource=nilreviewDeferredShield=nil"))
        let drain = try section(profileSource, "funcdrainReviewBeforeUncover(", "varcanDeferReviewLayout:Bool")
        XCTAssertTrue(drain.contains("guardreviewForegroundLayoutDeferred,!reviewActivationHandled,reviewDeferredConnection==connection"))
        XCTAssertTrue(drain.contains("letshield=reviewDeferredShield,window.subviews.last===shield,BearyAppLockScene.hasInstalledShield(on:window)"))
        XCTAssertTrue(drain.contains("letsource=reviewInactiveSource,source===photoSourceelse{return}guardphotoSourceIsCurrentelse{withdrawProfilePhotos()return}"))
        XCTAssertTrue(drain.contains("guardisCurrentReview(on:window),reviewWeek==nil,reviewMoment.isHiddenelse{return}"))
        XCTAssertTrue(drain.contains("reviewDeferredShield=nilreviewForegroundLayoutDeferred=falseletphotos=cachedPhotosFooterView.flatMap"))
        XCTAssertTrue(drain.contains("layoutModuleLayer(photosView:photos,footerWidth:moduleScrollView.bounds.width,withdrawalOnly:true)moduleContentView.layoutIfNeeded()"))
        XCTAssertFalse(drain.contains("refreshFooter("))
        XCTAssertFalse(drain.contains("reconcileReviewLeaves("))
        XCTAssertFalse(drain.contains("refreshReviewWeek("))
        XCTAssertFalse(drain.contains("reviewDidBecomeActive("))
        XCTAssertFalse(drain.contains("makePhotosFooterView("))
        XCTAssertFalse(drain.contains("requestExposure("))
        let geometry = try compact("BearyProfileViewControllerLayout")
        XCTAssertTrue(geometry.contains("if!withdrawalOnly,child.superview!==moduleContentView"))
        XCTAssertTrue(geometry.contains("if!withdrawalOnly,!reviewMoment.isHidden"))
        let peopleBlock = try section(geometry, "if!withdrawalOnly{", "//地图行无带地点")
        XCTAssertTrue(peopleBlock.contains("BearyPeopleModule.make("))
        XCTAssertTrue(peopleBlock.contains("retain(peopleView)totalHeight=peopleView.frame.maxY}}"))
        XCTAssertTrue(geometry.contains("!withdrawalOnly||modulesContainer.superview===moduleContentView"))
        XCTAssertTrue(geometry.contains("!withdrawalOnly||mapEntryRow.superview===moduleContentView"))
        // An initially hidden module cannot launch its own scanner. The visible
        // Review page must start the same authorized scan without requiring a module.
        XCTAssertTrue(profileSource.contains("@objcfuncstartPeopleRecognitionIfNeeded(){guardyearReviewPageActive,isOwnProfile,isViewLoaded,!view.isHidden,view.window!=nil,UIApplication.shared.applicationState==.activeelse{return}"))
        XCTAssertTrue(profileSource.contains("guardproof.sourceVerified,peopleRecognitionScanScope!=proof.scopeelse{return}"))
        XCTAssertTrue(profileSource.contains("overridefuncviewWillAppear(_animated:Bool){super.viewWillAppear(animated)yearReviewPageActive=truerefreshRandomPersonMemory()startPeopleRecognitionIfNeeded()"))
        // First appearance still starts scanning as before; the new memory
        // projection is independently refreshed once the view is attached.
        XCTAssertTrue(profileSource.contains("overridefuncviewDidAppear(_animated:Bool){super.viewDidAppear(animated)refreshRandomPersonMemory()startPeopleRecognitionIfNeeded()}"))
        XCTAssertTrue(profileSource.contains("overridefuncviewDidDisappear(_animated:Bool){super.viewDidDisappear(animated)yearReviewPageActive=falseclearRandomPersonMemory()resetPeopleRecognitionVisit()"))
        XCTAssertFalse(profileSource.contains("cachedPeopleModuleView!=nil"))
    }
}

final class BearyPeoplePublicationFenceTests: XCTestCase {
    func testInflightAndFailedMarkerPublicationRevokeOldProof() {
        let fence = BearyPeoplePublicationFence()
        let original = fence.current()
        XCTAssertNotNil(original)
        // Simulates primary write where revision.marker never advances.
        XCTAssertThrowsError(try fence.withPublication {
            XCTAssertNil(fence.current())
            throw CocoaError(.fileWriteUnknown)
        })
        XCTAssertNotNil(fence.current())
        XCTAssertNotEqual(fence.current(), original)
    }

    func testNestedTrashMergeAndClearRevokeWithoutSyncSequenceChange() {
        let fence = BearyPeoplePublicationFence()
        let initial = fence.current()
        let fakeSyncSequence = 3
        fence.withPublication {
            XCTAssertNil(fence.current())
            // Simulates noteWrite:false and overlapping purge. Privacy
            // authority is independent of the sync CAS sequence.
            fence.withPublication {
                XCTAssertNil(fence.current())
                XCTAssertEqual(fakeSyncSequence, 3)
            }
            XCTAssertNil(fence.current())
        }
        XCTAssertNotNil(fence.current())
        XCTAssertNotEqual(fence.current(), initial)
        XCTAssertEqual(fakeSyncSequence, 3)
    }
}

final class BearyEditCheckpointTagIdentityTests: XCTestCase {
    func testLegacyMissingAndExplicitEmptyTagsAreDifferent() throws {
        XCTAssertFalse(BearyEditCheckpointTagIdentity.differs(nil, original: ["original"]))
        XCTAssertFalse(BearyEditCheckpointTagIdentity.differs(["original"], original: ["original"]))
        XCTAssertTrue(BearyEditCheckpointTagIdentity.differs([], original: ["original"]))
        XCTAssertTrue(BearyEditCheckpointTagIdentity.differs(["new"], original: ["original"]))
        var checkpoint = BearyDraftStore.BearyEditCheckpoint(
            entryId: "synthetic", accountId: -1, content: "text", title: nil, weather: nil,
            temperature: nil, locationName: nil, locationDistrict: nil, locationLatitude: nil,
            locationLongitude: nil, images: [], updatedAt: 1)
        let legacy = try JSONDecoder().decode(BearyDraftStore.BearyEditCheckpoint.self,
            from: JSONEncoder().encode(checkpoint))
        XCTAssertNil(legacy.tags)
        checkpoint.tags = []
        let removed = try JSONDecoder().decode(BearyDraftStore.BearyEditCheckpoint.self,
            from: JSONEncoder().encode(checkpoint))
        XCTAssertEqual(removed.tags, [])
        XCTAssertTrue(BearyEditCheckpointTagIdentity.differs(removed.tags, original: ["original"]))
    }
}


final class BearySettingsIconChangeTests: XCTestCase {
    @MainActor func testReceiptRequiresActualTargetAndRunsOnce() {
        let gate = BearySettingsIconChange()
        var current: String? = "old"
        var reply: ((Error?) -> Void)?
        let done = expectation(description: "verified reply")
        done.assertForOverFulfill = true
        XCTAssertTrue(gate.start(target: "new", current: { current }, canChange: true,
            request: { _, callback in reply = callback }) { outcome in
                XCTAssertEqual(outcome, .changed)
                XCTAssertFalse(gate.isPending)
                done.fulfill()
            })
        XCTAssertTrue(gate.isPending)
        XCTAssertFalse(gate.start(target: nil, current: { current }, canChange: true,
            request: { _, _ in XCTFail("parallel request") }, completion: { _ in XCTFail("parallel completion") }))
        current = "new"
        reply?(nil)
        reply?(nil)
        wait(for: [done], timeout: 1)
    }

    @MainActor func testErrorAndTargetMismatchCannotReportSuccess() {
        let error = NSError(domain: "fixture", code: 1)
        for failure in [error, nil] as [NSError?] {
            let gate = BearySettingsIconChange()
            let done = expectation(description: "failed reply")
            // An error cannot count as success even if another operation
            // happened to set the same icon; nil error also needs verification.
            var current = "old"
            XCTAssertTrue(gate.start(target: "new", current: { current }, canChange: true,
                request: { _, reply in
                    if failure != nil { current = "new" }
                    reply(failure)
                }) { outcome in
                    XCTAssertEqual(outcome, .failed)
                    XCTAssertFalse(gate.isPending)
                    done.fulfill()
                })
            wait(for: [done], timeout: 1)
        }
    }

    @MainActor func testOldDuplicateCannotFinishNewRequest() {
        let gate = BearySettingsIconChange()
        var current: String? = "old"
        var oldReply: ((Error?) -> Void)?
        var newReply: ((Error?) -> Void)?
        let first = expectation(description: "first receipt")
        let second = expectation(description: "second receipt")
        XCTAssertTrue(gate.start(target: "first", current: { current }, canChange: true,
            request: { _, reply in oldReply = reply }) { outcome in
                XCTAssertEqual(outcome, .changed)
                XCTAssertTrue(gate.start(target: "second", current: { current }, canChange: true,
                    request: { _, reply in newReply = reply }) { result in
                        XCTAssertEqual(result, .changed)
                        second.fulfill()
                    })
                first.fulfill()
            })
        current = "first"
        oldReply?(nil)
        wait(for: [first], timeout: 1)
        XCTAssertTrue(gate.isPending)
        current = "second"
        oldReply?(nil)
        newReply?(nil)
        wait(for: [second], timeout: 1)
        XCTAssertFalse(gate.isPending)
    }

    @MainActor func testDefaultNoOpAndUnsupportedChangeNeedNoSystemRequest() {
        let gate = BearySettingsIconChange()
        XCTAssertTrue(gate.start(target: nil, current: { nil }, canChange: false,
            request: { _, _ in XCTFail("no-op requested system") }) { outcome in
                XCTAssertEqual(outcome, .unchanged)
            })
        XCTAssertTrue(gate.start(target: nil, current: { "custom" }, canChange: false,
            request: { _, _ in XCTFail("unsupported requested system") }) { outcome in
                XCTAssertEqual(outcome, .failed)
            })
        XCTAssertFalse(gate.isPending)
    }
}


final class BearyImageReorderTransactionTests: XCTestCase {
    private let scope = BearyImageReorderScope(documentGeneration: 1,
        ownerAccountId: 101, currentAccountId: 101, authEpoch: 5)

    func testPreviewDoesNotMutateCanonicalOrderAndCancelNeverCommits() {
        let canonical = ["a", "b", "c"]
        var transaction = BearyImageReorderTransaction(original: canonical, scope: scope)
        XCTAssertTrue(transaction.move("a", to: 2))
        XCTAssertEqual(transaction.preview, ["b", "c", "a"])
        XCTAssertEqual(canonical, ["a", "b", "c"])
        XCTAssertNil(transaction.committedOrder(current: canonical, scope: scope, ended: false))
        XCTAssertEqual(transaction.committedOrder(current: canonical, scope: scope, ended: true), ["b", "c", "a"])
    }

    /// No cached or unresolved user may inherit the physical guest bucket.
    func testAccessibleReorderRequiresRealOwnerNotDeviceBucket() {
        func owner(_ id: Int?, guest: Bool, resolved: Bool, unknown: Bool = false,
                   expired: Bool = false) -> Int? {
            BearyImageReorderAdmission.accessibleOwner(currentUserId: id, confirmedLocalGuest: guest,
                identityResolved: resolved, authUnknown: unknown, cloudSessionExpired: expired,
                localAccountId: -1)
        }
        // An unresolved or cached nil user is not a confirmed local guest.
        XCTAssertNil(owner(nil, guest: false, resolved: false))
        XCTAssertNil(owner(nil, guest: false, resolved: true))
        XCTAssertEqual(owner(nil, guest: true, resolved: false), -1)
        XCTAssertNil(owner(nil, guest: true, resolved: false, unknown: true))
        XCTAssertNil(owner(101, guest: false, resolved: false))
        XCTAssertNil(owner(101, guest: false, resolved: true, unknown: true))
        XCTAssertNil(owner(101, guest: false, resolved: true, expired: true))
        XCTAssertNil(owner(101, guest: true, resolved: true))
        XCTAssertEqual(owner(101, guest: false, resolved: true), 101)
        XCTAssertNil(owner(-1, guest: false, resolved: true))
    }

    /// Rotor actions are adjacent logical moves on the same immutable
    /// drag transaction; no movement at a boundary or stale scope/order.
    func testAccessibleAdjacentMovesUseTheExistingCommitAuthority() {
        let canonical = ["a", "b", "c"]
        var first = BearyImageReorderTransaction(original: canonical, scope: scope)
        XCTAssertFalse(first.moveAdjacent("a", direction: .earlier))
        XCTAssertFalse(first.moveAdjacent("c", direction: .later))
        XCTAssertFalse(first.moveAdjacent("missing", direction: .later))
        XCTAssertNil(first.committedOrder(current: canonical, scope: scope, ended: true))
        XCTAssertTrue(first.moveAdjacent("b", direction: .earlier))
        XCTAssertEqual(first.committedOrder(current: canonical, scope: scope, ended: true), ["b", "a", "c"])
        XCTAssertEqual(canonical, ["a", "b", "c"])
        XCTAssertNil(first.committedOrder(current: ["a", "c"], scope: scope, ended: true))
        XCTAssertNil(first.committedOrder(current: ["c", "b", "a"], scope: scope, ended: true))
        XCTAssertNil(first.committedOrder(current: canonical,
            scope: .init(documentGeneration: 1, ownerAccountId: 101, currentAccountId: 101, authEpoch: 6), ended: true))
        XCTAssertNil(first.committedOrder(current: canonical, scope: scope, ended: false))
        var second = BearyImageReorderTransaction(original: ["b", "a", "c"], scope: scope)
        XCTAssertTrue(second.moveAdjacent("b", direction: .later))
        XCTAssertEqual(second.committedOrder(current: ["b", "a", "c"], scope: scope, ended: true), canonical)
        var single = BearyImageReorderTransaction(original: ["a"], scope: scope)
        for direction in BearyImageReorderDirection.allCases {
            XCTAssertFalse(single.moveAdjacent("a", direction: direction))
        }
        var guest = BearyImageReorderTransaction(original: canonical,
            scope: .init(documentGeneration: 1, ownerAccountId: -1, currentAccountId: -1, authEpoch: 5))
        XCTAssertTrue(guest.moveAdjacent("a", direction: .later))
        XCTAssertEqual(guest.committedOrder(current: canonical, scope: guest.scope, ended: true), ["b", "a", "c"])
        XCTAssertNil(guest.committedOrder(current: canonical, scope: scope, ended: true))
    }

    func testCloseConfirmationAndAllFreezeReasonsRejectLateEnd() {
        let canonical = [1, 2, 3]
        var transaction = BearyImageReorderTransaction(original: canonical, scope: scope)
        XCTAssertTrue(transaction.move(1, to: 2))
        for flags in [[true, false, false, false, false], [false, true, false, false, false],
                      [false, false, true, false, false], [false, false, false, true, false],
                      [false, false, false, false, true]] {
            let admitted = BearyImageReorderAdmission.allows(isClosing: flags[0], isPublishing: flags[1],
                isDraftExitSaving: flags[2], editOriginFrozen: flags[3], originMismatch: flags[4])
            XCTAssertFalse(admitted)
            XCTAssertNil(transaction.committedOrder(current: canonical, scope: scope, ended: admitted))
        }
        XCTAssertTrue(BearyImageReorderAdmission.allows(isClosing: false, isPublishing: false,
            isDraftExitSaving: false, editOriginFrozen: false, originMismatch: false))
    }

    func testNoOpAndRestoredPositionDoNotWrite() {
        let canonical = [1, 2, 3]
        var transaction = BearyImageReorderTransaction(original: canonical, scope: scope)
        XCTAssertFalse(transaction.move(1, to: 0))
        XCTAssertFalse(transaction.move(4, to: 1))
        XCTAssertFalse(transaction.move(1, to: 3))
        XCTAssertNil(transaction.committedOrder(current: canonical, scope: scope, ended: true))
        XCTAssertTrue(transaction.move(1, to: 2))
        XCTAssertTrue(transaction.move(1, to: 0))
        XCTAssertNil(transaction.committedOrder(current: canonical, scope: scope, ended: true))
    }

    func testMembershipOrDocumentAuthorityChangeCannotRestoreOrCommitOldOrder() {
        let canonical = ["a", "b", "c"]
        var transaction = BearyImageReorderTransaction(original: canonical, scope: scope)
        XCTAssertTrue(transaction.move("a", to: 1))
        for current in [["b", "c"], ["a", "b", "c", "d"], ["c", "b", "a"], ["x", "y", "z"]] {
            XCTAssertNil(transaction.committedOrder(current: current, scope: scope, ended: true))
        }
        let changed = [BearyImageReorderScope(documentGeneration: 2, ownerAccountId: 101, currentAccountId: 101, authEpoch: 5),
            BearyImageReorderScope(documentGeneration: 1, ownerAccountId: 202, currentAccountId: 101, authEpoch: 5),
            BearyImageReorderScope(documentGeneration: 1, ownerAccountId: 101, currentAccountId: 202, authEpoch: 5),
            BearyImageReorderScope(documentGeneration: 1, ownerAccountId: 101, currentAccountId: 101, authEpoch: 6)]
        for now in changed {
            XCTAssertNil(transaction.committedOrder(current: canonical, scope: now, ended: true))
        }
    }
}

final class BearyEditVideoCheckpointTests: XCTestCase {
    func testOriginalAndExplicitRemovalRemainDistinct() {
        let old = BearyDraftVideoItem(serverKey: "original", state: .uploaded)
        XCTAssertEqual(BearyEditVideoIntent.classify(old, removed: nil, originalKey: "original"), .unchanged)
        XCTAssertEqual(BearyEditVideoIntent.classify(nil, removed: nil, originalKey: "original"), .unchanged)
        XCTAssertEqual(BearyEditVideoIntent.classify(nil, removed: true, originalKey: "original"), .removed)
    }

    func testUnresolvedReplacementCannotEraseOriginal() {
        let missingPoster = BearyDraftVideoItem(serverKey: "replacement", duration: 8, state: .failed)
        let missingDuration = BearyDraftVideoItem(serverKey: "replacement", posterKey: "poster", state: .failed)
        let fullReplacement = BearyDraftVideoItem(serverKey: "replacement", posterKey: "poster", duration: 0, state: .uploaded)
        XCTAssertEqual(BearyEditVideoIntent.classify(missingPoster, removed: false, originalKey: "original"), .unresolved)
        XCTAssertEqual(BearyEditVideoIntent.classify(missingDuration, removed: false, originalKey: "original"), .unresolved)
        XCTAssertEqual(BearyEditVideoIntent.classify(fullReplacement, removed: false, originalKey: "original"), .replacement)
    }

    func testCrashRecoveryCheckpointKeepsReferencesUntilReplacementCommitted() throws {
        var checkpoint = BearyDraftStore.BearyEditCheckpoint(
            entryId: "synthetic", accountId: -1, content: "", title: nil, weather: nil,
            temperature: nil, locationName: nil, locationDistrict: nil, locationLatitude: nil,
            locationLongitude: nil, images: [], updatedAt: 1)
        checkpoint.video = BearyDraftVideoItem(localFile: "old.mp4", posterFile: "old.jpg", duration: 12, state: .pending)
        let beforeBytes = try JSONEncoder().encode(checkpoint)
        checkpoint.video = BearyDraftVideoItem(localFile: "new.mp4", posterFile: "new.jpg", duration: 10, state: .pending)
        let before = try JSONDecoder().decode(BearyDraftStore.BearyEditCheckpoint.self, from: beforeBytes)
        XCTAssertEqual(before.referencedVideoFiles, Set(["old.mp4", "old.jpg"]))
        XCTAssertFalse(before.isEmptyText)
        let after = try JSONDecoder().decode(BearyDraftStore.BearyEditCheckpoint.self, from: JSONEncoder().encode(checkpoint))
        XCTAssertEqual(after.referencedVideoFiles, Set(["new.mp4", "new.jpg"]))
        checkpoint.video = nil
        checkpoint.videoRemoved = true
        XCTAssertFalse(checkpoint.isEmptyText)
    }

    func testCompressionCommitGateRejectsStaleOrIncompleteResults() {
        final class Fixture {}
        let old = Fixture()
        let new = Fixture()
        let oldID = ObjectIdentifier(old)
        let newID = ObjectIdentifier(new)
        func allowed(_ generation: Int, _ identity: ObjectIdentifier?, _ bytes: Bool, _ poster: Bool) -> Bool {
            BearyVideoReplacementGate.canInstall(expectedGeneration: 4, currentGeneration: generation,
                expectedItem: oldID, currentItem: identity, hasDurableVideo: bytes, hasPoster: poster)
        }
        XCTAssertTrue(allowed(4, oldID, true, true))
        XCTAssertFalse(allowed(5, oldID, true, true))
        XCTAssertFalse(allowed(4, newID, true, true))
        XCTAssertFalse(allowed(4, nil, true, true))
        XCTAssertFalse(allowed(4, oldID, false, true))
        XCTAssertFalse(allowed(4, oldID, true, false))
    }
}

final class BearyVideoPhysicalInventoryTests: XCTestCase {
    func testLoggedInSweepKeepsDurableSharedCheckpointVideoAndPoster() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let media = root.appendingPathComponent("beary_draft_images_-1")
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let old = Date(timeIntervalSinceNow: -120)
        for name in ["clip.mp4", "clip_poster.jpg", "orphan.mp4"] {
            let url = media.appendingPathComponent(name)
            try Data([1, 2, 3]).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
        }
        var checkpoint = BearyDraftStore.BearyEditCheckpoint(
            entryId: "fixture", accountId: 24680, content: "", title: nil, weather: nil,
            temperature: nil, locationName: nil, locationDistrict: nil, locationLatitude: nil,
            locationLongitude: nil, images: [], updatedAt: 1)
        checkpoint.video = BearyDraftVideoItem(localFile: "clip.mp4", posterFile: "clip_poster.jpg", duration: 4)
        let file = root.appendingPathComponent("beary_edit_checkpoint_-1_fixture.json")
        XCTAssertTrue(BearyDraftStore.writeEditCheckpoint(checkpoint, to: file))
        let refs = try XCTUnwrap(BearyDraftStore.strictPhysicalReferences(in: root, drafts: [], forLogicalAccountId: 13579))
        XCTAssertEqual(refs, Set(["clip.mp4", "clip_poster.jpg"]))
        XCTAssertEqual(BearyDraftImageStore.sweepCandidates(in: media, keeping: refs), ["orphan.mp4"])
        let encoded = try Data(contentsOf: file)
        var future = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        future["schemaVersion"] = BearyStoreSchema.currentVersion + 1
        try JSONSerialization.data(withJSONObject: future).write(to: file)
        XCTAssertNil(BearyDraftStore.strictPhysicalReferences(in: root, drafts: [], forLogicalAccountId: 13579))
        try encoded.write(to: file)
        let legacy = root.appendingPathComponent("beary_draft_v3_24680.json")
        try JSONSerialization.data(withJSONObject: ["schemaVersion": BearyStoreSchema.currentVersion + 1,
            "items": []]).write(to: legacy)
        XCTAssertNil(BearyDraftStore.strictPhysicalReferences(in: root, drafts: [], forLogicalAccountId: 13579))
        try FileManager.default.removeItem(at: legacy)
        try Data([0]).write(to: root.appendingPathComponent("beary_edit_checkpoint_-1_fixture.json.corrupt-1.bak"))
        XCTAssertNil(BearyDraftStore.strictPhysicalReferences(in: root, drafts: [], forLogicalAccountId: 13579))
    }

    func testVideoPickScopeRejectsAnotherDocumentOrAccountEpoch() {
        let original = BearyVideoPickScope(generation: 5, documentGeneration: 1,
            ownerAccountId: 101, currentAccountId: 101, authEpoch: 8)
        XCTAssertEqual(original, BearyVideoPickScope(generation: 5, documentGeneration: 1,
            ownerAccountId: 101, currentAccountId: 101, authEpoch: 8))
        XCTAssertNotEqual(original, BearyVideoPickScope(generation: 5, documentGeneration: 2,
            ownerAccountId: 101, currentAccountId: 101, authEpoch: 8))
        XCTAssertNotEqual(original, BearyVideoPickScope(generation: 5, documentGeneration: 1,
            ownerAccountId: 101, currentAccountId: 101, authEpoch: 9))
        XCTAssertNotEqual(original, BearyVideoPickScope(generation: 5, documentGeneration: 1,
            ownerAccountId: 101, currentAccountId: 202, authEpoch: 8))
    }
}

final class BearyAlbumPickerCapacityTests: XCTestCase {
    private func capacity(_ count: Int, hasVideo: Bool = false) -> BearyAlbumPickerCapacity {
        BearyAlbumPickerCapacity(imageCount: count, maxImages: 9, hasVideo: hasVideo)
    }

    func testFullAndLegacyOverfullRowsOnlyAllowOneVideoOrNoPicker() throws {
        for count in [9, 10, 11, 30, Int.max] {
            var budget = capacity(count)
            let selection = try XCTUnwrap(budget.selection)
            XCTAssertEqual(budget.imageSlots, 0)
            XCTAssertEqual(selection.filter, .videos)
            XCTAssertEqual(selection.limit, 1)
            XCTAssertFalse(budget.takeImage(current: capacity(0)))
            XCTAssertTrue(budget.takeVideo(current: capacity(count)))
            XCTAssertFalse(budget.takeVideo(current: capacity(count)))
            XCTAssertNil(capacity(count, hasVideo: true).selection)
        }
    }

    func testPhotosAndLivePhotosShareSlotsAndCannotBorrowTheVideoSlot() throws {
        for count in 0..<9 {
            var budget = capacity(count)
            let selection = try XCTUnwrap(budget.selection)
            XCTAssertEqual(selection.filter, .mixed)
            XCTAssertEqual(selection.limit, 9 - count + 1)
            for currentCount in count..<9 {
                XCTAssertTrue(budget.takeImage(current: capacity(currentCount)))
            }
            XCTAssertFalse(budget.takeImage(current: capacity(0)))
            XCTAssertTrue(budget.takeVideo(current: capacity(9)))
            XCTAssertFalse(budget.takeVideo(current: capacity(9)))

            var photos = capacity(count, hasVideo: true)
            let imagesOnly = try XCTUnwrap(photos.selection)
            XCTAssertEqual(imagesOnly.filter, .photos)
            XCTAssertEqual(imagesOnly.limit, 9 - count)
            XCTAssertFalse(photos.takeVideo(current: capacity(0)))
            XCTAssertTrue(photos.takeImage(current: capacity(count, hasVideo: true)))
        }
    }

    func testReturningResultsRespectNewPlaceholdersAndConcurrentVideo() {
        var budget = capacity(4)
        XCTAssertTrue(budget.takeImage(current: capacity(8)))
        XCTAssertFalse(budget.takeImage(current: capacity(9)))
        XCTAssertFalse(budget.takeVideo(current: capacity(9, hasVideo: true)))
        var videoFirst = capacity(8)
        XCTAssertTrue(videoFirst.takeVideo(current: capacity(8)))
        XCTAssertFalse(videoFirst.takeVideo(current: capacity(8)))
        XCTAssertTrue(videoFirst.takeImage(current: capacity(8)))
    }

    func testCapacityFollowsOnlyTheBoundControllerAndExpiresOnCancelOrTake() throws {
        let first = NSObject(), second = NSObject()
        let a = ObjectIdentifier(first), b = ObjectIdentifier(second)
        let scope = BearyVideoPickerPresentation(documentGeneration: 1, ownerAccountId: 73,
            currentAccountId: 73, authEpoch: 4)
        var binding = BearyVideoPickerBinding()
        binding.bind(controller: a, scope: scope, albumCapacity: capacity(10))
        XCTAssertNil(binding.albumCapacity(for: b))
        XCTAssertNil(binding.take(controller: b))
        XCTAssertEqual(binding.albumCapacity(for: a), capacity(10))
        XCTAssertEqual(binding.take(controller: a), scope)
        XCTAssertNil(binding.albumCapacity(for: a))

        binding.bind(controller: a, scope: scope, albumCapacity: capacity(10))
        binding.bind(controller: b, scope: scope, albumCapacity: capacity(8, hasVideo: true))
        XCTAssertNil(binding.albumCapacity(for: a))
        XCTAssertNil(binding.take(controller: a))
        let returned = try XCTUnwrap(binding.albumCapacity(for: b))
        XCTAssertEqual(returned, capacity(8, hasVideo: true))
        XCTAssertEqual(binding.take(controller: b), scope)
        XCTAssertNil(binding.albumCapacity(for: b))
        XCTAssertNil(binding.take(controller: b))
        binding.bind(controller: a, scope: scope)
        XCTAssertNil(binding.albumCapacity(for: a))
    }
}

final class BearyVideoPickerBindingTests: XCTestCase {
    func testControllerSpecificSingleUseBindingPreservesOriginalScope() {
        final class Fixture {}
        let first = Fixture()
        let second = Fixture()
        let original = BearyVideoPickerPresentation(documentGeneration: 1,
            ownerAccountId: 101, currentAccountId: 101, authEpoch: 5)
        let newDocument = BearyVideoPickerPresentation(documentGeneration: 2,
            ownerAccountId: 101, currentAccountId: 101, authEpoch: 7)
        var binding = BearyVideoPickerBinding()
        binding.bind(controller: ObjectIdentifier(first), scope: original)
        XCTAssertNil(binding.take(controller: ObjectIdentifier(second)))
        XCTAssertEqual(binding.take(controller: ObjectIdentifier(first)), original)
        XCTAssertNil(binding.take(controller: ObjectIdentifier(first)))
        binding.bind(controller: ObjectIdentifier(second), scope: newDocument)
        XCTAssertNil(binding.take(controller: ObjectIdentifier(first)))
        XCTAssertEqual(binding.take(controller: ObjectIdentifier(second)), newDocument)
        XCTAssertNotEqual(original, newDocument)
    }
    func testPhotoAndCancelDoNotSupersedeAcceptedVideoOperation() throws {
        final class Fixture {}
        let first = Fixture()
        let second = Fixture()
        let presentation = BearyVideoPickerPresentation(documentGeneration: 1,
            ownerAccountId: 101, currentAccountId: 101, authEpoch: 5)
        var activeGeneration = 4
        var binding = BearyVideoPickerBinding()
        binding.bind(controller: ObjectIdentifier(first), scope: presentation)
        let presentedA = try XCTUnwrap(binding.take(controller: ObjectIdentifier(first)))
        let acceptedA = try XCTUnwrap(presentedA.acceptVideo(current: presentation, activeGeneration: &activeGeneration))
        XCTAssertEqual(activeGeneration, 5)
        // Cancel: only consume the picker binding.
        binding.bind(controller: ObjectIdentifier(second), scope: presentation)
        XCTAssertEqual(binding.take(controller: ObjectIdentifier(second)), presentation)
        XCTAssertEqual(acceptedA, presentation.operation(generation: activeGeneration))
        // Photo-only selection: consume, but never allocate a video operation.
        binding.bind(controller: ObjectIdentifier(second), scope: presentation)
        XCTAssertEqual(binding.take(controller: ObjectIdentifier(second)), presentation)
        XCTAssertEqual(acceptedA, presentation.operation(generation: activeGeneration))
        // The next actual video selection is the only superseding operation.
        binding.bind(controller: ObjectIdentifier(second), scope: presentation)
        let presentedB = try XCTUnwrap(binding.take(controller: ObjectIdentifier(second)))
        let acceptedB = try XCTUnwrap(presentedB.acceptVideo(current: presentation, activeGeneration: &activeGeneration))
        XCTAssertEqual(activeGeneration, 6)
        XCTAssertNotEqual(acceptedA, acceptedB)
        let newEpoch = BearyVideoPickerPresentation(documentGeneration: 1,
            ownerAccountId: 101, currentAccountId: 101, authEpoch: 6)
        let newDocument = BearyVideoPickerPresentation(documentGeneration: 2,
            ownerAccountId: 101, currentAccountId: 101, authEpoch: 5)
        XCTAssertNil(presentation.acceptVideo(current: newEpoch, activeGeneration: &activeGeneration))
        XCTAssertNil(presentation.acceptVideo(current: newDocument, activeGeneration: &activeGeneration))
        XCTAssertEqual(activeGeneration, 6)
    }

}


final class BearyDraftVideoLiveLeaseTests: XCTestCase {
    func testOldMtimeAndLongDelayCannotSweepInflightPair() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let video = "clip.mov", poster = "clip_poster.jpg"
        let names = Set([video, poster])
        let registry = BearyDraftMediaLeaseRegistry()
        var lease: BearyDraftMediaLeaseRegistry.Lease? = registry.acquire(names)
        let source = root.appendingPathComponent("source.mov")
        try Data([1, 2, 3]).write(to: source)
        let old = Date(timeIntervalSinceNow: -3600)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: source.path)
        let target = root.appendingPathComponent(video)
        try FileManager.copyItemReplacing(at: source, to: target)
        // Simulate a preserved source mtime independent of platform copy semantics.
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: target.path)
        let posterURL = root.appendingPathComponent(poster)
        try Data([4, 5, 6]).write(to: posterURL)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: posterURL.path)
        XCTAssertEqual(Set(BearyDraftImageStore.sweepCandidates(in: root, keeping: [])), names.union(["source.mov"]))
        XCTAssertEqual(BearyDraftImageStore.sweepCandidates(in: root, keeping: registry.referencedNames), ["source.mov"])
        XCTAssertNotNil(lease)
        XCTAssertFalse(registry.withUnleasedFiles([video]) { XCTFail("live video deletion") })
        // A queued write retains the same owner after the editor drops its item.
        var queuedWriteLease = lease
        lease = nil
        XCTAssertNotNil(queuedWriteLease)
        XCTAssertFalse(registry.withUnleasedFiles(names) { XCTFail("queued snapshot deletion") })
        // Once a durable checkpoint exists, release the in-memory owner.
        queuedWriteLease = nil
        XCTAssertTrue(registry.referencedNames.isEmpty)
        var checkpoint = BearyDraftStore.BearyEditCheckpoint(entryId: "fixture", accountId: -1,
            content: "", title: nil, weather: nil, temperature: nil, locationName: nil,
            locationDistrict: nil, locationLatitude: nil, locationLongitude: nil, images: [], updatedAt: 1)
        checkpoint.video = BearyDraftVideoItem(localFile: video, posterFile: poster, duration: 4)
        XCTAssertEqual(BearyDraftImageStore.sweepCandidates(in: root, keeping: checkpoint.referencedVideoFiles), ["source.mov"])
        // Explicitly removed and no longer owned: normal orphan collection resumes.
        checkpoint.video = nil
        checkpoint.videoRemoved = true
        XCTAssertEqual(Set(BearyDraftImageStore.sweepCandidates(in: root, keeping: checkpoint.referencedVideoFiles)), names.union(["source.mov"]))
        XCTAssertTrue(registry.withUnleasedFiles(names) {})
    }

    func testLateAndOverlappingOwnersRecheckedAgainstStaleInventory() {
        let registry = BearyDraftMediaLeaseRegistry()
        XCTAssertTrue(registry.referencedNames.isEmpty)
        var first: BearyDraftMediaLeaseRegistry.Lease? = registry.acquire(["clip.mov", "poster.jpg"])
        var second: BearyDraftMediaLeaseRegistry.Lease? = registry.acquire(["clip.mov"])
        XCTAssertNotNil(first)
        XCTAssertNotNil(second)
        XCTAssertFalse(registry.withUnleasedFiles(["poster.jpg"]) { XCTFail("stale inventory") })
        first = nil
        XCTAssertFalse(registry.withUnleasedFiles(["clip.mov"]) { XCTFail("second owner lost") })
        XCTAssertTrue(registry.withUnleasedFiles(["poster.jpg"]) {})
        second = nil
        XCTAssertTrue(registry.withUnleasedFiles(["clip.mov"]) {})
    }

    func testMissingPosterOrDurationKeepsFailedRowAndOriginalFileReference() {
        let video = BearyDraftVideoItem(localFile: "clip.mov", posterFile: "poster.jpg", duration: 4)
        XCTAssertTrue(BearyDraftVideoRecovery.needsFailedRow(video, hasLocalVideo: true, hasLocalPoster: false))
        XCTAssertTrue(BearyDraftVideoRecovery.needsFailedRow(video, hasLocalVideo: false, hasLocalPoster: true))
        XCTAssertFalse(BearyDraftVideoRecovery.needsFailedRow(video, hasLocalVideo: true, hasLocalPoster: true))
        let unknown = BearyDraftVideoItem(localFile: "clip.mov", posterFile: "poster.jpg")
        XCTAssertTrue(BearyDraftVideoRecovery.needsFailedRow(unknown, hasLocalVideo: true, hasLocalPoster: true))
        let existing = BearyDraftVideoItem(serverKey: "original", posterKey: "poster", duration: 4, state: .uploaded)
        XCTAssertFalse(BearyDraftVideoRecovery.needsFailedRow(existing, hasLocalVideo: false, hasLocalPoster: false))
    }

    func testVideoIntentNeverDropsMissingPairOrUnknownDuration() {
        typealias Intent = BearyDraftVideoRecovery.Intent
        let video = "clip.mov", poster = "clip_poster.jpg"
        func intent(_ item: BearyDraftVideoItem?, videoExists: Bool = true,
                    posterExists: Bool = true) -> Intent {
            BearyDraftVideoRecovery.intent(item, hasLocalVideo: videoExists, hasLocalPoster: posterExists)
        }
        XCTAssertEqual(intent(nil), .none) // explicit removal only
        XCTAssertEqual(intent(BearyDraftVideoItem()), .unresolved)
        XCTAssertEqual(intent(BearyDraftVideoItem(posterFile: poster, duration: 4)), .unresolved)
        XCTAssertEqual(intent(BearyDraftVideoItem(localFile: video, duration: 4)), .unresolved)
        XCTAssertEqual(intent(BearyDraftVideoItem(localFile: video, posterFile: poster)), .unresolved)
        let replacement = BearyDraftVideoItem(localFile: video, serverKey: "old", posterKey: "old-poster",
            posterFile: poster, duration: 4)
        XCTAssertEqual(intent(replacement, videoExists: false), .unresolved)
        XCTAssertEqual(intent(replacement, posterExists: false), .unresolved)
        XCTAssertEqual(intent(replacement), .localPair(video: video, poster: poster, duration: 4))
        XCTAssertEqual(intent(BearyDraftVideoItem(serverKey: "old", posterKey: "old-poster",
            duration: 4, state: .uploaded), videoExists: false, posterExists: false),
            .uploadedReference(key: "old", posterKey: "old-poster", duration: 4))
        XCTAssertEqual(intent(BearyDraftVideoItem(serverKey: "old", posterKey: "old-poster",
            state: .uploaded)), .unresolved)
    }

    func testVideoRetryPresentationBindsOriginalRowIdentity() {
        let first = NSObject(), newer = NSObject()
        var generation = 1
        let retry = BearyVideoPickerPresentation(documentGeneration: 8, ownerAccountId: -1,
            currentAccountId: -1, authEpoch: 9, replacementItem: ObjectIdentifier(first))
        let replaced = BearyVideoPickerPresentation(documentGeneration: 8, ownerAccountId: -1,
            currentAccountId: -1, authEpoch: 9, replacementItem: ObjectIdentifier(newer))
        XCTAssertNil(retry.acceptVideo(current: replaced, activeGeneration: &generation))
        XCTAssertEqual(generation, 1)
        XCTAssertEqual(retry.acceptVideo(current: retry, activeGeneration: &generation)?.expectedVideoItem,
                       ObjectIdentifier(first))
        XCTAssertEqual(generation, 2)
    }

    func testVideoPairRejectsPosterMasqueradingAsMovieEvenWithOldMTime() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let video = root.appendingPathComponent("clip.mp4")
        let poster = root.appendingPathComponent("clip_poster.jpg")
        let image = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        }
        let data = try XCTUnwrap(image.jpegData(compressionQuality: 0.8))
        try data.write(to: video)
        try data.write(to: poster)
        let old = Date(timeIntervalSince1970: 1000)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: video.path)
        XCTAssertFalse(BearyDraftImageStore.validVideoPair(videoURL: video, posterURL: poster))
        // Same stale timestamp/name cannot certify different bytes.
        try Data([1, 2, 3, 4]).write(to: video)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: video.path)
        XCTAssertFalse(BearyDraftImageStore.validVideoPair(videoURL: video, posterURL: poster))
        try FileManager.default.removeItem(at: video)
        XCTAssertFalse(BearyDraftImageStore.validVideoPair(videoURL: video, posterURL: poster))
    }

    func testRealSyntheticLocalVideoPairAndMissingPoster() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let video = root.appendingPathComponent("clip.mp4")
        let poster = root.appendingPathComponent("clip_poster.jpg")
        let image = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        }
        let jpeg = try XCTUnwrap(image.jpegData(compressionQuality: 0.8))
        try jpeg.write(to: poster)
        // Fixed local synthetic fixture: two 32x32 RGB planes (red then blue),
        // 30 fps, H.264 constrained baseline, intra-only, no audio or external media.
        // Generated offline with libx264 from exact RGB24 byte planes; do not
        // depend on an available runtime encoder/finishWriting callback on CI.
        let encoded = """
        AAAAIGZ0eXBpc29tAAACAGlzb21pc28yYXZjMW1wNDEAAAMEbW9vdgAAAGxtdmhkAAAAAAAAAAAAAAAAAAAD6AAAAEMAAQAA
        AQAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
        AAAAAgAAAi90cmFrAAAAXHRraGQAAAADAAAAAAAAAAAAAAABAAAAAAAAAEMAAAAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAA
        AAAAAAABAAAAAAAAAAAAAAAAAABAAAAAACAAAAAgAAAAAAAkZWR0cwAAABxlbHN0AAAAAAAAAAEAAABDAAAAAAABAAAAAAGn
        bWRpYQAAACBtZGhkAAAAAAAAAAAAAAAAAAA8AAAABABVxAAAAAAALWhkbHIAAAAAAAAAAHZpZGUAAAAAAAAAAAAAAABWaWRl
        b0hhbmRsZXIAAAABUm1pbmYAAAAUdm1oZAAAAAEAAAAAAAAAAAAAACRkaW5mAAAAHGRyZWYAAAAAAAAAAQAAAAx1cmwgAAAA
        AQAAARJzdGJsAAAApnN0c2QAAAAAAAAAAQAAAJZhdmMxAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAACAAIABIAAAASAAAAAAA
        AAABFUxhdmM2MS4xOS4xMDEgbGlieDI2NAAAAAAAAAAAAAAAGP//AAAALGF2Y0MBQsAK/+EAFGdCwArcloQAAAMABAAAAwDw
        PEieAQAFaM4PLIAAAAAUYnRydAAAAAAAATZQAAAAAAAAABhzdHRzAAAAAAAAAAEAAAACAAACAAAAABxzdHNjAAAAAAAAAAEA
        AAABAAAAAgAAAAEAAAAcc3RzegAAAAAAAAAAAAAAAgAAAnwAAAAaAAAAFHN0Y28AAAAAAAAAAQAAAzQAAABhdWR0YQAAAFlt
        ZXRhAAAAAAAAACFoZGxyAAAAAAAAAABtZGlyYXBwbAAAAAAAAAAAAAAAACxpbHN0AAAAJKl0b28AAAAcZGF0YQAAAAEAAAAA
        TGF2ZjYxLjcuMTAzAAAACGZyZWUAAAKebWRhdAAAAl4GBf//WtxF6b3m2Ui3lizYINkj7u94MjY0IC0gY29yZSAxNjQgcjMx
        MDggMzFlMTlmOSAtIEguMjY0L01QRUctNCBBVkMgY29kZWMgLSBDb3B5bGVmdCAyMDAzLTIwMjMgLSBodHRwOi8vd3d3LnZp
        ZGVvbGFuLm9yZy94MjY0Lmh0bWwgLSBvcHRpb25zOiBjYWJhYz0wIHJlZj0xIGRlYmxvY2s9MTowOjAgYW5hbHlzZT0weDE6
        MHgxMTEgbWU9aGV4IHN1Ym1lPTcgcHN5PTEgcHN5X3JkPTEuMDA6MC4wMCBtaXhlZF9yZWY9MCBtZV9yYW5nZT0xNiBjaHJv
        bWFfbWU9MSB0cmVsbGlzPTEgOHg4ZGN0PTAgY3FtPTAgZGVhZHpvbmU9MjEsMTEgZmFzdF9wc2tpcD0xIGNocm9tYV9xcF9v
        ZmZzZXQ9LTIgdGhyZWFkcz0xIGxvb2thaGVhZF90aHJlYWRzPTEgc2xpY2VkX3RocmVhZHM9MCBucj0wIGRlY2ltYXRlPTEg
        aW50ZXJsYWNlZD0wIGJsdXJheV9jb21wYXQ9MCBjb25zdHJhaW5lZF9pbnRyYT0wIGJmcmFtZXM9MCB3ZWlnaHRwPTAga2V5
        aW50PTEga2V5aW50X21pbj0xIHNjZW5lY3V0PTQwIGludHJhX3JlZnJlc2g9MCByYz1jcmYgbWJ0cmVlPTAgY3JmPTIzLjAg
        cWNvbXA9MC42MCBxcG1pbj0wIHFwbWF4PTY5IHFwc3RlcD00IGlwX3JhdGlvPTEuNDAgYXE9MToxLjAwAIAAAAAWZYiEBLxG
        KAAKi8cAASjY4AAvrSddeAAAABZliIIBDxGKAAL48cAAWEI4AAhsydde
        """
        let movie = try XCTUnwrap(Data(base64Encoded: encoded, options: .ignoreUnknownCharacters))
        XCTAssertEqual(movie.count, 1482)
        XCTAssertEqual(BearyCrypto.sha256Hex(movie), "0cc00f0064be4ff52c3fdc6162eac7867dd99f65f985918389b109c1ab0751c3")
        try movie.write(to: video)

        // Keep a genuine positive movie, not merely a container recognizable
        // by validVideoPair: actually decode both distinct frames using AVFoundation.
        let asset = AVURLAsset(url: video)
        let track = try XCTUnwrap(asset.tracks(withMediaType: .video).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        guard reader.canAdd(output) else { XCTFail("fixture video output unavailable"); return }
        reader.add(output)
        guard reader.startReading() else { XCTFail("fixture decode failed: " + String(describing: reader.error)); return }
        func readFrame() throws -> (time: Double, red: UInt8, blue: UInt8) {
            let sample = try XCTUnwrap(output.copyNextSampleBuffer())
            let pixel = try XCTUnwrap(CMSampleBufferGetImageBuffer(sample))
            guard CVPixelBufferGetWidth(pixel) == 32, CVPixelBufferGetHeight(pixel) == 32,
                  CVPixelBufferGetPixelFormatType(pixel) == kCVPixelFormatType_32BGRA,
                  CVPixelBufferGetBytesPerRow(pixel) >= 32 * 4 else {
                throw NSError(domain: "fixture.pixelFormat", code: 2)
            }
            guard CVPixelBufferLockBaseAddress(pixel, .readOnly) == kCVReturnSuccess else {
                throw NSError(domain: "fixture.pixelLock", code: 1)
            }
            defer { CVPixelBufferUnlockBaseAddress(pixel, .readOnly) }
            let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(pixel))
                .assumingMemoryBound(to: UInt8.self)
            let center = 16 * CVPixelBufferGetBytesPerRow(pixel) + 16 * 4
            return (CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample)),
                    base[center + 2], base[center])
        }
        let red = try readFrame()
        let blue = try readFrame()
        XCTAssertEqual(red.time, 0, accuracy: 0.001)
        XCTAssertEqual(blue.time, 1.0 / 30.0, accuracy: 0.001)
        XCTAssertGreaterThan(Int(red.red), Int(red.blue) + 100)
        XCTAssertGreaterThan(Int(blue.blue), Int(blue.red) + 100)
        XCTAssertNil(output.copyNextSampleBuffer())
        XCTAssertEqual(reader.status, .completed)
        XCTAssertTrue(BearyDraftImageStore.validVideoPair(videoURL: video, posterURL: poster))
        XCTAssertTrue(BearyDraftImageStore.validVideoPair(videoURL: video, posterURL: poster, expectedDuration: 0))
        XCTAssertFalse(BearyDraftImageStore.validVideoPair(videoURL: video, posterURL: poster, expectedDuration: 5))
        try FileManager.default.removeItem(at: poster)
        XCTAssertFalse(BearyDraftImageStore.validVideoPair(videoURL: video, posterURL: poster))
        try jpeg.write(to: poster)
        XCTAssertTrue(BearyDraftImageStore.validVideoPair(videoURL: video, posterURL: poster))
        let mtime = try XCTUnwrap(try video.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        let before = try XCTUnwrap(BearyDraftImageStore.VideoFileFingerprint.read(video))
        // Same file, same size, same mtime: content-change time must invalidate.
        let sameSize = Data(repeating: 0x42, count: Int(before.bytes))
        try sameSize.write(to: video)
        try FileManager.default.setAttributes([.modificationDate: mtime], ofItemAtPath: video.path)
        let after = try XCTUnwrap(BearyDraftImageStore.VideoFileFingerprint.read(video))
        XCTAssertNotEqual(before, after)
        try jpeg.write(to: video)
        try FileManager.default.setAttributes([.modificationDate: mtime], ofItemAtPath: video.path)
        XCTAssertFalse(BearyDraftImageStore.validVideoPair(videoURL: video, posterURL: poster))
    }

    func testUnknownHistoricalDraftLayoutBlocksCleanup() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["beary_draft_v2.json", "beary_draft_v4_123.json"] {
            let url = root.appendingPathComponent(name)
            try Data([0]).write(to: url)
            XCTAssertNil(BearyDraftStore.strictPhysicalReferences(in: root, drafts: [], forLogicalAccountId: 123))
            try FileManager.default.removeItem(at: url)
        }
        XCTAssertEqual(BearyDraftStore.strictPhysicalReferences(in: root, drafts: [], forLogicalAccountId: 123), [])
    }
}

final class BearyDailyReminderProjectionTests: XCTestCase {
    private func date(_ string: String) -> Date {
        ISO8601DateFormatter().date(from: string)!
    }

    private func entry(_ id: String, time: Date, zone: String, version: Int? = nil) -> Entry {
        var result = BearySyncTestHelpers.makeEntry(id: id,
            createdAtMs: Int(time.timeIntervalSince1970 * 1000), updatedAtMs: version)
        result.tzName = zone
        return result
    }

    func testEligibilityMatchesSchedulingAndTapWithoutExposingLockedContent() {
        let now = date("2026-12-24T02:00:00Z")
        let calendar = BearyBeijingDay.calendar(tzName: "Asia/Shanghai")
        let normal = entry("normal", time: now, zone: "Asia/Shanghai")
        var locked = entry("locked", time: now, zone: "Asia/Shanghai")
        locked.faceLocked = 1
        var archived = entry("archived", time: now, zone: "Asia/Shanghai")
        archived.archived = 1
        let sample = entry("sample-1", time: now, zone: "Asia/Shanghai")
        let missingDate = try! JSONDecoder().decode(Entry.self, from: Data("{\"id\":\"missing-date\",\"content\":\"x\"}".utf8))
        let query: ([Entry]) -> Bool = { entries in
            BearyDailyReminderProjection.hasWrittenToday(now: now, calendar: calendar) { key in
                key == "2026-12-24" ? .entries(entries) : .missing
            }
        }
        XCTAssertFalse(query([sample, archived, missingDate]))
        XCTAssertNil(BearyDailyReminderProjection.writtenDayKey(archived, calendar: calendar))
        XCTAssertTrue(query([locked]))
        XCTAssertEqual(BearyDailyReminderProjection.writtenDayKey(locked, calendar: calendar), "2026-12-24")
        XCTAssertTrue(query([normal]))
        XCTAssertEqual(BearyDailyReminderProjection.writtenDayKey(normal, calendar: calendar), "2026-12-24")
    }

    func testExtremeViewerAndOriginalZonesUseBoundedTwoDayNeighbors() {
        let plus14 = BearyBeijingDay.calendar(tzName: "Pacific/Kiritimati")
        let minus12 = BearyBeijingDay.calendar(tzName: "Etc/GMT+12")
        let cases: [(Date, Calendar, String, String, String)] = [
            (date("2026-01-02T10:30:00Z"), plus14, "Etc/GMT+12", "2026-01-01", "2026-01-03"),
            (date("2026-01-02T11:30:00Z"), minus12, "Pacific/Kiritimati", "2026-01-03", "2026-01-01"),
        ]
        for (now, calendar, originalZone, originalKey, viewerKey) in cases {
            let diary = entry("travel", time: now, zone: originalZone)
            XCTAssertEqual(BearyBeijingDay.dayKey(ofMs: diary.createdAt!, tzName: diary.tzName), originalKey)
            XCTAssertEqual(BearyDailyReminderProjection.writtenDayKey(diary, calendar: calendar), viewerKey)
            var reads: [String] = []
            XCTAssertTrue(BearyDailyReminderProjection.hasWrittenToday(now: now, calendar: calendar) { key in
                reads.append(key)
                return key == originalKey ? .entries([diary]) : .missing
            })
            XCTAssertEqual(reads.first, viewerKey)
            XCTAssertEqual(Set(reads).count, 5)
            XCTAssertEqual(reads.count, 5)
        }
    }

    func testDSTAndMidnightUseViewerCalendarAndDoNotChangeLocale() {
        let ny = BearyBeijingDay.calendar(tzName: "America/New_York")
        let spring = date("2026-03-08T07:30:00Z")
        let before = entry("before", time: date("2026-03-08T06:30:00Z"), zone: "America/New_York")
        let next = entry("next", time: date("2026-03-09T04:00:00Z"), zone: "America/New_York")
        XCTAssertEqual(BearyDailyReminderProjection.writtenDayKey(before, calendar: ny), "2026-03-08")
        XCTAssertEqual(BearyDailyReminderProjection.writtenDayKey(next, calendar: ny), "2026-03-09")
        XCTAssertTrue(BearyDailyReminderProjection.hasWrittenToday(now: spring, calendar: ny) { key in
            key == "2026-03-08" ? .entries([before]) : .missing
        })
        XCTAssertFalse(BearyDailyReminderProjection.hasWrittenToday(now: spring, calendar: ny) { key in
            key == "2026-03-09" ? .entries([next]) : .missing
        })
        let repeated1 = entry("first-fall", time: date("2026-11-01T05:30:00Z"), zone: "America/New_York")
        let repeated2 = entry("second-fall", time: date("2026-11-01T06:30:00Z"), zone: "America/New_York")
        XCTAssertEqual(BearyDailyReminderProjection.writtenDayKey(repeated1, calendar: ny),
                       BearyDailyReminderProjection.writtenDayKey(repeated2, calendar: ny))
        var buddhist = Calendar(identifier: .buddhist)
        buddhist.timeZone = ny.timeZone
        XCTAssertEqual(BearyDailyReminderProjection.dayKey(spring, calendar: buddhist), "2569-03-08")
        XCTAssertTrue(BearyDailyReminderProjection.hasWrittenToday(now: spring, calendar: buddhist) { key in
            key == "2026-03-08" ? .entries([before]) : .missing
        })
    }

    func testUnreadablePrimaryOrAmbiguousDuplicateCannotProveWrittenToday() throws {
        let now = date("2026-01-01T12:00:00Z")
        let calendar = BearyBeijingDay.calendar(tzName: "Asia/Shanghai")
        let live = entry("same", time: now, zone: "Asia/Shanghai", version: 1)
        var archived = entry("same", time: now, zone: "Asia/Shanghai", version: 2)
        archived.archived = 1
        XCTAssertFalse(BearyDailyReminderProjection.hasWrittenToday(now: now, calendar: calendar) { key in
            key == "2026-01-01" ? .entries([live]) : key == "2025-12-31" ? .entries([archived]) : .missing
        })
        archived.updatedAt = 1
        XCTAssertFalse(BearyDailyReminderProjection.hasWrittenToday(now: now, calendar: calendar) { key in
            key == "2026-01-01" ? .entries([live]) : key == "2025-12-31" ? .entries([archived]) : .missing
        })
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let primary = root.appendingPathComponent("primary.json")
        let backup = root.appendingPathComponent("backup.json")
        let good = try XCTUnwrap(BearyStoreSchema.encodeArray([live], encoder: BearyJSON.encoder))
        try good.write(to: backup)
        if case .missing = BearyDailyReminderProjection.readPrimaryDay(at: primary) {} else { XCTFail("missing primary") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: primary.path))
        let bad = Data([0,1,2])
        try bad.write(to: primary)
        if case .unreadable = BearyDailyReminderProjection.readPrimaryDay(at: primary) {} else { XCTFail("corrupt primary") }
        XCTAssertFalse(BearyDailyReminderProjection.hasWrittenToday(now: now, calendar: calendar) { key in
            key == "2026-01-01" ? .entries([live]) : key == "2025-12-31" ? .unreadable : .missing
        })
        XCTAssertEqual(try Data(contentsOf: primary), bad)
        XCTAssertEqual(try Data(contentsOf: backup), good)
        try good.write(to: primary)
        if case .entries(let rows) = BearyDailyReminderProjection.readPrimaryDay(at: primary) {
            XCTAssertEqual(rows.first?.id, "same")
        } else { XCTFail("valid primary") }
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: root.path)), ["primary.json", "backup.json"])
    }
}


final class BearyReminderRouteQueueTests: XCTestCase {
    private typealias Queue = BearyReminderRouteQueue<String>
    private let owner = Queue.Owner(accountId: 42, sessionGeneration: 1, authEpoch: 2)

    func testOutOfOrderProofsAndLaterReadyRoutesPreserveArrivalOrder() throws {
        var queue = Queue()
        let first = try XCTUnwrap(queue.reserve(owner: owner))
        XCTAssertTrue(queue.append("manual-write"))
        let second = try XCTUnwrap(queue.reserve(owner: owner))
        XCTAssertTrue(queue.append("entry"))
        XCTAssertTrue(queue.firstIsPending)
        XCTAssertEqual(queue.resolve(second, owner: owner, route: "second"), .resolved)
        XCTAssertNil(queue.popReady(owner: owner))
        XCTAssertEqual(queue.resolve(first, owner: owner, route: "first"), .resolved)
        XCTAssertEqual(queue.resolve(first, owner: owner, route: "duplicate"), .ignored)
        XCTAssertEqual(queue.popReady(owner: owner), "first")
        XCTAssertEqual(queue.popReady(owner: owner), "manual-write")
        XCTAssertEqual(queue.popReady(owner: owner), "second")
        XCTAssertEqual(queue.popReady(owner: owner), "entry")
        XCTAssertNil(queue.popReady(owner: owner))
        XCTAssertEqual(queue.resolve(second, owner: owner, route: "late"), .ignored)
    }

    func testChangingOwnerOrSameAccountEpochDropsOldPendingAndReadyReminderOnly() throws {
        var queue = Queue()
        let pending = try XCTUnwrap(queue.reserve(owner: owner))
        let resolved = try XCTUnwrap(queue.reserve(owner: owner))
        XCTAssertEqual(queue.resolve(resolved, owner: owner, route: "old-ready"), .resolved)
        XCTAssertTrue(queue.append("ordinary"))
        let changed = Queue.Owner(accountId: 42, sessionGeneration: 1, authEpoch: 3)
        let newer = try XCTUnwrap(queue.reserve(owner: changed))
        XCTAssertEqual(queue.resolve(pending, owner: changed, route: "old-pending"), .ignored)
        XCTAssertEqual(queue.popReady(owner: changed), "ordinary")
        XCTAssertNil(queue.popReady(owner: changed))
        XCTAssertEqual(queue.resolve(newer, owner: changed, route: "new"), .resolved)
        XCTAssertEqual(queue.popReady(owner: changed), "new")
        let after = try XCTUnwrap(queue.reserve(owner: changed))
        let differentAccount = Queue.Owner(accountId: 43, sessionGeneration: 2, authEpoch: 4)
        XCTAssertEqual(queue.resolve(after, owner: differentAccount, route: "wrong-owner"), .discardedStale)
        XCTAssertTrue(queue.isEmpty)
    }

    func testBoundRemainsFiveIncludingUnresolvedSlotsAndNeverEvictsEarlierRequest() throws {
        var queue = Queue()
        let first = try XCTUnwrap(queue.reserve(owner: owner))
        for value in 1...4 { XCTAssertTrue(queue.append("queued-\(value)")) }
        XCTAssertNil(queue.reserve(owner: owner))
        XCTAssertFalse(queue.append("overflow"))
        XCTAssertEqual(queue.resolve(first, owner: owner, route: "first"), .resolved)
        XCTAssertEqual(queue.popReady(owner: owner), "first")
        for value in 1...4 { XCTAssertEqual(queue.popReady(owner: owner), "queued-\(value)") }
        XCTAssertTrue(queue.isEmpty)
    }

    func testRejectedStaleHeadSignalsDrainOfValidReadyRoute() throws {
        var queue = Queue()
        let stale = try XCTUnwrap(queue.reserve(owner: owner))
        XCTAssertTrue(queue.append("ready"))
        let changed = Queue.Owner(accountId: 43, sessionGeneration: 2, authEpoch: 3)
        XCTAssertEqual(queue.resolve(stale, owner: changed, route: "old"), .discardedStale)
        XCTAssertEqual(queue.popReady(owner: changed), "ready")
        XCTAssertEqual(queue.resolve(stale, owner: changed, route: "duplicate"), .ignored)
        XCTAssertTrue(queue.isEmpty)
    }

    func testReadyPositiveProofIsRecheckedAtActualPopAfterMidnightOrZoneChange() throws {
        let formatter = ISO8601DateFormatter()
        let before = try XCTUnwrap(formatter.date(from: "2026-03-09T03:59:00Z"))
        let after = try XCTUnwrap(formatter.date(from: "2026-03-09T04:00:00Z"))
        let calendar = BearyBeijingDay.calendar(tzName: "America/New_York")
        let captured = BearyDailyReminderProjection.DayScope(now: before, calendar: calendar)
        let newDay = BearyDailyReminderProjection.DayScope(now: after, calendar: calendar)
        XCTAssertNotEqual(captured, newDay)
        var otherCalendar = Calendar(identifier: .buddhist)
        otherCalendar.timeZone = calendar.timeZone
        let changedCalendar = BearyDailyReminderProjection.DayScope(now: before, calendar: otherCalendar)
        let changedZone = BearyDailyReminderProjection.DayScope(now: before,
            calendar: BearyBeijingDay.calendar(tzName: "America/Toronto"))
        XCTAssertNotEqual(captured, changedZone)
        XCTAssertNotEqual(captured, changedCalendar)
        for today in [captured, newDay, changedZone, changedCalendar] {
            var queue = Queue()
            let ticket = try XCTUnwrap(queue.reserve(owner: owner))
            XCTAssertEqual(queue.resolve(ticket, owner: owner, route: "timeline",
                dayProof: .init(scope: captured, fallback: "editor")), .resolved)
            XCTAssertEqual(queue.popReady(owner: owner, today: today), today == captured ? "timeline" : "editor")
            XCTAssertTrue(queue.isEmpty)
        }
    }

    func testTimeoutConsumesOnlyExactPendingSlotAndLateProofCannotReorder() throws {
        var queue = Queue()
        let waiting = try XCTUnwrap(queue.reserve(owner: owner))
        let second = try XCTUnwrap(queue.reserve(owner: owner))
        XCTAssertTrue(queue.append("later"))
        XCTAssertEqual(queue.resolve(second, owner: owner, route: "second"), .resolved)
        XCTAssertNil(queue.popReady(owner: owner))
        // The one-shot timeout uses the identical ticket as its worker.
        XCTAssertEqual(queue.resolve(waiting, owner: owner, route: "editor"), .resolved)
        XCTAssertEqual(queue.resolve(waiting, owner: owner, route: "timeline"), .ignored)
        XCTAssertEqual(queue.popReady(owner: owner), "editor")
        XCTAssertEqual(queue.popReady(owner: owner), "second")
        XCTAssertEqual(queue.popReady(owner: owner), "later")
        XCTAssertTrue(queue.isEmpty)
        XCTAssertEqual(queue.resolve(waiting, owner: owner, route: "late"), .ignored)
    }
}


final class BearyFeedbackExportAuthorityTests: XCTestCase {
    private typealias Authority = BearyFeedbackExportAuthority
    private let owner = Authority.Owner(accountId: 1, sessionGeneration: 2, authEpoch: 3)
    private let changed = Authority.Owner(accountId: 1, sessionGeneration: 4, authEpoch: 5)

    private func receipt(_ value: UInt8 = 1) -> Authority.Receipt {
        Authority.Receipt(owner: owner, url: URL(fileURLWithPath: "/synthetic-feedback.zip"),
            manifest: ["synthetic.txt"], data: Data([value, 2, 3]))
    }

    func testOrdinaryTapMustMatchRenderedOutletAndNeverAutomaticallySwitch() {
        for canMail in [false, true] {
            let shown = Authority.Outlet.ordinary(canSendMail: canMail)
            XCTAssertTrue(Authority.Outlet.matchesRenderedOrdinary(shown, canSendMail: canMail))
            XCTAssertFalse(Authority.Outlet.matchesRenderedOrdinary(shown, canSendMail: !canMail))
            XCTAssertFalse(Authority.Outlet.matchesRenderedOrdinary(nil, canSendMail: canMail))
            let refreshed = Authority.Outlet.ordinary(canSendMail: !canMail)
            XCTAssertTrue(Authority.Outlet.matchesRenderedOrdinary(refreshed, canSendMail: !canMail))
        }
    }

    func testOrdinaryFeedbackCannotIncludePreparedDiagnosticsOrChangeOutlet() {
        var authority = Authority()
        let log = receipt()
        let ticket = authority.begin(outlet: .feedbackMail, owner: owner)
        XCTAssertFalse(authority.confirm(ticket, receipt: log, owner: owner))
        XCTAssertFalse(authority.consume(ticket, outlet: .feedbackMail, owner: owner, receipt: log))
        XCTAssertFalse(authority.consume(ticket, outlet: .feedbackShare, owner: owner, receipt: nil))
        XCTAssertTrue(authority.consume(ticket, outlet: .feedbackMail, owner: owner, receipt: nil))
        XCTAssertFalse(authority.consume(ticket, outlet: .feedbackMail, owner: owner, receipt: nil))
    }

    func testDiagnosticApprovalIsExactSingleUseAndChecksActualBytes() {
        var authority = Authority()
        let log = receipt()
        let replacement = receipt()
        let ticket = authority.begin(outlet: .diagnosticsShare, owner: owner)
        XCTAssertFalse(authority.consume(ticket, outlet: .diagnosticsShare, owner: owner, receipt: log))
        XCTAssertTrue(authority.confirm(ticket, receipt: log, owner: owner))
        XCTAssertFalse(authority.confirm(ticket, receipt: replacement, owner: owner))
        XCTAssertFalse(authority.consume(ticket, outlet: .diagnosticsShare, owner: owner, receipt: replacement))
        XCTAssertFalse(authority.consume(ticket, outlet: .diagnosticsMail, owner: owner, receipt: log))
        XCTAssertFalse(authority.consume(ticket, outlet: .diagnosticsShare, owner: changed, receipt: log))
        XCTAssertFalse(log.verifies(Data([9, 2, 3])))
        XCTAssertFalse(log.verifies(Data([1, 2])))
        XCTAssertTrue(log.verifies(Data([1, 2, 3])))
        XCTAssertTrue(authority.consume(ticket, outlet: .diagnosticsShare, owner: owner, receipt: log))
        XCTAssertFalse(authority.consume(ticket, outlet: .diagnosticsShare, owner: owner, receipt: log))
    }

    func testCancelledAndObsoleteActionsCannotConsumeOrCancelFreshApproval() {
        var authority = Authority()
        let log = receipt()
        let old = authority.begin(outlet: .diagnosticsMail, owner: owner)
        XCTAssertTrue(authority.confirm(old, receipt: log, owner: owner))
        authority.cancel(old)
        XCTAssertFalse(authority.consume(old, outlet: .diagnosticsMail, owner: owner, receipt: log))
        let fresh = authority.begin(outlet: .feedbackShare, owner: changed)
        authority.cancel(old)
        XCTAssertEqual(authority.pending, fresh)
        XCTAssertFalse(authority.confirm(old, receipt: log, owner: owner))
        authority.cancelOrdinaryFeedback()
        XCTAssertFalse(authority.consume(fresh, outlet: .feedbackShare, owner: changed, receipt: nil))
        let current = authority.begin(outlet: .diagnosticsShare, owner: owner)
        XCTAssertTrue(authority.confirm(current, receipt: log, owner: owner))
        authority.cancelOrdinaryFeedback()
        XCTAssertEqual(authority.pending, current)
        authority.reset()
        XCTAssertFalse(authority.consume(current, outlet: .diagnosticsShare, owner: owner, receipt: log))
    }
}

// VFS behavior used by the search index's physical-connection check. Temporary
// fictional databases only; no Beary diary archive or app data.
final class BearySearchSQLiteInodeTests: XCTestCase {
    func testMovedHandleAndNoFollowOnSystemSQLite() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("fixture.sqlite3")
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOFOLLOW
        XCTAssertEqual(sqlite3_open_v2(url.path, &handle, flags, nil), SQLITE_OK)
        let connection = try XCTUnwrap(handle)
        defer { sqlite3_close(connection) }
        XCTAssertEqual(sqlite3_exec(connection, "CREATE TABLE fixture(value INTEGER)", nil, nil, nil), SQLITE_OK)
        struct FileIdentity: Equatable {
            let device: UInt64
            let inode: UInt64
        }
        func identity(_ file: URL) throws -> FileIdentity {
            let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
            return FileIdentity(device: try XCTUnwrap(attributes[.systemNumber] as? NSNumber).uint64Value,
                                inode: try XCTUnwrap(attributes[.systemFileNumber] as? NSNumber).uint64Value)
        }
        func movedResult(_ handle: OpaquePointer) -> (code: Int32, value: Int32) {
            var value: Int32 = -1
            let code = sqlite3_file_control(handle, "main", SQLITE_FCNTL_HAS_MOVED, &value)
            return (code, value)
        }
        func assertUnmoved(_ handle: OpaquePointer, file: StaticString = #filePath, line: UInt = #line) {
            let result = movedResult(handle)
            XCTAssertEqual(result.code, SQLITE_OK, file: file, line: line)
            XCTAssertEqual(result.value, 0, file: file, line: line)
        }
        func assertRetired(_ handle: OpaquePointer, file: StaticString = #filePath, line: UInt = #line) {
            let result = movedResult(handle)
            // Apple SQLite's vnode monitoring rejects API calls after an illegal rename
            // (WWDC16 session 242). Upstream SQLite instead reports HAS_MOVED = 1.
            // SQLITE_IOERR_VNODE is extended result 6922 (27 << 8 | SQLITE_IOERR).
            // Accept only these two concrete rejections, never an arbitrary VFS error.
            let vnodeError = SQLITE_IOERR | (27 << 8)
            XCTAssertTrue((result.code == SQLITE_OK && result.value == 1) || result.code == vnodeError,
                          "Unexpected VFS move response: \(result.code), \(result.value)", file: file, line: line)
        }

        let originalIdentity = try identity(url)
        assertUnmoved(connection)
        XCTAssertEqual(sqlite3_exec(connection, "INSERT INTO fixture VALUES(1)", nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(try identity(url), originalIdentity)
        assertUnmoved(connection)
        let old = folder.appendingPathComponent("old.sqlite3")
        try FileManager.default.moveItem(at: url, to: old)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(try identity(old), originalIdentity)
        assertRetired(connection)
        var replacement: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(url.path, &replacement, flags, nil), SQLITE_OK)
        let replacementConnection = try XCTUnwrap(replacement)
        XCTAssertEqual(sqlite3_exec(replacementConnection, "CREATE TABLE replacement(value INTEGER)", nil, nil, nil), SQLITE_OK)
        let replacementIdentity = try identity(url)
        XCTAssertNotEqual(replacementIdentity, originalIdentity)
        assertUnmoved(replacementConnection)
        XCTAssertEqual(sqlite3_close(replacementConnection), SQLITE_OK)
        XCTAssertEqual(try identity(old), originalIdentity)
        assertRetired(connection)
        let link = folder.appendingPathComponent("link.sqlite3")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
        let targetBytes = try Data(contentsOf: url)
        var symlinkHandle: OpaquePointer?
        XCTAssertNotEqual(sqlite3_open_v2(link.path, &symlinkHandle, flags, nil), SQLITE_OK)
        if let symlinkHandle { sqlite3_close(symlinkHandle) }
        XCTAssertEqual(try identity(url), replacementIdentity)
        XCTAssertEqual(try Data(contentsOf: url), targetBytes)
    }
}


final class BearyLunarNewYearsEveTests: XCTestCase {
    func testShortAndLongLunarDecemberInBeijing() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let civil = BearyBeijingDay.calendar(timeZone: zone)
        for (year, month, day) in [(2024, 2, 9), (2025, 1, 28)] {
            let start = try XCTUnwrap(civil.date(from: DateComponents(year: year, month: month, day: day)))
            for hour in [0, 12, 23] {
                let date = try XCTUnwrap(civil.date(byAdding: .hour, value: hour, to: start))
                XCTAssertEqual(BearyBeijingDay.lunarNewYearHoliday(on: date, timeZone: zone), .eve)
            }
            XCTAssertNil(BearyBeijingDay.lunarNewYearHoliday(on: try XCTUnwrap(civil.date(byAdding: .day, value: -1, to: start)), timeZone: zone))
            let first = try XCTUnwrap(civil.date(byAdding: .day, value: 1, to: start))
            XCTAssertEqual(BearyBeijingDay.lunarNewYearHoliday(on: first, timeZone: zone), .firstDay)
            XCTAssertEqual(BearyBeijingDay.lunarNewYearDate(year: year, timeZone: zone), first)
        }
    }

    func testOfficial2027BoundaryAndExistingSevenDaySpringWindowAcrossCivilZones() throws {
        for id in ["Asia/Shanghai", "America/Los_Angeles", "Pacific/Kiritimati", "Etc/GMT+12"] {
            let zone = try XCTUnwrap(TimeZone(identifier: id))
            let civil = BearyBeijingDay.calendar(timeZone: zone)
            let eve = try XCTUnwrap(civil.date(from: DateComponents(year: 2027, month: 2, day: 5)))
            let first = try XCTUnwrap(civil.date(byAdding: .day, value: 1, to: eve))
            XCTAssertEqual(BearyBeijingDay.lunarNewYearDate(year: 2027, timeZone: zone), first)
            for hour in [0, 12, 23] {
                XCTAssertEqual(BearyBeijingDay.lunarNewYearHoliday(on: try XCTUnwrap(civil.date(byAdding: .hour, value: hour, to: eve)), timeZone: zone), .eve)
                XCTAssertEqual(BearyBeijingDay.lunarNewYearHoliday(on: try XCTUnwrap(civil.date(byAdding: .hour, value: hour, to: first)), timeZone: zone), .firstDay)
            }
            for offset in [-1, 2, 3, 4, 5, 6, 7, 8] {
                XCTAssertNil(BearyBeijingDay.lunarNewYearHoliday(on: try XCTUnwrap(civil.date(byAdding: .day, value: offset, to: eve)), timeZone: zone))
            }
            let start = try XCTUnwrap(BearyBeijingDay.lunarNewYearDate(year: 2027, timeZone: zone))
            XCTAssertEqual(civil.component(.day, from: start), 6)
            XCTAssertEqual(civil.component(.day, from: try XCTUnwrap(civil.date(byAdding: .day, value: 6, to: start))), 12)
        }
    }
}

final class BearyPeopleAvatarTests: XCTestCase {
    private let ref = BearyFacePhotoRef(entryId: "entry", imageKey: "test-image")

    func testOnlyOwnedCurrentRefAndOriginalAssociation() throws {
        var row = BearySyncTestHelpers.makeEntry(id: ref.entryId, createdAtMs: 1)
        row.authorId = 7
        row.content = "@小楠"
        row.images = [ref.imageKey]
        let derived = BearyPerson(id: BearyMentionIndex.key("小楠", owner: 7), name: "小楠",
                                  reminderOn: false, createdAt: 1)
        var directory = BearyPeopleDirectory(owner: 7)
        let saved = try XCTUnwrap(directory.add(derived.name, now: 2, retaining: derived))
        let link = BearyPersonAvatar.selection(ref, for: derived, groupID: nil)
        let pick = BearyPersonAvatar.picked(Data([1]), anchor: row.id)
        let manual = BearyPersonAvatar.selection(ref, for: saved, groupID: nil)
        XCTAssertEqual(link, .linked(ref, groupID: nil))
        XCTAssertNotEqual(manual, link)
        XCTAssertEqual(try JSONDecoder().decode(BearyPersonAvatar.self, from: JSONEncoder().encode(manual)), manual)
        func allows(_ avatar: BearyPersonAvatar, _ person: BearyPerson, owner: Int = 7,
                    lost: Bool = false, blocked: Bool = false) -> Bool {
            let rows = BearyPeopleExposurePolicy.visibleEntries([row], blockedIds: blocked ? [ref.entryId] : [])
            return avatar.authorized(for: person, owner: owner, index: BearyMentionIndex(entries: rows, owner: owner),
                                     mentions: rows, owned: lost ? [] : [ref], groups: [])
        }
        for person in [derived, saved] {
            XCTAssertTrue(allows(link, person))
            XCTAssertTrue(allows(pick, person))
            XCTAssertFalse(allows(link, person, lost: true))
            XCTAssertFalse(allows(link, person, blocked: true))
            XCTAssertFalse(allows(link, person, owner: 8))
        }
        for body in ["小楠楠", "@小楠楠", "小楠"] {
            row.content = body
            XCTAssertFalse(allows(link, saved))
            XCTAssertFalse(allows(pick, saved))
            XCTAssertTrue(allows(manual, saved))
            XCTAssertFalse(allows(manual, derived))
        }
        var sameName = saved
        sameName.id = directory.idPrefix + "other"
        sameName.retainedMentionID = nil
        XCTAssertFalse(allows(manual, sameName))
        row.content = "@小楠"
        XCTAssertFalse(allows(link, sameName))
        row.faceLocked = 1
        for avatar in [link, pick, manual] { XCTAssertFalse(allows(avatar, saved)) }
        row.faceLocked = 0
        row.id = "same-name-other-entry"
        for avatar in [link, pick, manual] { XCTAssertFalse(allows(avatar, saved)) }
    }

    func testFaceCorrectionInvalidatesEvenIfStillMentioned() {
        let source = BearyPersonAvatar.linked(ref, groupID: "g")
        let person = BearyPerson(id: "local.7.p", name: "禾", reminderOn: false, createdAt: 1)
        var group = BearyFaceGroup(id: "g", personId: person.id, photos: [ref], featureData: nil, ignored: false)
        var row = BearySyncTestHelpers.makeEntry(id: ref.entryId, createdAtMs: 1)
        row.images = [ref.imageKey]
        func visible() -> Bool {
            source.authorized(for: person, owner: 7, index: BearyMentionIndex(entries: [], owner: 7),
                              mentions: [row], owned: [ref], groups: [group])
        }
        XCTAssertTrue(visible())
        group.ignored = true
        XCTAssertFalse(visible())
        group.ignored = false
        group.personId = "other"
        XCTAssertFalse(visible())
        group.personId = person.id
        group.photos = []
        XCTAssertFalse(visible())
    }

    func testProviderRetirementIsOneShot() {
        var requests = BearyAvatarRequest()
        let cancelled = requests.begin()
        requests.cancel()
        XCTAssertFalse(requests.consume(cancelled))
        let old = requests.begin()
        let next = requests.begin()
        XCTAssertFalse(requests.consume(old))
        XCTAssertTrue(requests.consume(next))
        XCTAssertFalse(requests.consume(next))
    }

    func testAutomaticPortraitRequiresCurrentConfirmedGroupAndExactFeatureSource() throws {
        var directory = BearyPeopleDirectory(owner: 7)
        let person = try XCTUnwrap(directory.add("禾", now: 1))
        let second = BearyFacePhotoRef(entryId: "second", imageKey: "test-second")
        var group = BearyFaceGroup(id: "g", personId: person.id, photos: [second, ref],
                                   featureData: Data([1]), ignored: false, featureSource: ref)
        func source(_ owner: Int = 7) -> BearyFacePhotoRef? {
            BearyPortraitGroups(raw: [group], owner: 7, allowed: [second, ref])
                .confirmedSource(for: person, currentOwner: owner)
        }
        XCTAssertEqual(source(), ref)
        XCTAssertNil(source(8))
        XCTAssertNil(BearyPortraitGroups(raw: [group], owner: 7, allowed: [ref])
            .confirmedSource(for: person, currentOwner: 7))
        let clipped = BearyPeopleExposurePolicy.visibleGroups([group], allowed: [second])
        XCTAssertNil(BearyPortraitGroups(raw: clipped, owner: 7, allowed: [second])
            .confirmedSource(for: person, currentOwner: 7))
        group.ignored = true
        XCTAssertNil(source())
        group.ignored = false
        group.personId = nil
        XCTAssertNil(source())
        group.personId = "another"
        XCTAssertNil(source())
        group.personId = person.id
        group.featureSource = nil
        XCTAssertNil(source())
        group.featureSource = ref
        group.featureData = nil
        XCTAssertNil(source())
        let evidence = BearyPerson(id: BearyMentionIndex.key(person.name, owner: 7),
                                   name: person.name, reminderOn: false, createdAt: 1)
        group.featureData = Data([1])
        group.personId = evidence.id
        XCTAssertNil(BearyPortraitGroups(raw: [group], owner: 7, allowed: [ref, second])
            .confirmedSource(for: evidence, currentOwner: 7))
    }

    func testDetailListAndEditorKeepConflictsOutsideThePhotoDeck() throws {
        let person = BearyPerson(id: "local.7.a", name: "小楠", reminderOn: false, createdAt: 1)
        var other = person
        other.id = "local.7.b"
        let source = BearyFaceGroup(id: "g", personId: person.id, photos: [ref],
                                    featureData: Data([1]), ignored: false, featureSource: ref)
        let hidden = BearyFacePhotoRef(entryId: "locked", imageKey: "hidden")
        for collision in [other.id, nil, person.id] as [String?] {
            var second = BearyFaceGroup(id: "g2", personId: collision, photos: [ref, hidden],
                                        featureData: Data([2]), ignored: false, featureSource: ref)
            for variant in 0...2 {
                second.ignored = variant == 1
                second.id = variant == 2 ? source.id : "g2"
                let snapshot = BearyPortraitGroups(raw: [source, second], owner: 7, allowed: [ref])
                XCTAssertEqual(snapshot.visible.count, 2)
                XCTAssertNil(snapshot.visible.last?.featureData)
                XCTAssertFalse(snapshot.visible.flatMap(\.photos).contains(hidden))
                XCTAssertEqual(snapshot.detail(for: person.id).count, collision == person.id && !second.ignored ? 2 : 1)
                XCTAssertEqual(snapshot.named.count, collision != nil && !second.ignored ? 2 : 1)
                XCTAssertFalse(snapshot.permits(ref))
                XCTAssertNil(snapshot.confirmedSource(for: person, currentOwner: 7))
                XCTAssertNil(snapshot.confirmedSource(for: other, currentOwner: 7))
            }
        }
        let unique = BearyPortraitGroups(raw: [source], owner: 7, allowed: [ref])
        XCTAssertEqual(unique.confirmedSource(for: person, currentOwner: 7), ref)
        XCTAssertNil(unique.confirmedSource(for: other, currentOwner: 7))
        XCTAssertNil(unique.confirmedSource(for: person, currentOwner: 8))
        let revoked = BearyPortraitGroups(raw: [source], owner: 7, allowed: [])
        XCTAssertFalse(revoked.permits(ref))
        XCTAssertNil(revoked.confirmedSource(for: person, currentOwner: 7))
    }

    func testOriginalTicketReadbackAndLogicalHideLeaveMediaIntact() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let files = BearyPersonAvatarFiles(directory: root)
        defer { try? files.clear() }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let original = BearyPersonAvatar.picked(Data([1]), anchor: "entry")
        let replacement = BearyPersonAvatar.linked(ref, groupID: nil)
        let key = BearyMentionIndex.key("禾", owner: 7)
        let evidence = BearyPerson(id: key, name: "禾", reminderOn: false, createdAt: 1)
        let empty = BearyPeopleDirectory(owner: 7)
        var retained = empty
        let person = try XCTUnwrap(retained.add("禾", now: 2, retaining: evidence))
        XCTAssertEqual(person.portraitID, key)
        XCTAssertNotEqual(person.id, key)
        var other = BearyPeopleDirectory(owner: 8)
        XCTAssertNil(other.add("禾", now: 3, retaining: evidence))
        XCTAssertTrue(try files.commit(original, replacing: nil, owner: 7, id: key) { true })
        XCTAssertNil(try files.read(owner: 8, id: key))
        XCTAssertFalse(try files.commit(nil, replacing: replacement, owner: 7, id: key) { true })
        for generation in [2, 3] {
            XCTAssertFalse(try files.commit(replacement, replacing: original, owner: 7, id: key) { generation == 1 })
        }
        func save(_ next: BearyPeopleDirectory, _ previous: BearyPeopleDirectory, allowed: Bool) -> Bool {
            next.install(replacing: previous, defaults: defaults, admitted: { allowed }) { defaults.set($0, forKey: $1) }
        }
        XCTAssertTrue(save(retained, empty, allowed: true))
        var hidden = retained
        XCTAssertTrue(hidden.hide(person))
        XCTAssertFalse(save(hidden, retained, allowed: false))
        XCTAssertEqual(try files.read(owner: 7, id: key), original)
        XCTAssertTrue(save(hidden, retained, allowed: true))
        XCTAssertFalse(save(retained, hidden, allowed: false))
        XCTAssertEqual(BearyPeopleDirectory.read(7, defaults: defaults)?.visible, [])
        XCTAssertEqual(try files.read(owner: 7, id: key), original)
        XCTAssertTrue(save(retained, hidden, allowed: true))
        XCTAssertEqual(BearyPeopleDirectory.read(7, defaults: defaults)?.visible, [person])
        XCTAssertTrue(try files.commit(replacement, replacing: original, owner: 7, id: key) { true })
        XCTAssertTrue(try files.commit(original, replacing: replacement, owner: 7, id: key) { true })
        XCTAssertTrue(try files.commit(.neutral, replacing: original, owner: 7, id: key) { true })
        XCTAssertEqual(try files.read(owner: 7, id: key), .neutral)
        XCTAssertTrue(try files.commit(original, replacing: .neutral, owner: 7, id: key) { true })
        let path = files.location(owner: 7, id: key)
        let invalid = Data([0, 1])
        try invalid.write(to: path)
        XCTAssertThrowsError(try files.commit(nil, replacing: nil, owner: 7, id: key) { true })
        XCTAssertEqual(try Data(contentsOf: path), invalid)
        try files.clear()
        XCTAssertFalse(try files.commit(original, replacing: nil, owner: 7, id: key) { false })
        XCTAssertNil(try files.read(owner: 7, id: key))
    }

    func testSyntheticMediaProtectedReplacementUndoRemovalAndClear() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = BearyPersonAvatarFiles(directory: root.appendingPathComponent("avatars", isDirectory: true))
        let input = root.appendingPathComponent("synthetic.png")
        let canvas = UIGraphicsImageRenderer(size: CGSize(width: 320, height: 180))
        let png = canvas.pngData { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 320, height: 180))
        }
        try png.write(to: input)
        let bytes = try XCTUnwrap(BearyPickedPortrait.jpeg(input))
        let bitmap = try XCTUnwrap(UIImage(data: bytes)?.cgImage)
        XCTAssertLessThanOrEqual(max(bitmap.width, bitmap.height), 256)
        try Data([1, 2, 3]).write(to: input)
        XCTAssertNil(BearyPickedPortrait.jpeg(input))
        let initial = BearyPersonAvatar.picked(bytes, anchor: nil)
        let link = BearyPersonAvatar.linked(ref, groupID: "g")
        try files.replace(initial, owner: -1, id: "p")
        let path = files.location(owner: -1, id: "p")
        checkAvatarProtection(at: path, root: root, stage: "initial")
        XCTAssertEqual(try files.directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        XCTAssertNil(try files.read(owner: 42, id: "p"))
        XCTAssertNil(try files.read(owner: -1, id: "q"))
        let undo = try files.read(owner: -1, id: "p")
        XCTAssertEqual(undo, initial)
        try files.replace(link, owner: -1, id: "p")
        checkAvatarProtection(at: path, root: root, stage: "replacement")
        XCTAssertEqual(try files.read(owner: -1, id: "p"), link)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: files.directory.path).count, 1)
        try files.replace(undo, owner: -1, id: "p")
        checkAvatarProtection(at: path, root: root, stage: "undo")
        XCTAssertThrowsError(try files.replace(.picked(Data(), anchor: nil), owner: -1, id: "p"))
        XCTAssertEqual(try files.read(owner: -1, id: "p"), initial)
        try files.replace(nil, owner: -1, id: "p")
        XCTAssertFalse(FileManager.default.fileExists(atPath: path.path))
        try files.replace(link, owner: 42, id: "p")
        try files.replace(initial, owner: -1, id: "q")
        try files.clear()
        try files.clear()
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.directory.path))
    }

    private enum ProtectionResult: String {
        case verified, unobservable, mismatch

        static func assess(avatar: Any?, written: Any?, assigned: Any?) -> Self {
            #if targetEnvironment(simulator)
            if avatar == nil && written == nil && assigned == nil { return .unobservable }
            #endif
            // A present but unrecognized value must never count as a missing key.
            for raw in [avatar, written, assigned] {
                let name = (raw as? FileProtectionType)?.rawValue ?? (raw as? String)
                guard name == FileProtectionType.complete.rawValue else { return .mismatch }
            }
            return .verified
        }
    }

    private func checkAvatarProtection(at avatar: URL, root: URL, stage: String, line: UInt = #line) {
        let manager = FileManager.default
        let control = root.appendingPathComponent(UUID().uuidString)
        do {
            // A sibling of the avatar directory, outside the protected directory's inheritance.
            try Data([0x41, 0x56]).write(to: control, options: [.atomic, .completeFileProtection])
            var subject = stat(), probe = stat()
            guard Darwin.lstat(avatar.path, &subject) == 0, Darwin.lstat(control.path, &probe) == 0,
                  subject.st_dev == probe.st_dev, subject.st_ino != probe.st_ino else {
                XCTFail("Expected independent same-volume files (\(stage))", line: line)
                return
            }
            let observed = try manager.attributesOfItem(atPath: avatar.path)[.protectionKey]
            let written = try manager.attributesOfItem(atPath: control.path)[.protectionKey]
            try manager.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: control.path)
            let assigned = try manager.attributesOfItem(atPath: control.path)[.protectionKey]
            let result = ProtectionResult.assess(avatar: observed, written: written, assigned: assigned)
            func rawType(_ raw: Any?) -> String {
                raw.map { String(reflecting: type(of: $0)) } ?? "nil"
            }
            let report = "Avatar protection \(stage) \(result.rawValue) — avatar \(rawType(observed)), "
                + "control write \(rawType(written)), control set \(rawType(assigned))"
            let attachment = XCTAttachment(string: report)
            attachment.lifetime = .keepAlways
            add(attachment)
            if result == .unobservable {
                print("\(report). Simulator cannot verify file protection. Device verification required.")
            } else {
                XCTAssertEqual(result, .verified, report, line: line)
            }
        } catch {
            XCTFail("Avatar protection probe failed (\(stage), \(type(of: error)))", line: line)
        }
    }

    func testAvatarProtectionRequiresCompleteOrSimulatorWithAllThreeKeysMissing() {
        let complete = FileProtectionType.complete
        let raw = complete.rawValue
        XCTAssertEqual(ProtectionResult.assess(avatar: complete, written: raw, assigned: raw as NSString), .verified)
        XCTAssertEqual(ProtectionResult.assess(avatar: raw as NSString, written: complete, assigned: raw), .verified)
        for bad in [nil, FileProtectionType.completeUntilFirstUserAuthentication, "unknown", NSNull()] as [Any?] {
            XCTAssertEqual(ProtectionResult.assess(avatar: bad, written: complete, assigned: complete), .mismatch)
            XCTAssertEqual(ProtectionResult.assess(avatar: complete, written: bad, assigned: complete), .mismatch)
            XCTAssertEqual(ProtectionResult.assess(avatar: complete, written: complete, assigned: bad), .mismatch)
        }
        for present in [complete, NSNull()] as [Any] {
            XCTAssertEqual(ProtectionResult.assess(avatar: present, written: nil, assigned: nil), .mismatch)
            XCTAssertEqual(ProtectionResult.assess(avatar: nil, written: present, assigned: nil), .mismatch)
            XCTAssertEqual(ProtectionResult.assess(avatar: nil, written: nil, assigned: present), .mismatch)
        }
        #if targetEnvironment(simulator)
        XCTAssertEqual(ProtectionResult.assess(avatar: nil, written: nil, assigned: nil), .unobservable)
        #else
        XCTAssertEqual(ProtectionResult.assess(avatar: nil, written: nil, assigned: nil), .mismatch)
        #endif
    }

    func testAvatarReplaceRequiresAtomicCompleteProtectionAndBackupExclusion() throws {
        let url = URL(fileURLWithPath: #file)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("App/BearyAPIModels.swift")
        let source = try String(contentsOf: url, encoding: .utf8)
            .replacingOccurrences(of: "\r\n", with: "\n")

        // Metadata can be unobservable on Simulator. Pin the actual method body,
        // including the write arguments. Extra comments, strings or branches cannot
        // substitute for any statement in this short, straight-line write path.
        let write = "try data.write(to: url, options: [.atomic, .completeFileProtection])"
        let expected = """
        let url = location(owner: owner, id: id)
        guard let avatar else { try remove(url); return }
        if case let .picked(bytes, _) = avatar, bytes.isEmpty || bytes.count > BearyPersonAvatar.byteLimit {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let data = try JSONEncoder().encode(avatar)
        guard data.count <= 2 * BearyPersonAvatar.byteLimit else { throw CocoaError(.fileWriteOutOfSpace) }
        var folder = directory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.complete])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        \(write)
        """
        func protectedWriter(in text: String) -> Bool {
            let files = text.components(separatedBy: "\nstruct BearyPersonAvatarFiles {")
            guard files.count == 2, let members = files[1].components(separatedBy: "\n}").first else { return false }
            let methods = members.components(separatedBy:
                "\n    func replace(_ avatar: BearyPersonAvatar?, owner: Int, id: String) throws {")
            guard methods.count == 2, let end = methods[1].range(of: "\n    }\n") else { return false }
            let body = methods[1][..<end.lowerBound]
            return body.split(whereSeparator: { $0.isWhitespace }) == expected.split(whereSeparator: { $0.isWhitespace })
        }

        XCTAssertTrue(protectedWriter(in: source), "Review BearyPersonAvatarFiles.replace and its actual write options")
        let weak = "try data.write(to: url, options: [.atomic])"
        let mutations = [
            (write, weak),
            (write, "try data.write(to: url, options: [.completeFileProtection])"),
            (write, "// \(write)\n        \(weak)"),
            (write, "/* \(write) */ \(weak)"),
            (write, "if false { \(write) }"),
            ("attributes: [.protectionKey: FileProtectionType.complete]", "attributes: nil"),
            ("values.isExcludedFromBackup = true", "values.isExcludedFromBackup = false")
        ]
        for (original, replacement) in mutations {
            let mutant = source.replacingOccurrences(of: original, with: replacement)
            XCTAssertTrue(mutant != source)
            XCTAssertFalse(protectedWriter(in: mutant), replacement)
        }
    }
}

final class BearyAdditionalFestivalDateTests: XCTestCase {
    private func civil(_ year: Int, _ month: Int, _ day: Int, hour: Int = 12,
                       in zone: TimeZone) throws -> Date {
        try XCTUnwrap(BearyBeijingDay.calendar(timeZone: zone).date(
            from: DateComponents(year: year, month: month, day: day, hour: hour)))
    }

    func testSolarTermCivilDatesAndUnsupportedYears() throws {
        for identifier in ["Asia/Shanghai", "America/Los_Angeles", "Europe/London"] {
            let zone = try XCTUnwrap(TimeZone(identifier: identifier))
            for (year, qingming, dongzhi) in [(2024, 4, 21), (2026, 5, 22), (2027, 5, 22),
                                              (2028, 4, 21), (2039, 5, 22), (2040, 4, 21)] {
                let qDay = try XCTUnwrap(BearyBeijingDay.additionalSolarFestivalDay(year: year, festival: .qingming))
                let wDay = try XCTUnwrap(BearyBeijingDay.additionalSolarFestivalDay(year: year, festival: .dongzhi))
                XCTAssertEqual(qDay.month, 4)
                XCTAssertEqual(qDay.day, qingming)
                XCTAssertEqual(wDay.month, 12)
                XCTAssertEqual(wDay.day, dongzhi)
                let q = try civil(year, 4, qingming, hour: 0, in: zone)
                let w = try civil(year, 12, dongzhi, hour: 0, in: zone)
                XCTAssertTrue(BearyBeijingDay.additionalFestivalHolidays(on: q, timeZone: zone).contains(.qingming))
                XCTAssertTrue(BearyBeijingDay.additionalFestivalHolidays(on: w, timeZone: zone).contains(.dongzhi))
                XCTAssertFalse(BearyBeijingDay.additionalFestivalHolidays(
                    on: q.addingTimeInterval(-1), timeZone: zone).contains(.qingming))
                XCTAssertFalse(BearyBeijingDay.additionalFestivalHolidays(
                    on: w.addingTimeInterval(-1), timeZone: zone).contains(.dongzhi))
            }
            for year in [2023, 2041] {
                XCTAssertNil(BearyBeijingDay.additionalSolarFestivalDay(year: year, festival: .qingming))
                XCTAssertNil(BearyBeijingDay.additionalSolarFestivalDay(year: year, festival: .dongzhi))
                for day in 4...5 {
                    let date = try civil(year, 4, day, in: zone)
                    XCTAssertFalse(BearyBeijingDay.additionalFestivalHolidays(on: date, timeZone: zone).contains(.qingming))
                }
                for day in 21...22 {
                    let date = try civil(year, 12, day, in: zone)
                    XCTAssertFalse(BearyBeijingDay.additionalFestivalHolidays(on: date, timeZone: zone).contains(.dongzhi))
                }
            }
        }
    }

    func testFixedAndNonLeapLunarDaysAndTimeZoneBoundary() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let west = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let valentine = try civil(2026, 2, 14, hour: 0, in: zone)
        XCTAssertTrue(BearyBeijingDay.additionalFestivalHolidays(on: valentine, timeZone: zone).contains(.valentine))
        XCTAssertFalse(BearyBeijingDay.additionalFestivalHolidays(on: valentine, timeZone: west).contains(.valentine))
        // Official 2026 conversion table: lunar 5/5 is June 19 and 9/9 October 18.
        let duanwu = try civil(2026, 6, 19, in: zone)
        let chongyang = try civil(2026, 10, 18, in: zone)
        XCTAssertTrue(BearyBeijingDay.additionalFestivalHolidays(on: duanwu, timeZone: zone).contains(.duanwu))
        XCTAssertTrue(BearyBeijingDay.additionalFestivalHolidays(on: chongyang, timeZone: zone).contains(.chongyang))
        var leapMay = DateComponents(month: 5, day: 5)
        leapMay.isLeapMonth = true
        var leapSeptember = DateComponents(month: 9, day: 9)
        leapSeptember.isLeapMonth = true
        XCTAssertFalse(BearyBeijingDay.additionalFestivalHolidays(
            on: duanwu, timeZone: zone, lunarComponents: leapMay).contains(.duanwu))
        XCTAssertFalse(BearyBeijingDay.additionalFestivalHolidays(
            on: chongyang, timeZone: zone, lunarComponents: leapSeptember).contains(.chongyang))
    }
}

final class BearyBatchSelectionTests: XCTestCase {
    func testInterruptedPaperTurnAndReverse() {
        for reduce in [false, true] {
            for voice in [false, true] {
                var pile = BearyPaperOrder()
                pile.publish(["a", "b", "c"], ["a", "b", "c"])
                let allowed = BearyPaperOrder.allowsTurn(motion: true, reduceMotion: reduce, voiceOver: voice)
                XCTAssertEqual(allowed, !reduce && !voice)
                XCTAssertFalse(pile.finishTurn(from: "a", to: "b", ended: false, allowed: true, progress: 1, velocity: 999))
                XCTAssertFalse(pile.finishTurn(from: "a", to: "c", ended: true, allowed: true, progress: 1, velocity: 999))
                XCTAssertEqual(pile.finishTurn(from: "a", to: "b", ended: true, allowed: allowed, progress: 0.8, velocity: 0), allowed)
                XCTAssertEqual(pile.focus, allowed ? "b" : "a")
                if !allowed {
                    XCTAssertTrue(pile.finishTurn(from: "a", to: "b", ended: true, allowed: true, progress: 0.2, velocity: 600))
                }
                XCTAssertTrue(pile.finishTurn(from: "b", to: "a", ended: true, allowed: true, progress: 0.6, velocity: 0))
                XCTAssertEqual(pile.focus, "a")
            }
        }
        XCTAssertFalse(BearyPaperOrder.allowsTurn(motion: false, reduceMotion: false, voiceOver: false))
    }

    func testPaperOrderAndReturnAcrossPages() {
        for count in [3, 8, 32] {
            let original = (0...count).map { String($0) }
            let source = [original[0]] + original
            var selection = BearyBatchSelection()
            var pile = BearyPaperOrder()
            for id in original.dropLast().reversed() {
                selection.insert(id)
                pile.publish(source, selection.ids)
                XCTAssertEqual(pile.focus, id)
            }
            XCTAssertEqual(pile.slots.compactMap { $0 }.map { source[$0] }, selection.ids + [String(count)])
            pile.focus = "1"
            pile.folded = true
            selection.insert(String(count))
            pile.publish(source, selection.ids)
            XCTAssertEqual(pile.focus, "1")
            XCTAssertEqual(pile.slots.compactMap { $0 }.count, 1)
            pile.folded = false
            selection.remove("1")
            pile.publish(source, selection.ids)
            XCTAssertNotEqual(pile.focus, "1")
            XCTAssertEqual(source[pile.slots.compactMap { $0 }.last!], "1")
            pile.publish(source, [])
            XCTAssertEqual(pile.slots.compactMap { $0 }, Array(source.indices))
        }
    }

    func testSameCountReplacementAndDuplicates() {
        var selection = BearyBatchSelection()
        selection.toggleAll(["a", "b", "a", ""])
        XCTAssertEqual(selection.ids, ["a", "b"])
        selection.toggleAll(["c", "b", "c"])
        XCTAssertEqual(selection.ids, ["c", "b"])
        selection.toggleAll(["b", "c"])
        XCTAssertTrue(selection.isEmpty)
    }

    func testSortAndPartialFailureDoNotReselectRemovedRows() {
        var selection = BearyBatchSelection()
        for id in ["c", "a", "b", "c"] { selection.insert(id) }
        selection.retain(["a", "b", "c"])
        XCTAssertEqual(selection.ids, ["c", "a", "b"])
        selection.retain(["b", "c"])
        selection.retain(["a", "b", "c"])
        XCTAssertEqual(selection.ids, ["c", "b"])
        selection.remove("c")
        selection.insert("c")
        XCTAssertEqual(selection.ids, ["b", "c"])
    }
}
