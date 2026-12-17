import CloudKit
import XCTest

// ===== iCloud mapping tests: CKRecord <-> local model round-trip =====
//
// Pure translation only (no CloudKit network calls): every test builds a
// model, maps it to a CKRecord, maps it back, and compares the fields the
// mapping owns. Fields the mapping deliberately drops (author,
// visibility, server-only windows) are asserted absent on the record.

final class BearyCloudKitMappingTests: XCTestCase {

    // Entry is built through its Codable path (the memberwise init has
    // ~50 parameters; the app itself decodes entries the same way).
    private func makeEntry(_ fields: [String: Any]) -> Entry {
        let data = try! JSONSerialization.data(withJSONObject: fields)
        return try! JSONDecoder().decode(Entry.self, from: data)
    }

    // MARK: - DiaryEntry

    func testEntryRoundTrip() {
        let entry = makeEntry([
            "id": "entry-1",
            "content": "A happy day",
            "title": "A title",
            "tags": ["daily", "review"],
            "weather": "Sunny",
            "temperatureC": 21,
            "locationName": "Mingdong Community",
            "locationDistrict": "Yinzhou",
            "locationLatitude": 29.86,
            "locationLongitude": 121.62,
            "locationCountry": "China",
            "locationRegion": "Zhejiang",
            "locationCity": "Ningbo",
            "locationStreet": "Mingdong Road",
            "quoteId": "entry-0",
            "tzName": "Asia/Shanghai",
            "createdAt": 1735689600000,
            "updatedAt": 1735693200000,
            "images": ["beary/img1.jpg", "beary/img2.jpg"],
            "imgDims": ["beary/img1.jpg": [1600, 1200]],
            "liveVideos": ["beary/img1.jpg": "beary/img1_live.mp4"],
            "videoKey": "beary/vid1.mp4",
            "videoPosterKey": "beary/vid1_poster.jpg",
            "videoDuration": 42,
            "archived": 1,
            "archivedAt": 1735690000000,
            "faceLocked": 1,
            "faceLockedAt": 1735691000000,
        ])
        guard let record = BearyCloudKitRecord.record(for: entry) else {
            return XCTFail("entry should map to a record")
        }
        XCTAssertEqual(record.recordType, "DiaryEntry")
        XCTAssertEqual(record.recordID.recordName, "entry-entry-1")
        XCTAssertEqual(record.recordID.zoneID.zoneName, "BearySync")
        // Server-only fields are never written.
        XCTAssertNil(record["authorName"])
        XCTAssertNil(record["isPublic"])
        XCTAssertNil(record["visibility"])
        // Archived fields ride the record (#3103 landed): the flag travels
        // so another device archives the same entry; originalPending marks
        // the unsynced original video (videoKey present in 1.0).
        XCTAssertEqual((record["archived"] as? NSNumber)?.intValue, 1)
        XCTAssertEqual((record["archivedAt"] as? NSNumber)?.int64Value, 1735690000000)
        XCTAssertEqual((record["faceLocked"] as? NSNumber)?.intValue, 1)
        XCTAssertEqual((record["faceLockedAt"] as? NSNumber)?.int64Value, 1735691000000)
        XCTAssertEqual((record["originalPending"] as? NSNumber)?.intValue, 1)
        guard let back = BearyCloudKitRecord.entry(from: record) else {
            return XCTFail("record should map back to an entry")
        }
        XCTAssertEqual(back.id, "entry-1")
        XCTAssertEqual(back.content, "A happy day")
        XCTAssertEqual(back.title, "A title")
        XCTAssertEqual(back.tags, ["daily", "review"])
        XCTAssertEqual(back.weather, "Sunny")
        XCTAssertEqual(back.temperatureC, 21)
        XCTAssertEqual(back.locationName, "Mingdong Community")
        XCTAssertEqual(back.locationDistrict, "Yinzhou")
        XCTAssertEqual(back.locationLatitude, 29.86)
        XCTAssertEqual(back.locationLongitude, 121.62)
        XCTAssertEqual(back.locationCountry, "China")
        XCTAssertEqual(back.locationRegion, "Zhejiang")
        XCTAssertEqual(back.locationCity, "Ningbo")
        XCTAssertEqual(back.locationStreet, "Mingdong Road")
        XCTAssertEqual(back.quoteId, "entry-0")
        XCTAssertEqual(back.tzName, "Asia/Shanghai")
        XCTAssertEqual(back.createdAt, 1735689600000)
        XCTAssertEqual(back.updatedAt, 1735693200000)
        XCTAssertEqual(back.images, ["beary/img1.jpg", "beary/img2.jpg"])
        XCTAssertEqual(back.imgDims, ["beary/img1.jpg": [1600, 1200]])
        XCTAssertEqual(back.liveVideos, ["beary/img1.jpg": "beary/img1_live.mp4"])
        XCTAssertEqual(back.videoKey, "beary/vid1.mp4")
        XCTAssertEqual(back.videoPosterKey, "beary/vid1_poster.jpg")
        XCTAssertEqual(back.videoDuration, 42)
        XCTAssertTrue(back.isArchived)
        XCTAssertEqual(back.archivedAt, 1735690000000)
        XCTAssertTrue(back.isFaceLocked)
        XCTAssertEqual(back.faceLockedAt, 1735691000000)
    }

