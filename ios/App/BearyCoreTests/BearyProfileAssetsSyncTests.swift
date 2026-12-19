import XCTest

// profile-assets 通用同步腿核心合并逻辑（切片 1）：头像 LWW／deviceId
// 破平局／远古空记录／墓碑、预留集合并集保全、解码容缺、本地 store。
// 只碰 BearyProfileAssetsSync.swift 的符号（双 target），不引用 app-only 类型。

final class BearyProfileAssetsSyncTests: XCTestCase {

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

    func testSetMergeKeepsReservedCollectionsAndTombstonesWin() {
        let local = BearyProfileAssetsSet(
            avatar: avatar("aaa", 1000, "device-a"),
            emojis: [BearyEmojiSyncRecord(hash: "e1", addedAt: 10, deleted: false),
                     BearyEmojiSyncRecord(hash: "e2", addedAt: 20, deleted: false)],
            comments: [BearyCommentSyncRecord(uuid: "c1", entryId: "b_1", content: "hi",
                                              imageHash: "img1", createdAt: 10, deleted: false)])
        let remote = BearyProfileAssetsSet(
            avatar: avatar("bbb", 2000, "device-b"),
            emojis: [BearyEmojiSyncRecord(hash: "e2", addedAt: 30, deleted: true),
                     BearyEmojiSyncRecord(hash: "e3", addedAt: 40, deleted: false)],
            comments: [BearyCommentSyncRecord(uuid: "c1", entryId: "b_1", content: "hi",
                                              imageHash: "img1", createdAt: 10, deleted: true),
                       BearyCommentSyncRecord(uuid: "c2", entryId: "b_2", content: "yo",
                                              imageHash: nil, createdAt: 20, deleted: false)])
        let merged = BearyProfileAssetsSet.merge(local: local, remote: remote)
        XCTAssertEqual(merged.avatar.hash, "bbb")
        XCTAssertEqual(merged.emojis.map { $0.hash }, ["e1", "e2", "e3"])
        XCTAssertEqual(merged.emojis.first { $0.hash == "e2" }?.deleted, true)
        XCTAssertEqual(merged.emojis.first { $0.hash == "e2" }?.addedAt, 30)
        XCTAssertEqual(merged.comments.map { $0.uuid }, ["c1", "c2"])
        XCTAssertEqual(merged.comments.first { $0.uuid == "c1" }?.deleted, true)
        // 交换顺序结果一致（收敛）。
        XCTAssertEqual(BearyProfileAssetsSet.merge(local: remote, remote: local), merged)
        // 引用哈希只含未删条目。
        XCTAssertEqual(Set(merged.referencedHashes), Set(["bbb", "e1", "e3"]))
    }

