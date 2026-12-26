import XCTest

// ===== 第四轮增量同步批 01/04/11：分批持久化与纯逻辑单测 =====
//
// 覆盖 BearyEntrySyncStore 新增的分批契约与 BearySyncTaskIdentity：
//   - 01 上限分批：多页合并落盘（不攒全量进内存）、重复合并幂等、
//     合并永不删旧数据（只做 additive 合并，删旧只在收尾 finalize 时做）；
//   - 04 跳过拦截：groupByDay 计跳过数（缺 createdAt / 缺 id），合并
//     本身不删任何条目——跳过发生时编排层不调 finalize、不清缓存；
//   - 04 nil entries 不清缓存：收尾清理只删“未见日”，且只认 YYYY-MM-DD.json
//     文件名，进度文件不动；nil entries 的拦截在编排层 fetchDiaryPage
//     的回包守卫（依赖网络），按 #933 惯例由代码审查 + PR CI 覆盖；
//   - 11 旧代次回包丢弃：任务身份（epoch + 代次）匹配逻辑；分页回调与
//     收尾的双重校验在编排层（依赖网络与 SessionManager），同上由审查 + CI 覆盖。
// 测试桶用固定大号测试账号，setUp / tearDown 各清一次，不碰真实账号桶。

final class BearyEntrySyncIncrementalTests: XCTestCase {
    private let testAccountId = 987654321

    override func setUp() {
        super.setUp()
        BearySyncTestHelpers.purgeSyncStores(accountId: testAccountId)
        BearySyncConflictSnapshotStore.purgeAccount(accountId: testAccountId)
    }

    override func tearDown() {
        BearySyncTestHelpers.purgeSyncStores(accountId: testAccountId)
        BearySyncConflictSnapshotStore.purgeAccount(accountId: testAccountId)
        super.tearDown()
    }

    // MARK: - 04 分组跳过计数