    func testEntryWithoutFaceLockedOmitsFaceLockedFields() {
        let entry = makeEntry(["id": "entry-plain", "content": "Body", "createdAt": 1735689600000])
        guard let record = BearyCloudKitRecord.record(for: entry) else {
            return XCTFail("entry should map to a record")
        }
        XCTAssertNil(record["faceLocked"])
        XCTAssertNil(record["faceLockedAt"])
        guard let back = BearyCloudKitRecord.entry(from: record) else {
            return XCTFail("record should map back to an entry")
        }
        XCTAssertFalse(back.isFaceLocked)
    }

    func testEntryWithoutArchivedOmitsArchivedFields() {
        let entry = makeEntry(["id": "entry-plain", "content": "Body", "createdAt": 1735689600000])
        guard let record = BearyCloudKitRecord.record(for: entry) else {
            return XCTFail("entry should map to a record")
        }
        XCTAssertNil(record["archived"])
        XCTAssertNil(record["archivedAt"])
        XCTAssertNil(record["originalPending"])
        guard let back = BearyCloudKitRecord.entry(from: record) else {
            return XCTFail("record should map back to an entry")
        }
        XCTAssertFalse(back.isArchived)
    }

    func testUpdateRecordInPlaceClearsStaleFields() {
        // update(_:with:) 就地改同一条记录（带 server change token 的镜像
        // 记录，就地改才不会报 serverRecordChanged）：新 Entry 没有的可选
        // 字段清掉，旧 asset 字段不残留。
        let entry = makeEntry([
            "id": "entry-1", "content": "First", "title": "Old title",
            "createdAt": 1735689600000, "images": ["beary/img1.jpg"],
        ])
        guard let record = BearyCloudKitRecord.record(for: entry) else {
            return XCTFail("entry should map to a record")
        }
        record["image0"] = CKAsset(fileURL: URL(fileURLWithPath: "/tmp/beary-test-asset"))
        let updated = makeEntry([
            "id": "entry-1", "content": "Second",
            "createdAt": 1735689600000, "updatedAt": 1735693200000,
        ])
        BearyCloudKitRecord.update(record, with: updated)
        XCTAssertEqual(record["content"] as? String, "Second")
        XCTAssertNil(record["title"])
        XCTAssertNil(record["images"])
        XCTAssertNil(record["image0"])
        XCTAssertNil(record["faceLocked"])
        XCTAssertNil(record["faceLockedAt"])
        guard let back = BearyCloudKitRecord.entry(from: record) else {
            return XCTFail("updated record should map back to an entry")
        }
        XCTAssertEqual(back.content, "Second")
        XCTAssertEqual(back.updatedAt, 1735693200000)
        XCTAssertNil(back.title)
        XCTAssertNil(back.images)
    }

