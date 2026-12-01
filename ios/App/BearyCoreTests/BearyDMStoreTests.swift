import XCTest

// 审计四轮 01/17：DMStore 纯存储核心＋真实文件故障路径。
// 测试 target 无宿主 App，直接把 BearyDMStore.swift 与 BearyAPI.swift 编进来；
// BearyDMStore.testBaseDirectory 指到临时目录，跑真实文件的损坏/写盘失败/切号路径。
final class BearyDMStoreTests: XCTestCase {

    private var tmpDir: URL!

    override func setUp() {
        super.setUp()
        tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("beary-dmstore-tests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true, attributes: nil)
        BearyDMStore.testBaseDirectory = tmpDir
    }

    override func tearDown() {
        BearyDMStore.testBaseDirectory = nil
        if let tmpDir = tmpDir {
            try? FileManager.default.removeItem(at: tmpDir)
        }
        super.tearDown()
    }

    private func peer(id: Int) -> BearyAPI.FriendUser {
        BearyAPI.FriendUser(id: id, displayName: "对方", handle: "peer", avatarUrl: nil, createdAt: nil)
    }

    private func message(id: Int, senderId: Int = 99, body: String) -> BearyAPI.DMMessage {
        BearyAPI.DMMessage(id: id, senderId: senderId, body: body, createdAt: 1793000000000)
    }

    private func storeFile(accountId: Int) -> URL {
        tmpDir.appendingPathComponent("beary_dm_\(accountId).json")
    }

    private func backupFiles(accountId: Int) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: tmpDir.path)) ?? []
        return names.filter { $0.hasPrefix("beary_dm_\(accountId).json.corrupt-") && $0.hasSuffix(".bak") }
            .sorted().map { tmpDir.appendingPathComponent($0) }
    }

    private func saveMessages(accountId: Int, peer peerId: Int, messages: [BearyAPI.DMMessage]) -> [BearyAPI.DMMessage] {
        let exp = expectation(description: "saveMessages")
        var merged: [BearyAPI.DMMessage] = []
        BearyDMStore.saveMessages(accountId: accountId, peer: peer(id: peerId), messages: messages) { result, _ in
            merged = result
            exp.fulfill()
        }
        waitForExpectations(timeout: 30)
        return merged
    }

    // MARK: - 纯核心：编解码与合并

    func testCoreDecodeDistinguishesMissingCorruptLoaded() {
        if case .missing = BearyDMStoreCore.decode(nil) {} else { XCTFail("nil 应为 missing") }
        if case .corrupt = BearyDMStoreCore.decode(Data("不是 json".utf8)) {} else { XCTFail("垃圾应为 corrupt") }
        if case .corrupt = BearyDMStoreCore.decode(Data()) {} else { XCTFail("空数据应为 corrupt") }
        let store: [String: BearyDMStore.StoredConversation] = [
            "5": BearyDMStore.StoredConversation(
                peer: BearyDMStore.StoredPeer(id: 5, displayName: "对方", handle: "peer", avatarUrl: nil),
                messages: [BearyDMStore.StoredMessage(id: 1, senderId: 99, body: "你好", createdAt: 1793000000000)])
        ]
        guard let data = BearyDMStoreCore.encode(store) else { XCTFail("编码不应失败"); return }
        if case .loaded(let decoded) = BearyDMStoreCore.decode(data) {
            XCTAssertEqual(decoded["5"]?.messages.first?.body, "你好")
        } else {
            XCTFail("合法 JSON 应为 loaded")
        }
    }

    func testCoreMergeServerWinsOnSameId() {
        let local: [String: BearyDMStore.StoredConversation] = [
            "5": BearyDMStore.StoredConversation(
                peer: BearyDMStore.StoredPeer(id: 5, displayName: "旧名", handle: "peer", avatarUrl: nil),
                messages: [
                    BearyDMStore.StoredMessage(id: 1, senderId: 99, body: "旧正文", createdAt: 1793000000000),
                    BearyDMStore.StoredMessage(id: 2, senderId: 5, body: "本地独有", createdAt: 1793000001000)
                ])
        ]
        let merged = BearyDMStoreCore.merge(local, peer: peer(id: 5), messages: [message(id: 1, body: "新正文")])
        let rows = merged["5"]?.messages ?? []
        XCTAssertEqual(rows.map { $0.id }, [1, 2])
        XCTAssertEqual(rows.first?.body, "新正文")
        XCTAssertEqual(rows.last?.body, "本地独有")
        XCTAssertEqual(merged["5"]?.peer.displayName, "对方")
    }

    /// 私信发图（2026-11-29）：合并透传图片字段（key／宽高／签名链接），
    /// 服务端行覆盖本地同 id 行时图片字段以服务端为准；旧文件无此键时
    /// 默认 nil，不影响解码。
    func testCoreMergePreservesImageFields() {
        let imageMessage = BearyAPI.DMMessage(id: 7, senderId: 5, body: "", createdAt: 1793000000000,
                                              imageKey: "5/1793000000000_ab12cd34.heic", imageW: 1200, imageH: 1600,
                                              imageUrl: "https://teddyhn.com/beary/api/images/5/1793000000000_ab12cd34.heic?exp=1&sig=2",
                                              thumbUrl: "https://teddyhn.com/beary/api/images/5/1793000000000_ab12cd34.heic_t?exp=1&sig=2")
        let merged = BearyDMStoreCore.merge([:], peer: peer(id: 5), messages: [imageMessage])
        let row = merged["5"]?.messages.first
        XCTAssertEqual(row?.imageKey, "5/1793000000000_ab12cd34.heic")
        XCTAssertEqual(row?.imageW, 1200)
        XCTAssertEqual(row?.imageH, 1600)
        XCTAssertEqual(row?.imageUrl, imageMessage.imageUrl)
        XCTAssertEqual(row?.thumbUrl, imageMessage.thumbUrl)
        // 编解码往返：图片字段落盘再读回不丢；旧文件（无图片键）仍能解出。
        guard let data = BearyDMStoreCore.encode(merged),
              case .loaded(let decoded) = BearyDMStoreCore.decode(data) else {
            XCTFail()
            return
        }
        XCTAssertEqual(decoded["5"]?.messages.first?.imageKey, "5/1793000000000_ab12cd34.heic")
        let legacy = Data("{\"5\":{\"peer\":{\"id\":5},\"messages\":[{\"id\":1,\"senderId\":99,\"body\":\"legacy\",\"createdAt\":1793000000000}]}}".utf8)
        if case .loaded(let legacyDecoded) = BearyDMStoreCore.decode(legacy) {
            XCTAssertNil(legacyDecoded["5"]?.messages.first?.imageKey)
        } else {
            XCTFail()
        }
    }

    /// 私信发图（2026-11-29）：待发图片字段（key／宽高）编解码往返不丢。
    func testPendingImageFieldsRoundTrip() {
        let pending = BearyDMStore.PendingSend(localKey: "pending-image-1", peerId: 5, body: "", createdAt: 1793000000000, status: .sending,
                                               imageKey: "1/1793000000000_ab12cd34.jpg", imageW: 1600, imageH: 1200)
        guard let data = BearyDMStoreCore.encodePendings([pending]),
              let decoded = BearyDMStoreCore.decodePendings(data) else {
            XCTFail()
            return
        }
        XCTAssertEqual(decoded.first?.imageKey, "1/1793000000000_ab12cd34.jpg")
        XCTAssertEqual(decoded.first?.imageW, 1600)
        XCTAssertEqual(decoded.first?.imageH, 1200)
    }

    // MARK: - 真实文件：损坏不覆盖

    func testCorruptFileIsNotOverwritten() {
        let accountId = 9001
        let garbage = Data("这不是 JSON，文件已损坏".utf8)
        try? garbage.write(to: storeFile(accountId: accountId))
        let merged = saveMessages(accountId: accountId, peer: 5, messages: [message(id: 10, body: "新消息")])
        // 损坏时只回本次服务端新消息，不写盘。
        XCTAssertEqual(merged.map { $0.id }, [10])
        // 原文件一字未动。
        let after = try? Data(contentsOf: storeFile(accountId: accountId))
        XCTAssertEqual(after, garbage)
        // 备份已留一份，内容与原文件一致（先守住再取下标，免得断言失败后直接崩溃）。
        let backups = backupFiles(accountId: accountId)
        XCTAssertEqual(backups.count, 1)
        guard let backup = backups.first else { XCTFail("应留一份损坏备份"); return }
        let backupData = try? Data(contentsOf: backup)
        XCTAssertEqual(backupData, garbage)
        XCTAssertTrue(BearyDMStore.isStoreCorrupt(accountId: accountId))
        // 再存一次：备份不重复刷，原文件仍不动。
        _ = saveMessages(accountId: accountId, peer: 5, messages: [message(id: 11, body: "又一条")])
        XCTAssertEqual(backupFiles(accountId: accountId).count, 1)
        let afterSecond = try? Data(contentsOf: storeFile(accountId: accountId))
        XCTAssertEqual(afterSecond, garbage)
    }

    // MARK: - 第 17 轮 #9：persistMessages（损坏检查＋合并＋写盘合一）

    func testPersistMessagesMergesTwoPagesOnHealthyStore() {
        let accountId = 9030
        // 第一页 5 条，第二页（更早）另 5 条：两页合并无丢、按 id 升序。
        let exp1 = expectation(description: "persist page 1")
        var first: [BearyAPI.DMMessage] = []
        var firstSaved = false
        BearyDMStore.persistMessages(accountId: accountId, peer: peer(id: 5), messages: (1...5).map { message(id: $0, body: "新 \($0)") }) { outcome in
            if case .merged(let merged, let saved) = outcome { first = merged; firstSaved = saved }
            exp1.fulfill()
        }
        waitForExpectations(timeout: 30)
        XCTAssertTrue(firstSaved)
        XCTAssertEqual(first.map { $0.id }, [1, 2, 3, 4, 5])
        let exp2 = expectation(description: "persist page 2")
        var second: [BearyAPI.DMMessage] = []
        var secondSaved = false
        BearyDMStore.persistMessages(accountId: accountId, peer: peer(id: 5), messages: (6...10).map { message(id: $0, body: "旧 \($0)") }) { outcome in
            if case .merged(let merged, let saved) = outcome { second = merged; secondSaved = saved }
            exp2.fulfill()
        }
        waitForExpectations(timeout: 30)
        XCTAssertTrue(secondSaved)
        XCTAssertEqual(second.map { $0.id }, [1, 2, 3, 4, 5, 6, 7, 8, 9, 10])
        // 磁盘上的库同样是两页合并后的 10 条。
        if case .loaded(let all) = BearyDMStore.loadAll(accountId: accountId) {
            XCTAssertEqual(all["5"]?.messages.map { $0.id }, [1, 2, 3, 4, 5, 6, 7, 8, 9, 10])
        } else {
            XCTFail("健康库应能读出两页合并结果")
        }
    }

    // 无变化短路：空批／重复批不写盘（测量 #1817：24/24 空批与重复批都整文件重写）。
    func testPersistMessagesSkipsWriteWhenNothingChanged() {
        let accountId = 9032
        let batch = (1...5).map { message(id: $0, body: "新 \($0)") }
        let exp1 = expectation(description: "persist first batch")
        var firstSaved = false
        BearyDMStore.persistMessages(accountId: accountId, peer: peer(id: 5), messages: batch) { outcome in
            if case .merged(_, let saved) = outcome { firstSaved = saved }
            exp1.fulfill()
        }
        waitForExpectations(timeout: 30)
        XCTAssertTrue(firstSaved)
        let bytesAfterFirst = try? Data(contentsOf: storeFile(accountId: accountId))
        let mtimeAfterFirst = try? FileManager.default.attributesOfItem(atPath: storeFile(accountId: accountId).path)[.modificationDate] as? Date
        XCTAssertNotNil(bytesAfterFirst)
        XCTAssertNotNil(mtimeAfterFirst)
        // 空批：不写盘（字节与 mtime 都不动），仍回 saved=true——磁盘上已是同一份内容。
        let expEmpty = expectation(description: "persist empty batch")
        var emptySaved = false
        BearyDMStore.persistMessages(accountId: accountId, peer: peer(id: 5), messages: []) { outcome in
            if case .merged(_, let saved) = outcome { emptySaved = saved }
            expEmpty.fulfill()
        }
        waitForExpectations(timeout: 30)
        XCTAssertTrue(emptySaved)
        XCTAssertEqual(try? Data(contentsOf: storeFile(accountId: accountId)), bytesAfterFirst)
        XCTAssertEqual(try? FileManager.default.attributesOfItem(atPath: storeFile(accountId: accountId).path)[.modificationDate] as? Date, mtimeAfterFirst)
        // 重复批：同样不写盘。
        let expDup = expectation(description: "persist duplicate batch")
        var dupSaved = false
        BearyDMStore.persistMessages(accountId: accountId, peer: peer(id: 5), messages: batch) { outcome in
            if case .merged(_, let saved) = outcome { dupSaved = saved }
            expDup.fulfill()
        }
        waitForExpectations(timeout: 30)
        XCTAssertTrue(dupSaved)
        XCTAssertEqual(try? Data(contentsOf: storeFile(accountId: accountId)), bytesAfterFirst)
        XCTAssertEqual(try? FileManager.default.attributesOfItem(atPath: storeFile(accountId: accountId).path)[.modificationDate] as? Date, mtimeAfterFirst)
        // 有新消息时照常写盘。
        let expNew = expectation(description: "persist new batch")
        var newSaved = false
        BearyDMStore.persistMessages(accountId: accountId, peer: peer(id: 5), messages: [message(id: 6, body: "新 6")]) { outcome in
            if case .merged(_, let saved) = outcome { newSaved = saved }
            expNew.fulfill()
        }
        waitForExpectations(timeout: 30)
        XCTAssertTrue(newSaved)
        if case .loaded(let all) = BearyDMStore.loadAll(accountId: accountId) {
            XCTAssertEqual(all["5"]?.messages.map { $0.id }, [1, 2, 3, 4, 5, 6])
        } else {
            XCTFail("有新消息后磁盘上应有 6 条")
        }
    }

    func testPersistMessagesCorruptStoreReturnsFreshOnly() {
        let accountId = 9031
        let garbage = Data("这不是 JSON，文件已损坏".utf8)
        try? garbage.write(to: storeFile(accountId: accountId))
        let exp = expectation(description: "persist corrupt")
        var gotCorrupt = false
        var fresh: [BearyAPI.DMMessage] = []
        BearyDMStore.persistMessages(accountId: accountId, peer: peer(id: 5), messages: [message(id: 10, body: "新消息")]) { outcome in
            if case .corrupt(let rows) = outcome { gotCorrupt = true; fresh = rows }
            exp.fulfill()
        }
        waitForExpectations(timeout: 30)
        XCTAssertTrue(gotCorrupt)
        // 损坏时只回本次新消息，不写盘。
        XCTAssertEqual(fresh.map { $0.id }, [10])
        let after = try? Data(contentsOf: storeFile(accountId: accountId))
        XCTAssertEqual(after, garbage)
        // 恰一份备份，损坏态已登记。
        XCTAssertEqual(backupFiles(accountId: accountId).count, 1)
        XCTAssertTrue(BearyDMStore.isStoreCorrupt(accountId: accountId))
    }

    // MARK: - 第十轮 V-Data：异步版 isCorrupt（读盘只在 ioQueue 上做）

    func testAsyncIsCorruptDetectsCorruptFileAndRegisters() {
        let accountId = 9011
        let garbage = Data("这不是 JSON，文件已损坏".utf8)
        try? garbage.write(to: storeFile(accountId: accountId))
        let exp = expectation(description: "async isCorrupt corrupt")
        var corrupt = false
        BearyDMStore.isCorrupt(accountId: accountId) { value in
            corrupt = value
            exp.fulfill()
        }
        waitForExpectations(timeout: 30)
        XCTAssertTrue(corrupt)
        // 异步检查同样登记损坏态：空态判断经 isStoreCorrupt 读到同一结论，
        // 且只留一份损坏备份、原文件一字未动。
        XCTAssertTrue(BearyDMStore.isStoreCorrupt(accountId: accountId))
        XCTAssertEqual(backupFiles(accountId: accountId).count, 1)
        XCTAssertEqual(try? Data(contentsOf: storeFile(accountId: accountId)), garbage)
    }

    func testAsyncIsCorruptReturnsFalseForHealthyOrMissingFile() {
        let healthyId = 9012
        _ = saveMessages(accountId: healthyId, peer: 5, messages: [message(id: 10, body: "你好")])
        let expHealthy = expectation(description: "async isCorrupt healthy")
        var healthyCorrupt = true
        BearyDMStore.isCorrupt(accountId: healthyId) { value in
            healthyCorrupt = value
            expHealthy.fulfill()
        }
        waitForExpectations(timeout: 30)
        XCTAssertFalse(healthyCorrupt)
        XCTAssertFalse(BearyDMStore.isStoreCorrupt(accountId: healthyId))
        // 无文件（新库）同样不算损坏。
        let expMissing = expectation(description: "async isCorrupt missing")
        var missingCorrupt = true
        BearyDMStore.isCorrupt(accountId: 9013) { value in
            missingCorrupt = value
            expMissing.fulfill()
        }
        waitForExpectations(timeout: 30)
        XCTAssertFalse(missingCorrupt)
    }

    func testWriteFailureReturnsFalse() {
        // 根目录本身是个普通文件：建目录失败，写盘必然失败。
        let blocker = tmpDir.appendingPathComponent("blocker")
        try? Data("占位".utf8).write(to: blocker)
        BearyDMStore.testBaseDirectory = blocker
        XCTAssertFalse(BearyDMStore.saveAll([:], accountId: 9002))
        if case .missing = BearyDMStore.loadAll(accountId: 9002) {} else {
            XCTFail("写不进盘的文件应按 missing 处理，不当成损坏")
        }
        // 写盘失败也不得把账号记成损坏。
        XCTAssertFalse(BearyDMStore.isStoreCorrupt(accountId: 9002))
        // 写盘失败不影响界面：本次服务端消息照常返回，只是没落盘。
        let merged = saveMessages(accountId: 9002, peer: 5, messages: [message(id: 10, body: "新消息")])
        XCTAssertEqual(merged.map { $0.id }, [10])
        XCTAssertFalse(FileManager.default.fileExists(atPath: blocker.appendingPathComponent("beary_dm_9002.json").path))
    }

    // MARK: - 真实文件：切号隔离

    func testAccountSwitchDoesNotCrossContaminate() {
        let first = 9003
        let second = 9004
        // 两号交错写入（模拟切号中先后回包），串行队列内按到达顺序落盘。
        let exp1 = expectation(description: "save first")
        let exp2 = expectation(description: "save second")
        BearyDMStore.saveMessages(accountId: first, peer: peer(id: 5), messages: [message(id: 10, body: "一号的消息")]) { _, _ in exp1.fulfill() }
        BearyDMStore.saveMessages(accountId: second, peer: peer(id: 6), messages: [message(id: 20, body: "二号的消息")]) { _, _ in exp2.fulfill() }
        waitForExpectations(timeout: 30)
        // 各号只读到自己的文件。
        if case .loaded(let allFirst) = BearyDMStore.loadAll(accountId: first) {
            XCTAssertEqual(allFirst.keys.sorted(), ["5"])
        } else {
            XCTFail("一号应读到自己的会话")
        }
        if case .loaded(let allSecond) = BearyDMStore.loadAll(accountId: second) {
            XCTAssertEqual(allSecond.keys.sorted(), ["6"])
        } else {
            XCTFail("二号应读到自己的会话")
        }
        // 会话列表合并也不串号：二号看不到一号仅本地有的对方。
        let merged = BearyDMStore.mergedConversations(server: [], accountId: second)
        XCTAssertEqual(merged.compactMap { $0.peer?.id }, [6])
    }

    // MARK: - 真实文件：恢复与丢弃

    func testRestoreCorruptBackup() {
        let accountId = 9005
        // 先存一份好的，再把主文件写坏、把好备份放到“最新”位置。
        _ = saveMessages(accountId: accountId, peer: 5, messages: [message(id: 10, body: "好消息")])
        guard let goodData = try? Data(contentsOf: storeFile(accountId: accountId)) else {
            XCTFail("应先有合法文件"); return
        }
        let futureBak = tmpDir.appendingPathComponent("beary_dm_\(accountId).json.corrupt-9999999999.bak")
        try? goodData.write(to: futureBak)
        try? Data("坏了".utf8).write(to: storeFile(accountId: accountId))
        // 触发一次读取，确认损坏态、原文件不动。
        if case .corrupt = BearyDMStore.loadAll(accountId: accountId) {} else {
            XCTFail("写坏后应为 corrupt")
        }
        XCTAssertTrue(BearyDMStore.isStoreCorrupt(accountId: accountId))
        // 恢复：用好备份覆盖坏文件。
        let exp = expectation(description: "restore")
        var restored = false
        BearyDMStore.restoreCorruptBackup(accountId: accountId) { ok in
            restored = ok
            exp.fulfill()
        }
        waitForExpectations(timeout: 30)
        XCTAssertTrue(restored)
        XCTAssertFalse(BearyDMStore.isStoreCorrupt(accountId: accountId))
        if case .loaded(let all) = BearyDMStore.loadAll(accountId: accountId) {
            XCTAssertEqual(all["5"]?.messages.first?.body, "好消息")
        } else {
            XCTFail("恢复后应能读出好消息")
        }
    }

    func testDiscardCorruptStore() {
        let accountId = 9006
        try? Data("坏了".utf8).write(to: storeFile(accountId: accountId))
        if case .corrupt = BearyDMStore.loadAll(accountId: accountId) {} else {
            XCTFail("应为 corrupt")
        }
        XCTAssertEqual(backupFiles(accountId: accountId).count, 1)
        let exp = expectation(description: "discard")
        var discarded = false
        BearyDMStore.discardCorruptStore(accountId: accountId) { ok in
            discarded = ok
            exp.fulfill()
        }
        waitForExpectations(timeout: 30)
        XCTAssertTrue(discarded)
        XCTAssertFalse(FileManager.default.fileExists(atPath: storeFile(accountId: accountId).path))
        XCTAssertFalse(BearyDMStore.isStoreCorrupt(accountId: accountId))
        // 丢弃后重新同步即重建：再存一条就写出新文件。
        let merged = saveMessages(accountId: accountId, peer: 5, messages: [message(id: 10, body: "重建后")])
        XCTAssertEqual(merged.map { $0.id }, [10])
        XCTAssertTrue(FileManager.default.fileExists(atPath: storeFile(accountId: accountId).path))
        // 没有损坏态时丢弃返回 false。
        let exp2 = expectation(description: "discard again")
        var discardedAgain = true
        BearyDMStore.discardCorruptStore(accountId: accountId) { ok in
            discardedAgain = ok
            exp2.fulfill()
        }
        waitForExpectations(timeout: 30)
        XCTAssertFalse(discardedAgain)
    }

    // MARK: - 待发存储（审计四轮增量 12）

    private func pendingFile(accountId: Int) -> URL {
        tmpDir.appendingPathComponent("beary_dm_pending_\(accountId).json")
    }

    private func pendingBackupFiles(accountId: Int) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: tmpDir.path)) ?? []
        return names.filter { $0.hasPrefix("beary_dm_pending_\(accountId).json.corrupt-") && $0.hasSuffix(".bak") }
            .sorted().map { tmpDir.appendingPathComponent($0) }
    }

    /// 同一 ioQueue 串行执行：先排队的 savePending 一定先于本次 loadPendings 落盘。
    private func loadPendings(accountId: Int, peerId: Int) -> [BearyDMStore.PendingSend] {
        let exp = expectation(description: "loadPendings")
        var result: [BearyDMStore.PendingSend] = []
        BearyDMStore.loadPendings(accountId: accountId, peerId: peerId) { list in
            result = list
            exp.fulfill()
        }
        // 审计四轮增量 12：超时 30 秒——#935 教训：CI 冷启动下纯同步用例也跑过 4.5 秒，5 秒太贴边。
        waitForExpectations(timeout: 30)
        return result
    }

    func testPendingCoreRoundTrip() {
        let p1 = BearyDMStore.PendingSend(localKey: "k1", peerId: 5, body: "你好", createdAt: 1000, status: .sending)
        let p2 = BearyDMStore.PendingSend(localKey: "k2", peerId: 5, body: "在吗", createdAt: 2000, status: .failed)
        guard let data = BearyDMStoreCore.encodePendings([p1, p2]),
              let decoded = BearyDMStoreCore.decodePendings(data) else {
            XCTFail("待发编解码应成功")
            return
        }
        XCTAssertEqual(decoded.map { $0.localKey }, ["k1", "k2"])
        // 同 localKey 覆盖（改状态不增行）。
        let p1Failed = BearyDMStore.PendingSend(localKey: "k1", peerId: 5, body: "你好", createdAt: 1000, status: .failed)
        let upserted = BearyDMStoreCore.upsertPending(decoded, p1Failed)
        XCTAssertEqual(upserted.count, 2)
        XCTAssertEqual(upserted.first(where: { $0.localKey == "k1" })?.status, .failed)
        // 删指定 key，不动其他。
        let kept = BearyDMStoreCore.removePending(upserted, localKey: "k1")
        XCTAssertEqual(kept.map { $0.localKey }, ["k2"])
        // 坏 JSON → nil（调用方复制备份保留原文件）。
        XCTAssertNil(BearyDMStoreCore.decodePendings(Data("不是 json".utf8)))
    }

    func testPendingFileSurvivesMainStoreCorruption() {
        let accountId = 9010
        // 主库先写坏：待发是独立文件，仍可读写、不被损坏保护锁住。
        try? Data("坏了".utf8).write(to: storeFile(accountId: accountId))
        if case .corrupt = BearyDMStore.loadAll(accountId: accountId) {} else {
            XCTFail("主库应为 corrupt")
        }
        BearyDMStore.savePending(.init(localKey: "k1", peerId: 5, body: "待发", createdAt: 1000, status: .sending), accountId: accountId)
        let list = loadPendings(accountId: accountId, peerId: 5)
        XCTAssertEqual(list.map { $0.body }, ["待发"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: pendingFile(accountId: accountId).path))
    }

    func testPendingFileCorruptIsPreservedAsBak() {
        let accountId = 9011
        try? Data("坏了".utf8).write(to: pendingFile(accountId: accountId))
        // 损坏待发文件 → 读回空，原文件不动、另存一份 .bak（不丢记录、不阻塞）。
        XCTAssertEqual(loadPendings(accountId: accountId, peerId: 5).count, 0)
        XCTAssertEqual(pendingBackupFiles(accountId: accountId).count, 1)
        XCTAssertEqual(try? Data(contentsOf: pendingBackupFiles(accountId: accountId)[0]), Data("坏了".utf8))
        XCTAssertEqual(try? Data(contentsOf: pendingFile(accountId: accountId)), Data("坏了".utf8))
        // 损坏后写盘禁：新待发不落盘，原文件与 .bak 都不动（审计第二轮 6）。
        BearyDMStore.savePending(.init(localKey: "k1", peerId: 5, body: "新待发", createdAt: 1000, status: .sending), accountId: accountId)
        XCTAssertEqual(loadPendings(accountId: accountId, peerId: 5).count, 0)
        XCTAssertEqual(try? Data(contentsOf: pendingFile(accountId: accountId)), Data("坏了".utf8))
        XCTAssertEqual(pendingBackupFiles(accountId: accountId).count, 1)
        // 改状态／删行同样不动原文件。
        BearyDMStore.updatePendingStatus(localKey: "k1", status: .failed, accountId: accountId)
        BearyDMStore.removePending(localKey: "k1", accountId: accountId)
        XCTAssertEqual(try? Data(contentsOf: pendingFile(accountId: accountId)), Data("坏了".utf8))
    }

    // 审计第 18 轮 #12：改状态／删行的写盘结果经 completion 回传。
    func testPendingStatusAndRemoveReportWriteResult() {
        // 损坏态：改状态与删行都回 false，且原文件不动。
        let corruptAccount = 9013
        try? Data("坏了".utf8).write(to: pendingFile(accountId: corruptAccount))
        let corruptStatus = expectation(description: "corrupt update returns false")
        BearyDMStore.updatePendingStatus(localKey: "k1", status: .failed, accountId: corruptAccount) { saved in
            XCTAssertFalse(saved)
            corruptStatus.fulfill()
        }
        let corruptRemove = expectation(description: "corrupt remove returns false")
        BearyDMStore.removePending(localKey: "k1", accountId: corruptAccount) { saved in
            XCTAssertFalse(saved)
            corruptRemove.fulfill()
        }
        waitForExpectations(timeout: 30)
        XCTAssertEqual(try? Data(contentsOf: pendingFile(accountId: corruptAccount)), Data("坏了".utf8))
        // 正常态：改状态成功回 true，落盘后的状态读回一致。
        let accountId = 9014
        BearyDMStore.savePending(.init(localKey: "k1", peerId: 5, body: "待发", createdAt: 1000, status: .sending), accountId: accountId)
        let statusExp = expectation(description: "update returns true")
        BearyDMStore.updatePendingStatus(localKey: "k1", status: .failed, accountId: accountId) { saved in
            XCTAssertTrue(saved)
            statusExp.fulfill()
        }
        waitForExpectations(timeout: 30)
        XCTAssertEqual(loadPendings(accountId: accountId, peerId: 5).first?.status, .failed)
        // 删行成功回 true，行已不在；再删不存在的行回 true（目标态已达成）。
        let removeExp = expectation(description: "remove returns true")
        BearyDMStore.removePending(localKey: "k1", accountId: accountId) { saved in
            XCTAssertTrue(saved)
            removeExp.fulfill()
        }
        waitForExpectations(timeout: 30)
        XCTAssertEqual(loadPendings(accountId: accountId, peerId: 5).count, 0)
        let removeMissingExp = expectation(description: "remove missing returns true")
        BearyDMStore.removePending(localKey: "k1", accountId: accountId) { saved in
            XCTAssertTrue(saved)
            removeMissingExp.fulfill()
        }
        waitForExpectations(timeout: 30)
        // 改不存在的行回 false（未落盘）。
        let missingStatusExp = expectation(description: "update missing returns false")
        BearyDMStore.updatePendingStatus(localKey: "k1", status: .failed, accountId: accountId) { saved in
            XCTAssertFalse(saved)
            missingStatusExp.fulfill()
        }
        waitForExpectations(timeout: 30)
    }

    func testPendingCorruptBackupURLIsUnique() {
        // 同秒内多次损坏也不撞名（审计第二轮 6：秒级时间戳会撞，须加 UUID）。
        let url = pendingFile(accountId: 9012)
        XCTAssertNotEqual(
            BearyDMStoreCore.pendingCorruptBackupURL(for: url),
            BearyDMStoreCore.pendingCorruptBackupURL(for: url)
        )
    }

    func testPendingAccountIsolation() {
        BearyDMStore.savePending(.init(localKey: "k1", peerId: 5, body: "A 的", createdAt: 1000, status: .sending), accountId: 9020)
        BearyDMStore.savePending(.init(localKey: "k2", peerId: 5, body: "B 的", createdAt: 1000, status: .sending), accountId: 9021)
        XCTAssertEqual(loadPendings(accountId: 9020, peerId: 5).map { $0.body }, ["A 的"])
        XCTAssertEqual(loadPendings(accountId: 9021, peerId: 5).map { $0.body }, ["B 的"])
        // 同账号不同对方也互不干扰。
        BearyDMStore.savePending(.init(localKey: "k3", peerId: 7, body: "另一人", createdAt: 1000, status: .sending), accountId: 9020)
        XCTAssertEqual(loadPendings(accountId: 9020, peerId: 5).map { $0.localKey }, ["k1"])
        XCTAssertEqual(loadPendings(accountId: 9020, peerId: 7).map { $0.localKey }, ["k3"])
    }

    // MARK: - 会话内本机搜索（第二批体验检查第 12 项）

    func testCoreSearchMessagesFiltersAndOrdersNewestFirst() {
        let messages = [
            BearyAPI.DMMessage(id: 1, senderId: 99, body: "周末去爬山吗", createdAt: 1000),
            BearyAPI.DMMessage(id: 2, senderId: 7, body: "周末要加班", createdAt: 3000),
            BearyAPI.DMMessage(id: 3, senderId: 99, body: "今天天气不错", createdAt: 2000),
            BearyAPI.DMMessage(id: 4, senderId: 99, body: nil, createdAt: 4000),
            BearyAPI.DMMessage(id: nil, senderId: 7, body: "周末的待发", createdAt: 5000, localKey: "pending-1"),
        ]
        // 新的在前；无正文的行不进结果；待发行同样可搜。
        XCTAssertEqual(BearyDMStoreCore.searchMessages(messages, query: "周末").map { $0.id }, [nil, 2, 1])
        // 大小写不敏感；空关键词／纯空白回 []。
        let english = [BearyAPI.DMMessage(id: 10, senderId: 99, body: "Hello Beary", createdAt: 1000)]
        XCTAssertEqual(BearyDMStoreCore.searchMessages(english, query: "hello").count, 1)
        XCTAssertTrue(BearyDMStoreCore.searchMessages(messages, query: "  ").isEmpty)
        XCTAssertTrue(BearyDMStoreCore.searchMessages(messages, query: "").isEmpty)
        XCTAssertTrue(BearyDMStoreCore.searchMessages(messages, query: "不存在的词").isEmpty)
    }

    func testCoreSearchSnippetCentersOnKeyword() {
        // 短正文直接返回全文，不加省略号。
        XCTAssertEqual(BearyDMStoreCore.searchSnippet(body: "周末去爬山", query: "周末"), "周末去爬山")
        // 长正文：命中处前留 20 字、后留 40 字，两头截断加 "…"。
        let long = String(repeating: "甲", count: 50) + "关键词" + String(repeating: "乙", count: 60)
        let snippet = BearyDMStoreCore.searchSnippet(body: long, query: "关键词")
        XCTAssertTrue(snippet.hasPrefix("…" + String(repeating: "甲", count: 20)))
        XCTAssertTrue(snippet.hasSuffix(String(repeating: "乙", count: 40) + "…"))
        XCTAssertTrue(snippet.contains("关键词"))
        // 关键词不在正文里时返回全文。
        XCTAssertEqual(BearyDMStoreCore.searchSnippet(body: "你好", query: "再见"), "你好")
    }

    func testStoreSearchMessagesSearchesLocalOnlyAndIncludesPendings() {
        let accountId = 9030
        _ = saveMessages(accountId: accountId, peer: 5, messages: [
            message(id: 1, body: "周末去爬山吗"),
            message(id: 2, body: "今天天气不错"),
        ])
        // 另一会话的同词消息不进结果。
        _ = saveMessages(accountId: accountId, peer: 6, messages: [message(id: 3, body: "周末去爬山吗")])
        // 待发同样可搜。
        let pendingExp = expectation(description: "savePending")
        BearyDMStore.savePending(.init(localKey: "sk1", peerId: 5, body: "周末的待发", createdAt: 1793000000001, status: .sending), accountId: accountId) { _ in
            pendingExp.fulfill()
        }
        waitForExpectations(timeout: 30)
        let exp = expectation(description: "searchMessages")
        var results: [BearyAPI.DMMessage] = []
        BearyDMStore.searchMessages(accountId: accountId, peerId: 5, query: "周末") { found in
            results = found
            exp.fulfill()
        }
        waitForExpectations(timeout: 30)
        // 待发最新在前，其次是已落盘的同会话消息；另一会话的不在内。
        XCTAssertEqual(results.map { $0.id }, [nil, 1])
        XCTAssertEqual(results.first?.localKey, "sk1")
        // 另一账号的同会话消息不进结果。
        _ = saveMessages(accountId: 9031, peer: 5, messages: [message(id: 9, body: "周末去爬山吗")])
        let exp2 = expectation(description: "searchMessages other account")
        var results2: [BearyAPI.DMMessage] = []
        BearyDMStore.searchMessages(accountId: accountId, peerId: 5, query: "周末") { found in
            results2 = found
            exp2.fulfill()
        }
        waitForExpectations(timeout: 30)
        XCTAssertEqual(results2.map { $0.id }, [nil, 1])
        // accountId==nil 回 []。
        let exp3 = expectation(description: "searchMessages nil account")
        BearyDMStore.searchMessages(accountId: nil, peerId: 5, query: "周末") { found in
            XCTAssertTrue(found.isEmpty)
            exp3.fulfill()
        }
        waitForExpectations(timeout: 30)
    }

    // MARK: - 本地优先（2026-11-30 Li 定）：刚发出去的消息立刻进会话行

    func testLocalNewerMessageOverridesServerPreview() {
        let accountId = 9006
        // 本地末条比服务端末条新：行里显示本地的文案＋时间，未读数仍取服务端。
        _ = saveMessages(accountId: accountId, peer: 5, messages: [
            BearyAPI.DMMessage(id: 10, senderId: 99, body: "just-sent", createdAt: 1793000000000)
        ])
        let server = [BearyAPI.DMConversation(peer: peer(id: 5), lastBody: "old-body", lastAt: 1792000000000, unreadCount: 0)]
        let merged = BearyDMStore.mergedConversations(server: server, accountId: accountId)
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged.first?.lastBody, "just-sent")
        XCTAssertEqual(merged.first?.lastAt, 1793000000000)
        XCTAssertEqual(merged.first?.unreadCount, 0)
    }

    func testServerNewerMessageKeepsServerPreview() {
        let accountId = 9007
        // 服务端末条更新：本地旧末条不得盖掉对方新来的消息。
        _ = saveMessages(accountId: accountId, peer: 5, messages: [
            BearyAPI.DMMessage(id: 10, senderId: 99, body: "local-old", createdAt: 1793000000000)
        ])
        let server = [BearyAPI.DMConversation(peer: peer(id: 5), lastBody: "peer-new", lastAt: 1794000000000, unreadCount: 2)]
        let merged = BearyDMStore.mergedConversations(server: server, accountId: accountId)
        XCTAssertEqual(merged.first?.lastBody, "peer-new")
        XCTAssertEqual(merged.first?.lastAt, 1794000000000)
        XCTAssertEqual(merged.first?.unreadCount, 2)
    }

    func testPendingSendOverridesServerPreview() {
        let accountId = 9008
        // 待发（发送中）还没进主库：行里立刻显示待发文案＋时间。
        let pending = BearyDMStore.PendingSend(localKey: "k1", peerId: 5, body: "unconfirmed-body", createdAt: 1793000000000, status: .sending)
        let saveExp = expectation(description: "savePending")
        BearyDMStore.savePending(pending, accountId: accountId) { _ in saveExp.fulfill() }
        waitForExpectations(timeout: 30)
        let server = [BearyAPI.DMConversation(peer: peer(id: 5), lastBody: "old-body", lastAt: 1792000000000, unreadCount: 0)]
        let exp = expectation(description: "merged")
        var merged: [BearyAPI.DMConversation] = []
        BearyDMStore.mergedConversations(server: server, accountId: accountId) { result in
            merged = result
            exp.fulfill()
        }
        waitForExpectations(timeout: 30)
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged.first?.lastBody, "unconfirmed-body")
        XCTAssertEqual(merged.first?.lastAt, 1793000000000)
    }

    func testPendingSendDoesNotCreateRowForUnknownPeer() {
        let accountId = 9009
        // 待发文件里没有对方信息：无行可盖的待发不凭空建行，等服务端列表回包。
        let pending = BearyDMStore.PendingSend(localKey: "k1", peerId: 5, body: "first-body", createdAt: 1793000000000, status: .sending)
        let saveExp = expectation(description: "savePending")
        BearyDMStore.savePending(pending, accountId: accountId) { _ in saveExp.fulfill() }
        waitForExpectations(timeout: 30)
        let exp = expectation(description: "merged")
        var merged: [BearyAPI.DMConversation] = []
        BearyDMStore.mergedConversations(server: [], accountId: accountId) { result in
            merged = result
            exp.fulfill()
        }
        waitForExpectations(timeout: 30)
        XCTAssertTrue(merged.isEmpty)
    }

    func testPendingSendReordersConversationToTop() {
        let accountId = 9010
        // 待发把 B 行顶到最前：覆盖后按末条时间重排，不只是改文案。
        let pending = BearyDMStore.PendingSend(localKey: "k1", peerId: 6, body: "just-sent", createdAt: 1793000000000, status: .sending)
        let saveExp = expectation(description: "savePending")
        BearyDMStore.savePending(pending, accountId: accountId) { _ in saveExp.fulfill() }
        waitForExpectations(timeout: 30)
        let server = [
            BearyAPI.DMConversation(peer: peer(id: 5), lastBody: "peer-a-body", lastAt: 1792500000000, unreadCount: 0),
            BearyAPI.DMConversation(peer: peer(id: 6), lastBody: "peer-b-old", lastAt: 1792000000000, unreadCount: 0)
        ]
        let exp = expectation(description: "merged")
        var merged: [BearyAPI.DMConversation] = []
        BearyDMStore.mergedConversations(server: server, accountId: accountId) { result in
            merged = result
            exp.fulfill()
        }
        waitForExpectations(timeout: 30)
        XCTAssertEqual(merged.map { $0.peer?.id ?? -1 }, [6, 5])
        XCTAssertEqual(merged.first?.lastBody, "just-sent")
    }
}