    func testGroupByDayCountsSkippedEntries() {
        // 缺 createdAt 一条、缺 id 一条，均丢弃并计数；其余正常归日。
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let noDate = try! decoder.decode(Entry.self, from: Data("{\"id\": \"no-date\", \"content\": \"x\"}".utf8))
        let noId = try! decoder.decode(Entry.self, from: Data("{\"created_at\": 1735689600000, \"content\": \"x\"}".utf8))
        let result = BearyEntrySyncStore.groupByDay([
            BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: 1735689600000),
            noDate,
            noId,
        ])
        XCTAssertEqual(result.grouped["2025-01-01"]?.map({ $0.id }), ["e1"])
        XCTAssertEqual(result.skippedCount, 2)
    }

    // MARK: - 01 日记分批持久化

    func testMergeDayPageAcrossPagesWithoutFullAccumulation() {
        // 模拟 3 页 × 50 篇（150 篇、跨 2 个北京日）：逐页合并，不攒全量。
        // 北京 2025-01-02 00:00 = 1735747200000；北京 2025-01-01 00:00 = 1735660800000。
        let day2Base = 1735747200000
        let day1Base = 1735660800000
        let page1 = (0..<50).map { BearySyncTestHelpers.makeEntry(id: "p1-e\($0)", createdAtMs: day2Base + $0 * 60000) }
        let page2 = (0..<25).map { BearySyncTestHelpers.makeEntry(id: "p2-a\($0)", createdAtMs: day2Base + 3600000 + $0 * 60000) }
            + (0..<25).map { BearySyncTestHelpers.makeEntry(id: "p2-b\($0)", createdAtMs: day1Base + $0 * 60000) }
        let page3 = (0..<50).map { BearySyncTestHelpers.makeEntry(id: "p3-e\($0)", createdAtMs: day1Base + 3600000 + $0 * 60000) }
        for page in [page1, page2, page3] {
            let grouped = BearyEntrySyncStore.groupByDay(page)
            XCTAssertEqual(grouped.skippedCount, 0)
            XCTAssertTrue(BearyEntrySyncStore.mergeDayPage(accountId: testAccountId, grouped: grouped.grouped))
        }
        let day2 = BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-02")
        let day1 = BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-01")
        XCTAssertEqual(day2?.count, 75)
        XCTAssertEqual(day1?.count, 75)
        XCTAssertEqual(Set(day2?.compactMap({ $0.id }) ?? []),
                       Set((0..<50).map { "p1-e\($0)" } + (0..<25).map { "p2-a\($0)" }))
        XCTAssertEqual(Set(day1?.compactMap({ $0.id }) ?? []),
                       Set((0..<25).map { "p2-b\($0)" } + (0..<50).map { "p3-e\($0)" }))
        // 重复合并同一页幂等：不翻倍、不丢篇。
        let grouped1 = BearyEntrySyncStore.groupByDay(page1)
        XCTAssertTrue(BearyEntrySyncStore.mergeDayPage(accountId: testAccountId, grouped: grouped1.grouped))
        XCTAssertEqual(BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-02")?.count, 75)
    }

    func testMergeDayPageNeverDeletesStaleEntries() {
        // 合并是 additive 的：旧日文件、旧条目在合并后仍在——删旧只在收尾做。
        // 若某页有条目无法归日（跳过），编排层不调收尾，旧缓存就靠这一条保住。
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: "2024-12-31",
                                                 entries: [BearySyncTestHelpers.makeEntry(id: "stale-day", createdAtMs: 1735657200000)]))
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: "2025-01-01",
                                                 entries: [BearySyncTestHelpers.makeEntry(id: "stale-entry", createdAtMs: 1735689600000)]))
        let grouped = BearyEntrySyncStore.groupByDay([BearySyncTestHelpers.makeEntry(id: "fresh", createdAtMs: 1735689660000)])
        XCTAssertTrue(BearyEntrySyncStore.mergeDayPage(accountId: testAccountId, grouped: grouped.grouped))
        XCTAssertEqual(BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2024-12-31")?.first?.id, "stale-day")
        XCTAssertEqual(Set(BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-01")?.compactMap({ $0.id }) ?? []),
                       ["stale-entry", "fresh"])
    }

    func testFinalizeDayDropsUnfetchedEntries() {
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: "2025-01-01", entries: [
            BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: 1735689600000),
            BearySyncTestHelpers.makeEntry(id: "e2", createdAtMs: 1735689660000),
            BearySyncTestHelpers.makeEntry(id: "e3", createdAtMs: 1735689720000),
        ]))
        XCTAssertTrue(BearyEntrySyncStore.finalizeDay(accountId: testAccountId, dayKey: "2025-01-01", entryIds: ["e1", "e3"]))
        XCTAssertEqual(BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-01")?.compactMap({ $0.id }), ["e1", "e3"])
        // 精确集合为空时删掉该日文件。
        XCTAssertTrue(BearyEntrySyncStore.finalizeDay(accountId: testAccountId, dayKey: "2025-01-01", entryIds: []))
        XCTAssertNil(BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-01"))
    }

    // MARK: - 同步冲突：最新者胜，输掉的本地版先存快照

    /// 真冲突：服务端版更新（updatedAt 更大）＋本机有未提交编辑（检查点文字与
    /// 两边都不同）→ 服务端版胜出，输掉的检查点版以原样进冲突快照；
    /// 重复合并同一页幂等，快照不翻倍。
    func testMergeDayPageConflictSavesLocalSnapshotBeforeOverwrite() {
        let dayKey = "2025-01-01"
        let baseMs = 1735689600000
        let local = BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: baseMs, updatedAtMs: baseMs + 1000, content: "local base text")
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: dayKey, entries: [local]))
        let checkpoint = BearyDraftStore.BearyEditCheckpoint(
            entryId: "e1", accountId: testAccountId, content: "local edited text", title: "local title",
            weather: nil, temperature: nil, tags: nil,
            locationName: nil, locationDistrict: nil, locationLatitude: nil, locationLongitude: nil,
            locationCountry: nil, locationRegion: nil, locationCity: nil, locationStreet: nil,
            images: [], quoteId: nil, mentionedUserId: nil, mentionCleared: false,
            updatedAt: Date().timeIntervalSince1970)
        XCTAssertTrue(BearyDraftStore.saveEditCheckpoint(checkpoint, forAccount: testAccountId))
        defer {
            _ = BearyDraftStore.clearEditCheckpoint(entryId: "e1", forAccount: testAccountId)
        }
        let server = BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: baseMs, updatedAtMs: baseMs + 2000, content: "server newer text")
        let grouped = BearyEntrySyncStore.groupByDay([server])
        XCTAssertTrue(BearyEntrySyncStore.mergeDayPage(accountId: testAccountId, grouped: grouped.grouped))
        // 服务端版胜出。
        XCTAssertEqual(BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: dayKey)?.first?.content, "server newer text")
        // 输掉的本地版进了快照，正文与标题原样。
        let snapshots = BearySyncConflictSnapshotStore.loadConflictSnapshots(accountId: testAccountId, entryId: "e1")
        XCTAssertEqual(snapshots.count, 1)
        XCTAssertEqual(snapshots.first?.content, "local edited text")
        XCTAssertEqual(snapshots.first?.title, "local title")
        XCTAssertEqual(snapshots.first?.entryId, "e1")
        // 重复合并同一页幂等：快照不翻倍。
        XCTAssertTrue(BearyEntrySyncStore.mergeDayPage(accountId: testAccountId, grouped: grouped.grouped))
        XCTAssertEqual(BearySyncConflictSnapshotStore.loadConflictSnapshots(accountId: testAccountId, entryId: "e1").count, 1)
    }

    /// 纯快进：本机无未提交编辑（无检查点），服务端版更新直接覆盖，不建快照。
    func testMergeDayPageFastForwardCreatesNoSnapshot() {
        let dayKey = "2025-01-01"
        let baseMs = 1735689600000
        let local = BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: baseMs, updatedAtMs: baseMs + 1000, content: "local base text")
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: dayKey, entries: [local]))
        let server = BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: baseMs, updatedAtMs: baseMs + 2000, content: "server newer text")
        let grouped = BearyEntrySyncStore.groupByDay([server])
        XCTAssertTrue(BearyEntrySyncStore.mergeDayPage(accountId: testAccountId, grouped: grouped.grouped))
        XCTAssertEqual(BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: dayKey)?.first?.content, "server newer text")
        XCTAssertTrue(BearySyncConflictSnapshotStore.loadConflictSnapshots(accountId: testAccountId, entryId: "e1").isEmpty)
    }

    /// 检查点文字与服务端版一致（只改了图片／位置等快照不存的字段，或改完又改回），
    /// 没有文字可丢，不建快照。
    func testMergeDayPageCheckpointMatchingServerCreatesNoSnapshot() {
        let dayKey = "2025-01-01"
        let baseMs = 1735689600000
        let local = BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: baseMs, updatedAtMs: baseMs + 1000, content: "local base text")
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: dayKey, entries: [local]))
        let checkpoint = BearyDraftStore.BearyEditCheckpoint(
            entryId: "e1", accountId: testAccountId, content: "server newer text", title: nil,
            weather: nil, temperature: nil, tags: nil,
            locationName: nil, locationDistrict: nil, locationLatitude: nil, locationLongitude: nil,
            locationCountry: nil, locationRegion: nil, locationCity: nil, locationStreet: nil,
            images: [], quoteId: nil, mentionedUserId: nil, mentionCleared: false,
            updatedAt: Date().timeIntervalSince1970)
        XCTAssertTrue(BearyDraftStore.saveEditCheckpoint(checkpoint, forAccount: testAccountId))
        defer {
            _ = BearyDraftStore.clearEditCheckpoint(entryId: "e1", forAccount: testAccountId)
        }
        let server = BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: baseMs, updatedAtMs: baseMs + 2000, content: "server newer text")
        let grouped = BearyEntrySyncStore.groupByDay([server])
        XCTAssertTrue(BearyEntrySyncStore.mergeDayPage(accountId: testAccountId, grouped: grouped.grouped))
        XCTAssertEqual(BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: dayKey)?.first?.content, "server newer text")
        XCTAssertTrue(BearySyncConflictSnapshotStore.loadConflictSnapshots(accountId: testAccountId, entryId: "e1").isEmpty)
    }

    /// 检查点文字与本机落盘版一致（没改文字）：没有输掉的本地文字，不建快照。
    func testMergeDayPageCheckpointMatchingLocalCreatesNoSnapshot() {
        let dayKey = "2025-01-01"
        let baseMs = 1735689600000
        let local = BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: baseMs, updatedAtMs: baseMs + 1000, content: "local base text")
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: dayKey, entries: [local]))
        let checkpoint = BearyDraftStore.BearyEditCheckpoint(
            entryId: "e1", accountId: testAccountId, content: "local base text", title: nil,
            weather: nil, temperature: nil, tags: nil,
            locationName: nil, locationDistrict: nil, locationLatitude: nil, locationLongitude: nil,
            locationCountry: nil, locationRegion: nil, locationCity: nil, locationStreet: nil,
            images: [], quoteId: nil, mentionedUserId: nil, mentionCleared: false,
            updatedAt: Date().timeIntervalSince1970)
        XCTAssertTrue(BearyDraftStore.saveEditCheckpoint(checkpoint, forAccount: testAccountId))
        defer {
            _ = BearyDraftStore.clearEditCheckpoint(entryId: "e1", forAccount: testAccountId)
        }
        let server = BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: baseMs, updatedAtMs: baseMs + 2000, content: "server newer text")
        let grouped = BearyEntrySyncStore.groupByDay([server])
        XCTAssertTrue(BearyEntrySyncStore.mergeDayPage(accountId: testAccountId, grouped: grouped.grouped))
        XCTAssertEqual(BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: dayKey)?.first?.content, "server newer text")
        XCTAssertTrue(BearySyncConflictSnapshotStore.loadConflictSnapshots(accountId: testAccountId, entryId: "e1").isEmpty)
    }

    /// 服务端版不更新（updatedAt 相等且正文相同、指纹相等）：即使有未提交编辑，
    /// 合并也不改版本基线，检查点仍由编辑器恢复流程接管，不建快照。
    /// 同毫秒正文真不同不属此例——按指纹 tie-break 定胜负，见下一用例
    /// （2026-12-21 #4167：旧用例正文不同却断言无快照，只靠旧指纹
    /// 哈希序本地胜才过，去 visibility／isPublic 后序翻转即红）。
    func testMergeDayPageServerNotNewerCreatesNoSnapshot() {
        let dayKey = "2025-01-01"
        let baseMs = 1735689600000
        let local = BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: baseMs, updatedAtMs: baseMs + 1000, content: "local base text")
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: dayKey, entries: [local]))
        let checkpoint = BearyDraftStore.BearyEditCheckpoint(
            entryId: "e1", accountId: testAccountId, content: "local edited text", title: nil,
            weather: nil, temperature: nil, tags: nil,
            locationName: nil, locationDistrict: nil, locationLatitude: nil, locationLongitude: nil,
            locationCountry: nil, locationRegion: nil, locationCity: nil, locationStreet: nil,
            images: [], quoteId: nil, mentionedUserId: nil, mentionCleared: false,
            updatedAt: Date().timeIntervalSince1970)
        XCTAssertTrue(BearyDraftStore.saveEditCheckpoint(checkpoint, forAccount: testAccountId))
        defer {
            _ = BearyDraftStore.clearEditCheckpoint(entryId: "e1", forAccount: testAccountId)
        }
        let server = BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: baseMs, updatedAtMs: baseMs + 1000, content: "local base text")
        let grouped = BearyEntrySyncStore.groupByDay([server])
        XCTAssertTrue(BearyEntrySyncStore.mergeDayPage(accountId: testAccountId, grouped: grouped.grouped))
        XCTAssertEqual(BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: dayKey)?.first?.content, "local base text")
        XCTAssertTrue(BearySyncConflictSnapshotStore.loadConflictSnapshots(accountId: testAccountId, entryId: "e1").isEmpty)
    }

    /// 同毫秒正文真不同按指纹 tie-break 定胜负（四路统一、两台收敛）：
    /// 拉回指纹胜即拉回版覆盖，检查点文字与两版都不同须存冲突快照，
    /// 绝不静默丢。正文按指纹大小动态分配，不绑具体哈希序——指纹
    /// 字段增删使哈希序翻转时本用例仍成立。
    func testMergeDayPageSameStampTieBreakServerWinsSavesCheckpointSnapshot() {
        let dayKey = "2025-01-01"
        let baseMs = 1735689600000
        let candidateA = BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: baseMs, updatedAtMs: baseMs + 1000, content: "tie break alpha")
        let candidateB = BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: baseMs, updatedAtMs: baseMs + 1000, content: "tie break beta")
        let fingerprintA = BearyEntrySyncStore.contentFingerprint(candidateA)
        let fingerprintB = BearyEntrySyncStore.contentFingerprint(candidateB)
        XCTAssertNotEqual(fingerprintA, fingerprintB)
        let local = fingerprintA < fingerprintB ? candidateA : candidateB
        let server = fingerprintA < fingerprintB ? candidateB : candidateA
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: dayKey, entries: [local]))
        let checkpoint = BearyDraftStore.BearyEditCheckpoint(
            entryId: "e1", accountId: testAccountId, content: "local edited text", title: nil,
            weather: nil, temperature: nil, tags: nil,
            locationName: nil, locationDistrict: nil, locationLatitude: nil, locationLongitude: nil,
            locationCountry: nil, locationRegion: nil, locationCity: nil, locationStreet: nil,
            images: [], quoteId: nil, mentionedUserId: nil, mentionCleared: false,
            updatedAt: Date().timeIntervalSince1970)
        XCTAssertTrue(BearyDraftStore.saveEditCheckpoint(checkpoint, forAccount: testAccountId))
        defer {
            _ = BearyDraftStore.clearEditCheckpoint(entryId: "e1", forAccount: testAccountId)
        }
        let grouped = BearyEntrySyncStore.groupByDay([server])
        XCTAssertTrue(BearyEntrySyncStore.mergeDayPage(accountId: testAccountId, grouped: grouped.grouped))
        XCTAssertEqual(BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: dayKey)?.first?.content, server.content)
        let snapshots = BearySyncConflictSnapshotStore.loadConflictSnapshots(accountId: testAccountId, entryId: "e1")
        XCTAssertEqual(snapshots.count, 1)
        XCTAssertEqual(snapshots.first?.content, "local edited text")
    }

    func testCleanupDaysNotInKeepsSeenDaysAndProgressFile() {
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: "2025-01-01",
                                                 entries: [BearySyncTestHelpers.makeEntry(id: "e1", createdAtMs: 1735689600000)]))
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: testAccountId, dayKey: "2024-12-31",
                                                 entries: [BearySyncTestHelpers.makeEntry(id: "old", createdAtMs: 1735657200000)]))
        let progress = DiarySyncProgress(epoch: 7, writeSequence: 3, before: nil, beforeId: nil,
                                         pageCount: 1, totalFetched: 1,
                                         seenDayKeys: ["2025-01-01"], entryIdsByDay: ["2025-01-01": ["e1"]])
        XCTAssertTrue(BearyEntrySyncStore.saveDiaryProgress(accountId: testAccountId, progress: progress))
        XCTAssertTrue(BearyEntrySyncStore.cleanupDaysNotIn(accountId: testAccountId, seenDayKeys: ["2025-01-01"]))
        XCTAssertNotNil(BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2025-01-01"))
        XCTAssertNil(BearyEntrySyncStore.loadDay(accountId: testAccountId, dayKey: "2024-12-31"))
        // 进度文件不是日文件，不被清理（续跑游标还在）。
        XCTAssertNotNil(BearyEntrySyncStore.loadDiaryProgress(accountId: testAccountId))
    }

    func testCleanupDaysNotInWithNoBucketReturnsTrue() {
        // 本轮零日记、桶都不存在：无可清理即返回 true，不谎报失败。
        XCTAssertTrue(BearyEntrySyncStore.cleanupDaysNotIn(accountId: testAccountId, seenDayKeys: []))
    }

    // MARK: - 01 日记分批进度往返

    func testDiaryProgressRoundTripAndClear() {
        XCTAssertNil(BearyEntrySyncStore.loadDiaryProgress(accountId: testAccountId))
        let progress = DiarySyncProgress(epoch: 7, writeSequence: 3, before: 1735689600000, beforeId: "e1",
                                         pageCount: 2, totalFetched: 100,
                                         seenDayKeys: ["2025-01-01"],
                                         entryIdsByDay: ["2025-01-01": ["e1", "e2"]])
        XCTAssertTrue(BearyEntrySyncStore.saveDiaryProgress(accountId: testAccountId, progress: progress))
        let loaded = BearyEntrySyncStore.loadDiaryProgress(accountId: testAccountId)
        XCTAssertEqual(loaded?.epoch, 7)
        XCTAssertEqual(loaded?.writeSequence, 3)
        XCTAssertEqual(loaded?.before, 1735689600000)
        XCTAssertEqual(loaded?.beforeId, "e1")
        XCTAssertEqual(loaded?.pageCount, 2)
        XCTAssertEqual(loaded?.totalFetched, 100)
        XCTAssertEqual(loaded?.seenDayKeys, ["2025-01-01"])
        XCTAssertEqual(loaded?.entryIdsByDay, ["2025-01-01": ["e1", "e2"]])
        BearyEntrySyncStore.clearDiaryProgress(accountId: testAccountId)
        XCTAssertNil(BearyEntrySyncStore.loadDiaryProgress(accountId: testAccountId))
    }

    // MARK: - 11 任务身份匹配

    func testTaskIdentityRejectsStaleEpochAndGeneration() {
        let identity = BearySyncTaskIdentity(epoch: 5, generation: 2)
        XCTAssertTrue(identity.matches(epoch: 5, generation: 2))
        // 重登/切号（epoch 变）——旧任务回包丢弃。
        XCTAssertFalse(identity.matches(epoch: 6, generation: 2))
        // 新一轮 kick（代次变）——旧任务回包丢弃。
        XCTAssertFalse(identity.matches(epoch: 5, generation: 3))
        XCTAssertFalse(identity.matches(epoch: 6, generation: 3))
    }

    // MARK: - 01 回收站分批持久化

    func testMergeTrashPageAcrossPages() {
        let page1 = [BearySyncTestHelpers.makeTrashItem(id: "t1", deletedAtMs: 1735689600000),
                     BearySyncTestHelpers.makeTrashItem(id: "t2", deletedAtMs: 1735689500000)]
        let page2 = [BearySyncTestHelpers.makeTrashItem(id: "t3", deletedAtMs: 1735689400000)]
        XCTAssertTrue(BearyTrashSyncStore.mergeTrashPage(accountId: testAccountId, items: page1))
        XCTAssertTrue(BearyTrashSyncStore.mergeTrashPage(accountId: testAccountId, items: page2))
        XCTAssertEqual(BearyTrashSyncStore.loadAll(accountId: testAccountId)?.map({ $0.id }), ["t1", "t2", "t3"])
        // 重复合并同一页幂等。
        XCTAssertTrue(BearyTrashSyncStore.mergeTrashPage(accountId: testAccountId, items: page1))
        XCTAssertEqual(BearyTrashSyncStore.loadAll(accountId: testAccountId)?.count, 3)
    }

    func testMergeTrashPageNeverDeletesStaleItems() {
        XCTAssertTrue(BearyTrashSyncStore.saveAll(accountId: testAccountId, items: [BearySyncTestHelpers.makeTrashItem(id: "stale", deletedAtMs: 1735689600000)]))
        XCTAssertTrue(BearyTrashSyncStore.mergeTrashPage(accountId: testAccountId, items: [BearySyncTestHelpers.makeTrashItem(id: "fresh", deletedAtMs: 1735689700000)]))
        XCTAssertEqual(Set(BearyTrashSyncStore.loadAll(accountId: testAccountId)?.map({ $0.id }) ?? []), ["stale", "fresh"])
    }

    func testFinalizeTrashDropsUnseenItems() {
        XCTAssertTrue(BearyTrashSyncStore.saveAll(accountId: testAccountId, items: [
            BearySyncTestHelpers.makeTrashItem(id: "t1", deletedAtMs: 1735689600000),
            BearySyncTestHelpers.makeTrashItem(id: "t2", deletedAtMs: 1735689500000),
            BearySyncTestHelpers.makeTrashItem(id: "t3", deletedAtMs: 1735689400000),
        ]))
        XCTAssertTrue(BearyTrashSyncStore.finalizeTrash(accountId: testAccountId, seenIds: ["t1", "t3"]))
        XCTAssertEqual(BearyTrashSyncStore.loadAll(accountId: testAccountId)?.map({ $0.id }), ["t1", "t3"])
        // 精确集合为空时写空数组文件（“已同步、回收站为空”），不删文件。
        XCTAssertTrue(BearyTrashSyncStore.finalizeTrash(accountId: testAccountId, seenIds: []))
        XCTAssertEqual(BearyTrashSyncStore.loadAll(accountId: testAccountId)?.count, 0)
    }

    func testTrashProgressRoundTripAndClear() {
        XCTAssertNil(BearyTrashSyncStore.loadTrashProgress(accountId: testAccountId))
        let progress = TrashSyncProgress(epoch: 7, writeSequence: 3, before: "1735689600000", beforeId: "t1",
                                         pageCount: 1, totalFetched: 50, seenIds: ["t1", "t2"])
        XCTAssertTrue(BearyTrashSyncStore.saveTrashProgress(accountId: testAccountId, progress: progress))
        let loaded = BearyTrashSyncStore.loadTrashProgress(accountId: testAccountId)
        XCTAssertEqual(loaded?.epoch, 7)
        XCTAssertEqual(loaded?.writeSequence, 3)
        XCTAssertEqual(loaded?.before, "1735689600000")
        XCTAssertEqual(loaded?.beforeId, "t1")
        XCTAssertEqual(loaded?.seenIds, ["t1", "t2"])
        BearyTrashSyncStore.clearTrashProgress(accountId: testAccountId)
        XCTAssertNil(BearyTrashSyncStore.loadTrashProgress(accountId: testAccountId))
    }

    // MARK: - 审计新一轮 P1-1：断点启动标识往返与旧版文件兼容

    func testSyncProgressLaunchTokenRoundTripAndLegacyNil() {
        // 新版：盖上启动标识的进度落盘再读回，标识原样保留（续跑时凭它认同启动）。
        let token = BearySyncLaunchIdentity.token
        XCTAssertFalse(token.isEmpty)
        var diary = DiarySyncProgress(epoch: 7, writeSequence: 3, before: nil, beforeId: nil,
                                      pageCount: 1, totalFetched: 1,
                                      seenDayKeys: ["2025-01-01"], entryIdsByDay: ["2025-01-01": ["e1"]])
        diary.launchToken = token
        XCTAssertTrue(BearyEntrySyncStore.saveDiaryProgress(accountId: testAccountId, progress: diary))
        XCTAssertEqual(BearyEntrySyncStore.loadDiaryProgress(accountId: testAccountId)?.launchToken, token)
        var trash = TrashSyncProgress(epoch: 7, writeSequence: 3, before: "1735689600000", beforeId: "t1",
                                      pageCount: 1, totalFetched: 50, seenIds: ["t1", "t2"])
        trash.launchToken = token
        XCTAssertTrue(BearyTrashSyncStore.saveTrashProgress(accountId: testAccountId, progress: trash))
        XCTAssertEqual(BearyTrashSyncStore.loadTrashProgress(accountId: testAccountId)?.launchToken, token)
        // 旧版：修法前落盘的文件没有 launchToken 键，解码为 nil——与本启动
        // 标识比对不上，续跑时作废（正好清掉可能已误认的旧进度）。
        let legacyDiaryJSON = """
        {"epoch":7,"writeSequence":3,"before":null,"beforeId":null,"pageCount":1,"totalFetched":1,"seenDayKeys":["2025-01-01"],"entryIdsByDay":{"2025-01-01":["e1"]}}
        """
        let legacyDiary = try! JSONDecoder().decode(DiarySyncProgress.self, from: Data(legacyDiaryJSON.utf8))
        XCTAssertNil(legacyDiary.launchToken)
        let legacyTrashJSON = """
        {"epoch":7,"writeSequence":3,"before":"1735689600000","beforeId":"t1","pageCount":1,"totalFetched":50,"seenIds":["t1","t2"]}
        """
        let legacyTrash = try! JSONDecoder().decode(TrashSyncProgress.self, from: Data(legacyTrashJSON.utf8))
        XCTAssertNil(legacyTrash.launchToken)
        BearyEntrySyncStore.clearDiaryProgress(accountId: testAccountId)
        BearyTrashSyncStore.clearTrashProgress(accountId: testAccountId)
    }

    // MARK: - 真实进度计数（Li 2026-12-21）

    func testNamesOnlyAndReissuedIDsNeverFillTheLiveSeam() {
        var work = BearySyncWorkProgress()
        work.registerUpload(ids: ["upload-only"])
        work.completeUpload(ids: ["upload-only"])
        XCTAssertNil(work.seamProgress.uploadFraction)
        XCTAssertEqual(work.seamProgress.processedCount, 0)
        work.noteDownloaded(ids: ["mirror"])
        for _ in 0..<3 {
            work.registerUpload(ids: ["a"])
            work.completeUpload(ids: ["a"])
            work.registerUpload(ids: ["a"])
            XCTAssertEqual(work.uploadFraction, 1)
            XCTAssertNil(work.seamProgress.uploadFraction)
            XCTAssertEqual(work.seamProgress.processedCount, 1)
        }
    }

    func testSyncWorkProgressUploadFractionAndCounts() {
        var progress = BearySyncWorkProgress()
        // 无待发登记：无分母不画比例，计数为零。
        XCTAssertNil(progress.uploadFraction)
        XCTAssertEqual(progress.processedCount, 0)
        // 登记待发集合，重复登记按 id 去重不虚增分母。
        progress.registerUpload(ids: ["a", "b", "c", "d"])
        progress.registerUpload(ids: ["c", "d"])
        XCTAssertEqual(progress.uploadFraction, 0)
        // 服务端确认两条：真完成率一半；未登记的确认不虚增。
        progress.completeUpload(ids: ["a", "b", "zzz"])
        XCTAssertEqual(progress.uploadFraction, 0.5)
        XCTAssertEqual(progress.processedCount, 2)
        // 新待发登记进来分母变大，比例如实回退，不钳制。
        progress.registerUpload(ids: ["e", "f", "g", "h"])
        XCTAssertEqual(progress.uploadFraction, 0.25)
        // 下载只数已处理项数（按 id 去重），不进比例分母。
        progress.noteDownloaded(ids: ["x", "y"])
        progress.noteDownloaded(ids: ["y", "z"])
        XCTAssertEqual(progress.processedCount, 5)
        XCTAssertEqual(progress.uploadFraction, 0.25)
        // 全部确认才满格。
        progress.completeUpload(ids: ["c", "d", "e", "f", "g", "h"])
        XCTAssertEqual(progress.uploadFraction, 1)
    }
}