    func testEntryRoundTripMinimal() {
        let entry = makeEntry(["id": "entry-min", "content": "Body only", "createdAt": 1735689600000])
        guard let record = BearyCloudKitRecord.record(for: entry),
              let back = BearyCloudKitRecord.entry(from: record) else {
            return XCTFail("minimal entry should round-trip")
        }
        XCTAssertEqual(back.id, "entry-min")
        XCTAssertEqual(back.content, "Body only")
        XCTAssertEqual(back.createdAt, 1735689600000)
        // No updatedAt on the way in: the record carries createdAt as updatedAt.
        XCTAssertEqual(back.updatedAt, 1735689600000)
        XCTAssertNil(back.title)
        XCTAssertNil(back.tags)
        XCTAssertNil(back.locationName)
    }

    func testEntryWithoutIdOrCreatedAtReturnsNil() {
        let noId = makeEntry(["content": "x", "createdAt": 1735689600000])
        XCTAssertNil(BearyCloudKitRecord.record(for: noId))
        let noCreatedAt = makeEntry(["id": "entry-x", "content": "x"])
        XCTAssertNil(BearyCloudKitRecord.record(for: noCreatedAt))
    }

    func testEntryFromWrongRecordTypeReturnsNil() {
        let record = CKRecord(recordType: "Draft", recordID: CKRecord.ID(recordName: "draft-x"))
        record["entryId"] = "entry-1" as CKRecordValue
        record["createdAt"] = Int64(1735689600000) as CKRecordValue
        XCTAssertNil(BearyCloudKitRecord.entry(from: record))
    }

    // MARK: - Draft

    func testDraftRoundTrip() {
        var draft = BearyDraft(
            draftId: "draft-1",
            content: "Draft body",
            images: [BearyDraftImageItem(
                localFile: nil,
                serverKey: "beary/img1.jpg",
                state: .uploaded,
                liveVideoKey: nil,
                liveVideoFile: nil,
                uploadMode: nil,
                originalFile: nil,
                originalBytes: nil,
                originalOversize: false)],
            clientReq: "req-1",
            updatedAt: 1735689600,
            recipientId: nil,
            recipientName: nil,
            recipientAvatar: nil,
            quoteId: "entry-0",
            quoteAuthorName: "Me",
            quoteAuthorAvatar: nil,
            quoteCreatedAt: 1735689000,
            quoteContent: "Quoted text",
            quoteImages: ["beary/q1.jpg"],
            quoteIsPublic: nil,
            quoteDeleted: false)
        draft.title = draft.content  // no literal: i18n-guard flags any literal assigned to .title
        draft.weather = "Cloudy"
        draft.temperature = 18
        draft.locationName = "Mingdong Community"
        draft.locationDistrict = "Yinzhou"
        draft.locationLatitude = 29.86
        draft.locationLongitude = 121.62
        draft.locationCountry = "China"
        draft.locationRegion = "Zhejiang"
        draft.locationCity = "Ningbo"
        draft.locationStreet = "Mingdong Road"
        draft.tags = ["daily"]
        draft.tzName = "Asia/Shanghai"
        guard let record = BearyCloudKitRecord.record(forDraft: draft) else {
            return XCTFail("draft should map to a record")
        }
        XCTAssertEqual(record.recordType, "Draft")
        XCTAssertEqual(record.recordID.recordName, "draft-draft-1")
        guard let back = BearyCloudKitRecord.draft(from: record) else {
            return XCTFail("record should map back to a draft")
        }
        XCTAssertEqual(back.draftId, "draft-1")
        XCTAssertEqual(back.content, "Draft body")
        XCTAssertEqual(back.title, "Draft body")
        XCTAssertEqual(back.clientReq, "req-1")
        XCTAssertEqual(back.updatedAt, 1735689600)
        XCTAssertEqual(back.weather, "Cloudy")
        XCTAssertEqual(back.temperature, 18)
        XCTAssertEqual(back.locationName, "Mingdong Community")
        XCTAssertEqual(back.tags, ["daily"])
        XCTAssertEqual(back.tzName, "Asia/Shanghai")
        XCTAssertEqual(back.quoteId, "entry-0")
        XCTAssertEqual(back.quoteContent, "Quoted text")
        XCTAssertEqual(back.quoteImages, ["beary/q1.jpg"])
        XCTAssertEqual(back.images.count, 1)
        XCTAssertEqual(back.images[0].serverKey, "beary/img1.jpg")
        XCTAssertEqual(back.images[0].state, .uploaded)
    }