    func testSetDecodingToleratesMissingFields() throws {
        let onlyAvatar = try JSONDecoder().decode(
            BearyProfileAssetsSet.self,
            from: Data(#"{"avatar":{"hash":"aaa","updatedAt":1000,"deviceId":"d"}}"#.utf8))
        XCTAssertEqual(onlyAvatar.avatar.hash, "aaa")
        XCTAssertTrue(onlyAvatar.emojis.isEmpty)
        XCTAssertTrue(onlyAvatar.comments.isEmpty)

        let emptyObject = try JSONDecoder().decode(
            BearyProfileAssetsSet.self, from: Data("{}".utf8))
        XCTAssertEqual(emptyObject, .empty)
    }

    func testSnakeCaseRoundTripForLANAndWebDAV() throws {
        // LAN／WebDAV 走 snake_case 编解码：字段名往返必须全等，
        // 否则 updatedAt 解成 0 会让 LWW 把真头像当空记录。
        let set = BearyProfileAssetsSet(
            avatar: avatar("aaa", 1000, "device-a"),
            emojis: [BearyEmojiSyncRecord(hash: "e1", addedAt: 10, deleted: false)],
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
            avatar: avatar("aaa", 1000, "device-a"), emojis: [], comments: [])
        XCTAssertTrue(BearyProfileAssetsStore.applyRemote(remote, accountId: accountId))
        XCTAssertEqual(BearyProfileAssetsStore.set(accountId: accountId).avatar.hash, "aaa")
        XCTAssertFalse(BearyProfileAssetsStore.applyRemote(remote, accountId: accountId))
        // 远古空集不覆盖已有真头像。
        XCTAssertFalse(BearyProfileAssetsStore.applyRemote(.empty, accountId: accountId))
        XCTAssertEqual(BearyProfileAssetsStore.set(accountId: accountId).avatar.hash, "aaa")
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

// MARK: - 表情集合（切片 2）

extension BearyProfileAssetsSyncTests {

    private func emoji(_ hash: String, _ addedAt: Int64, _ deleted: Bool = false) -> BearyEmojiSyncRecord {
        BearyEmojiSyncRecord(hash: hash, addedAt: addedAt, deleted: deleted)
    }

    func testEmojiUnionDedupAndTombstoneAlwaysWins() {
        let local = BearyProfileAssetsSet(
            avatar: .empty,
            emojis: [emoji("e1", 10), emoji("e2", 20)],
            comments: [])
        let remote = BearyProfileAssetsSet(
            avatar: .empty,
            emojis: [emoji("e2", 30, true), emoji("e3", 40)],
            comments: [])
        let merged = BearyProfileAssetsSet.merge(local: local, remote: remote)
        XCTAssertEqual(merged.liveEmojis.map { $0.hash }, ["e3", "e1"])
        XCTAssertEqual(merged.emojis.first { $0.hash == "e2" }?.deleted, true)
        XCTAssertEqual(BearyProfileAssetsSet.merge(local: remote, remote: local), merged)
        // 墓碑再与活记录合并仍胜（防复活）。
        let again = BearyProfileAssetsSet.merge(local: merged, remote: local)
        XCTAssertEqual(again.emojis.first { $0.hash == "e2" }?.deleted, true)
    }

    func testEmojiMergeTruncatesLiveTo100DeterministicallyKeepingTombstones() {
        // 本地 80 活 + 远端 80 活（重叠 10）+ 5 墓碑：并集活 150，
        // 按 addedAt 降序、hash 升序截前 100，墓碑全保留。
        let localEmojis = (0..<80).map { emoji(String(format: "a%03d", $0), Int64($0)) }
        let remoteEmojis = (70..<150).map { emoji(String(format: "a%03d", $0), Int64($0)) }
            + (0..<5).map { emoji("dead\($0)", 999, true) }
        let local = BearyProfileAssetsSet(avatar: .empty, emojis: localEmojis, comments: [])
        let remote = BearyProfileAssetsSet(avatar: .empty, emojis: remoteEmojis, comments: [])
        let merged = BearyProfileAssetsSet.merge(local: local, remote: remote)
        XCTAssertEqual(merged.liveEmojis.count, 100)
        XCTAssertEqual(merged.liveEmojis.first?.hash, "a149")
        XCTAssertEqual(merged.liveEmojis.last?.hash, "a050")
        XCTAssertEqual(merged.emojis.filter { $0.deleted }.count, 5)
        XCTAssertEqual(BearyProfileAssetsSet.merge(local: remote, remote: local), merged)
        // 被截掉的旧条目被旧设备带回仍截掉（可见集收敛）。
        let reintroduced = BearyProfileAssetsSet.merge(local: merged, remote: local)
        XCTAssertEqual(reintroduced.liveEmojis.map { $0.hash }, merged.liveEmojis.map { $0.hash })
    }

    func testEmojiTruncationTieBreaksByHashAscending() {
        let emojis = (0..<105).map { emoji(String(format: "b%03d", $0), 1000) }
        let set = BearyProfileAssetsSet(avatar: .empty, emojis: emojis, comments: [])
        let merged = BearyProfileAssetsSet.merge(local: set, remote: .empty)
        XCTAssertEqual(merged.liveEmojis.count, 100)
        XCTAssertEqual(merged.liveEmojis.first?.hash, "b000")
        XCTAssertEqual(merged.liveEmojis.last?.hash, "b099")
    }

    func testAddRemoveEmojiStoreOutcomes() {
        let accountId = 987_101
        defer { UserDefaults.standard.removeObject(forKey: BearyProfileAssetsStore.key(accountId: accountId)) }
        UserDefaults.standard.removeObject(forKey: BearyProfileAssetsStore.key(accountId: accountId))

        XCTAssertEqual(BearyProfileAssetsStore.addEmoji(hash: "h1", accountId: accountId, nowMs: 10), .added)
        XCTAssertEqual(BearyProfileAssetsStore.addEmoji(hash: "h1", accountId: accountId, nowMs: 20), .alreadyAdded)
        XCTAssertEqual(BearyProfileAssetsStore.liveEmojiHashes(accountId: accountId), ["h1"])

        BearyProfileAssetsStore.removeEmoji(hash: "h1", accountId: accountId)
        XCTAssertEqual(BearyProfileAssetsStore.liveEmojiHashes(accountId: accountId), [])
        // 删过同哈希再加：墓碑恒胜，不复活。
        XCTAssertEqual(BearyProfileAssetsStore.addEmoji(hash: "h1", accountId: accountId, nowMs: 30), .tombstoned)
        // 无记录直接删也写墓碑，防对端旧记录复活。
        BearyProfileAssetsStore.removeEmoji(hash: "h2", accountId: accountId, nowMs: 40)
        XCTAssertEqual(BearyProfileAssetsStore.emojiRecord(hash: "h2", accountId: accountId)?.deleted, true)
    }

    func testAddEmojiFullAt100() {
        let accountId = 987_102
        defer { UserDefaults.standard.removeObject(forKey: BearyProfileAssetsStore.key(accountId: accountId)) }
        UserDefaults.standard.removeObject(forKey: BearyProfileAssetsStore.key(accountId: accountId))
        for i in 0..<100 {
            XCTAssertEqual(
                BearyProfileAssetsStore.addEmoji(hash: "f\(i)", accountId: accountId, nowMs: Int64(i)),
                .added)
        }
        XCTAssertEqual(BearyProfileAssetsStore.addEmoji(hash: "overflow", accountId: accountId), .full)
        // 删一个腾位后可再加。
        BearyProfileAssetsStore.removeEmoji(hash: "f0", accountId: accountId)
        XCTAssertEqual(BearyProfileAssetsStore.addEmoji(hash: "overflow", accountId: accountId), .added)
    }

    func testEmojiMigrationPlanSkipsMappedAndDedups() {
        let plan = BearyProfileAssetsStore.emojiMigrationPlan(
            serverKeys: ["k1", "k2", "k2", "k3", "k4"],
            mapping: ["k2": "hash2", "k4": ""])
        XCTAssertEqual(plan, ["k1", "k3"])
        XCTAssertEqual(
            BearyProfileAssetsStore.emojiMigrationPlan(serverKeys: [], mapping: [:]), [])
    }

    func testEmojiMigrationMappingRoundTrip() {
        let accountId = 987_104
        let key = "beary.v2.profileAssets.migratedEmojis.\(accountId)"
        defer { UserDefaults.standard.removeObject(forKey: key) }
        UserDefaults.standard.removeObject(forKey: key)
        BearyProfileAssetsStore.recordEmojiMigration(serverKey: "srv1", hash: "hash1", accountId: accountId)
        BearyProfileAssetsStore.recordEmojiMigration(serverKey: "srv2", hash: "", accountId: accountId)
        XCTAssertEqual(
            BearyProfileAssetsStore.emojiMigrationMapping(accountId: accountId),
            ["srv1": "hash1", "srv2": ""])
    }
}

extension BearyProfileAssetsSyncTests {

    func testStoreAssetDataRepairsCorruptExistingFile() {
        let data = Data("beary-emoji-repair-\(UUID().uuidString)".utf8)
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
        let local = BearyProfileAssetsSet(avatar: .empty, emojis: [], comments: [live])
        let remote = BearyProfileAssetsSet(avatar: .empty, emojis: [], comments: [tombstone, other])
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
            avatar: .empty, emojis: [],
            comments: [comment("c9", "b_1", "deleted-body", imageHash: "img9", deleted: true)])
        let cleaned = BearyProfileAssetsSet.merge(local: .empty, remote: dirty)
        XCTAssertEqual(cleaned.comments.first?.content, "")
        XCTAssertNil(cleaned.comments.first?.imageHash)
    }

    func testLiveCommentsSortedOldToNewAndImageHashes() {
        let set = BearyProfileAssetsSet(
            avatar: .empty, emojis: [],
            comments: [comment("c2", createdAt: 20),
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
        // 单桶已有表情与评论；存量账号有更新头像、表情、评论（含示例篇）。
        _ = BearyProfileAssetsStore.addEmoji(hash: "local1", accountId: -1, nowMs: 5)
        _ = BearyProfileAssetsStore.addComment(
            entryId: "b_1", content: "local", imageHash: nil,
            accountId: -1, uuid: "a1", createdAtMs: 10)
        let legacy = BearyProfileAssetsSet(
            avatar: BearyAvatarSyncRecord(hash: "legacyhash", updatedAt: 1000, deviceId: "device-a"),
            emojis: [BearyEmojiSyncRecord(hash: "legacy1", addedAt: 10, deleted: false)],
            comments: [
                BearyCommentSyncRecord(uuid: "g1", entryId: "b_1", content: "legacy",
                                       imageHash: nil, createdAt: 20, deleted: false),
                BearyCommentSyncRecord(uuid: "g2", entryId: "sample-1", content: "sample",
                                       imageHash: nil, createdAt: 30, deleted: false),
            ])
        UserDefaults.standard.set(try! JSONEncoder().encode(legacy), forKey: legacyKey)
        XCTAssertTrue(BearyProfileAssetsStore.mergeLegacySet(from: legacyId))
        XCTAssertEqual(BearyProfileAssetsStore.set(accountId: -1).avatar.hash, "legacyhash")
        XCTAssertEqual(Set(BearyProfileAssetsStore.liveEmojiHashes(accountId: -1)), ["local1", "legacy1"])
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
            avatar: .empty, emojis: [],
            comments: [comment("c1", "b_1"), comment("c2", "b_2"), comment("c3", "b_2", "", deleted: true)])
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

        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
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
}