// In-memory counterexamples. No store access, account purge or network setup.
final class BearySyncSeamEvidenceTests: XCTestCase {
    private let save = #"{"entryId":"a","op":"save","attempts":0,"nextRetryAtMs":0,"updatedAtMs":1}"#

    func testConfirmedSaveLeavesAnUndecodableDeleteBehind() throws {
        let badDelete = #"{"entryId":"b","op":"delete","attempts":"broken"}"#
        let data = Data("[\(save),\(badDelete)]".utf8)
        let result = try XCTUnwrap(BearyStoreSchema.decodeArray(
            BearySyncOutbox.Item.self, from: data, decoder: JSONDecoder()))
        XCTAssertEqual(result.items.map(\.entryId), ["a"])
        XCTAssertEqual(result.badRawItems.count, 1)
        let remaining = result.items.filter { !($0.entryId == "a" && $0.op == .save) }
        XCTAssertTrue(remaining.isEmpty)
        XCTAssertThrowsError(try JSONDecoder().decode([BearySyncOutbox.Item].self, from: data))
    }

    func testDistinctOperationsOnSameIDCollapseInAnIDProjection() throws {
        let delete = save.replacingOccurrences(of: "save", with: "delete")
        let data = Data("[\(save),\(delete)]".utf8)
        let result = try XCTUnwrap(BearyStoreSchema.decodeArray(
            BearySyncOutbox.Item.self, from: data, decoder: JSONDecoder()))
        XCTAssertEqual(result.items.map(\.op), [.save, .delete])
        XCTAssertEqual(Set(result.items.map(\.entryId)).count, 1)
    }