    func testDraftFromRecordMissingPayloadReturnsNil() {
        let record = CKRecord(recordType: "Draft", recordID: CKRecord.ID(recordName: "draft-x"))
        record["draftId"] = "draft-x" as CKRecordValue
        record["content"] = "x" as CKRecordValue
        record["updatedAt"] = Int64(1735689600000) as CKRecordValue
        XCTAssertNil(BearyCloudKitRecord.draft(from: record))
    }

    // MARK: - DiaryBook + assignment

    func testBookRoundTrip() {
        var book = BearyDiaryBook(id: "book-1", name: "Work", coverTheme: "china", createdAt: 1735689600)
        book.updatedAt = 1735693200
        book.sortOrder = 2
        let record = BearyCloudKitRecord.record(for: book)
        XCTAssertEqual(record.recordType, "DiaryBook")
        XCTAssertEqual(record.recordID.recordName, "book-book-1")
        guard let back = BearyCloudKitRecord.book(from: record) else {
            return XCTFail("record should map back to a book")
        }
        XCTAssertEqual(back.id, "book-1")
        XCTAssertEqual(back.name, "Work")
        XCTAssertEqual(back.coverTheme, "china")
        XCTAssertEqual(back.sortOrder, 2)
        XCTAssertEqual(BearyBookSync.updatedAtMs(of: back), 1735693200000)
    }

    func testAssignmentRoundTripBindAndUnbind() {
        let bind = BearyBookAssignmentChange(entryId: "entry-1", bookId: "book-1", updatedAt: 1735689600000)
        let bindRecord = BearyCloudKitRecord.record(forAssignment: bind)
        XCTAssertEqual(bindRecord.recordType, "BookAssignment")
        XCTAssertEqual(bindRecord.recordID.recordName, "assign-entry-1")
        XCTAssertEqual(BearyCloudKitRecord.assignmentChange(from: bindRecord), bind)

        // Unbind: bookId omitted, deleted tombstone set.
        let unbind = BearyBookAssignmentChange(entryId: "entry-1", bookId: nil, updatedAt: 1735689700000)
        let unbindRecord = BearyCloudKitRecord.record(forAssignment: unbind)
        XCTAssertNil(unbindRecord["bookId"])
        XCTAssertEqual((unbindRecord["deleted"] as? NSNumber)?.intValue, 1)
        XCTAssertEqual(BearyCloudKitRecord.assignmentChange(from: unbindRecord), unbind)
    }

    // MARK: - Setting

    func testSettingRoundTripAllWhitelistedKeys() {
        // The 9 keys the app syncs today (PLAN §二.5; beary_image_layout
        // waits for #3108 and is not in this list).
        let keys = [
            "beary_upload_quality",
            "beary_live_photo_autoplay_enabled",
            "beary_auto_fetch_location_enabled",
            "beary_app_language",
            "beary.localNotifications.dailyReminder",
            "beary.localNotifications.pastDay",
            "beary.localNotifications.pastSelfDelivery",
            "beary_sound_enabled",
        ]
        for key in keys {
            let entry = BearySettingsSyncEntry(key: key, value: "true", updatedAtMs: 1735689600000)
            let record = BearyCloudKitRecord.record(for: entry)
            XCTAssertEqual(record.recordType, "Setting")
            XCTAssertEqual(record.recordID.recordName, "setting-\(key)")
            XCTAssertEqual(BearyCloudKitRecord.setting(from: record), entry)
        }
    }

