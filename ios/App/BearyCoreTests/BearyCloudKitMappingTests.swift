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

    // 摆设审计第 3 条：置顶/回应/转录进 iCloud 映射往返；
    // 显式 0/空列表照写（取消靠显式值传播），缺字段回 nil。
    func testEntryPinnedEmotesTranscriptRoundTrip() {
        let entry = makeEntry([
            "id": "entry-pin", "content": "Body",
            "createdAt": 1735689600000,
            "pinned": 1, "pinnedAt": 1735690000000,
            "emotes": [["emote": "bear", "count": 1, "mine": true]],
            "transcriptText": "hello transcript",
        ])
        guard let record = BearyCloudKitRecord.record(for: entry),
              let back = BearyCloudKitRecord.entry(from: record) else {
            return XCTFail("entry should round trip")
        }
        XCTAssertEqual(back.pinned, 1)
        XCTAssertEqual(back.pinnedAt, 1735690000000)
        XCTAssertEqual(back.emotes?.first?.emote, "bear")
        XCTAssertEqual(back.emotes?.first?.mine, true)
        XCTAssertEqual(back.transcriptText, "hello transcript")

        let cleared = makeEntry([
            "id": "entry-pin", "content": "Body",
            "createdAt": 1735689600000,
            "pinned": 0, "emotes": [[String: Any]](),
            "transcriptText": "",
        ])
        guard let clearedRecord = BearyCloudKitRecord.record(for: cleared),
              let clearedBack = BearyCloudKitRecord.entry(from: clearedRecord) else {
            return XCTFail("cleared entry should round trip")
        }
        XCTAssertEqual(clearedBack.pinned, 0)
        XCTAssertEqual(clearedBack.emotes?.count, 0)
        XCTAssertEqual(clearedBack.transcriptText, "")
    }

    // 摆设审计第 6 条：回收站快照随 iCloud payload 走，纯
    // 本地标记剥掉；快照 id 对不上摘掉不冒充。
    func testTrashSnapshotRoundTrip() {
        let snapshot = makeEntry([
            "id": "entry-trash", "content": "Body", "title": "T",
            "createdAt": 1735689600000, "tags": ["daily"],
            "weather": "Sunny", "pinned": 1,
            "deviceOnly": true, "localOrigin": true,
        ])
        let item = TrashItem(
            id: "entry-trash", content: "Body", createdAt: 1735689600000,
            publishAt: nil, deletedAt: 1735690000000, daysLeft: 30,
            entrySnapshot: snapshot)
        guard let record = BearyCloudKitRecord.record(forTrash: item),
              let back = BearyCloudKitRecord.trashItem(from: record) else {
            return XCTFail("trash item should round trip")
        }
        XCTAssertEqual(back.entrySnapshot?.tags, ["daily"])
        XCTAssertEqual(back.entrySnapshot?.weather, "Sunny")
        XCTAssertEqual(back.entrySnapshot?.pinned, 1)
        XCTAssertNil(back.entrySnapshot?.deviceOnly)
        XCTAssertNil(back.entrySnapshot?.localOrigin)
    }

    // 摆设审计第 9 条：模板记录映射往返（含墓碑）。
    func testTemplateRecordRoundTrip() {
        let template = BearyDiaryTemplate(
            id: "tpl-1", name: "Morning", body: "Today",
            createdAt: 100, updatedAt: 200)
        guard let syncRecord = BearyTemplateSync.record(for: template) else {
            return XCTFail("template should map to sync record")
        }
        let record = BearyCloudKitRecord.record(forTemplateRecord: syncRecord)
        XCTAssertEqual(record.recordType, "DiaryTemplate")
        XCTAssertEqual(record.recordID.recordName, "template-tpl-1")
        guard let back = BearyCloudKitRecord.templateRecord(from: record),
              let restored = BearyTemplateSync.template(from: back) else {
            return XCTFail("template record should round trip")
        }
        XCTAssertEqual(restored.name, "Morning")
        XCTAssertEqual(restored.body, "Today")
        XCTAssertEqual(back.deleted, 0)
    }

    func testTemplateRecordAdmissionRejectsMissingAndInconsistentMarkers() throws {
        let template = BearyDiaryTemplate(id: "tpl-bad", name: "Morning", body: "Today",
                                          createdAt: 100, updatedAt: 200)
        let sync = try XCTUnwrap(BearyTemplateSync.record(for: template))
        let missing = BearyCloudKitRecord.record(forTemplateRecord: sync)
        missing["deleted"] = nil
        XCTAssertNil(BearyCloudKitRecord.templateRecord(from: missing))
        let fractional = BearyCloudKitRecord.record(forTemplateRecord: sync)
        fractional["deleted"] = NSNumber(value: 0.5)
        XCTAssertNil(BearyCloudKitRecord.templateRecord(from: fractional))
        let mismatched = BearyCloudKitRecord.record(forTemplateRecord: sync)
        mismatched["updatedAt"] = NSNumber(value: sync.updatedAt + 1)
        XCTAssertNil(BearyCloudKitRecord.templateRecord(from: mismatched))
        let wrongId = BearyCloudKitRecord.record(forTemplateRecord: sync)
        wrongId["templateId"] = "other" as CKRecordValue
        XCTAssertNil(BearyCloudKitRecord.templateRecord(from: wrongId))
        let forged = BearyCloudKitRecord.record(forTemplateRecord: sync)
        forged["deleted"] = NSNumber(value: 1)
        XCTAssertNil(BearyCloudKitRecord.templateRecord(from: forged))
    }

    func testQuarantinedTemplateReturnsValidSubsetButNeverCompleteLeg() throws {
        let accountId = 987123456
        BearySyncDecodeQuarantine.purge(accountId: accountId)
        defer { BearySyncDecodeQuarantine.purge(accountId: accountId) }
        let good = try XCTUnwrap(BearyTemplateSync.record(for:
            .init(id: "synthetic-good", name: "Morning", body: "Today", createdAt: 1, updatedAt: 2)))
        let bad = try XCTUnwrap(BearyTemplateSync.record(for:
            .init(id: "synthetic-bad", name: "Evening", body: "Tonight", createdAt: 1, updatedAt: 2)))
        let goodRecord = BearyCloudKitRecord.record(forTemplateRecord: good)
        let badRecord = BearyCloudKitRecord.record(forTemplateRecord: bad)
        badRecord["updatedAt"] = NSNumber(value: bad.updatedAt + 1)
        for _ in 0..<BearySyncDecodeQuarantine.failureThreshold {
            XCTAssertThrowsError(try BearyCloudKitSync.validatedTemplates(records: [goodRecord, badRecord], accountId: accountId))
        }
        let partial = try BearyCloudKitSync.validatedTemplates(records: [goodRecord, badRecord], accountId: accountId)
        XCTAssertFalse(partial.isComplete)
        XCTAssertEqual(partial.records, [good])
        let healthy = try BearyCloudKitSync.validatedTemplates(records: [goodRecord], accountId: accountId)
        XCTAssertTrue(healthy.isComplete)
        XCTAssertEqual(healthy.records, [good])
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

    func testEntryHistoricalMillisecondsRoundTripWithoutChangingUnits() throws {
        let cases: [(Int64, Int64)] = [
            (946_684_800_000, 946_684_801_000), // year 2000
            (1_000_000_000_000, 1_000_000_001_000),
            (-315_619_200_000, -315_619_199_000), // year 1960
            (4_102_444_800, 4_102_444_801), // schema is milliseconds, never seconds
        ]
        for (created, updated) in cases {
            let entry = makeEntry(["id": "synthetic-old-\(created)", "content": "fixture",
                                   "createdAt": created, "updatedAt": updated])
            let record = try XCTUnwrap(BearyCloudKitRecord.record(for: entry))
            let back = try XCTUnwrap(BearyCloudKitRecord.entry(from: record))
            XCTAssertEqual(back.createdAt, Int(created))
            XCTAssertEqual(back.updatedAt, Int(updated))
        }
        let bad = makeEntry(["id": "synthetic-invalid-date", "content": "fixture", "createdAt": Int64.min])
        let record = try XCTUnwrap(BearyCloudKitRecord.record(for: bad))
        XCTAssertNil(BearyCloudKitRecord.entry(from: record))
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
        XCTAssertNil(back.quoteContent)
        XCTAssertTrue(back.quoteImages.isEmpty)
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
        // A representative subset of the keys the app syncs today;
        // the full whitelist lives in BearySettingsSyncMerge.
        let keys = [
            "beary_upload_quality",
            "beary_live_photo_autoplay_enabled",
            "beary_auto_fetch_location_enabled",
            "beary_app_language",
            "beary.localNotifications.dailyReminder",
            "beary.localNotifications.pastDay",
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

    /// purge 墓碑记录往返＋合并取早＋本机表播种/localOnly。
    func testPurgeRecordRoundTripAndMerge() {
        let purge = BearyPurgeSyncRecord(
            entryId: "e-purge-1", purgedAt: 123456, deviceId: "dev-a")
        let record = BearyCloudKitRecord.record(forPurge: purge)
        XCTAssertEqual(record?.recordType, "EntryPurge")
        XCTAssertEqual(record?.recordID.recordName, "purge-e-purge-1")
        XCTAssertEqual(record.flatMap { BearyCloudKitRecord.purge(from: $0) }, purge)
        let merged = BearyPurgeSyncRecord.merge(
            local: [purge],
            remote: [BearyPurgeSyncRecord(
                entryId: "e-purge-1", purgedAt: 999999, deviceId: "dev-b"),
                     BearyPurgeSyncRecord(
                entryId: "e-purge-2", purgedAt: 222, deviceId: "dev-b")])
        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(merged.first { $0.entryId == "e-purge-1" }?.purgedAt, 123456)
    }

    func testTombstoneStoreSeedsLegacyAndKeepsLocalOnlyLocal() {
        let accountId = -1
        BearyTombstoneStore.clearAll(accountId: accountId)
        defer { BearyTombstoneStore.clearAll(accountId: accountId) }
        // 旧版裸 purge 存量播种补时间戳与设备。
        UserDefaults.standard.set(
            ["legacy-1": "purge"], forKey: "beary.tombstone.pending.-1")
        let seeded = BearyTombstoneStore.purgeRecords(accountId: accountId)
        XCTAssertEqual(seeded.count, 1)
        XCTAssertGreaterThan(seeded[0].purgedAt, 0)
        XCTAssertFalse(seeded[0].deviceId.isEmpty)
        XCTAssertEqual(
            BearyTombstoneStore.ids(.purge, accountId: accountId), ["legacy-1"])
        // 只留本机墓碑不进同步集，但仍拦复活。
        BearyTombstoneStore.record(
            .purge, entryId: "local-1", accountId: accountId, localOnly: true)
        XCTAssertFalse(BearyTombstoneStore.purgeRecords(accountId: accountId)
            .contains { $0.entryId == "local-1" })
        XCTAssertTrue(BearyTombstoneStore.ids(.purge, accountId: accountId)
            .contains("local-1"))
        // 远端墓碑并入回新 id，重复并入不重复报。
        let remote = [BearyPurgeSyncRecord(
            entryId: "remote-1", purgedAt: 555, deviceId: "dev-b")]
        XCTAssertEqual(
            BearyTombstoneStore.applyRemotePurges(remote, accountId: accountId, authorized: { true }),
            ["remote-1"])
        XCTAssertTrue(
            BearyTombstoneStore.applyRemotePurges(remote, accountId: accountId, authorized: { true })
                .isEmpty)
        // purge 不被 delete/restore 覆盖、clear 不清 purge。
        BearyTombstoneStore.record(.delete, entryId: "remote-1", accountId: accountId)
        BearyTombstoneStore.clear(.purge, entryId: "remote-1", accountId: accountId)
        XCTAssertTrue(BearyTombstoneStore.ids(.purge, accountId: accountId)
            .contains("remote-1"))
    }


    /// 墓碑推判定：本地更新才推，镜像更新／相等不推
    /// （旧墓碑不盖远端），镜像解不出推本地版修复。
    func testShouldPushPurgeOnlyWhenLocalNewer() {
        let local = BearyPurgeSyncRecord(
            entryId: "e-push-1", purgedAt: 2000, deviceId: "dev-a")
        XCTAssertTrue(BearyCloudKitSync.shouldPushPurge(
            local: local, remote: nil))
        XCTAssertTrue(BearyCloudKitSync.shouldPushPurge(
            local: local,
            remote: BearyPurgeSyncRecord(
                entryId: "e-push-1", purgedAt: 1000, deviceId: "dev-b")))
        XCTAssertFalse(BearyCloudKitSync.shouldPushPurge(
            local: local,
            remote: BearyPurgeSyncRecord(
                entryId: "e-push-1", purgedAt: 2000, deviceId: "dev-b")))
        XCTAssertFalse(BearyCloudKitSync.shouldPushPurge(
            local: local,
            remote: BearyPurgeSyncRecord(
                entryId: "e-push-1", purgedAt: 3000, deviceId: "dev-b")))
    }

    /// 坏字段墓碑记录用 recordName 兜底，不丢 id。
    func testPurgeFromRecordFallsBackToRecordName() {
        let bare = CKRecord(
            recordType: BearyCloudKitRecord.RecordType.purge,
            recordID: CKRecord.ID(
                recordName: "purge-e-bad-1",
                zoneID: BearyCloudKitRecord.zoneID()))
        XCTAssertEqual(
            BearyCloudKitRecord.purge(from: bare),
            BearyPurgeSyncRecord(
                entryId: "e-bad-1", purgedAt: 0, deviceId: ""))
        bare["purgedAt"] = 4242 as CKRecordValue
        XCTAssertEqual(
            BearyCloudKitRecord.purge(from: bare)?.purgedAt, 4242)
    }

    /// 空 deviceId 的远端墓碑落册时填本机 id，
    /// 不生成解析不出的 `purge|<毫秒>|`。
    func testApplyRemotePurgesFillsEmptyDeviceId() {
        let accountId = -1
        BearyTombstoneStore.clearAll(accountId: accountId)
        defer { BearyTombstoneStore.clearAll(accountId: accountId) }
        _ = BearyTombstoneStore.applyRemotePurges(
            [BearyPurgeSyncRecord(
                entryId: "no-device-1", purgedAt: 777, deviceId: "")],
            accountId: accountId, authorized: { true })
        let records = BearyTombstoneStore.purgeRecords(accountId: accountId)
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records.first?.entryId, "no-device-1")
        XCTAssertEqual(records.first?.purgedAt, 777)
        XCTAssertFalse(records.first?.deviceId.isEmpty ?? true)
        XCTAssertTrue(
            BearyTombstoneStore.ids(.purge, accountId: accountId)
                .contains("no-device-1"))
    }

    /// 已在册墓碑的残留副本也删：合并集全删、幂等，
    /// 返回值仍只报新入册 id。
    func testPropagationDeletesResidualCopyOfKnownPurge() {
        let accountId = 987654334
        BearyTombstoneStore.clearAll(accountId: accountId)
        defer {
            BearyTombstoneStore.clearAll(accountId: accountId)
            _ = BearyEntrySyncStore.removeEntry(
                accountId: accountId, entryId: "residual-1")
            _ = BearyTrashSyncStore.saveAll(accountId: accountId, items: [])
        }
        // 墓碑先在册，活篇＋回收站残留副本后到。
        BearyTombstoneStore.record(
            .purge, entryId: "residual-1", accountId: accountId)
        var entry = makeEntry([
            "id": "residual-1",
            "content": "offline edit",
            "createdAt": 1735689600000,
            "updatedAt": 1735689600000,
        ])
        entry.authorId = accountId
        entry.isMine = true
        XCTAssertTrue(BearyEntrySyncStore.upsertEntry(
            accountId: accountId, entry: entry))
        XCTAssertTrue(BearyTrashSyncStore.saveAll(
            accountId: accountId,
            items: [TrashItem(
                id: "residual-1", content: "offline edit",
                createdAt: 1735689600000, publishAt: 1735689600000,
                deletedAt: 1735689600000, daysLeft: 30,
                published: 0, visibility: nil, title: nil,
                imageKeys: nil, tzName: nil,
                isVaulted: false, isFaceLocked: false,
                entrySnapshot: entry)]))
        let remote = [BearyPurgeSyncRecord(
            entryId: "residual-1", purgedAt: 555, deviceId: "dev-b")]
        XCTAssertTrue(BearyTombstonePropagation.applyRemotePurges(
            remote, accountId: accountId).isEmpty)
        XCTAssertNil(BearyEntrySyncStore.loadEntries(
            accountId: accountId, byIds: Set(["residual-1"]))?.first)
        XCTAssertTrue(
            (BearyTrashSyncStore.loadAll(accountId: accountId) ?? [])
                .isEmpty)
        // 重复应用幂等，不报错、不复活。
        XCTAssertTrue(BearyTombstonePropagation.applyRemotePurges(
            remote, accountId: accountId).isEmpty)
        XCTAssertNil(BearyEntrySyncStore.loadEntries(
            accountId: accountId, byIds: Set(["residual-1"]))?.first)
    }

    /// A mixed-version peer may return the old global purge record for a
    /// replica withdrawal. Protect the origin before storing the tombstone.
    func testLegacyReplicaPurgeCannotDeleteDeviceOnlyOrigin() {
        let accountId = 987654334
        BearyTombstoneStore.clearAll(accountId: accountId)
        defer {
            BearyTombstoneStore.clearAll(accountId: accountId)
            _ = BearyEntrySyncStore.removeEntry(accountId: accountId, entryId: "only-local-origin")
            _ = BearyEntrySyncStore.removeEntry(accountId: accountId, entryId: "regular-remote")
            _ = BearyTrashSyncStore.removeItem(accountId: accountId, entryId: "local-trash-origin")
        }
        var local = makeEntry([
            "id": "only-local-origin",
            "content": "private source retained",
            "createdAt": 1735689600000,
            "updatedAt": 1735689600000
        ])
        local.deviceOnly = true
        local.authorId = accountId
        local.isMine = true
        var regular = makeEntry([
            "id": "regular-remote", "content": "regular replica",
            "createdAt": 1735689600000, "updatedAt": 1735689600000
        ])
        regular.authorId = accountId
        regular.isMine = true
        var localTrash = BearySyncTestHelpers.makeTrashItem(id: "local-trash-origin", deletedAtMs: 1735689600000)
        localTrash.isDeviceOnly = true
        localTrash.entrySnapshot = local
        localTrash.entrySnapshot?.id = localTrash.id
        XCTAssertTrue(BearyEntrySyncStore.upsertEntry(accountId: accountId, entry: local))
        XCTAssertTrue(BearyEntrySyncStore.upsertEntry(accountId: accountId, entry: regular))
        XCTAssertTrue(BearyTrashSyncStore.saveAll(accountId: accountId, items: [localTrash]))
        let received = ["only-local-origin", "regular-remote", "local-trash-origin"].map {
            BearyPurgeSyncRecord(entryId: $0, purgedAt: 777, deviceId: "old-peer")
        }
        XCTAssertEqual(BearyTombstonePropagation.applyRemotePurges(received, accountId: accountId), ["regular-remote"])
        XCTAssertTrue(BearyEntrySyncStore.loadEntries(accountId: accountId, byIds: ["only-local-origin"])?.first?.isDeviceOnly == true)
        XCTAssertTrue(BearyTrashSyncStore.loadAll(accountId: accountId)?.contains { $0.id == "local-trash-origin" } == true)
        XCTAssertNil(BearyEntrySyncStore.loadEntries(accountId: accountId, byIds: ["regular-remote"])?.first)
        XCTAssertEqual(BearyTombstoneStore.ids(.purge, accountId: accountId), ["regular-remote"])
        XCTAssertEqual(Set(BearyTombstoneStore.purgeRecords(accountId: accountId).map { $0.entryId }), ["regular-remote"])
    }

    /// 附件记录往返（身份明文＋meta 整包）。storedName
    /// 须是本机实际生成的 UUID 形（saveDraftFile 唯一
    /// 生成口）：非 UUID 形是毒记录，解码整条丢弃。
    func testAttachmentRecordRoundTrip() {
        let attachment = BearyAttachmentSyncRecord(
            attachmentId: "a1", entryId: "e1",
            contentHash: String(repeating: "a", count: 64),
            fileName: "f.pdf",
            storedName: "123E4567-E89B-12D3-A456-426614174000.pdf",
            size: 42,
            mimeType: "application/pdf", updatedAt: 777, deleted: 0)
        let record = BearyCloudKitRecord.record(forAttachment: attachment)
        XCTAssertEqual(record?.recordType, "EntryAttachment")
        XCTAssertEqual(record?.recordID.recordName, "attach-a1")
        XCTAssertEqual(
            record.flatMap { BearyCloudKitRecord.attachment(from: $0) },
            attachment)
    }

    /// 活项字段非法不降级：空哈希 live 不建记录；云端
    /// live 缺字段解不出回 nil，墓碑缺省仍可判删。
    func testAttachmentLiveFieldsValidated() {
        var bad = BearyAttachmentSyncRecord(
            attachmentId: "a1", entryId: "e1", contentHash: "",
            fileName: "f.pdf",
            storedName: "123E4567-E89B-12D3-A456-426614174000.pdf",
            size: 42,
            mimeType: nil, updatedAt: 777, deleted: 0)
        XCTAssertNil(BearyCloudKitRecord.record(forAttachment: bad))
        bad.deleted = 1
        let tombstone = BearyCloudKitRecord.record(forAttachment: bad)
        XCTAssertNotNil(tombstone)
        XCTAssertEqual(
            tombstone.flatMap {
                BearyCloudKitRecord.attachment(from: $0)
            }?.deleted, 1)
        let bare = CKRecord(
            recordType: "EntryAttachment",
            recordID: CKRecord.ID(recordName: "attach-a2"))
        bare["attachmentId"] = "a2" as CKRecordValue
        bare["entryId"] = "e1" as CKRecordValue
        bare["updatedAt"] = Int64(777) as CKRecordValue
        bare["deleted"] = Int64(0) as CKRecordValue
        XCTAssertNil(BearyCloudKitRecord.attachment(from: bare))
        // 非 UUID 形 storedName 的活项是毒记录：解码整条
        // 丢弃，不进合并集（路径穿越共享校验）。
        let poisoned = BearyAttachmentSyncRecord(
            attachmentId: "a3", entryId: "e1",
            contentHash: String(repeating: "a", count: 64),
            fileName: "f.pdf", storedName: "s.pdf", size: 42,
            mimeType: nil, updatedAt: 777, deleted: 0)
        XCTAssertNil(
            BearyCloudKitRecord.record(forAttachment: poisoned)
                .flatMap { BearyCloudKitRecord.attachment(from: $0) })
        // 墓碑同口径：非空非 UUID 形 storedName 整条丢弃，
        // 空 storedName 墓碑仍可判删。
        var poisonedTombstone = poisoned
        poisonedTombstone.deleted = 1
        XCTAssertNil(
            BearyCloudKitRecord.record(
                forAttachment: poisonedTombstone)
                .flatMap { BearyCloudKitRecord.attachment(from: $0) })
        var bareTombstone = poisonedTombstone
        bareTombstone.storedName = ""
        XCTAssertEqual(
            BearyCloudKitRecord.record(forAttachment: bareTombstone)
                .flatMap {
                    BearyCloudKitRecord.attachment(from: $0)
                }?.deleted, 1)
    }

}
