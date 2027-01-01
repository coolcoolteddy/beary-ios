import XCTest

// profile-assets 通用同步腿核心合并逻辑（切片 1）：头像 LWW／deviceId
// 破平局／远古空记录／墓碑、评论集合并集保全、解码容缺、本地 store。
// 只碰 BearyProfileAssetsSync.swift 的符号（双 target），不引用 app-only 类型。

final class BearyMCPCommentReceiptTests: XCTestCase {
    func testMCPCommentReceiptRejectsReplacementAndDeleteBeforeStart() throws {
        typealias Store = BearyProfileAssetsStore
        typealias Proof = BearyEntrySyncStore.MCPResultProof
        let account = 987654321
        let key = Store.key(accountId: account)
        let defaults = UserDefaults.standard
        try XCTSkipIf(defaults.object(forKey: key) != nil || BearyAuxStoreGuard.hasExportRecoveryEvidence(forKey: key),
                      "Requires a clean isolated test container")
        defer {
            defaults.removeObject(forKey: key)
            BearyAuxStoreGuard.clearDefaultsGuard(forKey: key)
        }
        var row = try XCTUnwrap(Store.addComment(entryId: "row", content: "old", imageHash: nil,
                                                 accountId: account, uuid: "fixture", createdAtMs: 1000))
        var sent = [[String]]()
        func attempt(_ change: () -> Void) throws -> Bool {
            let proof = try XCTUnwrap(Proof.capture(accountId: account, command: "list_comments"))
            let rows = try XCTUnwrap(Store.strictMCPComments(entryId: "row", accountId: account))
            let bodies = rows.map { $0.content }
            change()
            let dispatch: BearyAPI.MCPSubmission = { _, resume in proof.submit { resume(); return true } }
            return dispatch("fixture") { sent.append(bodies) }
        }
        var remote = BearyProfileAssetsSet.empty
        XCTAssertFalse(try attempt {
            row.content = "replacement"
            row.createdAt += 1
            remote.comments = [row]
            XCTAssertTrue(Store.applyRemote(remote, accountId: account))
        })
        XCTAssertTrue(try attempt { XCTAssertFalse(Store.applyRemote(remote, accountId: account)) })
        XCTAssertFalse(try attempt { Store.removeComment(uuid: row.uuid, entryId: "row", accountId: account) })
        XCTAssertTrue(try attempt {})
        XCTAssertEqual(sent, [["replacement"], []])
        defaults.set(Data("bad".utf8), forKey: key)
        XCTAssertNil(Store.strictMCPComments(entryId: "row", accountId: account))
        XCTAssertEqual(defaults.data(forKey: key), Data("bad".utf8))
    }


    private typealias Store = BearyProfileAssetsStore
    private let row = BearyCommentSyncRecord(uuid: "mcp-fake", entryId: "entry-A",
        content: "fixture", imageHash: nil, createdAt: 11, deleted: false)

    private func table(_ rows: [BearyCommentSyncRecord]) -> BearyProfileAssetsSet {
        BearyProfileAssetsSet(avatar: .empty, comments: rows)
    }

    func testMCPFailedSaveOrFailedReadbackNeverConfirmsADeletion() throws {
        let original = table([row])
        let bytes = try JSONEncoder().encode(original)
        for saved in [false, true] {
            var reads = 0
            var admitted = true
            let result = Store.applyMCPComment(.delete, expected: row, current: original,
                isAuthorized: { admitted }, write: { _ in admitted = false; return saved },
                confirms: { proposed in
                    reads += 1
                    return Store.matchesCommentSave(proposed, primary: bytes, lastGood: bytes)
                })
            XCTAssertNil(result)
            XCTAssertEqual(reads, saved ? 1 : 0)
        }
        XCTAssertFalse(Store.matchesCommentSave(original, primary: nil, lastGood: nil))
        XCTAssertFalse(Store.matchesCommentSave(original, primary: bytes, lastGood: nil))
        XCTAssertFalse(Store.matchesCommentSave(original, primary: bytes, lastGood: Data()))
        XCTAssertFalse(Store.matchesCommentSave(original, primary: Data(), lastGood: Data()))
    }

    func testMCPChangedAndRetryUseExactTombstoneAfterLostReply() throws {
        var expected = row
        expected.imageHash = "fixture-image"
        var tombstone = expected
        tombstone.deleted = true
        tombstone.content = ""
        tombstone.imageHash = nil
        let deleted = table([tombstone])
        let bytes = try JSONEncoder().encode(deleted)
        var writes = 0
        var live = true
        func attempt(_ current: BearyProfileAssetsSet) -> Store.MCPCommentReceipt? {
            Store.applyMCPComment(.delete, expected: expected, current: current, isAuthorized: { live },
                write: { proposed in
                    XCTAssertEqual(proposed, deleted)
                    writes += 1
                    live = false
                    return true
                }, confirms: { Store.matchesCommentSave($0, primary: bytes, lastGood: bytes) })
        }
        XCTAssertEqual(attempt(table([expected])), .changed(tombstone))
        XCTAssertNil(attempt(deleted))
        live = true
        XCTAssertEqual(attempt(deleted), .unchanged(tombstone))
        var malformed = tombstone
        malformed.content = "retained"
        XCTAssertEqual(attempt(table([malformed])), .conflict)
        malformed = tombstone
        malformed.createdAt += 1
        XCTAssertEqual(attempt(table([malformed])), .conflict)
        XCTAssertEqual(writes, 1)
    }

    func testMCPMissingDuplicateCrossEntryAndChangedRowNeverWrite() {
        var other = row
        other.entryId = "entry-B"
        var edited = row
        edited.content = "changed"
        for rows in [[], [other], [row, other], [row, row], [edited]] {
            XCTAssertEqual(Store.applyMCPComment(.delete, expected: row, current: table(rows),
                isAuthorized: { true }, write: { _ in XCTFail(); return false },
                confirms: { _ in XCTFail(); return false }), .conflict)
        }
        XCTAssertNil(Store.applyMCPComment(.delete, expected: row, current: table([row]),
            isAuthorized: { false }, write: { _ in XCTFail(); return true }, confirms: { _ in true }))
    }

    func testMCPAddRetriesOnlyMatchTheOriginalEntryAndBody() {
        var writes = 0
        func attempt(_ proposed: BearyCommentSyncRecord, _ existing: [BearyCommentSyncRecord]) -> Store.MCPCommentReceipt? {
            Store.applyMCPComment(.add, expected: proposed, current: table(existing),
                isAuthorized: { true }, write: { _ in writes += 1; return true }, confirms: { _ in true })
        }
        XCTAssertEqual(attempt(row, []), .changed(row))
        var retry = row
        retry.createdAt += 1
        XCTAssertEqual(attempt(retry, [row]), .unchanged(row))
        retry.entryId = "entry-B"
        XCTAssertEqual(attempt(retry, [row]), .conflict)
        retry = row
        retry.content = "different"
        XCTAssertEqual(attempt(retry, [row]), .conflict)
        retry = row
        retry.deleted = true
        XCTAssertEqual(attempt(row, [retry]), .conflict)
        XCTAssertEqual(attempt(row, [row, row]), .conflict)
        XCTAssertEqual(writes, 1)
    }
}

final class BearyProfileAssetsSyncTests: XCTestCase {

    func testGuestAdoptionSkipsSharedBucketBeforeRecovery() throws {
        // Run only in the isolated test host. Preserve any existing fixture.
        let defaults = UserDefaults.standard
        let key = BearyProfileAssetsStore.key(accountId: -1)
        XCTAssertEqual(key, BearyProfileAssetsStore.key(accountId: 72003))
        let lastGood = BearyAuxStoreGuard.lastGoodKey(forKey: key)
        let saved = defaults.object(forKey: key)
        let backup = defaults.object(forKey: lastGood)
        defer {
            defaults.set(saved, forKey: key)
            defaults.set(backup, forKey: lastGood)
        }
        let valid = try JSONEncoder().encode(BearyProfileAssetsSet.empty)
        defaults.set(valid, forKey: lastGood)
        for primary in [nil, Data([0xff]), valid] as [Data?] {
            defaults.set(primary, forKey: key)
            for account in [-1, 72003] {
                XCTAssertFalse(BearyProfileAssetsStore.adoptGuestCommentsIfNeeded(accountId: account))
                XCTAssertEqual(defaults.data(forKey: key), primary)
                XCTAssertEqual(defaults.data(forKey: lastGood), valid)
            }
        }
    }

    private func avatar(_ hash: String?, _ updatedAt: Int64, _ deviceId: String) -> BearyAvatarSyncRecord {
        BearyAvatarSyncRecord(hash: hash, updatedAt: updatedAt, deviceId: deviceId)
    }

    // MARK: 头像合并

    func testEmptyRecordNeverOverwritesRealAvatar() {
        let real = avatar("aaa", 1000, "device-a")
        XCTAssertEqual(BearyAvatarSyncRecord.merge(.empty, real), real)
        XCTAssertEqual(BearyAvatarSyncRecord.merge(real, .empty), real)
        XCTAssertTrue(BearyAvatarSyncRecord.empty.isEmpty)
        XCTAssertFalse(real.isEmpty)
    }

    func testLastWriterWins() {
        let older = avatar("aaa", 1000, "device-a")
        let newer = avatar("bbb", 2000, "device-a")
        XCTAssertEqual(BearyAvatarSyncRecord.merge(older, newer), newer)
        XCTAssertEqual(BearyAvatarSyncRecord.merge(newer, older), newer)
    }

    func testSameMillisecondDeviceIdBreaksTie() {
        let a = avatar("aaa", 1000, "device-a")
        let b = avatar("bbb", 1000, "device-b")
        XCTAssertEqual(BearyAvatarSyncRecord.merge(a, b), b)
        XCTAssertEqual(BearyAvatarSyncRecord.merge(b, a), b)
    }

    func testSameDeviceSameMillisecondTombstoneWins() {
        let real = avatar("aaa", 1000, "device-a")
        let tombstone = avatar(nil, 1000, "device-a")
        XCTAssertEqual(BearyAvatarSyncRecord.merge(real, tombstone), tombstone)
        XCTAssertEqual(BearyAvatarSyncRecord.merge(tombstone, real), tombstone)
        XCTAssertFalse(tombstone.isEmpty)
    }

    func testTombstoneBeatsOlderAvatarAndNewerAvatarBeatsTombstone() {
        let old = avatar("aaa", 1000, "device-a")
        let tombstone = avatar(nil, 2000, "device-a")
        let fresh = avatar("bbb", 3000, "device-a")
        XCTAssertEqual(BearyAvatarSyncRecord.merge(old, tombstone), tombstone)
        XCTAssertEqual(BearyAvatarSyncRecord.merge(tombstone, fresh), fresh)
    }

    // MARK: 全集合并（预留集合只保全并集）

    func testSetMergeKeepsCommentsAndTombstonesWin() {
        let local = BearyProfileAssetsSet(
            avatar: avatar("aaa", 1000, "device-a"),
            comments: [BearyCommentSyncRecord(uuid: "c1", entryId: "b_1", content: "hi",
                                              imageHash: "img1", createdAt: 10, deleted: false)])
        let remote = BearyProfileAssetsSet(
            avatar: avatar("bbb", 2000, "device-b"),
            comments: [BearyCommentSyncRecord(uuid: "c1", entryId: "b_1", content: "hi",
                                              imageHash: "img1", createdAt: 10, deleted: true),
                       BearyCommentSyncRecord(uuid: "c2", entryId: "b_2", content: "yo",
                                              imageHash: nil, createdAt: 20, deleted: false)])
        let merged = BearyProfileAssetsSet.merge(local: local, remote: remote)
        XCTAssertEqual(merged.avatar.hash, "bbb")
        XCTAssertEqual(merged.comments.map { $0.uuid }, ["c1", "c2"])
        XCTAssertEqual(merged.comments.first { $0.uuid == "c1" }?.deleted, true)
        // 交换顺序结果一致（收敛）。
        XCTAssertEqual(BearyProfileAssetsSet.merge(local: remote, remote: local), merged)
        // 引用哈希只含未删条目。
        XCTAssertEqual(Set(merged.referencedHashes), Set(["bbb"]))
    }