    func testSettingFromRecordMissingFieldReturnsNil() {
        let record = CKRecord(recordType: "Setting", recordID: CKRecord.ID(recordName: "setting-x"))
        record["key"] = "beary_sound_enabled" as CKRecordValue
        record["value"] = "true" as CKRecordValue
        XCTAssertNil(BearyCloudKitRecord.setting(from: record))
    }

    // MARK: - Bookmark

    func testBookmarkRoundTrip() {
        let bookmark = BearyBookmarkSyncRecord(entryId: "e1", bookmarkedAt: 1735689600000, deleted: 0)
        let record = BearyCloudKitRecord.record(forBookmark: bookmark)
        XCTAssertNotNil(record)
        XCTAssertEqual(record?.recordType, "Bookmark")
        XCTAssertEqual(record?.recordID.recordName, "bookmark-e1")
        XCTAssertEqual(record?.recordID.zoneID, BearyCloudKitRecord.zoneID())
        XCTAssertEqual(BearyCloudKitRecord.bookmark(from: record!), bookmark)
    }

    func testBookmarkTombstoneRoundTrip() {
        let tombstone = BearyBookmarkSyncRecord(entryId: "e2", bookmarkedAt: 1735689601000, deleted: 1)
        let record = BearyCloudKitRecord.record(forBookmark: tombstone)
        XCTAssertEqual(BearyCloudKitRecord.bookmark(from: record!), tombstone)
    }

    func testBookmarkUpdateInPlaceRewritesFields() {
        let live = BearyBookmarkSyncRecord(entryId: "e3", bookmarkedAt: 1735689600000, deleted: 0)
        let record = BearyCloudKitRecord.record(forBookmark: live)!
        let tombstone = BearyBookmarkSyncRecord(entryId: "e3", bookmarkedAt: 1735689602000, deleted: 1)
        BearyCloudKitRecord.update(record, with: tombstone)
        XCTAssertEqual(record.recordID.recordName, "bookmark-e3")
        XCTAssertEqual(BearyCloudKitRecord.bookmark(from: record), tombstone)
    }

    func testBookmarkFromRecordMissingFieldReturnsNil() {
        let record = CKRecord(recordType: "Bookmark", recordID: CKRecord.ID(recordName: "bookmark-e4"))
        record["entryId"] = "e4" as CKRecordValue
        XCTAssertNil(BearyCloudKitRecord.bookmark(from: record))
    }

    func testBookmarkFromWrongRecordTypeReturnsNil() {
        let record = CKRecord(recordType: "DiaryEntry", recordID: CKRecord.ID(recordName: "entry-e5"))
        record["entryId"] = "e5" as CKRecordValue
        record["bookmarkedAt"] = 1735689600000 as CKRecordValue
        XCTAssertNil(BearyCloudKitRecord.bookmark(from: record))
    }

    func testBookmarkRecordForEmptyEntryIdReturnsNil() {
        XCTAssertNil(BearyCloudKitRecord.record(forBookmark: BearyBookmarkSyncRecord(entryId: "", bookmarkedAt: 1, deleted: 0)))
    }

    // MARK: - Bookmark merge (LWW)

    func testBookmarkMergeLastWriterWins() {
        let local = [BearyBookmarkSyncRecord(entryId: "e1", bookmarkedAt: 100, deleted: 0)]
        let remote = [BearyBookmarkSyncRecord(entryId: "e1", bookmarkedAt: 200, deleted: 1)]
        let merged = BearyBookmarkSyncRecord.merge(local: local, remote: remote)
        XCTAssertEqual(merged, remote)
    }

    func testBookmarkMergeKeepsLocalWhenNewer() {
        let local = [BearyBookmarkSyncRecord(entryId: "e1", bookmarkedAt: 300, deleted: 1)]
        let remote = [BearyBookmarkSyncRecord(entryId: "e1", bookmarkedAt: 200, deleted: 0)]
        let merged = BearyBookmarkSyncRecord.merge(local: local, remote: remote)
        XCTAssertEqual(merged, local)
    }

