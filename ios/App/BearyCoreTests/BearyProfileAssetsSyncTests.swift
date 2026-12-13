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

    func testAdoptGuestAvatarOnlyIntoEmptyAccount() {
        let accountId = 987_002
        let keys = [BearyProfileAssetsStore.key(accountId: accountId),
                    BearyProfileAssetsStore.key(accountId: -1)]
        let savedGuest = UserDefaults.standard.data(forKey: keys[1])
        defer {
            UserDefaults.standard.removeObject(forKey: keys[0])
            if let savedGuest {
                UserDefaults.standard.set(savedGuest, forKey: keys[1])
            } else {
                UserDefaults.standard.removeObject(forKey: keys[1])
            }
        }
        UserDefaults.standard.removeObject(forKey: keys[0])
        UserDefaults.standard.removeObject(forKey: keys[1])

        BearyProfileAssetsStore.setAvatar(hash: "guesthash", accountId: -1, nowMs: 1000)
        XCTAssertTrue(BearyProfileAssetsStore.adoptGuestAvatarIfNeeded(accountId: accountId))
        XCTAssertEqual(BearyProfileAssetsStore.set(accountId: accountId).avatar.hash, "guesthash")
        XCTAssertEqual(BearyProfileAssetsStore.set(accountId: accountId).avatar.updatedAt, 1000)

        // 账号已有墓碑时不再并入。
        BearyProfileAssetsStore.removeAvatar(accountId: accountId, nowMs: 2000)
        XCTAssertFalse(BearyProfileAssetsStore.adoptGuestAvatarIfNeeded(accountId: accountId))
        XCTAssertNil(BearyProfileAssetsStore.set(accountId: accountId).avatar.hash)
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

    func testAdoptGuestEmojisOnlyIntoEmptyAccount() {
        let accountId = 987_103
        let keys = [BearyProfileAssetsStore.key(accountId: accountId),
                    BearyProfileAssetsStore.key(accountId: -1)]
        let savedGuest = UserDefaults.standard.data(forKey: keys[1])
        defer {
            UserDefaults.standard.removeObject(forKey: keys[0])
            if let savedGuest {
                UserDefaults.standard.set(savedGuest, forKey: keys[1])
            } else {
                UserDefaults.standard.removeObject(forKey: keys[1])
            }
        }
        UserDefaults.standard.removeObject(forKey: keys[0])
        UserDefaults.standard.removeObject(forKey: keys[1])

        _ = BearyProfileAssetsStore.addEmoji(hash: "guest1", accountId: -1, nowMs: 10)
        XCTAssertTrue(BearyProfileAssetsStore.adoptGuestEmojisIfNeeded(accountId: accountId))
        XCTAssertEqual(BearyProfileAssetsStore.liveEmojiHashes(accountId: accountId), ["guest1"])
        // 账号已有记录后不再并入。
        XCTAssertFalse(BearyProfileAssetsStore.adoptGuestEmojisIfNeeded(accountId: accountId))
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