    func testSetDecodingToleratesMissingFields() throws {
        let onlyAvatar = try JSONDecoder().decode(
            BearyProfileAssetsSet.self,
            from: Data(#"{"avatar":{"hash":"aaa","updatedAt":1000,"deviceId":"d"}}"#.utf8))
        XCTAssertEqual(onlyAvatar.avatar.hash, "aaa")
        XCTAssertTrue(onlyAvatar.comments.isEmpty)

        let emptyObject = try JSONDecoder().decode(
            BearyProfileAssetsSet.self, from: Data("{}".utf8))
        XCTAssertEqual(emptyObject, .empty)
    }

    func testDecodingIgnoresLegacyEmojiField() throws {
        // 自定义表情已删：旧版本带回的 emojis 字段解码忽略、不崩，
        // 头像与评论照常读。
        let legacy = try JSONDecoder().decode(
            BearyProfileAssetsSet.self,
            from: Data(#"{"avatar":{"hash":"aaa","updatedAt":1000,"deviceId":"d"},"emojis":[{"hash":"e1","addedAt":10,"deleted":false}],"comments":[]}"#.utf8))
        XCTAssertEqual(legacy.avatar.hash, "aaa")
        XCTAssertTrue(legacy.comments.isEmpty)
    }

    func testSnakeCaseRoundTripForLANAndWebDAV() throws {
        // LAN／WebDAV 走 snake_case 编解码：字段名往返必须全等，
        // 否则 updatedAt 解成 0 会让 LWW 把真头像当空记录。
        let set = BearyProfileAssetsSet(
            avatar: avatar("aaa", 1000, "device-a"),
            comments: [BearyCommentSyncRecord(uuid: "c1", entryId: "b_1", content: "hi",
                                              imageHash: "img1", createdAt: 20, deleted: false)])
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let data = try encoder.encode(set)
        let json = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(json.contains("\"updated_at\":1000"))
        XCTAssertTrue(json.contains("\"device_id\":\"device-a\""))
        XCTAssertTrue(json.contains("\"image_hash\":\"img1\""))
        XCTAssertTrue(json.contains("\"entry_id\":\"b_1\""))
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        XCTAssertEqual(try decoder.decode(BearyProfileAssetsSet.self, from: data), set)
    }

    // MARK: 本地 store

    func testApplyRemoteWritesOnceAndSecondApplyIsNoChange() {
        let accountId = 987_001
        defer { UserDefaults.standard.removeObject(forKey: BearyProfileAssetsStore.key(accountId: accountId)) }
        UserDefaults.standard.removeObject(forKey: BearyProfileAssetsStore.key(accountId: accountId))

        let remote = BearyProfileAssetsSet(
            avatar: avatar("aaa", 1000, "device-a"), comments: [])
        XCTAssertTrue(BearyProfileAssetsStore.applyRemote(remote, accountId: accountId))
        XCTAssertEqual(BearyProfileAssetsStore.set(accountId: accountId).avatar.hash, "aaa")
        XCTAssertFalse(BearyProfileAssetsStore.applyRemote(remote, accountId: accountId))
        // 远古空集不覆盖已有真头像。
        XCTAssertFalse(BearyProfileAssetsStore.applyRemote(.empty, accountId: accountId))
        XCTAssertEqual(BearyProfileAssetsStore.set(accountId: accountId).avatar.hash, "aaa")
        XCTAssertEqual(BearyProfileAssetsStore.syncSet(accountId: accountId).avatar, .empty)
        let removal = BearyProfileAssetsSet(avatar: .init(hash: nil, updatedAt: 2000, deviceId: "old"), comments: [])
        XCTAssertFalse(BearyProfileAssetsStore.applyRemote(removal, accountId: accountId, commentsOnly: true))
        XCTAssertEqual(BearyProfileAssetsStore.set(accountId: accountId).avatar, remote.avatar)
        XCTAssertEqual(BearyProfileAssetsSet.merge(local: remote, remote: removal.diaryOnly).avatar, remote.avatar)
    }

    func testStoreAssetDataVerifiesHashAndLandsInPersistentDirectory() {
        let data = Data("beary-profile-assets-test-\(UUID().uuidString)".utf8)
        guard let hash = BearyProfileAssetsStore.storeAssetData(data) else {
            XCTFail("storeAssetData should land bytes")
            return
        }
        defer {
            if let url = BearyProfileAssetsStore.persistentFileURL(forHash: hash) {
                try? FileManager.default.removeItem(at: url)
            }
        }
        XCTAssertEqual(hash, BearyCrypto.sha256Hex(data))
        XCTAssertNotNil(BearyProfileAssetsStore.persistentFileURL(forHash: hash))
        XCTAssertEqual(BearyProfileAssetsStore.assetData(forHash: hash), data)
        XCTAssertTrue(BearyProfileAssetsStore.hasAssetData(forHash: hash))
        // 期望哈希对不上即丢弃。
        XCTAssertFalse(BearyProfileAssetsStore.storeAssetData(
            data, expectedHash: String(repeating: "0", count: 64)))
        // 非法哈希不拼路径。
        XCTAssertNil(BearyProfileAssetsStore.persistentFileURL(forHash: "../etc/passwd"))
    }
}

extension BearyProfileAssetsSyncTests {

    func testStoreAssetDataRepairsCorruptExistingFile() {
        let data = Data("beary-asset-repair-\(UUID().uuidString)".utf8)
        let hash = BearyCrypto.sha256Hex(data)
        let url = BearyProfileAssetsStore.persistentDirectory().appendingPathComponent(hash)
        defer { try? FileManager.default.removeItem(at: url) }
        // 同名坏文件先占位：落盘须重写修复而不是跳过。
        try? Data("corrupt".utf8).write(to: url)
        XCTAssertEqual(BearyProfileAssetsStore.storeAssetData(data), hash)
        XCTAssertEqual(BearyProfileAssetsStore.assetData(forHash: hash), data)
    }
}

// MARK: 评论（切片 3）

extension BearyProfileAssetsSyncTests {

    private func comment(
        _ uuid: String, _ entryId: String = "b_1", _ content: String = "hi",
        imageHash: String? = nil, createdAt: Int64 = 10, deleted: Bool = false
    ) -> BearyCommentSyncRecord {
        BearyCommentSyncRecord(
            uuid: uuid, entryId: entryId, content: content,
            imageHash: imageHash, createdAt: createdAt, deleted: deleted)
    }

    func testCommentUnionAndTombstoneAlwaysWinsBothOrders() {
        let live = comment("c1", "b_1", "body", imageHash: "img1")
        let tombstone = comment("c1", "b_1", "", deleted: true)
        let other = comment("c2", "b_2", "yo", createdAt: 20)
        let local = BearyProfileAssetsSet(avatar: .empty, comments: [live])
        let remote = BearyProfileAssetsSet(avatar: .empty, comments: [tombstone, other])
        let merged = BearyProfileAssetsSet.merge(local: local, remote: remote)
        XCTAssertEqual(merged.comments.map { $0.uuid }, ["c1", "c2"])
        // 墓碑胜且正文／图哈希剥离，不留已删内容。
        let winner = merged.comments.first { $0.uuid == "c1" }
        XCTAssertEqual(winner?.deleted, true)
        XCTAssertEqual(winner?.content, "")
        XCTAssertNil(winner?.imageHash)
        // 墓碑先到、后到正文同样压制；交换顺序收敛一致。
        XCTAssertEqual(BearyProfileAssetsSet.merge(local: remote, remote: local), merged)
        // 带正文的单边墓碑（旧版本／对端）合并后也剥离。
        let dirty = BearyProfileAssetsSet(
            avatar: .empty, comments: [comment("c9", "b_1", "deleted-body", imageHash: "img9", deleted: true)])
        let cleaned = BearyProfileAssetsSet.merge(local: .empty, remote: dirty)
        XCTAssertEqual(cleaned.comments.first?.content, "")
        XCTAssertNil(cleaned.comments.first?.imageHash)
    }

    func testLiveCommentsSortedOldToNewAndImageHashes() {
        let set = BearyProfileAssetsSet(
            avatar: .empty, comments: [comment("c2", createdAt: 20),
                       comment("c1", imageHash: "img1", createdAt: 10),
                       comment("c3", "b_2", createdAt: 5),
                       comment("c4", imageHash: "img1", createdAt: 30),
                       comment("c5", "b_1", "", imageHash: "img2", createdAt: 40, deleted: true)])
        XCTAssertEqual(set.liveComments(entryId: "b_1").map { $0.uuid }, ["c1", "c2", "c4"])
        XCTAssertEqual(set.liveCommentImageHashes, ["img1"])
        XCTAssertEqual(Set(set.referencedHashes), Set(["img1"]))
    }

    func testAddRemoveRestoreCommentStore() {
        let accountId = 987_201
        defer { UserDefaults.standard.removeObject(forKey: BearyProfileAssetsStore.key(accountId: accountId)) }
        UserDefaults.standard.removeObject(forKey: BearyProfileAssetsStore.key(accountId: accountId))

        let record = BearyProfileAssetsStore.addComment(
            entryId: "b_1", content: "hello", imageHash: nil,
            accountId: accountId, uuid: "c1", createdAtMs: 100)
        XCTAssertEqual(record?.uuid, "c1")
        // 纯图可发；空文无图、超长不建。
        XCTAssertNotNil(BearyProfileAssetsStore.addComment(
            entryId: "b_1", content: "", imageHash: "img1",
            accountId: accountId, uuid: "c2", createdAtMs: 200))
        XCTAssertNil(BearyProfileAssetsStore.addComment(
            entryId: "b_1", content: "", imageHash: nil, accountId: accountId))
        XCTAssertNil(BearyProfileAssetsStore.addComment(
            entryId: "b_1",
            content: String(repeating: "x", count: BearyProfileAssetsStore.commentMaxContentCount + 1),
            imageHash: nil, accountId: accountId))
        // 同 uuid 重复建回已有、不重复。
        XCTAssertEqual(
            BearyProfileAssetsStore.addComment(
                entryId: "b_1", content: "other", imageHash: nil,
                accountId: accountId, uuid: "c1", createdAtMs: 300)?.content,
            "hello")
        XCTAssertEqual(
            BearyProfileAssetsStore.liveComments(entryId: "b_1", accountId: accountId).map { $0.uuid },
            ["c1", "c2"])

        // 删除写墓碑剥离正文；撤销恢复原记录。
        BearyProfileAssetsStore.removeComment(uuid: "c1", entryId: "b_1", accountId: accountId)
        XCTAssertEqual(
            BearyProfileAssetsStore.liveComments(entryId: "b_1", accountId: accountId).map { $0.uuid },
            ["c2"])
        let tombstone = BearyProfileAssetsStore.set(accountId: accountId)
            .comments.first { $0.uuid == "c1" }
        XCTAssertEqual(tombstone?.deleted, true)
        XCTAssertEqual(tombstone?.content, "")
        if let record {
            BearyProfileAssetsStore.restoreComment(record, accountId: accountId)
        }
        XCTAssertEqual(
            BearyProfileAssetsStore.liveComments(entryId: "b_1", accountId: accountId).map { $0.uuid },
            ["c1", "c2"])
        // 无记录删除也写墓碑防复活。
        BearyProfileAssetsStore.removeComment(uuid: "cX", entryId: "b_9", accountId: accountId)
        XCTAssertEqual(
            BearyProfileAssetsStore.set(accountId: accountId)
                .comments.first { $0.uuid == "cX" }?.deleted,
            true)
    }

    func testMergeLegacySetUnionIntoSingleBucket() {
        let legacyId = 987_301
        let legacyKey = "beary.v2.profileAssets.\(legacyId)"
        let singleKey = BearyProfileAssetsStore.key(accountId: -1)
        let saved = UserDefaults.standard.data(forKey: singleKey)
        defer {
            UserDefaults.standard.removeObject(forKey: legacyKey)
            if let saved {
                UserDefaults.standard.set(saved, forKey: singleKey)
            } else {
                UserDefaults.standard.removeObject(forKey: singleKey)
            }
        }
        UserDefaults.standard.removeObject(forKey: singleKey)
        // 单桶已有评论；存量账号有更新头像、评论（含示例篇）。
        _ = BearyProfileAssetsStore.addComment(
            entryId: "b_1", content: "local", imageHash: nil,
            accountId: -1, uuid: "a1", createdAtMs: 10)
        let legacy = BearyProfileAssetsSet(
            avatar: BearyAvatarSyncRecord(hash: "legacyhash", updatedAt: 1000, deviceId: "device-a"),
            comments: [
                BearyCommentSyncRecord(uuid: "g1", entryId: "b_1", content: "legacy",
                                       imageHash: nil, createdAt: 20, deleted: false),
                BearyCommentSyncRecord(uuid: "g2", entryId: "sample-1", content: "sample",
                                       imageHash: nil, createdAt: 30, deleted: false),
            ])
        UserDefaults.standard.set(try! JSONEncoder().encode(legacy), forKey: legacyKey)
        XCTAssertTrue(BearyProfileAssetsStore.mergeLegacySet(from: legacyId))
        XCTAssertEqual(BearyProfileAssetsStore.set(accountId: -1).avatar.hash, "legacyhash")
        XCTAssertEqual(
            BearyProfileAssetsStore.liveComments(entryId: "b_1", accountId: -1).map { $0.uuid },
            ["a1", "g1"])
        XCTAssertTrue(BearyProfileAssetsStore.liveComments(entryId: "sample-1", accountId: -1).isEmpty)
        // 源键不删，重复并入幂等。
        XCTAssertNotNil(UserDefaults.standard.data(forKey: legacyKey))
        XCTAssertTrue(BearyProfileAssetsStore.mergeLegacySet(from: legacyId))
        XCTAssertEqual(BearyProfileAssetsStore.liveComments(entryId: "b_1", accountId: -1).count, 2)
    }

    func testFilteringCommentsExcludingDeviceOnlyEntries() {
        let set = BearyProfileAssetsSet(
            avatar: .empty, comments: [comment("c1", "b_1"), comment("c2", "b_2"), comment("c3", "b_2", "", deleted: true)])
        let filtered = BearyProfileAssetsStore.filteringComments(set, excludingEntryIds: ["b_2"])
        XCTAssertEqual(filtered.comments.map { $0.uuid }, ["c1"])
        // 本地仍保留全集（过滤只作用于外发集）。
        XCTAssertEqual(set.comments.count, 3)
    }

    func testCommentMigrationPlanMappingAndDeterministicUUID() {
        let accountId = 987_203
        let mappingKey = "beary.v2.profileAssets.migratedComments.\(accountId)"
        let entriesKey = "beary.v2.profileAssets.commentMigratedEntries.\(accountId)"
        defer {
            UserDefaults.standard.removeObject(forKey: mappingKey)
            UserDefaults.standard.removeObject(forKey: entriesKey)
        }
        UserDefaults.standard.removeObject(forKey: mappingKey)
        UserDefaults.standard.removeObject(forKey: entriesKey)

        // 确定性 uuid：同账号同 note 同值（多设备同迁不重复），
        // 不同 note／账号不同值。
        let uuid = BearyProfileAssetsStore.legacyCommentUUID(accountId: accountId, serverNoteId: 42)
        XCTAssertEqual(uuid, BearyProfileAssetsStore.legacyCommentUUID(accountId: accountId, serverNoteId: 42))
        XCTAssertNotEqual(uuid, BearyProfileAssetsStore.legacyCommentUUID(accountId: accountId, serverNoteId: 43))
        XCTAssertNotEqual(uuid, BearyProfileAssetsStore.legacyCommentUUID(accountId: accountId + 1, serverNoteId: 42))

        XCTAssertEqual(
            BearyProfileAssetsStore.commentMigrationPlan(
                serverNoteIds: [1, 2, 2, 3], mapping: ["2": uuid]),
            [1, 3])
        BearyProfileAssetsStore.recordCommentMigration(
            serverNoteId: 42, uuid: uuid, accountId: accountId)
        XCTAssertEqual(
            BearyProfileAssetsStore.commentMigrationMapping(accountId: accountId),
            ["42": uuid])
        BearyProfileAssetsStore.markCommentEntryMigrated(entryId: "b_1", accountId: accountId)
        BearyProfileAssetsStore.markCommentEntryMigrated(entryId: "b_1", accountId: accountId)
        XCTAssertEqual(
            BearyProfileAssetsStore.commentMigratedEntryIds(accountId: accountId), ["b_1"])
    }

    // MARK: Annotation anchor

    func testAnnotationAnchorResolveDirectAndAfterParagraphInserted() {
        let text = "First paragraph.\nMom called tonight, she wants to visit Ningbo next month.\nThird paragraph."
        let ns = text as NSString
        let range = ns.range(of: "visit Ningbo next month")
        let anchor = BearyAnnotationAnchor.make(text: text, range: range)
        XCTAssertNotNil(anchor)
        XCTAssertEqual(anchor?.resolve(in: text), range)
        let edited = "A new opening line.\n" + text
        XCTAssertEqual(
            anchor?.resolve(in: edited),
            (edited as NSString).range(of: "visit Ningbo next month"))
    }

    func testAnnotationAnchorResolveDisambiguatesByContext() {
        let text = "Drank tea in the morning.\nDrank tea at night too, could not sleep."
        let ns = text as NSString
        let second = ns.range(
            of: "Drank tea", options: [],
            range: NSRange(location: 10, length: ns.length - 10))
        let anchor = BearyAnnotationAnchor.make(text: text, range: second)
        let edited = "Drank tea in the morning.\nLater on, Drank tea at night too, could not sleep."
        let editedNS = edited as NSString
        XCTAssertEqual(
            anchor?.resolve(in: edited),
            editedNS.range(
                of: "Drank tea", options: [],
                range: NSRange(location: 10, length: editedNS.length - 10)))
    }

    func testAnnotationAnchorResolveClampsWhenSelectedTextEdited() {
        let text = "She said she will visit Ningbo next month, tidy the guest room first."
        let range = (text as NSString).range(of: "visit Ningbo next month")
        let anchor = BearyAnnotationAnchor.make(text: text, range: range)
        let edited = "She said she will visit Ningbo the month after, tidy the guest room first."
        let resolved = anchor?.resolve(in: edited)
        XCTAssertNotNil(resolved)
        if let resolved {
            XCTAssertEqual(
                (edited as NSString).substring(with: resolved),
                "visit Ningbo the month after")
        }
    }

    func testAnnotationAnchorResolveFailsWhenTextGone() {
        let text = "Mom called tonight, she wants to visit Ningbo next month."
        let range = (text as NSString).range(of: "visit Ningbo")
        let anchor = BearyAnnotationAnchor.make(text: text, range: range)
        XCTAssertNil(anchor?.resolve(in: "A completely different entry now."))
    }

    func testCommentRecordDecodesLegacyJSONWithoutAnchor() throws {
        let legacy = """
        {"uuid":"c1","entryId":"b_1","content":"hi","createdAt":10,"deleted":false}
        """
        let record = try JSONDecoder().decode(
            BearyCommentSyncRecord.self, from: Data(legacy.utf8))
        XCTAssertNil(record.anchor)
        XCTAssertEqual(record.content, "hi")
    }

    func testAnnotationAnchorDoesNotJumpToSameWordElsewhere() {
        let text = "Tea in the morning, then a long walk home.\nTea again at night."
        let anchor = BearyAnnotationAnchor.make(
            text: text, range: (text as NSString).range(of: "Tea"))
        // 原句整段删掉，只剩别处的同词：无前后文证据，不误染、回 nil 降级。
        XCTAssertNil(anchor?.resolve(in: "Tea again at night."))
    }

    func testCommentMergeAnchorKeyIsCommutative() {
        let text = "She wants to visit Ningbo next month."
        var a = comment("c9", "b_1", "tickets booked")
        a.anchor = BearyAnnotationAnchor.make(
            text: text, range: (text as NSString).range(of: "visit Ningbo"))
        var b = a
        b.anchor?.startOffset += 3
        XCTAssertEqual(
            BearyCommentSyncRecord.merge(a, b),
            BearyCommentSyncRecord.merge(b, a))
    }

    func testCommentTombstoneStripsAnchor() {
        let text = "She wants to visit Ningbo next month."
        let anchor = BearyAnnotationAnchor.make(
            text: text, range: (text as NSString).range(of: "visit Ningbo"))
        var live = comment("c9", "b_1", "tickets booked")
        live.anchor = anchor
        let tombstone = comment("c9", "b_1", "", deleted: true)
        let merged = BearyCommentSyncRecord.merge(live, tombstone)
        XCTAssertTrue(merged.deleted)
        XCTAssertNil(merged.anchor)
        XCTAssertEqual(merged.content, "")
    }

    // MARK: 导出集合往返（评论／快照／日记本／收藏）

    func testExportFileNameAndBOMRegression() {
        // 2026-12-19 实报：Markdown 导出无扩展名、保存落成 .bin，
        // 导入选择器选不中。导出名必须带 .zip；JSON BOM 须可剥。
        XCTAssertEqual(
            BearyExportCollections.markdownExportFileName(base: "beary-export-2026"),
            "beary-export-2026.zip")
        XCTAssertEqual(
            BearyExportCollections.markdownExportFileName(base: "beary-export-2026.zip"),
            "beary-export-2026.zip")
        let bomJSON = Data([0xEF, 0xBB, 0xBF]) + Data("{\"diaries\":[]}".utf8)
        XCTAssertEqual(
            String(decoding: BearyExportCollections.stripUTF8BOM(bomJSON), as: UTF8.self),
            "{\"diaries\":[]}")
    }

    func testExportCollectionsRoundTripWithIdRemap() throws {
        let accountId = 987_002
        let defaults = UserDefaults.standard
        let profileKey = BearyProfileAssetsStore.key(accountId: accountId)
        let bookmarkKey = BearyBookmarkSyncStore.key(accountId: accountId)
        let bookmarkRemovedKey = BearyBookmarkSyncStore.removedKey(accountId: accountId)
        let savedProfile = defaults.data(forKey: profileKey)
        let savedBookmarks = defaults.dictionary(forKey: bookmarkKey)
        let savedBookmarkRemoved = defaults.dictionary(forKey: bookmarkRemovedKey)
        let booksURL = BearyDiaryBookStore.fileURL(accountId: accountId)
        let savedBooks = booksURL.flatMap { try? Data(contentsOf: $0) }
        defer {
            if let savedProfile { defaults.set(savedProfile, forKey: profileKey) }
            else { defaults.removeObject(forKey: profileKey) }
            if let savedBookmarks { defaults.set(savedBookmarks, forKey: bookmarkKey) }
            else { defaults.removeObject(forKey: bookmarkKey) }
            if let savedBookmarkRemoved { defaults.set(savedBookmarkRemoved, forKey: bookmarkRemovedKey) }
            else { defaults.removeObject(forKey: bookmarkRemovedKey) }
            if let booksURL {
                if let savedBooks { try? savedBooks.write(to: booksURL, options: .atomic) }
                else { try? FileManager.default.removeItem(at: booksURL) }
            }
            // 快照测试文件与封面文件清理（单桶目录，entryId 用测试专名）。
            if let base = FileManager.default.urls(
                for: .applicationSupportDirectory, in: .userDomainMask).first {
                try? FileManager.default.removeItem(
                    at: base.appendingPathComponent("beary_snapshot_cache_-1_imp-export-test-1.json"))
            }
            BearyDiaryBookStore.deleteCoverImage(
                accountId: accountId, fileName: "export-test-book.jpg")
        }
        defaults.removeObject(forKey: profileKey)
        defaults.removeObject(forKey: bookmarkKey)
        defaults.removeObject(forKey: bookmarkRemovedKey)
        if let booksURL { try? FileManager.default.removeItem(at: booksURL) }

        let nowMs = Int64(Date.nowMs)
        let imageData = Data("comment-image-bytes".utf8)
        let imageHash = BearyCrypto.sha256Hex(imageData)
        let coverData = Data("cover-image-bytes".utf8)
        var payload = BearyExportCollections.Payload()
        let anchor = BearyAnnotationAnchor(
            paragraphFingerprint: "fp1", paragraphIndex: 0, startOffset: 2,
            selectedText: "hello", prefix: "say ", suffix: " world")
        payload.comments = [
            BearyCommentSyncRecord(
                uuid: "export-test-c1", entryId: "orig-export-1",
                content: "note", imageHash: imageHash,
                createdAt: nowMs, deleted: false, anchor: anchor),
            BearyCommentSyncRecord(
                uuid: "export-test-c2", entryId: "orig-export-1",
                content: "", imageHash: nil,
                createdAt: nowMs, deleted: true),
        ]
        payload.commentImageData = [imageHash: imageData.base64EncodedString()]
        var snapshot = BearyEntrySnapshot()
        snapshot.id = -123456789
        snapshot.entryId = "orig-export-1"
        snapshot.content = "old version"
        let snapshotTitle = "title"
        snapshot.title = snapshotTitle
        snapshot.createdAt = Int(nowMs)
        snapshot.starred = 1
        payload.snapshots = [BearyExportCollections.SnapshotGroup(
            entryId: "orig-export-1", snapshots: [snapshot],
            pendingStarred: nil, pendingClear: nil)]
        payload.books = [BearyDiaryBook(
            id: "export-test-book", name: "Travel", coverTheme: "china",
            customCoverImageFileName: "cover.jpg", customCoverImageKey: nil,
            customCoverColorHex: "#112233", coverFont: "songti",
            createdAt: 1000, updatedAt: 2000, sortOrder: 0)]
        payload.bookCoverImageData = [
            "export-test-book": coverData.base64EncodedString()]
        payload.bookAssignments = [
            BearyExportCollections.BookAssignment(
                entryId: "orig-export-1", bookId: "export-test-book",
                updatedAt: nowMs),
            BearyExportCollections.BookAssignment(
                entryId: "orig-export-2", bookId: nil, updatedAt: nowMs),
        ]
        payload.defaultsSeeded = true
        payload.bookmarks = [
            BearyBookmarkSyncRecord(
                entryId: "orig-export-1", bookmarkedAt: nowMs, deleted: 0),
            BearyBookmarkSyncRecord(
                entryId: "orig-export-2", bookmarkedAt: nowMs, deleted: 1),
        ]

        // 编解码往返全等（snake_case 顶层段）。
        let encoded = try XCTUnwrap(BearyExportCollections.encode(payload))
        XCTAssertEqual(BearyExportCollections.decode(encoded), payload)
        let dict = try XCTUnwrap(BearyExportCollections.dictionary(payload))
        XCTAssertEqual(
            BearyExportCollections.payload(fromExportDictionary: dict), payload)

        // 应用到清干净的 store，id 映射改写到实际落盘 id。
        let report = BearyExportCollections.apply(
            payload, accountId: accountId,
            entryIdMap: ["orig-export-1": "imp-export-test-1",
                         "orig-export-2": "imp-export-test-2"])
        XCTAssertEqual(report.comments, 2)
        XCTAssertEqual(report.snapshots, 1)
        XCTAssertEqual(report.books, 1)
        XCTAssertEqual(report.assignments, 2)
        XCTAssertEqual(report.bookmarks, 2)
        XCTAssertEqual(report.missingCommentImages, 0)

        let live = BearyProfileAssetsStore.liveComments(
            entryId: "imp-export-test-1", accountId: accountId)
        XCTAssertEqual(live.map { $0.uuid }, ["export-test-c1"])
        XCTAssertEqual(live.first?.anchor, anchor)
        XCTAssertEqual(
            BearyProfileAssetsStore.assetData(forHash: imageHash), imageData)
        XCTAssertEqual(
            BearyProfileAssetsStore.set(accountId: accountId).comments
                .first { $0.uuid == "export-test-c2" }?.deleted, true)

        let snapshotGroups = BearySnapshotCache.loadAllRecordsSync(accountId: accountId)
            .filter { $0.entryId == "imp-export-test-1" }
        XCTAssertEqual(snapshotGroups.first?.record.snapshots.count, 1)
        XCTAssertEqual(snapshotGroups.first?.record.snapshots.first?.isStarred, true)
        XCTAssertEqual(
            snapshotGroups.first?.record.snapshots.first?.content, "old version")

        let bookState = BearyDiaryBookStore.loadState(accountId: accountId)
        XCTAssertEqual(bookState.books.map { $0.id }, ["export-test-book"])
        XCTAssertEqual(bookState.assignments["imp-export-test-1"], "export-test-book")
        XCTAssertNil(bookState.assignments["imp-export-test-2"])
        XCTAssertTrue(bookState.defaultsSeeded)
        let coverFileName = try XCTUnwrap(bookState.books.first?.customCoverImageFileName)
        XCTAssertEqual(
            BearyDiaryBookStore.loadCoverImageData(
                accountId: accountId, fileName: coverFileName), coverData)
        XCTAssertEqual(
            BearyBookmarkSyncStore.bookmarks(accountId: accountId)["imp-export-test-1"],
            Int(nowMs))
        XCTAssertEqual(
            BearyBookmarkSyncStore.removedTable(accountId: accountId)["imp-export-test-2"],
            Int(nowMs))

        // 再收集回来：四类都在、entryId 已是映射后 id。
        let collected = BearyExportCollections.collect(
            accountId: accountId,
            entryIds: ["imp-export-test-1", "imp-export-test-2"])
        XCTAssertEqual(Set(collected.comments.map { $0.uuid }),
                       ["export-test-c1", "export-test-c2"])
        XCTAssertEqual(collected.commentImageData[imageHash],
                       imageData.base64EncodedString())
        XCTAssertEqual(collected.snapshots.first?.entryId, "imp-export-test-1")
        XCTAssertEqual(collected.books.map { $0.id }, ["export-test-book"])
        XCTAssertEqual(collected.bookCoverImageData["export-test-book"],
                       coverData.base64EncodedString())
        XCTAssertEqual(Set(collected.bookmarks.map { $0.entryId }),
                       ["imp-export-test-1", "imp-export-test-2"])

        // 重导同一包幂等：评论／快照不重复。
        _ = BearyExportCollections.apply(
            payload, accountId: accountId,
            entryIdMap: ["orig-export-1": "imp-export-test-1",
                         "orig-export-2": "imp-export-test-2"])
        XCTAssertEqual(
            BearyProfileAssetsStore.set(accountId: accountId).comments.count, 2)
        XCTAssertEqual(
            BearySnapshotCache.loadAllRecordsSync(accountId: accountId)
                .filter { $0.entryId == "imp-export-test-1" }
                .first?.record.snapshots.count, 1)

        // 负快照 id 跨设备撞号、正文不同：改号并存不吞。
        var colliding = BearyExportCollections.Payload()
        var other = snapshot
        other.content = "different version"
        other.starred = 0
        colliding.snapshots = [BearyExportCollections.SnapshotGroup(
            entryId: "orig-export-1", snapshots: [other],
            pendingStarred: nil, pendingClear: nil)]
        _ = BearyExportCollections.apply(
            colliding, accountId: accountId,
            entryIdMap: ["orig-export-1": "imp-export-test-1"])
        let contents = BearySnapshotCache.loadAllRecordsSync(accountId: accountId)
            .filter { $0.entryId == "imp-export-test-1" }
            .first?.record.snapshots.compactMap { $0.content } ?? []
        XCTAssertEqual(Set(contents), ["old version", "different version"])
        // 改号后 id 唯一；重导撞号包不重复追加（幂等）。
        let collidedIds = BearySnapshotCache.loadAllRecordsSync(accountId: accountId)
            .filter { $0.entryId == "imp-export-test-1" }
            .first?.record.snapshots.compactMap { $0.id } ?? []
        XCTAssertEqual(collidedIds.count, 2)
        XCTAssertEqual(Set(collidedIds).count, 2)
        _ = BearyExportCollections.apply(
            colliding, accountId: accountId,
            entryIdMap: ["orig-export-1": "imp-export-test-1"])
        XCTAssertEqual(
            BearySnapshotCache.loadAllRecordsSync(accountId: accountId)
                .filter { $0.entryId == "imp-export-test-1" }
                .first?.record.snapshots.count, 2)
    }
    // MARK: Markdown 自动分篇（榴莲包直认回归）

    /// 榴莲 Markdown 包实测结构：.md 平铺、文件名
    /// YYYYMMDDTHHMMSS+空格+标题、无 front matter、正文图片引用
    /// 指 image/。日期时间与标题只在文件名里，旧解析认不出整包
    /// 掉进手动对字段且日期无字段可选。
    func testAutoSplitDurianFileNameTimestampAndTitle() {
        let drafts = BearyDiaryImportAutoSplit.split(
            text: "\u{4eca}\u{5929}\u{53bb}\u{770b}\u{6d77}\u{3002}\n\n![](image/20261219_213000.jpg)\n",
            fileName: "20261219T213000 \u{770b}\u{6d77}.md")
        XCTAssertEqual(drafts.count, 1)
        XCTAssertEqual(drafts.first?.dateText, "2026-12-19 21:30")
        XCTAssertEqual(drafts.first?.title, "\u{770b}\u{6d77}")
        XCTAssertEqual(
            drafts.first?.bodyLines.filter { !$0.isEmpty }.count, 2)
    }

    func testAutoSplitMultiEntryDateHeadings() {
        let text = """
        ## 2026\u{5e74}12\u{6708}19\u{65e5} \u{661f}\u{671f}\u{516d}
        \u{7b2c}\u{4e00}\u{7bc7}\u{6b63}\u{6587}\u{3002}
        #\u{6d77}\u{8fb9} #\u{6563}\u{6b65}

        ## 2026.12.18 20:15 \u{591c}\u{8bfb}
        \u{7b2c}\u{4e8c}\u{7bc7}\u{6b63}\u{6587}\u{3002}
        \u{5730}\u{70b9}\u{ff1a}\u{5b81}\u{6ce2}
        """
        let drafts = BearyDiaryImportAutoSplit.split(
            text: text, fileName: "diary.md")
        XCTAssertEqual(drafts.count, 2)
        XCTAssertEqual(drafts[0].dateText, "2026-12-19")
        XCTAssertEqual(drafts[0].tags.count, 2)
        XCTAssertEqual(drafts[1].dateText, "2026-12-18 20:15")
        XCTAssertEqual(drafts[1].title, "\u{591c}\u{8bfb}")
        XCTAssertEqual(drafts[1].locationName, "\u{5b81}\u{6ce2}")
    }

    func testAutoSplitFrontMatterAliasesAndListTags() {
        let text = """
        ---
        title: "\u{770b}\u{6d77}"
        created_at: 2026-12-19 21:30
        tags:
          - \u{6d77}\u{8fb9}
          - \u{6563}\u{6b65}
        location: \u{5b81}\u{6ce2}
        ---
        \u{6b63}\u{6587}\u{3002}
        ---
        \u{65e5}\u{671f}: 2026-12-18
        ---
        \u{7b2c}\u{4e8c}\u{7bc7}\u{3002}
        """
        let drafts = BearyDiaryImportAutoSplit.split(
            text: text, fileName: "export.md")
        XCTAssertEqual(drafts.count, 2)
        XCTAssertEqual(drafts[0].dateText, "2026-12-19 21:30")
        XCTAssertEqual(drafts[0].title, "\u{770b}\u{6d77}")
        XCTAssertEqual(drafts[0].tags.count, 2)
        XCTAssertEqual(drafts[0].locationName, "\u{5b81}\u{6ce2}")
        XCTAssertEqual(drafts[1].dateText, "2026-12-18")
    }

    func testAutoSplitFrontMatterDateBeatsTimeAndKeepsPreamble() {
        // date 与 time 并存：取 date，不因字典顺序取到纯时间失效。
        let frontMatter = """
        ---
        date: 2026-12-19
        time: 20:00
        ---
        body text.
        """
        let drafts = BearyDiaryImportAutoSplit.split(
            text: frontMatter, fileName: "diary.md")
        XCTAssertEqual(drafts.count, 1)
        XCTAssertEqual(drafts.first?.dateText, "2026-12-19")

        // 标题行 + 日期行带天气：标题不丢，天气记下。
        let titled = "# \u{770b}\u{6d77}\n2026-12-19 \u{6674}\nbody text.\n"
        let titledDrafts = BearyDiaryImportAutoSplit.split(
            text: titled, fileName: "diary.md")
        XCTAssertEqual(titledDrafts.count, 1)
        XCTAssertEqual(titledDrafts.first?.title, "\u{770b}\u{6d77}")
        XCTAssertEqual(titledDrafts.first?.weather, "\u{6674}")

        // 正文内分隔线保留；首界前内容并入首篇不丢。
        let withRule = "intro line\n## 2026-12-19\nfirst\n---\nsecond\n"
        let ruleDrafts = BearyDiaryImportAutoSplit.split(
            text: withRule, fileName: "diary.md")
        XCTAssertEqual(ruleDrafts.count, 1)
        XCTAssertTrue(ruleDrafts.first?.bodyLines.contains("intro line") == true)
        XCTAssertTrue(ruleDrafts.first?.bodyLines.contains("---") == true)
    }

    func testAutoSplitRejectsInvalidAndDateless() {
        XCTAssertTrue(BearyDiaryImportAutoSplit.split(
            text: "## 2026-02-31\n\u{6b63}\u{6587}\u{3002}",
            fileName: "diary.md").isEmpty)
        XCTAssertTrue(BearyDiaryImportAutoSplit.split(
            text: "\u{6ca1}\u{6709}\u{65e5}\u{671f}\u{7684}\u{6b63}\u{6587}\u{3002}",
            fileName: "diary.md").isEmpty)
    }

    // MARK: - 损坏止血（评论/头像集＋收藏＋墓碑）

    private func purgeProfileKeys() {
        let defaults = UserDefaults.standard
        for key in defaults.dictionaryRepresentation().keys
        where key.hasPrefix("beary.v2.profileAssets.-1")
            || key.hasPrefix("beary.v2.bookmarks.")
            || key.hasPrefix("beary.tombstone.pending.-1") {
            defaults.removeObject(forKey: key)
        }
    }

    func testCompleteBackupExcludesTrashedVaultCollectionsButKeepsLockedEntries() throws {
        let accountId = -1
        let prefix = "backup-vault-" + UUID().uuidString
        let liveVaultId = prefix + "-live"
        let trashVaultId = prefix + "-trash"
        let snapshotVaultId = prefix + "-snapshot"
        let lockedId = prefix + "-locked"
        let ordinaryId = prefix + "-ordinary"
        let ids = [liveVaultId, trashVaultId, snapshotVaultId, lockedId, ordinaryId]
        let now = Date.nowMs
        var liveVault = BearySyncTestHelpers.makeEntry(id: liveVaultId, createdAtMs: now)
        liveVault.archived = 1
        let staleVisibleCopy = BearySyncTestHelpers.makeEntry(id: trashVaultId, createdAtMs: now)
        var locked = BearySyncTestHelpers.makeEntry(id: lockedId, createdAtMs: now)
        locked.faceLocked = 1
        var trashVault = BearySyncTestHelpers.makeTrashItem(id: trashVaultId, deletedAtMs: now)
        trashVault.isVaulted = true
        var snapshotVault = BearySyncTestHelpers.makeTrashItem(id: snapshotVaultId, deletedAtMs: now)
        var original = BearySyncTestHelpers.makeEntry(id: snapshotVaultId, createdAtMs: now)
        original.archived = 1
        snapshotVault.entrySnapshot = original
        var lockedTrash = BearySyncTestHelpers.makeTrashItem(id: lockedId, deletedAtMs: now)
        lockedTrash.isFaceLocked = true
        lockedTrash.entrySnapshot = locked
        let excluded = BearyExportCollections.backupVaultEntryIds(
            entries: [liveVault, staleVisibleCopy, locked],
            trash: [trashVault, snapshotVault, lockedTrash])
        XCTAssertEqual(excluded, [liveVaultId, trashVaultId, snapshotVaultId])

        let defaults = UserDefaults.standard
        let profile = BearyProfileAssetsStore.key(accountId: accountId)
        let bookmarks = BearyBookmarkSyncStore.key(accountId: accountId)
        let removed = BearyBookmarkSyncStore.removedKey(accountId: accountId)
        let keys = [profile, bookmarks, removed]
        let saved = keys.map { defaults.object(forKey: $0) }
        let bookURL = try XCTUnwrap(BearyDiaryBookStore.fileURL(accountId: accountId))
        let savedBooks = try? Data(contentsOf: bookURL)
        let base = try XCTUnwrap(BearyPaths.appSupport)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let fixtures = ids.map { base.appendingPathComponent("beary_snapshot_cache_-1_" + $0 + ".json") }
        let mediaDir = BearyProfileAssetsStore.persistentDirectory()
        var mediaFiles: [URL] = []
        defer {
            for (key, value) in zip(keys, saved) {
                if let value { defaults.set(value, forKey: key) }
                else { defaults.removeObject(forKey: key) }
            }
            if let savedBooks { try? savedBooks.writeAtomically(to: bookURL) }
            else { try? FileManager.default.removeItem(at: bookURL) }
            for url in fixtures + mediaFiles { try? FileManager.default.removeItem(at: url) }
        }
        var comments: [BearyCommentSyncRecord] = []
        var hashes: [String: String] = [:]
        for (id, url) in zip(ids, fixtures) {
            let bytes = Data(("synthetic-comment-" + id).utf8)
            let hash = BearyCrypto.sha256Hex(bytes)
            let media = mediaDir.appendingPathComponent(hash)
            try bytes.writeAtomically(to: media)
            mediaFiles.append(media)
            hashes[id] = hash
            comments.append(BearyCommentSyncRecord(
                uuid: id + "-comment", entryId: id, content: "synthetic annotation",
                imageHash: hash, createdAt: Int64(now), deleted: false))
            var snapshot = BearyEntrySnapshot()
            snapshot.entryId = id
            snapshot.content = "synthetic snapshot"
            snapshot.createdAt = now
            snapshot.starred = 1
            let record = BearySnapshotCache.Record(savedAt: 100, snapshots: [snapshot],
                                                  pendingStarred: nil, pendingClear: nil)
            let data = try XCTUnwrap(BearyStoreSchema.encodeObject(record, encoder: BearyJSON.encoder))
            try data.writeAtomically(to: url)
        }
        defaults.set(try JSONEncoder().encode(BearyProfileAssetsSet(avatar: .empty, comments: comments)), forKey: profile)
        defaults.set(Dictionary(uniqueKeysWithValues: ids.map { ($0, now) }), forKey: bookmarks)
        defaults.set([String: Int](), forKey: removed)
        var state = BearyDiaryBookStore.State()
        state.assignmentUpdatedAt = Dictionary(uniqueKeysWithValues: ids.map { ($0, Int64(now)) })
        state.defaultsSeeded = true
        try JSONEncoder().encode(state).writeAtomically(to: bookURL)
        let payload = try XCTUnwrap(BearyExportCollections.collectExport(
            accountId: accountId, excludingEntryIds: excluded, requireComplete: true))
        let expected: Set<String> = [lockedId, ordinaryId]
        XCTAssertEqual(Set(payload.comments.map(\.entryId)), expected)
        XCTAssertEqual(Set(payload.bookmarks.map(\.entryId)), expected)
        XCTAssertEqual(Set(payload.bookAssignments.map(\.entryId)), expected)
        XCTAssertEqual(Set(payload.snapshots.map(\.entryId)).intersection(ids), expected)
        XCTAssertEqual(Set(payload.commentImageData.keys), Set(expected.compactMap { hashes[$0] }))
        XCTAssertTrue(payload.defaultsSeeded)
    }

    func testCompleteExportSnapshotsRejectsNewerSchema() throws {
        let base = try XCTUnwrap(BearyPaths.appSupport)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let url = base.appendingPathComponent("beary_snapshot_cache_-1_future-" + UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        let empty = BearySnapshotCache.Record(savedAt: 100, snapshots: [], pendingStarred: nil, pendingClear: nil)
        let bytes = try XCTUnwrap(BearyStoreSchema.encodeObject(empty, encoder: BearyJSON.encoder))
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        object["schemaVersion"] = BearyStoreSchema.currentVersion + 1
        let future = try JSONSerialization.data(withJSONObject: object)
        try future.writeAtomically(to: url)
        XCTAssertNil(BearySnapshotCache.loadExportRecords(accountId: -1, requireComplete: true))
        XCTAssertEqual(try Data(contentsOf: url), future)
    }

    func testCompleteExportDoesNotHealProfileOrBookmarkValues() throws {
        purgeProfileKeys()
        defer { purgeProfileKeys() }
        let defaults = UserDefaults.standard
        let profile = BearyProfileAssetsStore.key(accountId: -1)
        let profileBackup = BearyAuxStoreGuard.lastGoodKey(forKey: profile)
        let old = try JSONEncoder().encode(BearyProfileAssetsSet.empty)
        defaults.set(old, forKey: profileBackup)
        defaults.set("bad profile", forKey: profile)
        XCTAssertNil(BearyProfileAssetsStore.completeExportSet(accountId: -1))
        XCTAssertEqual(defaults.string(forKey: profile), "bad profile")
        XCTAssertEqual(defaults.data(forKey: profileBackup), old)
        let bookmark = BearyBookmarkSyncStore.key(accountId: -1)
        let bookmarkBackup = BearyAuxStoreGuard.lastGoodKey(forKey: bookmark)
        defaults.set(["old": 1000], forKey: bookmarkBackup)
        defaults.set("bad bookmark", forKey: bookmark)
        XCTAssertNil(BearyBookmarkSyncStore.completeExportRecords(accountId: -1))
        XCTAssertEqual(defaults.string(forKey: bookmark), "bad bookmark")
        XCTAssertEqual(defaults.dictionary(forKey: bookmarkBackup)?["old"] as? Int, 1000)
    }

    func testCorruptProfileSetAbortsCommentAndQuarantinesOriginal() {
        purgeProfileKeys()
        defer { purgeProfileKeys() }
        let key = BearyProfileAssetsStore.key(accountId: -1)
        let corrupt = Data("{not-json".utf8)
        UserDefaults.standard.set(corrupt, forKey: key)
        // 无 last-good：新增评论中止，不拿空集覆盖整集。
        XCTAssertNil(BearyProfileAssetsStore.addComment(
            entryId: "b_1", content: "hi", imageHash: nil, accountId: -1))
        XCTAssertNil(UserDefaults.standard.object(forKey: key))
        let quarantined = UserDefaults.standard.dictionaryRepresentation().keys
            .filter { $0.hasPrefix(key + ".corrupt-") }
        XCTAssertEqual(quarantined.count, 1)
        XCTAssertEqual(UserDefaults.standard.data(forKey: quarantined[0]), corrupt)
        // 隔离后可重新开始。
        XCTAssertNotNil(BearyProfileAssetsStore.addComment(
            entryId: "b_1", content: "hi", imageHash: nil, accountId: -1))
    }

    func testCorruptProfileSetHealsFromLastGood() throws {
        purgeProfileKeys()
        defer { purgeProfileKeys() }
        let record = try XCTUnwrap(BearyProfileAssetsStore.addComment(
            entryId: "b_1", content: "hi", imageHash: nil, accountId: -1))
        let key = BearyProfileAssetsStore.key(accountId: -1)
        XCTAssertNotNil(UserDefaults.standard.data(
            forKey: BearyAuxStoreGuard.lastGoodKey(forKey: key)))
        UserDefaults.standard.set(Data("{broken".utf8), forKey: key)
        let healed = BearyProfileAssetsStore.set(accountId: -1)
        XCTAssertEqual(healed.comments.map { $0.uuid }, [record.uuid])
        XCTAssertNotNil(BearyProfileAssetsStore.addComment(
            entryId: "b_1", content: "yo", imageHash: nil, accountId: -1))
        XCTAssertEqual(BearyProfileAssetsStore.liveComments(entryId: "b_1", accountId: -1).count, 2)
    }

    func testCardCountsReconcileLiveRowsWithoutExposingHiddenOrUnverifiedEntries() {
        func record(_ uuid: String, _ entry: String, deleted: Bool = false) -> BearyCommentSyncRecord {
            BearyCommentSyncRecord(uuid: uuid, entryId: entry, content: "synthetic", imageHash: nil,
                                   createdAt: 1, deleted: deleted)
        }
        let assets = BearyProfileAssetsSet(avatar: .empty, comments: [
            record("a", "visible"), record("b", "visible"), record("c", "visible", deleted: true),
            record("d", "locked"), record("e", "vault"), record("f", "missing"),
            record("g", "duplicate"), record("h", "offscreen"),
            record("same-tombstone", "visible"), record("same-tombstone", "visible", deleted: true),
            record("same-cross", "visible"), record("same-cross", "offscreen"),
            record("a", "visible"), record("i", "placeholder"), record("j", "sample-1")
        ])
        let requested: Set<String> = ["visible", "locked", "vault", "missing", "duplicate", "placeholder", "sample-1"]
        let visible = BearySyncTestHelpers.makeEntry(id: "visible", createdAtMs: 1735689600000)
        var locked = BearySyncTestHelpers.makeEntry(id: "locked", createdAtMs: 1735689600000)
        locked.faceLocked = 1
        var vault = BearySyncTestHelpers.makeEntry(id: "vault", createdAtMs: 1735689600000)
        vault.archived = 1
        let duplicate = BearySyncTestHelpers.makeEntry(id: "duplicate", createdAtMs: 1735689600000)
        var nextDayDuplicate = duplicate
        nextDayDuplicate.createdAt = 1735776000000
        nextDayDuplicate.faceLocked = 1
        var placeholder = BearySyncTestHelpers.makeEntry(id: "placeholder", createdAtMs: 1735689600000)
        placeholder.placeholder = true
        let sample = BearySyncTestHelpers.makeEntry(id: "sample-1", createdAtMs: 1735689600000)
        let checked = BearyProfileAssetsSet.verifiedCardCommentIDs(
            requested: requested, liveEntries: [visible, locked, vault, duplicate, nextDayDuplicate, placeholder, sample])
        XCTAssertEqual(checked, ["visible"])
        XCTAssertEqual(assets.liveCommentCounts(visibleEntryIDs: checked), ["visible": 2])
        XCTAssertTrue(BearyProfileAssetsSet.verifiedCardCommentIDs(requested: requested, liveEntries: nil).isEmpty)
        var after = assets
        after.comments[0].deleted = true
        XCTAssertEqual(after.liveCommentCounts(visibleEntryIDs: checked), ["visible": 1])
        after.comments[1].deleted = true
        XCTAssertTrue(after.liveCommentCounts(visibleEntryIDs: checked).isEmpty)
    }

    func testSharedCommentProjectionMatchesDetailForBlankImagesConflictsAndDeletion() {
        let id = "synthetic-entry"
        let a = comment("a", id, "  \n ")
        let b = comment("b", id, "", imageHash: " ")
        var assets = BearyProfileAssetsSet(avatar: .empty, comments: [a, b])
        XCTAssertEqual(assets.liveComments(entryId: id).count, 2) // retain stored records
        XCTAssertTrue(assets.displayableComments(entryId: id).isEmpty)
        XCTAssertTrue(assets.liveCommentCounts(visibleEntryIDs: [id]).isEmpty)

        var text = comment("text", id, "fictional text", createdAt: 2)
        text.anchor = BearyAnnotationAnchor(
            paragraphFingerprint: "synthetic", paragraphIndex: 0, startOffset: 0,
            selectedText: "fictional", prefix: "", suffix: " text")
        let image = comment("image", id, "", imageHash: "test-hash", createdAt: 1)
        let conflicting = comment("cross", id, "fictional")
        let other = comment("cross", "other", "fictional")
        let duplicate = text
        let tombstone = comment("gone", id, "", deleted: true)
        assets.comments += [text, image, conflicting, other, duplicate, tombstone,
                            comment("gone", id, "old")]
        XCTAssertEqual(assets.displayableComments(entryId: id).map { $0.uuid }, ["image", "text"])
        XCTAssertEqual(assets.liveCommentCounts(visibleEntryIDs: [id, "other"]), [id: 1]) // image only
        assets.comments.append(comment("image", id, "", deleted: true))
        XCTAssertEqual(assets.displayableComments(entryId: id).map { $0.uuid }, ["text"])
        XCTAssertTrue(assets.liveCommentCounts(visibleEntryIDs: [id]).isEmpty) // only the annotation remains
        XCTAssertTrue(assets.displayableComments(entryId: "other").isEmpty)
    }

    func testSharedCommentProjectionInvisibleOnlyBodyAndBlankHash() {
        let id = "synthetic-invisible"
        var anchored = comment("anchored", id, "fictional", imageHash: "", createdAt: 3)
        anchored.anchor = BearyAnnotationAnchor(
            paragraphFingerprint: "synthetic", paragraphIndex: 0, startOffset: 0,
            selectedText: "fictional", prefix: "", suffix: "")
        let assets = BearyProfileAssetsSet(avatar: .empty, comments: [
            comment("zwsp", id, "\u{200B}\u{200D}", createdAt: 1),
            comment("object", id, "\u{FFFC}", createdAt: 2),
            anchored,
            comment("text-blank-hash", id, "fictional", imageHash: " ", createdAt: 4),
            comment("padded-hash", id, "", imageHash: " test-hash ", createdAt: 5),
        ])
        let projected = assets.displayableComments(entryId: id)
        XCTAssertEqual(projected.map { $0.uuid },
                       ["anchored", "text-blank-hash", "padded-hash"])
        // Blank hashes normalize to nil so no broken image slot renders
        // and the anchored record stays eligible for inline display.
        XCTAssertNil(projected[0].imageHash)
        XCTAssertNil(projected[1].imageHash)
        XCTAssertEqual(projected[2].imageHash, "test-hash")
        XCTAssertEqual(assets.liveCommentCounts(visibleEntryIDs: [id]), [id: 2])
        // Stored records keep their original values.
        XCTAssertEqual(assets.comments.first { $0.uuid == "anchored" }?.imageHash, "")
    }

    func testCardCountKeepsUnplacedAnnotationsSeparateFromOrdinaryReplies() {
        let id = "fixture-annotated"
        let anchor = BearyAnnotationAnchor(paragraphFingerprint: "fictional", paragraphIndex: 2,
                                           startOffset: 3, selectedText: "gone", prefix: "", suffix: "")
        var note = comment("note", id, "unchanged note", createdAt: 1)
        note.anchor = anchor
        var mediaNote = comment("note-image", id, "", imageHash: "fixture-image", createdAt: 2)
        mediaNote.anchor = anchor
        var assets = BearyProfileAssetsSet(avatar: .empty, comments: [note, mediaNote])
        XCTAssertTrue(assets.liveCommentCounts(visibleEntryIDs: [id]).isEmpty)
        let fallback = BearyCommentPlacement(records: assets.displayableComments(entryId: id),
                                              appliedRanges: [], appliedTextLength: nil)
        XCTAssertEqual(fallback.footerRecords.map { $0.uuid }, ["note", "note-image"])
        let reply = comment("plain", id, "unchanged note", createdAt: 3)
        assets.comments += [reply, reply, comment("image", id, "", imageHash: "fixture-image", createdAt: 4)]
        XCTAssertEqual(assets.liveCommentCounts(visibleEntryIDs: [id]), [id: 2])
        XCTAssertEqual(assets.displayableComments(entryId: id).count, 4)
        XCTAssertTrue(assets.liveCommentCounts(visibleEntryIDs: []).isEmpty)
        XCTAssertNotNil(assets.comments.first?.anchor)
    }

    func testSharedCommentProjectionSingleBucketAndStaleSnapshot() {
        // Single local bucket (settled 2026-12-22): comments ignore the
        // account, exactly like diaries, so an account switch must not
        // hide them. Owner authorization lives in the detail layer
        // (isAuthor/currentOwner), not in store bucketing; key(accountId:)
        // always resolves to the -1 bucket and legacy sets merge into it.
        purgeProfileKeys()
        defer { purgeProfileKeys() }
        let id = "synthetic-owner-" + UUID().uuidString
        let a = 987_219
        let b = 987_218
        let record = BearyProfileAssetsStore.addComment(entryId: id, content: "fictional", imageHash: nil, accountId: a)
        XCTAssertNotNil(record)
        XCTAssertNotNil(BearyProfileAssetsStore.addComment(entryId: id, content: "  ", imageHash: nil, accountId: a))
        let old = BearyProfileAssetsStore.readOnlyCardCounts(accountId: a, visibleEntryIDs: [id])
        XCTAssertEqual(old?.counts[id], 1)
        XCTAssertTrue(old?.isCurrent() == true)
        XCTAssertEqual(BearyProfileAssetsStore.displayableComments(entryId: id, accountId: a).count, 1)
        XCTAssertEqual(BearyProfileAssetsStore.displayableComments(entryId: id, accountId: b).count, 1)
        XCTAssertEqual(BearyProfileAssetsStore.readOnlyLiveCommentCounts(accountId: b, visibleEntryIDs: [id]), [id: 1])
        guard let uuid = record?.uuid else { return }
        BearyProfileAssetsStore.removeComment(uuid: uuid, entryId: id, accountId: a)
        XCTAssertFalse(old?.isCurrent() == true)
        XCTAssertTrue(BearyProfileAssetsStore.displayableComments(entryId: id, accountId: a).isEmpty)
        XCTAssertTrue(BearyProfileAssetsStore.readOnlyLiveCommentCounts(accountId: a, visibleEntryIDs: [id]).isEmpty)
    }

    func testDetailAnnotationExactInputsAndPlacement() throws {
        let text = "caf\u{e9}\n\u{fffc}note"
        let edited = "cafe\u{301}\n\u{fffc}note"
        XCTAssertEqual(text, edited)
        XCTAssertFalse(BearyAnnotationInputs.sameText(text, edited))
        var note = comment("same", "entry", "caf\u{e9}")
        note.anchor = try XCTUnwrap(BearyAnnotationAnchor.make(text: text, range: (text as NSString).range(of: "note")))
        let owner = BearyBookmarkProjection.Owner(accountId: 7, sessionGeneration: 1, authEpoch: 2)
        let ticket = try XCTUnwrap(BearyLocalClearDurableState.captureLocalMutation())
        let initial = BearyAnnotationInputs(page: UUID(), clear: ticket, owner: owner, style: 1, category: "M",
            contrast: 0, indent: false, zone: "UTC", comments: [note])
        var previous: BearyAnnotationInputs?
        var builds = 0
        func render(_ input: BearyAnnotationInputs, locked: Bool = false, visible: Bool = true) {
            _ = input.baseIfNeeded(applied: previous == input, locked: locked, visible: visible) {
                builds += 1
                return NSAttributedString(string: text)
            }
            previous = input
        }
        for _ in 0..<100 { render(initial) }
        XCTAssertEqual(builds, 1)
        var changed = initial
        changed.style = 2
        render(changed)
        changed.category = "XL"
        render(changed)
        changed.page = UUID()
        render(changed)
        changed.owner = .init(accountId: 7, sessionGeneration: 2, authEpoch: 2)
        render(changed)
        changed.comments[0].content = "cafe\u{301}"
        render(changed)
        changed.comments[0].anchor?.startOffset += 1
        render(changed)
        changed.comments[0].imageHash = "image"
        render(changed)
        XCTAssertEqual(builds, 8)
        render(changed, locked: true)
        render(changed, visible: false)
        changed.clear = nil
        render(changed)
        render(changed)
        changed.owner = nil
        changed.clear = ticket
        render(changed)
        render(changed)
        XCTAssertEqual(builds, 14)
        let range = NSRange(location: 10, length: 2)
        func footer(_ rows: [BearyCommentSyncRecord], length: Int?) -> [String] {
            BearyCommentPlacement(records: rows, appliedRanges: [("same", range)],
                                  appliedTextLength: length).footerRecords.map(\.uuid)
        }
        XCTAssertEqual(footer(changed.comments, length: 12), ["same"])
        XCTAssertEqual(footer([note], length: nil), ["same"])
        XCTAssertEqual(footer([note], length: 11), ["same"])
        XCTAssertEqual(footer([note], length: 12), [])
        XCTAssertNil(note.anchor?.resolve(in: "gone"))
        XCTAssertEqual(note.anchor?.resolve(in: edited), (edited as NSString).range(of: "note"))
    }

    func testInlinePlacementUsesAppliedRangeNotAnchorResolutionAlone() {
        let id = "synthetic-inline-placement"
        let anchor = BearyAnnotationAnchor(paragraphFingerprint: "test", paragraphIndex: 0,
            startOffset: 0, selectedText: "fictional", prefix: "", suffix: "")
        var inline = comment("inline", id, "placed")
        inline.anchor = anchor
        var orphan = comment("orphan", id, "unplaced")
        orphan.anchor = anchor
        let footer = comment("footer", id, "ordinary")
        let records = [inline, orphan, footer]
        let ranges = [(uuid: "inline", range: NSRange(location: 10, length: 6)),
                      (uuid: "orphan", range: NSRange(location: 30, length: 9)),
                      (uuid: "footer", range: NSRange(location: 0, length: 8))]
        let placed = BearyCommentPlacement(records: records, appliedRanges: ranges, appliedTextLength: 20)
        XCTAssertEqual(placed.inlineIDs, ["inline"])
        XCTAssertEqual(placed.footerRecords.map(\.uuid), ["orphan", "footer"])
        let hidden = BearyCommentPlacement(records: records, appliedRanges: ranges, appliedTextLength: nil)
        XCTAssertTrue(hidden.inlineIDs.isEmpty)
        XCTAssertEqual(hidden.footerRecords.map(\.uuid), ["inline", "orphan", "footer"])
    }

    func testConfirmedCommentRemovalUsesSelectedIdentityNotLaterRowPosition() throws {
        purgeProfileKeys()
        defer { purgeProfileKeys() }
        let ticket = try XCTUnwrap(BearyLocalClearDurableState.captureLocalMutation())
        let id = "synthetic-confirm-delete"
        let first = try XCTUnwrap(BearyProfileAssetsStore.addComment(entryId: id, content: "first",
            imageHash: nil, accountId: -1, uuid: "first", createdAtMs: 100))
        let selected = try XCTUnwrap(BearyProfileAssetsStore.addComment(entryId: id, content: "selected",
            imageHash: nil, accountId: -1, uuid: "selected", createdAtMs: 200))
        let inserted = try XCTUnwrap(BearyProfileAssetsStore.addComment(entryId: id, content: "inserted",
            imageHash: nil, accountId: -1, uuid: "inserted", createdAtMs: 150))
        let reordered = BearyProfileAssetsStore.displayableComments(entryId: id, accountId: -1)
        XCTAssertEqual(reordered.map(\.uuid), [first.uuid, inserted.uuid, selected.uuid])
        let receipt = try XCTUnwrap(BearyProfileAssetsStore.removeConfirmedComment(selected, accountId: -1,
            clearTicket: ticket, isAuthorized: { true }))
        XCTAssertEqual(receipt.original, selected)
        XCTAssertEqual(BearyProfileAssetsStore.displayableComments(entryId: id, accountId: -1).map(\.uuid),
                       [first.uuid, inserted.uuid])
        XCTAssertNil(BearyProfileAssetsStore.removeConfirmedComment(selected, accountId: -1,
            clearTicket: ticket, isAuthorized: { true }))
        // Unrelated save preserves the active deletion receipt.
        XCTAssertNotNil(BearyProfileAssetsStore.addComment(entryId: "unrelated", content: "new",
                                                          imageHash: nil, accountId: -1))
        XCTAssertTrue(BearyProfileAssetsStore.restoreConfirmedComment(receipt, accountId: -1, isAuthorized: { true }))
        XCTAssertFalse(BearyProfileAssetsStore.restoreConfirmedComment(receipt, accountId: -1, isAuthorized: { true }))
        let later = try XCTUnwrap(BearyProfileAssetsStore.removeConfirmedComment(selected, accountId: -1,
            clearTicket: ticket, isAuthorized: { true }))
        XCTAssertFalse(BearyProfileAssetsStore.restoreConfirmedComment(receipt, accountId: -1, isAuthorized: { true }))
        XCTAssertTrue(BearyProfileAssetsStore.restoreConfirmedComment(later, accountId: -1, isAuthorized: { true }))
        XCTAssertEqual(BearyProfileAssetsStore.displayableComments(entryId: id, accountId: -1).map(\.uuid),
                       [first.uuid, inserted.uuid, selected.uuid])
        // Existing non-UI save/restore paths also invalidate an old token.
        let third = try XCTUnwrap(BearyProfileAssetsStore.removeConfirmedComment(selected, accountId: -1,
            clearTicket: ticket, isAuthorized: { true }))
        BearyProfileAssetsStore.restoreComment(third.original, accountId: -1)
        BearyProfileAssetsStore.removeComment(uuid: selected.uuid, entryId: id, accountId: -1)
        XCTAssertFalse(BearyProfileAssetsStore.restoreConfirmedComment(third, accountId: -1, isAuthorized: { true }))
    }

    func testConfirmedCommentUndoKeepsRawNormalizedHash() throws {
        purgeProfileKeys()
        defer { purgeProfileKeys() }
        let ticket = try XCTUnwrap(BearyLocalClearDurableState.captureLocalMutation())
        let id = "synthetic-normalized-delete"
        let raw = try XCTUnwrap(BearyProfileAssetsStore.addComment(entryId: id, content: "fictional",
            imageHash: " ", accountId: -1))
        let projected = try XCTUnwrap(BearyProfileAssetsStore.displayableComments(entryId: id, accountId: -1).first)
        XCTAssertNil(projected.imageHash)
        let receipt = try XCTUnwrap(BearyProfileAssetsStore.removeConfirmedComment(projected, accountId: -1,
            clearTicket: ticket, isAuthorized: { true }))
        XCTAssertEqual(receipt.original, raw)
        XCTAssertTrue(BearyProfileAssetsStore.restoreConfirmedComment(receipt, accountId: -1, isAuthorized: { true }))
        XCTAssertEqual(BearyProfileAssetsStore.liveComments(entryId: id, accountId: -1).first?.imageHash, " ")
    }

    func testConfirmedCommentMutationRejectsChangedOrUnprovedSourceAndAbsentUndo() throws {
        purgeProfileKeys()
        defer { purgeProfileKeys() }
        let ticket = try XCTUnwrap(BearyLocalClearDurableState.captureLocalMutation())
        let defaults = UserDefaults.standard
        let id = "synthetic-confirm-source"
        let selected = try XCTUnwrap(BearyProfileAssetsStore.addComment(entryId: id, content: "selected",
            imageHash: nil, accountId: -1, uuid: "selected"))
        let key = BearyProfileAssetsStore.key(accountId: -1)
        let originalData = try XCTUnwrap(defaults.data(forKey: key))
        var wrong = selected
        wrong.entryId = "different"
        XCTAssertNil(BearyProfileAssetsStore.removeConfirmedComment(wrong, accountId: -1,
            clearTicket: ticket, isAuthorized: { true }))
        wrong = selected
        wrong.content = "changed"
        XCTAssertNil(BearyProfileAssetsStore.removeConfirmedComment(wrong, accountId: -1,
            clearTicket: ticket, isAuthorized: { true }))
        XCTAssertNil(BearyProfileAssetsStore.removeConfirmedComment(selected, accountId: -1,
            clearTicket: ticket, isAuthorized: { false }))
        XCTAssertEqual(defaults.data(forKey: key), originalData)

        let corrupt = Data("{broken".utf8)
        defaults.set(corrupt, forKey: key)
        XCTAssertNil(BearyProfileAssetsStore.removeConfirmedComment(selected, accountId: -1,
            clearTicket: ticket, isAuthorized: { true }))
        XCTAssertEqual(defaults.data(forKey: key), corrupt)
        defaults.set(originalData, forKey: key)
        let receipt = try XCTUnwrap(BearyProfileAssetsStore.removeConfirmedComment(selected, accountId: -1,
            clearTicket: ticket, isAuthorized: { true }))
        purgeProfileKeys()
        XCTAssertFalse(BearyProfileAssetsStore.restoreConfirmedComment(receipt, accountId: -1, isAuthorized: { true }))
        XCTAssertNil(defaults.object(forKey: key))
    }

    func testConfirmedCommentTicketRetiresDeleteAndUndoAcrossClear() throws {
        purgeProfileKeys()
        defer {
            BearyLocalClearDurableState.markCompleted()
            purgeProfileKeys()
        }
        let old = try XCTUnwrap(BearyLocalClearDurableState.captureLocalMutation())
        let id = "synthetic-clear-confirm"
        let selected = try XCTUnwrap(BearyProfileAssetsStore.addComment(entryId: id, content: "selected",
            imageHash: nil, accountId: -1, uuid: "selected"))
        BearyLocalClearDurableState.markUnresolved()
        BearyLocalClearDurableState.markCompleted()
        XCTAssertNil(BearyProfileAssetsStore.removeConfirmedComment(selected, accountId: -1,
            clearTicket: old, isAuthorized: { true }))
        XCTAssertEqual(BearyProfileAssetsStore.displayableComments(entryId: id, accountId: -1), [selected])
        let current = try XCTUnwrap(BearyLocalClearDurableState.captureLocalMutation())
        let receipt = try XCTUnwrap(BearyProfileAssetsStore.removeConfirmedComment(selected, accountId: -1,
            clearTicket: current, isAuthorized: { true }))
        BearyLocalClearDurableState.markUnresolved()
        BearyLocalClearDurableState.markCompleted()
        // Even if a matching synthetic tombstone still exists, the original
        // admission is retired. Do not re-capture a ticket just to undo.
        XCTAssertFalse(BearyProfileAssetsStore.restoreConfirmedComment(receipt, accountId: -1, isAuthorized: { true }))
        XCTAssertTrue(BearyProfileAssetsStore.displayableComments(entryId: id, accountId: -1).isEmpty)
    }

    func testDetailCommentReadSeparatesConfirmedEmptyFromUnavailableSource() throws {
        purgeProfileKeys()
        defer { purgeProfileKeys() }
        let id = "synthetic-detail-source"
        let defaults = UserDefaults.standard
        let key = BearyProfileAssetsStore.key(accountId: -1)
        let empty = BearyProfileAssetsStore.detailCommentRead(entryId: id, accountId: -1)
        XCTAssertTrue(empty.isComplete)
        XCTAssertTrue(empty.records.isEmpty)

        let corrupt = Data("{broken".utf8)
        defaults.set(corrupt, forKey: key)
        let failed = BearyProfileAssetsStore.detailCommentRead(entryId: id, accountId: -1)
        XCTAssertFalse(failed.isComplete)
        XCTAssertTrue(failed.records.isEmpty)
        XCTAssertNil(defaults.object(forKey: key))
        let quarantineKey = try XCTUnwrap(defaults.dictionaryRepresentation().keys.first {
            $0.hasPrefix(key + ".corrupt-")
        })
        XCTAssertEqual(defaults.data(forKey: quarantineKey), corrupt)
        // The next read must not treat the absent primary as a clean empty.
        XCTAssertFalse(BearyProfileAssetsStore.detailCommentRead(entryId: id, accountId: -1).isComplete)
        XCTAssertEqual(defaults.data(forKey: quarantineKey), corrupt)

        // Existing product policy permits a deliberate fresh write after
        // quarantine. Historical evidence alone cannot poison a valid set.
        XCTAssertNotNil(BearyProfileAssetsStore.addComment(entryId: id, content: "new",
                                                             imageHash: nil, accountId: -1))
        let new = BearyProfileAssetsStore.detailCommentRead(entryId: id, accountId: -1)
        XCTAssertTrue(new.isComplete)
        XCTAssertEqual(new.records.map(\.content), ["new"])
        XCTAssertEqual(defaults.data(forKey: quarantineKey), corrupt)
        if let record = new.records.first {
            BearyProfileAssetsStore.removeComment(uuid: record.uuid, entryId: id, accountId: -1)
        }
        let nowEmpty = BearyProfileAssetsStore.detailCommentRead(entryId: id, accountId: -1)
        XCTAssertTrue(nowEmpty.isComplete)
        XCTAssertTrue(nowEmpty.records.isEmpty)
    }

    func testDetailCommentReadKeepsObservedRecoveryUncertainUntilNewSave() throws {
        purgeProfileKeys()
        defer { purgeProfileKeys() }
        let id = "synthetic-detail-recovery"
        let defaults = UserDefaults.standard
        let key = BearyProfileAssetsStore.key(accountId: -1)
        let saved = try XCTUnwrap(BearyProfileAssetsStore.addComment(entryId: id,
            content: "old", imageHash: nil, accountId: -1))
        let original = try XCTUnwrap(defaults.data(forKey: key))
        defaults.set(Data("{broken".utf8), forKey: key)
        // Recovery can happen before detail (e.g. the existing guest merge).
        XCTAssertEqual(BearyProfileAssetsStore.set(accountId: -1).comments.map(\.uuid), [saved.uuid])
        XCTAssertEqual(defaults.dictionary(forKey: key + ".commentRecovery")?["state"] as? String, "pending")
        for _ in 0..<2 {
            let result = BearyProfileAssetsStore.detailCommentRead(entryId: id, accountId: -1)
            XCTAssertFalse(result.isComplete)
            XCTAssertEqual(result.records.map(\.uuid), [saved.uuid])
        }
        XCTAssertEqual(defaults.data(forKey: key), original)
        XCTAssertNotNil(BearyProfileAssetsStore.addComment(entryId: id, content: "new",
                                                             imageHash: nil, accountId: -1))
        let result = BearyProfileAssetsStore.detailCommentRead(entryId: id, accountId: -1)
        XCTAssertTrue(result.isComplete)
        XCTAssertEqual(defaults.dictionary(forKey: key + ".commentRecovery")?["state"] as? String, "confirmed")
        XCTAssertEqual(Set(result.records.map(\.content)), ["old", "new"])
    }

    func testRecoveredEmptyNeverImmediatelyBecomesConfirmedEmpty() throws {
        purgeProfileKeys()
        defer { purgeProfileKeys() }
        let defaults = UserDefaults.standard
        let key = BearyProfileAssetsStore.key(accountId: -1)
        let backup = BearyAuxStoreGuard.lastGoodKey(forKey: key)
        let emptyBytes = try JSONEncoder().encode(BearyProfileAssetsSet.empty)
        defaults.set(emptyBytes, forKey: backup)
        defaults.set(Data("{broken".utf8), forKey: key)
        for _ in 0..<2 {
            let result = BearyProfileAssetsStore.detailCommentRead(entryId: "synthetic-empty-recovered",
                                                                  accountId: -1)
            XCTAssertFalse(result.isComplete)
            XCTAssertTrue(result.records.isEmpty)
        }
        XCTAssertEqual(defaults.data(forKey: key), emptyBytes)
        XCTAssertEqual(defaults.data(forKey: backup), emptyBytes)
    }

    func testDetailCommentReadRejectsFutureSchemaWithoutRewriting() throws {
        purgeProfileKeys()
        defer { purgeProfileKeys() }
        let defaults = UserDefaults.standard
        let key = BearyProfileAssetsStore.key(accountId: -1)
        let bytes = try XCTUnwrap(BearyStoreSchema.encodeObject(BearyProfileAssetsSet.empty,
                                                               encoder: JSONEncoder()))
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        object["schemaVersion"] = BearyStoreSchema.currentVersion + 1
        let future = try JSONSerialization.data(withJSONObject: object)
        defaults.set(future, forKey: key)
        let result = BearyProfileAssetsStore.detailCommentRead(entryId: "synthetic-future", accountId: -1)
        XCTAssertFalse(result.isComplete)
        XCTAssertTrue(result.records.isEmpty)
        XCTAssertEqual(defaults.data(forKey: key), future)
    }

    func testDetailDurableRecoveryProofWorksWithoutPriorObservedCache() throws {
        purgeProfileKeys()
        defer { purgeProfileKeys() }
        let defaults = UserDefaults.standard
        let key = BearyProfileAssetsStore.key(accountId: -1)
        let backup = BearyAuxStoreGuard.lastGoodKey(forKey: key)
        let emptyBytes = try JSONEncoder().encode(BearyProfileAssetsSet.empty)
        // Simulate a recovered primary persisted by a previous process;
        // no recovery read in this process may be needed to label it.
        defaults.set(["version": 1, "state": "pending"] as [String: Any],
                     forKey: key + ".commentRecovery")
        defaults.set(emptyBytes, forKey: key)
        defaults.set(emptyBytes, forKey: backup)
        let result = BearyProfileAssetsStore.detailCommentRead(entryId: "synthetic-durable", accountId: -1)
        XCTAssertFalse(result.isComplete)
        XCTAssertTrue(result.records.isEmpty)
        XCTAssertEqual(defaults.data(forKey: key), emptyBytes)
        XCTAssertEqual(defaults.dictionary(forKey: key + ".commentRecovery")?["state"] as? String, "pending")

        // A legitimate normal save establishes a confirmed baseline.
        XCTAssertNotNil(BearyProfileAssetsStore.addComment(entryId: "synthetic-durable", content: "new",
                                                             imageHash: nil, accountId: -1))
        XCTAssertEqual(defaults.dictionary(forKey: key + ".commentRecovery")?["state"] as? String, "confirmed")
        XCTAssertTrue(BearyProfileAssetsStore.detailCommentRead(entryId: "synthetic-durable", accountId: -1).isComplete)
    }

    func testHistoricalRecoveryEvidenceBeforeNewConfirmedSaveAndAfterClear() throws {
        purgeProfileKeys()
        defer {
            BearyLocalClearDurableState.markCompleted()
            purgeProfileKeys()
        }
        let defaults = UserDefaults.standard
        let key = BearyProfileAssetsStore.key(accountId: -1)
        let backup = BearyAuxStoreGuard.lastGoodKey(forKey: key)
        let id = "synthetic-historical"
        let raw = try JSONEncoder().encode(BearyProfileAssetsSet(avatar: .empty,
            comments: [comment("historical", id, "fictional")]))
        // Historical versions had no durable marker.
        defaults.set(raw, forKey: key)
        defaults.set(raw, forKey: backup)
        defaults.set(Data("{historical-bad".utf8), forKey: key + ".corrupt-synthetic")
        let historical = BearyProfileAssetsStore.detailCommentRead(entryId: id, accountId: -1)
        XCTAssertFalse(historical.isComplete)
        XCTAssertEqual(historical.records.map(\.content), ["fictional"])
        XCTAssertNotNil(BearyProfileAssetsStore.addComment(entryId: id, content: "new",
                                                             imageHash: nil, accountId: -1))
        XCTAssertTrue(BearyProfileAssetsStore.detailCommentRead(entryId: id, accountId: -1).isComplete)
        XCTAssertNotNil(defaults.object(forKey: key + ".corrupt-synthetic"))
        BearyLocalClearDurableState.markUnresolved()
        purgeProfileKeys()
        BearyLocalClearDurableState.markCompleted()
        let cleared = BearyProfileAssetsStore.detailCommentRead(entryId: id, accountId: -1)
        XCTAssertTrue(cleared.isComplete)
        XCTAssertTrue(cleared.records.isEmpty)
    }

    func testDetailFingerprintRejectsOldMarkerDifferentBytesAndNewQuarantineGeneration() throws {
        purgeProfileKeys()
        defer { purgeProfileKeys() }
        let defaults = UserDefaults.standard
        let key = BearyProfileAssetsStore.key(accountId: -1)
        let backup = BearyAuxStoreGuard.lastGoodKey(forKey: key)
        let proofKey = key + ".commentRecovery"
        let id = "synthetic-proof-fingerprint"
        XCTAssertNotNil(BearyProfileAssetsStore.addComment(entryId: id, content: "one",
                                                             imageHash: nil, accountId: -1))
        let original = try XCTUnwrap(defaults.data(forKey: key))
        let proof = try XCTUnwrap(defaults.dictionary(forKey: proofKey))
        XCTAssertEqual(proof["sourceSHA256"] as? String, BearyCrypto.sha256Hex(original))
        // Historical app changed both values without updating this proof.
        let different = try JSONEncoder().encode(BearyProfileAssetsSet(avatar: .empty,
            comments: [comment("different", id, "fictional")]))
        defaults.set(different, forKey: key)
        defaults.set(different, forKey: backup)
        let changed = BearyProfileAssetsStore.detailCommentRead(entryId: id, accountId: -1)
        XCTAssertFalse(changed.isComplete)
        XCTAssertEqual(changed.records.map(\.content), ["fictional"])

        defaults.set("confirmed", forKey: proofKey)
        XCTAssertFalse(BearyProfileAssetsStore.detailCommentRead(entryId: id, accountId: -1).isComplete)
        XCTAssertNotNil(BearyProfileAssetsStore.addComment(entryId: id, content: "two",
                                                             imageHash: nil, accountId: -1))
        // Warm the exact primary, backup and proof. Real guard isolation
        // of the backup changes the shared canonical evidence revision.
        // Restore only its exact synthetic previous bytes: the primary,
        // backup and marker are now identical to the warm read, while the
        // quarantine key generation is not.
        XCTAssertTrue(BearyProfileAssetsStore.detailCommentRead(entryId: id, accountId: -1).isComplete)
        let samePrimary = try XCTUnwrap(defaults.data(forKey: key))
        let sameBackup = try XCTUnwrap(defaults.data(forKey: backup))
        let sameMarker = try XCTUnwrap(defaults.dictionary(forKey: proofKey))
        let beforeRevision = BearyAuxStoreGuard.defaultsEvidenceRevision(forKey: key)
        XCTAssertTrue(BearyAuxStoreGuard.quarantineDefaultsValue(forKey: backup))
        defaults.set(sameBackup, forKey: backup)
        XCTAssertEqual(defaults.data(forKey: key), samePrimary)
        XCTAssertEqual(defaults.data(forKey: backup), sameBackup)
        XCTAssertEqual(defaults.dictionary(forKey: proofKey)?["quarantineSHA256"] as? String,
                       sameMarker["quarantineSHA256"] as? String)
        XCTAssertNotEqual(BearyAuxStoreGuard.defaultsEvidenceRevision(forKey: key), beforeRevision)
        XCTAssertFalse(BearyProfileAssetsStore.detailCommentRead(entryId: id, accountId: -1).isComplete)
        XCTAssertNotNil(BearyProfileAssetsStore.addComment(entryId: id, content: "three",
                                                             imageHash: nil, accountId: -1))
        XCTAssertTrue(BearyProfileAssetsStore.detailCommentRead(entryId: id, accountId: -1).isComplete)
    }

    func testDetailFutureSchemaIndependentOfWarmGeneralDecodeCache() throws {
        purgeProfileKeys()
        defer { purgeProfileKeys() }
        let defaults = UserDefaults.standard
        let key = BearyProfileAssetsStore.key(accountId: -1)
        let id = "synthetic-future-warm"
        let encoded = try JSONEncoder().encode(BearyProfileAssetsSet(avatar: .empty,
            comments: [comment("future", id, "fictional")]))
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object["schemaVersion"] = BearyStoreSchema.currentVersion + 1
        let future = try JSONSerialization.data(withJSONObject: object)
        defaults.set(future, forKey: key)
        _ = BearyProfileAssetsStore.set(accountId: -1) // additive schema can decode here
        for _ in 0..<2 {
            let result = BearyProfileAssetsStore.detailCommentRead(entryId: id, accountId: -1)
            XCTAssertFalse(result.isComplete)
            XCTAssertTrue(result.records.isEmpty)
        }
        XCTAssertEqual(defaults.data(forKey: key), future)
    }

    func testProfileWriteAdmissionDeniesActiveClearBeforeReading() throws {
        purgeProfileKeys()
        defer {
            BearyLocalClearDurableState.markCompleted()
            purgeProfileKeys()
        }
        let defaults = UserDefaults.standard
        let key = BearyProfileAssetsStore.key(accountId: -1)
        let selected = try XCTUnwrap(BearyProfileAssetsStore.addComment(entryId: "synthetic-clear-write",
            content: "fictional", imageHash: nil, accountId: -1))
        let before = try XCTUnwrap(defaults.data(forKey: key))
        let proof = defaults.dictionary(forKey: key + ".commentRecovery")
        BearyLocalClearDurableState.markUnresolved()
        XCTAssertNil(BearyProfileAssetsStore.addComment(entryId: selected.entryId, content: "rejected",
                                                         imageHash: nil, accountId: -1))
        BearyProfileAssetsStore.removeComment(uuid: selected.uuid, entryId: selected.entryId, accountId: -1)
        XCTAssertEqual(defaults.data(forKey: key), before)
        XCTAssertEqual(defaults.dictionary(forKey: key + ".commentRecovery")?["sourceSHA256"] as? String,
                       proof?["sourceSHA256"] as? String)
        BearyLocalClearDurableState.markCompleted()
        XCTAssertNotNil(BearyProfileAssetsStore.addComment(entryId: selected.entryId, content: "new",
                                                            imageHash: nil, accountId: -1))
        XCTAssertTrue(BearyProfileAssetsStore.detailCommentRead(entryId: selected.entryId, accountId: -1).isComplete)
    }

    func testDetailDirectStablePrimaryReplacementAfterWarmDecode() throws {
        purgeProfileKeys()
        defer { purgeProfileKeys() }
        let defaults = UserDefaults.standard
        let key = BearyProfileAssetsStore.key(accountId: -1)
        let id = "synthetic-cache-replacement"
        let old = try XCTUnwrap(BearyProfileAssetsStore.addComment(entryId: id, content: "old",
            imageHash: nil, accountId: -1, uuid: "old"))
        XCTAssertEqual(BearyProfileAssetsStore.set(accountId: -1).comments.map(\.uuid), [old.uuid])
        XCTAssertTrue(BearyProfileAssetsStore.detailCommentRead(entryId: id, accountId: -1).isComplete)
        let new = comment("new", id, "fictional")
        let bytes = try JSONEncoder().encode(BearyProfileAssetsSet(avatar: .empty, comments: [new]))
        defaults.set(bytes, forKey: key)
        defaults.set(bytes, forKey: BearyAuxStoreGuard.lastGoodKey(forKey: key))
        // Existing proof belongs to old bytes, but both the strict and detail
        // reader should adopt the same actual new source, including on repeat.
        for _ in 0..<2 {
            let result = BearyProfileAssetsStore.detailCommentRead(entryId: id, accountId: -1)
            XCTAssertEqual(result.records.map(\.uuid), [new.uuid])
            XCTAssertFalse(result.isComplete)
            XCTAssertEqual(BearyProfileAssetsStore.set(accountId: -1).comments.map(\.uuid), [new.uuid])
        }
        XCTAssertEqual(defaults.data(forKey: key), bytes)
    }

    func testReadOnlyCardCountNeverRepairsCorruptAssetTableOrUsesPreviousCount() {
        purgeProfileKeys()
        defer { purgeProfileKeys() }
        let id = "synthetic-card-count-" + UUID().uuidString
        let uid = -1
        XCTAssertNotNil(BearyProfileAssetsStore.addComment(entryId: id, content: "synthetic", imageHash: nil, accountId: uid))
        XCTAssertEqual(BearyProfileAssetsStore.readOnlyLiveCommentCounts(accountId: uid, visibleEntryIDs: [id]), [id: 1])
        let proof = BearyProfileAssetsStore.readOnlyCardCounts(accountId: uid, visibleEntryIDs: [id])
        XCTAssertTrue(proof?.isCurrent() == true)
        let key = BearyProfileAssetsStore.key(accountId: uid)
        let defaults = UserDefaults.standard
        let damaged = Data([0xff, 0x00])
        defaults.set(damaged, forKey: key)
        XCTAssertFalse(proof?.isCurrent() == true)
        XCTAssertTrue(BearyProfileAssetsStore.readOnlyLiveCommentCounts(accountId: uid, visibleEntryIDs: [id]).isEmpty)
        XCTAssertEqual(defaults.object(forKey: key) as? Data, damaged)
        // Existing recovery evidence is not an authorized old count.
        defaults.removeObject(forKey: key)
        XCTAssertTrue(BearyProfileAssetsStore.readOnlyLiveCommentCounts(accountId: uid, visibleEntryIDs: [id]).isEmpty)
        XCTAssertNil(defaults.object(forKey: key))
    }

    func testCardCountsDenyAlreadyHealedPrimaryWithRecoveryEvidence() throws {
        purgeProfileKeys()
        defer { purgeProfileKeys() }
        let uid = -1
        let id = "synthetic-healed-" + UUID().uuidString
        XCTAssertNotNil(BearyProfileAssetsStore.addComment(entryId: id, content: "synthetic", imageHash: nil, accountId: uid))
        let defaults = UserDefaults.standard
        let key = BearyProfileAssetsStore.key(accountId: uid)
        let backupKey = BearyAuxStoreGuard.lastGoodKey(forKey: key)
        let original = try XCTUnwrap(defaults.object(forKey: backupKey) as? Data)
        let oldProof = try XCTUnwrap(BearyProfileAssetsStore.readOnlyCardCounts(accountId: uid, visibleEntryIDs: [id]))
        let corrupt = Data([0xff, 0x11, 0x00])
        defaults.set(corrupt, forKey: key)
        // Existing ordinary display path heals. Its valid-looking primary
        // and warmed cache do not prove that all later deletions survived.
        XCTAssertEqual(BearyProfileAssetsStore.set(accountId: uid).liveComments(entryId: id).count, 1)
        XCTAssertEqual(defaults.object(forKey: key) as? Data, original)
        let evidence = defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix(key + ".corrupt-") }
        XCTAssertEqual(evidence.count, 1)
        XCTAssertFalse(oldProof.isCurrent())
        XCTAssertNil(BearyProfileAssetsStore.readOnlyCardCounts(accountId: uid, visibleEntryIDs: [id]))
        XCTAssertEqual(defaults.object(forKey: key) as? Data, original)
        let evidenceKey = try XCTUnwrap(evidence.first)
        XCTAssertEqual(defaults.object(forKey: evidenceKey) as? Data, corrupt)
    }

    func testCardCountsDenyConflictingBackupAndNewEvidenceEvenIfPrimaryUnchanged() throws {
        purgeProfileKeys()
        defer { purgeProfileKeys() }
        let uid = -1
        let id = "synthetic-conflict-" + UUID().uuidString
        XCTAssertNotNil(BearyProfileAssetsStore.addComment(entryId: id, content: "synthetic", imageHash: nil, accountId: uid))
        let defaults = UserDefaults.standard
        let key = BearyProfileAssetsStore.key(accountId: uid)
        let backupKey = BearyAuxStoreGuard.lastGoodKey(forKey: key)
        let primary = try XCTUnwrap(defaults.object(forKey: key) as? Data)
        let proof = try XCTUnwrap(BearyProfileAssetsStore.readOnlyCardCounts(accountId: uid, visibleEntryIDs: [id]))
        let differentBackup = try XCTUnwrap(BearyStoreSchema.encodeObject(BearyProfileAssetsSet.empty, encoder: JSONEncoder()))
        defaults.set(differentBackup, forKey: backupKey)
        XCTAssertFalse(proof.isCurrent())
        XCTAssertNil(BearyProfileAssetsStore.readOnlyCardCounts(accountId: uid, visibleEntryIDs: [id]))
        XCTAssertEqual(defaults.object(forKey: key) as? Data, primary)
        XCTAssertEqual(defaults.object(forKey: backupKey) as? Data, differentBackup)

        defaults.set(primary, forKey: backupKey)
        let next = try XCTUnwrap(BearyProfileAssetsStore.readOnlyCardCounts(accountId: uid, visibleEntryIDs: [id]))
        let backupEvidenceKey = backupKey + ".corrupt-fixture-" + UUID().uuidString
        defaults.set(differentBackup, forKey: backupEvidenceKey)
        XCTAssertFalse(next.isCurrent())
        XCTAssertNil(BearyProfileAssetsStore.readOnlyCardCounts(accountId: uid, visibleEntryIDs: [id]))
        XCTAssertEqual(defaults.object(forKey: backupEvidenceKey) as? Data, differentBackup)
        XCTAssertEqual(defaults.object(forKey: key) as? Data, primary)
        XCTAssertEqual(defaults.object(forKey: backupKey) as? Data, primary)
    }

    func testBookmarkCommandProofRejectsUnknownConflictingAndOldAdmission() {
        let id = "synthetic-bookmark"
        XCTAssertEqual(BearyBookmarkSyncStore.confirmedLiveState(entryId: id, live: [id: 2], removed: [:]), true)
        XCTAssertEqual(BearyBookmarkSyncStore.confirmedLiveState(entryId: id, live: [:], removed: [id: 2]), false)
        XCTAssertNil(BearyBookmarkSyncStore.confirmedLiveState(entryId: id, live: nil, removed: [:]))
        XCTAssertNil(BearyBookmarkSyncStore.confirmedLiveState(entryId: id, live: [:], removed: nil))
        XCTAssertNil(BearyBookmarkSyncStore.confirmedLiveState(entryId: id, live: [id: 1], removed: [id: 2]))
        // No data access or mutation: stale admission is checked before table reads.
        let stale = UUID()
        XCTAssertNil(BearyBookmarkSyncStore.confirmedBookmarkState(entryId: id, accountId: -1,
            admission: stale, mayRead: { XCTFail("stale admission must not read"); return true }))
        XCTAssertEqual(BearyBookmarkSyncStore.setBookmarked(entryId: id, accountId: -1, bookmarked: true,
            admission: stale, mayCommit: { XCTFail("stale admission must not mutate"); return true }), .failed)
    }

    func testExplicitBookmarkActionPublishesCommittedProjectionOnlyOnce() {
        purgeProfileKeys()
        defer { purgeProfileKeys() }
        let id = "bookmark-projection-" + UUID().uuidString
        let account = -1
        let owner = BearyBookmarkProjection.Owner(accountId: account, sessionGeneration: 0, authEpoch: 0)
        var observed: [Bool] = []
        let token = NotificationCenter.default.addObserver(
            forName: BearyBookmarkSyncStore.bookmarksChangedName, object: nil, queue: nil) { _ in
                XCTAssertTrue(Thread.isMainThread)
                let snapshot = BearyBookmarkProjection(
                    owner: owner, live: BearyBookmarkSyncStore.bookmarks(accountId: account))
                observed.append(snapshot.contains(id))
            }
        defer { NotificationCenter.default.removeObserver(token) }
        XCTAssertEqual(BearyBookmarkSyncStore.setBookmarked(entryId: id, accountId: account, bookmarked: true, mayCommit: { false }), .failed)
        XCTAssertTrue(observed.isEmpty)
        XCTAssertEqual(BearyBookmarkSyncStore.setBookmarked(entryId: id, accountId: account, bookmarked: true), .changed(true))
        let old = BearyBookmarkSyncStore.allRecords(accountId: account)
        XCTAssertEqual(BearyBookmarkSyncStore.setBookmarked(entryId: id, accountId: account, bookmarked: true), .unchanged(true))
        XCTAssertEqual(BearyBookmarkSyncStore.setBookmarked(entryId: id, accountId: account, bookmarked: false), .changed(false))
        XCTAssertEqual(BearyBookmarkSyncStore.setBookmarked(entryId: id, accountId: account, bookmarked: false), .unchanged(false))
        XCTAssertFalse(BearyBookmarkSyncStore.applyRemote(old, accountId: account))
        XCTAssertEqual(observed, [true, false])
        XCTAssertFalse(BearyBookmarkProjection(owner: owner, live: BearyBookmarkSyncStore.bookmarks(accountId: account)).contains(id))
        XCTAssertTrue(BearyBookmarkSyncStore.removedTable(accountId: account)[id] != nil)
    }

    func testBatchBookmarkReceiptsPreserveUnchangedAndNewerVersions() throws {
        purgeProfileKeys()
        defer { purgeProfileKeys() }
        typealias Store = BearyBookmarkSyncStore
        let account = -1
        let admission = Store.remoteAdmission()
        let prefix = UUID().uuidString
        let old = prefix + "-old"
        let fresh = prefix + "-fresh"
        let edited = prefix + "-edited"
        XCTAssertEqual(Store.setBookmarked(entryId: old, accountId: account, bookmarked: true), .changed(true))
        let original = Store.bookmarks(accountId: account)[old]
        XCTAssertNil(Store.setBatchBookmarked(entryIds: [fresh, edited], accountId: account,
            bookmarked: true, admission: admission, mayCommit: { false }))
        var checks = 0
        XCTAssertNil(Store.setBatchBookmarked(entryIds: [fresh, edited], accountId: account,
            bookmarked: true, admission: admission, mayCommit: { checks += 1; return checks == 1 }))
        XCTAssertNil(Store.setBatchBookmarked(entryIds: [fresh], accountId: account,
            bookmarked: true, admission: UUID(), mayCommit: { true }))
        XCTAssertEqual(Store.bookmarks(accountId: account), [old: try XCTUnwrap(original)])
        let receipts = try XCTUnwrap(Store.setBatchBookmarked(entryIds: [old, fresh, edited, fresh],
            accountId: account, bookmarked: true, admission: admission, mayCommit: { true }))
        XCTAssertEqual(Set(receipts.map(\.entryId)), Set([fresh, edited]))
        XCTAssertEqual(Store.bookmarks(accountId: account)[old], original)
        XCTAssertEqual(Store.setBookmarked(entryId: edited, accountId: account, bookmarked: false), .changed(false))
        XCTAssertEqual(Store.setBookmarked(entryId: edited, accountId: account, bookmarked: true), .changed(true))
        let newer = Store.bookmarks(accountId: account)[edited]
        XCTAssertFalse(Store.undoBatchBookmarks(receipts, accountId: account, admission: admission, mayCommit: { true }))
        XCTAssertNil(Store.bookmarks(accountId: account)[fresh])
        XCTAssertEqual(Store.bookmarks(accountId: account)[old], original)
        XCTAssertEqual(Store.bookmarks(accountId: account)[edited], newer)
        let removals = try XCTUnwrap(Store.setBatchBookmarked(entryIds: [old, fresh], accountId: account,
            bookmarked: false, admission: admission, mayCommit: { true }))
        XCTAssertEqual(removals.map(\.entryId), [old])
        XCTAssertTrue(Store.undoBatchBookmarks(removals, accountId: account, admission: admission, mayCommit: { true }))
        XCTAssertTrue(Store.bookmarks(accountId: account)[old] != nil)
        XCTAssertNil(Store.bookmarks(accountId: account)[fresh])
        XCTAssertFalse(Store.undoBatchBookmarks(removals, accountId: account, admission: admission, mayCommit: { true }))
    }

    func testBookmarkPublicationVerifiesBothPrimaryAndRecoveryKeysAndRollsBack() {
        let desired: [(String, [String: Int])] = [
            ("live", ["new": 42]), ("removed", ["prior": 43]),
            ("live.backup", ["new": 42]), ("removed.backup", ["prior": 43]),
        ]
        let previous: [String: Any] = ["live": ["old": 1], "removed": ["a": 2],
                                        "live.backup": "historical raw", "removed.backup": ["a": 2]]
        for failedKey in ["removed", "removed.backup"] {
            var storage = previous
            var rejected = false
            var newlyWritten: [String] = []
            var rollbackUnverified = false
            let ok = BearyBookmarkSyncStore.publishVerifiedTables(
                desired: desired, read: { storage[$0] },
                write: { key, value in
                    if !rejected, key == failedKey {
                        rejected = true
                        return
                    }
                    if !rejected { newlyWritten.append(key) }
                    storage[key] = value
                }, onRollbackUnverified: { rollbackUnverified = true })
            XCTAssertFalse(ok)
            XCTAssertFalse(rollbackUnverified)
            XCTAssertEqual(storage["live"] as? [String: Int], previous["live"] as? [String: Int])
            XCTAssertEqual(storage["removed"] as? [String: Int], previous["removed"] as? [String: Int])
            XCTAssertEqual(storage["live.backup"] as? String, "historical raw")
            XCTAssertEqual(storage["removed.backup"] as? [String: Int], previous["removed.backup"] as? [String: Int])
            if failedKey == "removed" { XCTAssertEqual(newlyWritten, ["live"]) }
        }
        var storage = previous
        XCTAssertTrue(BearyBookmarkSyncStore.publishVerifiedTables(
            desired: desired, read: { storage[$0] }, write: { storage[$0] = $1 }))
        for (key, table) in desired { XCTAssertEqual(storage[key] as? [String: Int], table) }
    }

    func testConcurrentLocalAndRemoteBookmarkWritesShareOnePhysicalBucket() {
        purgeProfileKeys()
        let group = DispatchGroup()
        let queue = DispatchQueue(label: "beary.bookmark.synthetic.concurrent", attributes: .concurrent)
        let prefix = UUID().uuidString
        let localIDs = (0..<8).map { prefix + "-local-\($0)" }
        let remoteIDs = (0..<8).map { prefix + "-remote-\($0)" }
        for id in localIDs {
            queue.async(group: group) {
                _ = BearyBookmarkSyncStore.setBookmarked(entryId: id, accountId: 101, bookmarked: true)
            }
        }
        for id in remoteIDs {
            queue.async(group: group) {
                _ = BearyBookmarkSyncStore.applyRemote([
                    BearyBookmarkSyncRecord(entryId: id, bookmarkedAt: 1, deleted: 0)
                ], accountId: 102)
            }
        }
        let drained = expectation(description: "all bookmark transactions completed")
        group.notify(queue: .main) { drained.fulfill() }
        guard XCTWaiter.wait(for: [drained], timeout: 30) == .completed else {
            XCTFail("bookmark transactions did not complete")
            return
        }
        defer { purgeProfileKeys() }
        let expected = Set(localIDs + remoteIDs)
        XCTAssertEqual(Set(BearyBookmarkSyncStore.bookmarks(accountId: -1).keys), expected)
        XCTAssertEqual(Set(BearyBookmarkSyncStore.completeExportRecords(accountId: -1)?.filter { $0.deleted == 0 }.map { $0.entryId } ?? []), expected)
        XCTAssertTrue(BearyBookmarkSyncStore.clearLocalBookmarkTables())
        XCTAssertTrue(BearyBookmarkSyncStore.bookmarks(accountId: -1).isEmpty)
        XCTAssertTrue(BearyBookmarkSyncStore.removedTable(accountId: -1).isEmpty)
        for key in [BearyBookmarkSyncStore.key(accountId: -1), BearyBookmarkSyncStore.removedKey(accountId: -1)] {
            XCTAssertNil(UserDefaults.standard.object(forKey: key))
            XCTAssertNil(UserDefaults.standard.object(forKey: BearyAuxStoreGuard.lastGoodKey(forKey: key)))
        }
    }

    func testFavoritesLoadGateCoalescesCancelAndRejectsLateIdentityResponse() throws {
        let owner = BearyBookmarkProjection.Owner(accountId: 42, sessionGeneration: 1, authEpoch: 1)
        let newOwner = BearyBookmarkProjection.Owner(accountId: 42, sessionGeneration: 1, authEpoch: 2)
        let initial = BearyBookmarkProjection(owner: owner, live: ["a": 1, "b": 2])
        let cancelled = BearyBookmarkProjection(owner: owner, live: ["b": 2])
        XCTAssertEqual(initial.orderedEntryIds, ["b", "a"])
        XCTAssertFalse(cancelled.contains("a"))
        var gate = BearyBookmarkProjectionLoadGate()
        let old = try XCTUnwrap(gate.request(initial))
        XCTAssertNil(gate.request(cancelled))
        XCTAssertNil(gate.request(cancelled))
        let stale = try XCTUnwrap(gate.finish(old, current: cancelled))
        XCTAssertFalse(stale.accepted)
        let latest = try XCTUnwrap(stale.next)
        XCTAssertEqual(latest.projection, cancelled)
        XCTAssertNil(gate.finish(old, current: cancelled))
        XCTAssertEqual(gate.active, latest)
        let ownerChanged = BearyBookmarkProjection(owner: newOwner, live: cancelled.live)
        let outdated = try XCTUnwrap(gate.finish(latest, current: ownerChanged))
        XCTAssertFalse(outdated.accepted)
        let fresh = try XCTUnwrap(outdated.next)
        XCTAssertEqual(fresh.projection.owner, newOwner)
        let confirmed = try XCTUnwrap(gate.finish(fresh, current: ownerChanged))
        XCTAssertTrue(confirmed.accepted)
        XCTAssertNil(confirmed.next)
    }

    func testFavoritesLoadGateNeverRestoresLastCancelledRowOrReplaysOldCompletion() throws {
        let owner = BearyBookmarkProjection.Owner(accountId: -1, sessionGeneration: 0, authEpoch: 0)
        let initial = BearyBookmarkProjection(owner: owner, live: ["fixture": 42])
        let empty = BearyBookmarkProjection(owner: owner, live: [:])
        var gate = BearyBookmarkProjectionLoadGate()
        let old = try XCTUnwrap(gate.request(initial))
        XCTAssertNil(gate.request(empty))
        let result = try XCTUnwrap(gate.finish(old, current: empty))
        XCTAssertFalse(result.accepted)
        XCTAssertNil(result.next)
        XCTAssertNil(gate.request(empty))
        XCTAssertNil(gate.finish(old, current: empty))
        let newest = try XCTUnwrap(gate.request(initial))
        XCTAssertNotEqual(old.sequence, newest.sequence)
        XCTAssertNil(gate.finish(old, current: initial))
        XCTAssertEqual(gate.active, newest)
    }

    func testCorruptBookmarkTableAbortsToggleAndQuarantines() {
        purgeProfileKeys()
        defer { purgeProfileKeys() }
        let key = BearyBookmarkSyncStore.key(accountId: -1)
        UserDefaults.standard.set("not-a-table", forKey: key)
        XCTAssertFalse(BearyBookmarkSyncStore.toggle(entryId: "b_1", accountId: -1))
        XCTAssertNil(UserDefaults.standard.object(forKey: key))
        let quarantined = UserDefaults.standard.dictionaryRepresentation().keys
            .filter { $0.hasPrefix(key + ".corrupt-") }
        XCTAssertEqual(quarantined.count, 1)
        XCTAssertEqual(UserDefaults.standard.string(forKey: quarantined[0]), "not-a-table")
        // 隔离证据不是空库：后续读/写不能把丢失表当空表重建。
        XCTAssertTrue(BearyBookmarkSyncStore.bookmarks(accountId: -1).isEmpty)
        XCTAssertEqual(BearyBookmarkSyncStore.setBookmarked(entryId: "b_1", accountId: -1, bookmarked: true), .failed)
        XCTAssertNil(BearyBookmarkSyncStore.completeExportRecords(accountId: -1))
        XCTAssertNil(BearyBookmarkSyncStore.syncRecordsIfReadable(accountId: -1))
        XCTAssertNil(UserDefaults.standard.object(forKey: key))
    }

    func testBookmarkQuarantineNeverGrantsOverwriteWithoutVerifiedRawCopyAndRemoval() {
        let original = Data([0xff, 0x00, 0x42])
        for variant in ["rejectedCopy", "wrongCopy", "rejectedRemoval", "success"] {
            var values: [String: Any] = ["primary": original]
            let isolated = BearyBookmarkSyncStore.quarantineVerifiedValue(
                key: "primary", read: { values[$0] },
                write: { key, value in
                    if key == "quarantine", variant == "rejectedCopy" { return }
                    if key == "quarantine", variant == "wrongCopy" {
                        values[key] = Data([0x01])
                        return
                    }
                    if key == "primary", variant == "rejectedRemoval" { return }
                    values[key] = value
                }, makeDestination: { "quarantine" })
            XCTAssertEqual(isolated, variant == "success")
            if variant == "success" {
                XCTAssertNil(values["primary"])
                XCTAssertEqual(values["quarantine"] as? Data, original)
            } else {
                XCTAssertEqual(values["primary"] as? Data, original)
            }
        }
    }

    func testMissingBookmarkPrimaryRecoversVerifiedLastGoodTombstones() {
        purgeProfileKeys()
        defer { purgeProfileKeys() }
        let defaults = UserDefaults.standard
        let removedKey = BearyBookmarkSyncStore.removedKey(accountId: -1)
        let backup = BearyAuxStoreGuard.lastGoodKey(forKey: removedKey)
        let id = UUID().uuidString
        defaults.set([id: 100], forKey: backup)
        XCTAssertEqual(BearyBookmarkSyncStore.removedTable(accountId: -1), [id: 100])
        XCTAssertEqual(defaults.object(forKey: removedKey) as? [String: Int], [id: 100])
        let admission = BearyBookmarkSyncStore.remoteAdmission()
        XCTAssertEqual(BearyBookmarkSyncStore.mergeRemote(
            [BearyBookmarkSyncRecord(entryId: id, bookmarkedAt: 1, deleted: 0)],
            accountId: -1, admission: admission), .unchanged)
        XCTAssertFalse(BearyBookmarkSyncStore.bookmarks(accountId: -1).keys.contains(id))
    }

    func testOldBookmarkExchangeCannotPublishAcrossPhysicalBucketClear() {
        purgeProfileKeys()
        defer { purgeProfileKeys() }
        let id = UUID().uuidString
        let remote = [BearyBookmarkSyncRecord(entryId: id, bookmarkedAt: 1, deleted: 0)]
        let admittedBeforeClear = BearyBookmarkSyncStore.remoteAdmission()
        XCTAssertTrue(BearyBookmarkSyncStore.clearLocalBookmarkTables())
        XCTAssertEqual(BearyBookmarkSyncStore.mergeRemote(remote, accountId: 42, admission: admittedBeforeClear), .stale)
        XCTAssertTrue(BearyBookmarkSyncStore.bookmarks(accountId: -1).isEmpty)

        // Gate was granted at request time but the physical clear wins
        // before merge reaches its state lock.
        let admittedAtGate = BearyBookmarkSyncStore.remoteAdmission()
        XCTAssertEqual(BearyBookmarkSyncStore.mergeRemote(remote, accountId: 42,
            admission: admittedAtGate, commitIfAuthorized: { commit in
                XCTAssertTrue(BearyBookmarkSyncStore.clearLocalBookmarkTables())
                return commit()
            }), .stale)
        XCTAssertTrue(BearyBookmarkSyncStore.bookmarks(accountId: -1).isEmpty)
        let fresh = BearyBookmarkSyncStore.remoteAdmission()
        XCTAssertEqual(BearyBookmarkSyncStore.mergeRemote(remote, accountId: 42, admission: fresh,
            commitIfAuthorized: { _ in nil }), .stale)
        XCTAssertEqual(BearyBookmarkSyncStore.mergeRemote(remote, accountId: 42, admission: fresh), .changed)
        XCTAssertEqual(BearyBookmarkSyncStore.bookmarks(accountId: -1)[id], 1)
    }

    func testCorruptTombstoneTableQuarantinedNotOverwritten() {
        purgeProfileKeys()
        defer { purgeProfileKeys() }
        BearyTombstoneStore.record(.purge, entryId: "b_1", accountId: -1)
        XCTAssertEqual(BearyTombstoneStore.ids(.purge, accountId: -1), ["b_1"])
        // 主表损坏先自愈：last-good 恢复 purge 墓碑不丢。
        UserDefaults.standard.set("not-a-table", forKey: "beary.tombstone.pending.-1")
        XCTAssertEqual(BearyTombstoneStore.ids(.purge, accountId: -1), ["b_1"])
        // 双坏：原值隔离保留、读回空展示；新记录写入面对
        // 真空表，不把坏值整表覆盖掉。
        UserDefaults.standard.set("not-a-table", forKey: "beary.tombstone.pending.-1")
        UserDefaults.standard.set("also-bad", forKey: "beary.tombstone.pending.-1.lastgood")
        XCTAssertTrue(BearyTombstoneStore.ids(.purge, accountId: -1).isEmpty)
        let quarantined = UserDefaults.standard.dictionaryRepresentation().keys
            .filter { $0.hasPrefix("beary.tombstone.pending.-1.corrupt-") }
        // 两次损坏各隔离一份，互不覆盖。
        XCTAssertEqual(quarantined.count, 2)
        BearyTombstoneStore.record(.delete, entryId: "b_2", accountId: -1)
        XCTAssertEqual(BearyTombstoneStore.ids(.delete, accountId: -1), ["b_2"])
    }
}



final class BearyUICommentSendReceiptTests: XCTestCase {
    private typealias Store = BearyProfileAssetsStore
    private let row = BearyCommentSyncRecord(uuid: "send-identity", entryId: "entry-A",
        content: "fixture", imageHash: "fixture-image", createdAt: 11, deleted: false)

    func testLiveDraftVersionsDoNotEraseNewOrReenteredText() {
        let submitted = BearyCommentInputVersions()
        var next = submitted
        XCTAssertTrue(submitted.clearsText(current: next, sameText: true, markedText: false, sameDraft: true))
        next.text = UUID()
        // Same literal after delete/retype is still different intent.
        XCTAssertFalse(submitted.clearsText(current: next, sameText: true, markedText: false, sameDraft: true))
        XCTAssertTrue(submitted.clearsImage(current: next))
        XCTAssertFalse(submitted.clearsText(current: submitted, sameText: false, markedText: false, sameDraft: true))
        XCTAssertFalse(submitted.clearsText(current: submitted, sameText: true, markedText: true, sameDraft: true))
        XCTAssertFalse(submitted.clearsText(current: submitted, sameText: true, markedText: false, sameDraft: false))
        next.image = UUID()
        XCTAssertFalse(submitted.clearsImage(current: next))
        next = submitted
        next.anchor = UUID()
        XCTAssertFalse(submitted.clearsImage(current: next))
        XCTAssertFalse(submitted.clearsText(current: next, sameText: true, markedText: false, sameDraft: true))
    }

    func testBackgroundOnlyRetainsOrdinaryReceiptWithoutAuthorizingOldWrite() {
        XCTAssertTrue(BearyCommentReceiptRetentionPolicy.retains(ordinary: true, ownerUnchanged: true,
                                                                writeAuthorized: false))
        XCTAssertFalse(BearyCommentReceiptRetentionPolicy.retains(ordinary: false, ownerUnchanged: true,
                                                                 writeAuthorized: false))
        XCTAssertFalse(BearyCommentReceiptRetentionPolicy.retains(ordinary: true, ownerUnchanged: false,
                                                                 writeAuthorized: true))
    }

    func testConfirmedEmptyStampSupportsConsecutivePhotoAndDoesNotBorrowOtherPageDraft() {
        let diskRevision = UUID()
        let diskEmpty = BearyCommentDraftStamp(text: nil, revision: diskRevision.uuidString)
        let retired = BearyCommentDraftStamp.afterRetirement(diskEmpty)
        XCTAssertEqual(retired.stamp, diskEmpty)
        XCTAssertEqual(retired.version, diskRevision)
        var a = BearyCommentInputVersions()
        a.text = diskRevision
        var b = a
        b.text = UUID()
        b.image = UUID()
        XCTAssertFalse(a.clearsImage(current: b))
        XCTAssertFalse(a.clearsText(current: b, sameText: true, markedText: false, sameDraft: false))
        let other = BearyCommentDraftStamp(text: "fixture B", revision: UUID().uuidString)
        let fresh = UUID()
        let isolated = BearyCommentDraftStamp.afterRetirement(other, fresh: fresh)
        XCTAssertNotEqual(isolated.stamp, other)
        XCTAssertEqual(isolated.version, fresh)
        XCTAssertFalse(isolated.stamp.stillOwns(other, rawText: "", version: fresh))
        b.anchor = UUID()
        XCTAssertFalse(a.clearsImage(current: b))
    }

    func testDraftStampPreservesBOnAReceiptAndReopenEvenWhenLiteralMatches() {
        let a = BearyCommentInputVersions()
        let stampA = BearyCommentDraftStamp(text: "message A", revision: a.text.uuidString)
        var b = a
        b.text = UUID()
        let stampB = BearyCommentDraftStamp(text: "message A", revision: b.text.uuidString)
        XCTAssertFalse(stampA.stillOwns(stampB, rawText: "message A", version: a.text))
        XCTAssertTrue(stampB.stillOwns(stampB, rawText: "message A", version: b.text))
        XCTAssertFalse(a.clearsText(current: b, sameText: true, markedText: false, sameDraft: false))
        let reopenedB = BearyCommentDraftStamp(text: stampB.text, revision: stampB.revision)
        XCTAssertFalse(stampA.stillOwns(reopenedB, rawText: "message A", version: a.text))
        XCTAssertTrue(stampB.stillOwns(reopenedB, rawText: "message A", version: b.text))
        let cleared = BearyCommentDraftStamp(text: nil, revision: UUID().uuidString)
        XCTAssertFalse(stampA.stillOwns(cleared, rawText: "message A", version: a.text))
    }

    func testVerifiedImageHashIsRetainedOnlyForItsAttempt() throws {
        let a = BearyCommentInputVersions()
        let page = UUID()
        let identity = BearyCommentRetryIdentity(page: page, versions: a, uuid: row.uuid, createdAt: row.createdAt)
        let frozen = try XCTUnwrap(identity.retainingPreparedHash("hash-A", page: page, versions: a))
        XCTAssertEqual(frozen.preparedImageHash, "hash-A")
        XCTAssertEqual(frozen.uuid, row.uuid)
        XCTAssertEqual(frozen.retainingPreparedHash(nil, page: page, versions: a)?.preparedImageHash, "hash-A")
        XCTAssertNil(frozen.retainingPreparedHash("hash-B", page: page, versions: a))
        XCTAssertNil(frozen.retainingPreparedHash("hash-A", page: UUID(), versions: a))
        var b = a
        b.image = UUID()
        XCTAssertNil(frozen.retainingPreparedHash("hash-A", page: page, versions: b))
    }

    func testExactPrimaryPartialSaveCanRepairOnlyTruePredecessor() throws {
        var other = row
        other.uuid = "prior"
        let before = BearyProfileAssetsSet(avatar: .empty, comments: [other])
        let after = BearyProfileAssetsSet(avatar: .empty, comments: [other, row])
        XCTAssertTrue(Store.isExactUICommentPredecessor(before, of: after, added: row))
        var tombstone = row
        tombstone.deleted = true
        var incompatible = before
        incompatible.comments.append(tombstone)
        XCTAssertFalse(Store.isExactUICommentPredecessor(incompatible, of: after, added: row))
        incompatible = before
        incompatible.comments[0].content = "different"
        XCTAssertFalse(Store.isExactUICommentPredecessor(incompatible, of: after, added: row))
        var replica = before
        var writes = 0
        XCTAssertEqual(Store.applyConfirmedUIComment(row, current: after, isAuthorized: { true },
            write: { proposed in writes += 1; replica = proposed; return true },
            confirms: { $0 == replica },
            canRepairReplica: { Store.isExactUICommentPredecessor(replica, of: $0, added: row) }), row)
        XCTAssertEqual(replica, after)
        XCTAssertEqual(writes, 1)
        XCTAssertEqual(Store.applyConfirmedUIComment(row, current: after, isAuthorized: { true },
            write: { _ in XCTFail("Duplicate ACK rewrote"); return false },
            confirms: { $0 == replica }), row)
        XCTAssertNil(Store.applyConfirmedUIComment(row, current: after, isAuthorized: { true },
            write: { _ in XCTFail("Unknown replica was rewritten"); return false },
            confirms: { _ in false }, canRepairReplica: { _ in false }))
    }

    func testActualUICommitRecoversPrimaryAndRepairsReplicaWithoutInventingEmpty() throws {
        let defaults = UserDefaults.standard
        let key = Store.key(accountId: -1)
        let backup = BearyAuxStoreGuard.lastGoodKey(forKey: key)
        func purge() {
            for candidate in defaults.dictionaryRepresentation().keys where candidate == key || candidate.hasPrefix(key + ".") {
                defaults.removeObject(forKey: candidate)
            }
        }
        purge()
        defer { purge() }
        let ticket = try XCTUnwrap(BearyLocalClearDurableState.captureLocalMutation())
        let empty = BearyProfileAssetsSet(avatar: .empty, comments: [])
        let before = try XCTUnwrap(BearyStoreSchema.encodeObject(empty, encoder: JSONEncoder()))
        let after = BearyProfileAssetsSet(avatar: .empty, comments: [row])
        let committed = try XCTUnwrap(BearyStoreSchema.encodeObject(after, encoder: JSONEncoder()))
        defaults.set(before, forKey: backup)
        XCTAssertNil(Store.commitConfirmedUIComment(row, accountId: -1, clearTicket: ticket, isAuthorized: { true }))
        XCTAssertNil(defaults.object(forKey: key))
        XCTAssertEqual(defaults.data(forKey: backup), before)
        defaults.set(Data("{broken".utf8), forKey: key)
        XCTAssertEqual(Store.commitConfirmedUIComment(row, accountId: -1, clearTicket: ticket, isAuthorized: { true }), row)
        XCTAssertTrue(Store.matchesCommentSave(after, primary: defaults.data(forKey: key), lastGood: defaults.data(forKey: backup)))
        purge()
        defaults.set(committed, forKey: key)
        defaults.set(before, forKey: backup)
        XCTAssertEqual(Store.commitConfirmedUIComment(row, accountId: -1, clearTicket: ticket, isAuthorized: { true }), row)
        XCTAssertTrue(Store.matchesCommentSave(after, primary: defaults.data(forKey: key), lastGood: defaults.data(forKey: backup)))
        defaults.set(Data("{broken".utf8), forKey: backup)
        let actualPrimary = defaults.data(forKey: key)
        XCTAssertNil(Store.commitConfirmedUIComment(row, accountId: -1, clearTicket: ticket, isAuthorized: { true }))
        XCTAssertEqual(defaults.data(forKey: key), actualPrimary)
        XCTAssertEqual(defaults.data(forKey: backup), Data("{broken".utf8))
    }

    func testFailureAndUnconfirmedReadbackLeaveNoReceipt() {
        let original = BearyProfileAssetsSet(avatar: .empty, comments: [])
        for saved in [false, true] {
            XCTAssertNil(Store.applyConfirmedUIComment(row, current: original, isAuthorized: { true },
                write: { _ in saved }, confirms: { _ in false }))
        }
        XCTAssertNil(Store.applyConfirmedUIComment(row, current: original, isAuthorized: { false },
            write: { _ in XCTFail("Retired attempt wrote"); return true }, confirms: { _ in true }))
    }

    func testExactRetryIsIdempotentAndCannotResurrectDeletedOrReplaceDifferentRecord() {
        let original = BearyProfileAssetsSet(avatar: .empty, comments: [])
        var saved = original
        XCTAssertEqual(Store.applyConfirmedUIComment(row, current: original, isAuthorized: { true },
            write: { saved = $0; return true }, confirms: { $0 == saved }), row)
        XCTAssertEqual(saved.comments, [row])
        XCTAssertEqual(Store.applyConfirmedUIComment(row, current: saved, isAuthorized: { true },
            write: { _ in XCTFail("Retry wrote duplicate"); return false }, confirms: { $0 == saved }), row)
        var tombstone = row
        tombstone.deleted = true
        var other = row
        other.content = "different"
        for conflict in [[tombstone], [other], [row, row]] {
            let table = BearyProfileAssetsSet(avatar: .empty, comments: conflict)
            XCTAssertNil(Store.applyConfirmedUIComment(row, current: table, isAuthorized: { true },
                write: { _ in XCTFail("Conflict wrote"); return true }, confirms: { _ in true }))
        }
    }
}

/// JSON 导出集合段完整性判定（专家 F 组 19-2）：评论图／
/// 封面缺字节计数，三通道共用 missingMediaCount。
final class BearyExportCollectionsMissingMediaTests: XCTestCase {
    func testMissingCommentImagesAndCoversCounted() {
        var payload = BearyExportCollections.Payload()
        payload.comments = [
            BearyCommentSyncRecord(uuid: "c1", entryId: "e1", content: "a",
                                   imageHash: "h1", createdAt: 1, deleted: false),
            BearyCommentSyncRecord(uuid: "c2", entryId: "e1", content: "b",
                                   imageHash: "h1", createdAt: 2, deleted: false),
            BearyCommentSyncRecord(uuid: "c3", entryId: "e1", content: "c",
                                   imageHash: "h2", createdAt: 3, deleted: true),
            BearyCommentSyncRecord(uuid: "c4", entryId: "e1", content: "d",
                                   imageHash: "h3", createdAt: 4, deleted: false),
        ]
        payload.commentImageData = ["h3": "AA=="]
        var book = BearyDiaryBook(id: "b1", name: "book", coverTheme: "plain",
                                  createdAt: 1)
        book.customCoverImageFileName = "cover.jpg"
        var plainBook = BearyDiaryBook(id: "b2", name: "plain",
                                       coverTheme: "plain", createdAt: 1)
        plainBook.customCoverColorHex = "#FFFFFF"
        payload.books = [book, plainBook]
        // h1 缺字节（两条活评论共用只计一次）、h2 是墓碑不计、
        // h3 有字节；b1 封面缺字节、b2 纯色封面不计。
        XCTAssertEqual(BearyExportCollections.missingMediaCount(payload), 2)
        payload.commentImageData["h1"] = "AA=="
        payload.bookCoverImageData["b1"] = "AA=="
        XCTAssertEqual(BearyExportCollections.missingMediaCount(payload), 0)
    }

    func testEmptyPayloadHasNoMissingMedia() {
        XCTAssertEqual(BearyExportCollections.missingMediaCount(.init()), 0)
    }
}