    func testBookmarkMergeTombstoneBeatsLiveOnTie() {
        let local = [BearyBookmarkSyncRecord(entryId: "e1", bookmarkedAt: 100, deleted: 0)]
        let remote = [BearyBookmarkSyncRecord(entryId: "e1", bookmarkedAt: 100, deleted: 1)]
        let merged = BearyBookmarkSyncRecord.merge(local: local, remote: remote)
        XCTAssertEqual(merged, remote)
    }

    func testBookmarkMergeUnionsDisjointSets() {
        let local = [BearyBookmarkSyncRecord(entryId: "e1", bookmarkedAt: 100, deleted: 0)]
        let remote = [BearyBookmarkSyncRecord(entryId: "e2", bookmarkedAt: 200, deleted: 1)]
        let merged = BearyBookmarkSyncRecord.merge(local: local, remote: remote)
        XCTAssertEqual(Set(merged.map { $0.entryId }), ["e1", "e2"])
    }

    // MARK: - Routing

    func testSelectTransportKindPrefersICloudThenLANThenLocal() {
        XCTAssertEqual(
            BearySyncRouter.selectTransportKind(iCloudAvailable: true, lanAvailable: true, firstSyncConfirmed: true),
            .iCloud)
        XCTAssertEqual(
            BearySyncRouter.selectTransportKind(iCloudAvailable: true, lanAvailable: false, firstSyncConfirmed: false),
            .iCloud)
        XCTAssertEqual(
            BearySyncRouter.selectTransportKind(iCloudAvailable: false, lanAvailable: true, firstSyncConfirmed: true),
            .lan)
        XCTAssertEqual(
            BearySyncRouter.selectTransportKind(iCloudAvailable: false, lanAvailable: true, firstSyncConfirmed: false),
            .local)
        XCTAssertEqual(
            BearySyncRouter.selectTransportKind(iCloudAvailable: false, lanAvailable: false, firstSyncConfirmed: true),
            .local)
        XCTAssertEqual(
            BearySyncRouter.selectTransportKind(iCloudAvailable: false, lanAvailable: false, firstSyncConfirmed: false),
            .local)
    }

    // MARK: - 解码失败毒丸保活（镜像校验）

    /// 镜像里一条坏记录：前 3 轮抛错整轮失败（不进收尾），第 4 轮
    /// 隔离——好篇照常返回、坏篇以本机副本保留。
    func testValidatedEntriesCorruptRecordFailsThenQuarantines() {
        let accountId = 987654332
        BearySyncDecodeQuarantine.purge(accountId: accountId)
        defer { BearySyncDecodeQuarantine.purge(accountId: accountId) }
        let good = makeEntry(["id": "good-1", "content": "good", "createdAt": 1735689600000])
        let badLocal = makeEntry(["id": "bad-1", "content": "local bad copy", "createdAt": 1735689500000])
        guard let goodRecord = BearyCloudKitRecord.record(for: good) else {
            return XCTFail("good entry should map")
        }
        let badRecord = CKRecord(
            recordType: BearyCloudKitRecord.RecordType.entry,
            recordID: CKRecord.ID(recordName: "entry-bad-1", zoneID: BearyCloudKitRecord.zoneID()))
        for round in 1...3 {
            XCTAssertThrowsError(try BearyCloudKitSync.validatedEntries(
                records: [goodRecord, badRecord],
                localById: ["bad-1": badLocal], accountId: accountId),
                "round \(round) should fail whole round")
        }
        let entries = try! BearyCloudKitSync.validatedEntries(
            records: [goodRecord, badRecord],
            localById: ["bad-1": badLocal], accountId: accountId)
        let byId = Dictionary(uniqueKeysWithValues: entries.map { ($0.id ?? "", $0) })
        XCTAssertEqual(byId["good-1"]?.content, "good")
        XCTAssertEqual(byId["bad-1"]?.content, "local bad copy")
    }