    func testBrokenAndPartialRefetchAreNotCleanEmptyArrays() throws {
        typealias Row = BearyEntrySyncStore.PendingPublishRefetch
        let decoder = JSONDecoder()
        XCTAssertNil(BearyStoreSchema.decodeArray(Row.self, from: Data("[".utf8), decoder: decoder))
        let bad = Data(#"{"schemaVersion":1,"items":[{"entryId":"x"}]}"#.utf8)
        let filtered = try XCTUnwrap(BearyStoreSchema.decodeArray(Row.self, from: bad, decoder: decoder))
        XCTAssertTrue(filtered.items.isEmpty)
        XCTAssertEqual(filtered.badRawItems.count, 1)
        let clean = try XCTUnwrap(BearyStoreSchema.decodeArray(Row.self, from: Data("[]".utf8), decoder: decoder))
        XCTAssertEqual(clean.items, filtered.items)
        XCTAssertTrue(clean.badRawItems.isEmpty)
    }

    func testNameOnlyCompletionCannotDistinguishABAOrDelayedReply() {
        var work = BearySyncWorkProgress()
        XCTAssertNil(work.uploadFraction)
        work.registerUpload(ids: ["same"])
        work.completeUpload(ids: ["same"])
        work.registerUpload(ids: ["same"]) // another version of the same record
        XCTAssertEqual(work.uploadFraction, 1)
        var newWork = BearySyncWorkProgress()
        newWork.registerUpload(ids: ["same"])
        XCTAssertEqual(newWork.uploadFraction, 0) // lost acknowledgement
        newWork.completeUpload(ids: ["same"]) // old callback only supplies names
        XCTAssertEqual(newWork, work)
        let original = BearySyncTaskIdentity(epoch: 3, generation: 1)
        for generation in 2...4 {
            XCTAssertFalse(original.matches(epoch: 3, generation: generation))
        }
        XCTAssertFalse(original.matches(epoch: 5, generation: 1))
    }
}