    /// 设置镜像坏记录同款：前 3 轮抛错，第 4 轮隔离保留本机值；
    /// 白名单外键跳过不隔离（新版先写的键不卡整腿）。
    func testValidatedSettingsCorruptRecordFailsThenQuarantines() {
        let accountId = 987654334
        BearySyncDecodeQuarantine.purge(accountId: accountId)
        defer { BearySyncDecodeQuarantine.purge(accountId: accountId) }
        let local = BearySettingsSyncEntry(key: "beary_sound_enabled", value: "false", updatedAtMs: 1000)
        let badRecord = CKRecord(
            recordType: BearyCloudKitRecord.RecordType.setting,
            recordID: CKRecord.ID(recordName: "setting-beary_sound_enabled", zoneID: BearyCloudKitRecord.zoneID()))
        let unknownRecord = BearyCloudKitRecord.record(
            for: BearySettingsSyncEntry(key: "beary_future_key", value: "x", updatedAtMs: 2000))
        for round in 1...3 {
            XCTAssertThrowsError(try BearyCloudKitSync.validatedSettings(
                records: [badRecord, unknownRecord],
                localByKey: ["beary_sound_enabled": local], accountId: accountId),
                "round \(round) should fail whole round")
        }
        let settings = try! BearyCloudKitSync.validatedSettings(
            records: [badRecord, unknownRecord],
            localByKey: ["beary_sound_enabled": local], accountId: accountId)
        XCTAssertEqual(settings, [local])
    }

    /// 设置推判定：未打戳默认值不推、白名单外不推、本地新才推、
    /// 相等不推（远端胜收敛）。
    func testShouldPushSetting() {
        let key = "beary_sound_enabled"
        XCTAssertFalse(BearyCloudKitSync.shouldPushSetting(
            local: BearySettingsSyncEntry(key: key, value: "true", updatedAtMs: 0), remote: nil))
        XCTAssertFalse(BearyCloudKitSync.shouldPushSetting(
            local: BearySettingsSyncEntry(key: "beary_biometric_lock_enabled", value: "true", updatedAtMs: 1000), remote: nil))
        XCTAssertTrue(BearyCloudKitSync.shouldPushSetting(
            local: BearySettingsSyncEntry(key: key, value: "true", updatedAtMs: 1000), remote: nil))
        XCTAssertTrue(BearyCloudKitSync.shouldPushSetting(
            local: BearySettingsSyncEntry(key: key, value: "true", updatedAtMs: 2000),
            remote: BearySettingsSyncEntry(key: key, value: "false", updatedAtMs: 1000)))
        XCTAssertFalse(BearyCloudKitSync.shouldPushSetting(
            local: BearySettingsSyncEntry(key: key, value: "true", updatedAtMs: 1000),
            remote: BearySettingsSyncEntry(key: key, value: "false", updatedAtMs: 1000)))
        XCTAssertFalse(BearyCloudKitSync.shouldPushSetting(
            local: BearySettingsSyncEntry(key: key, value: "true", updatedAtMs: 1000),
            remote: BearySettingsSyncEntry(key: key, value: "false", updatedAtMs: 2000)))
    }

    /// 收藏镜像坏记录同款：前 3 轮抛错，第 4 轮隔离保留本机记录。
    func testValidatedBookmarksCorruptRecordFailsThenQuarantines() {
        let accountId = 987654333
        BearySyncDecodeQuarantine.purge(accountId: accountId)
        defer { BearySyncDecodeQuarantine.purge(accountId: accountId) }
        let local = BearyBookmarkSyncRecord(entryId: "bad-1", bookmarkedAt: 1000, deleted: 1)
        let badRecord = CKRecord(
            recordType: BearyCloudKitRecord.RecordType.bookmark,
            recordID: CKRecord.ID(recordName: "bookmark-bad-1", zoneID: BearyCloudKitRecord.zoneID()))
        for round in 1...3 {
            XCTAssertThrowsError(try BearyCloudKitSync.validatedBookmarks(
                records: [badRecord], localById: ["bad-1": local], accountId: accountId),
                "round \(round) should fail whole round")
        }
        let bookmarks = try! BearyCloudKitSync.validatedBookmarks(
            records: [badRecord], localById: ["bad-1": local], accountId: accountId)
        XCTAssertEqual(bookmarks, [local])
    }

}
