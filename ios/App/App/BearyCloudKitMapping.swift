import CloudKit
import Foundation

// ===== iCloud 同步：CKRecord <-> 本地模型纯翻译（transport 准备）=====
//
// 只做翻译，不调任何 CloudKit 网络接口、不接 CKSyncEngine（那是 P1 的
// BearyCloudKitSync 的活）。所有函数都是纯函数，可单测；合并逻辑复用现行
// 的 mergeDayPage / mergedDraft / Book.merge / SettingsMerge.plan，
// 本文件只负责“本地模型 <-> CKRecord”这一层。
//
// Zone：一个自定义 zone `BearySync`（私有数据库内），所有记录类型都进它。
// recordName 确定性命名（幂等 upsert，重发同一条＝覆盖，不产生重复；
// 与服务端 clientReq 去重同款思路）：
//   日记 entry-<entryId>、草稿 draft-<draftId>、日记本 book-<bookId>、
//   归属 assign-<entryId>、设置 setting-<key>。
//
// 字段口径按设计稿 §4（DESIGN.md），以下三处与设计稿不同，原因写在原地：
//   1. 日记带 archived / archivedAt（#3103 已合入，Entry 已有字段；
//      日记上锁 faceLocked / faceLockedAt（2026-12-11）：照 archived 同款走。
//      暗格照常上云，见 BearyCloudKitSync）。
//   2. 日记不带 clientReq：本地 Entry 模型本身没有 clientReq 字段（它是
//      发布时现生成的去重键）；iCloud 去重靠确定性 recordName，不靠它。
//   3. 日记多带 tzName：设计稿 §4.1 的字段表漏了它，但日记按 tzName 分天
//      （BearyBeijingDay.dayKey(ofMs:tzName:)），不同步它，另一台设备上
//      的篇会分到错日子。
// 图片只翻元数据（keys＋dims JSON）：CKAsset 挂接随 P1 的媒体管线来；
// 视频原图 1.0 不同步（设计稿 §4.3），记录里只留压缩版的 key 与时长，
// 另带 originalPending=1 标记（Entry 没有这个字段，只供别的设备识别）。
// 回收站与详情评论不在本轮：回收站随 P2，评论 v1 不同步（设计稿 §4.8）。
//
// 草稿／日记本复用现行服务端记录形态（BearyDraftSyncRecord／
// BearyBookSyncRecord／BearyBookAssignmentRecord）作中间层：
// 本地模型 -> 服务端记录（现成函数）-> CKRecord；反向亦然。合并函数
// （mergedDraft／Book.merge）不用改，P1 的引擎直接复用。

enum BearyCloudKitRecord {

    /// 自定义同步 zone 名（私有数据库内，所有记录类型共用一个 zone）。
    static let zoneName = "BearySync"

    /// 本轮用的记录类型名。
    enum RecordType {
        static let entry = "DiaryEntry"
        static let draft = "Draft"
        static let book = "DiaryBook"
        static let assignment = "BookAssignment"
        static let setting = "Setting"
        static let bookmark = "Bookmark"
        static let trash = "TrashEntry"
        static let profileAssets = "ProfileAssets"
    }

    /// 同步 zone ID（当前 iCloud 账号的私有数据库）。
    static func zoneID() -> CKRecordZone.ID {
        CKRecordZone.ID(zoneName: zoneName, ownerName: CKCurrentUserDefaultName)
    }

    /// 确定性 recordName：日记／草稿／日记本／归属／设置各一种前缀。
    static func entryRecordName(entryId: String) -> String { "entry-\(entryId)" }
    static func draftRecordName(draftId: String) -> String { "draft-\(draftId)" }
    static func bookRecordName(bookId: String) -> String { "book-\(bookId)" }
    static func assignmentRecordName(entryId: String) -> String { "assign-\(entryId)" }
    static func settingRecordName(key: String) -> String { "setting-\(key)" }
    static func bookmarkRecordName(entryId: String) -> String { "bookmark-\(entryId)" }
    static func trashRecordName(entryId: String) -> String { "trash-\(entryId)" }
    /// profile-assets 全集一条记录（单例，确定性名）：payload 存整集
    /// JSON，头像字节挂 CKAsset（字段 avatarAsset，引擎侧挂接）。
    static let profileAssetsRecordName = "profile-assets"

    // MARK: - 日记 Entry

    /// Entry -> CKRecord。id 或 createdAt 缺失时返回 nil（没有身份的篇不同步）。
    /// content 缺失时按 "" 存（正文恒有值，空篇也是 ""）；空标签／空图不占字段，
    /// 解回时与 nil 同义（调用方一律按 tags ?? [] 读）。
    static func record(for entry: Entry, zoneID: CKRecordZone.ID = zoneID()) -> CKRecord? {
        guard let entryId = entry.id, !entryId.isEmpty,
              entry.createdAt != nil else { return nil }
        let record = CKRecord(
            recordType: RecordType.entry,
            recordID: CKRecord.ID(recordName: entryRecordName(entryId: entryId), zoneID: zoneID))
        writeEntryFields(entry, into: record)
        return record
    }

    /// 已有记录就地更新（引擎 updateEntry／推阶段用）：从镜像记录出发（带
    /// server change token），按新 Entry 重写全部字段；新 Entry 没有的可选
    /// 字段清掉，旧 asset 字段（image<i>/live<i>/video0/poster0）先全清、
    /// 再由引擎挂新的——否则图片变少时旧 asset 残留。
    /// entry 无 id／createdAt 时不动原记录（调用方不应走到这里）。
    static func update(_ record: CKRecord, with entry: Entry) {
        guard record.recordType == RecordType.entry,
              let entryId = entry.id, !entryId.isEmpty,
              entry.createdAt != nil else { return }
        for key in ["title", "tags", "weather", "temperatureC",
                    "locationName", "locationDistrict", "locationLatitude", "locationLongitude",
                    "locationCountry", "locationRegion", "locationCity", "locationStreet",
                    "quoteId", "tzName", "images", "imageDims", "liveVideos",
                    "videoKey", "videoPosterHash", "videoDuration",
                    "voiceKey", "voiceDuration", "voiceFileExtension",
                    "archived", "archivedAt", "faceLocked", "faceLockedAt", "originalPending"] {
            record[key] = nil
        }
        for index in 0..<12 {
            record["image\(index)"] = nil
            record["live\(index)"] = nil
        }
        record["video0"] = nil
        record["poster0"] = nil
        record["voice0"] = nil
        writeEntryFields(entry, into: record)
    }

    /// Entry 各字段写进记录（record(for:) 与 update(_:with:) 共用）。
    /// 必填字段（entryId／createdAt／updatedAt／content）恒写；可选字段有值
    /// 才写；暗格标记（archived／archivedAt）、上锁标记（faceLocked／
    /// faceLockedAt）与原图待补标记（originalPending）随 Entry 走。
    private static func writeEntryFields(_ entry: Entry, into record: CKRecord) {
        guard let entryId = entry.id, !entryId.isEmpty,
              let createdAt = entry.createdAt else { return }
        record["entryId"] = entryId as CKRecordValue
        record["createdAt"] = Int64(createdAt) as CKRecordValue
        // 冲突裁决只认 updatedAt（毫秒）；未编辑过时取 createdAt。
        record["updatedAt"] = Int64(entry.updatedAt ?? createdAt) as CKRecordValue
        record["content"] = (entry.content ?? "") as CKRecordValue
        if let title = entry.title { record["title"] = title as CKRecordValue }
        if let tags = entry.tags, !tags.isEmpty { record["tags"] = tags as CKRecordValue }
        if let weather = entry.weather { record["weather"] = weather as CKRecordValue }
        if let temperatureC = entry.temperatureC { record["temperatureC"] = Int64(temperatureC) as CKRecordValue }
        if let locationName = entry.locationName { record["locationName"] = locationName as CKRecordValue }
        if let locationDistrict = entry.locationDistrict { record["locationDistrict"] = locationDistrict as CKRecordValue }
        if let locationLatitude = entry.locationLatitude { record["locationLatitude"] = locationLatitude as CKRecordValue }
        if let locationLongitude = entry.locationLongitude { record["locationLongitude"] = locationLongitude as CKRecordValue }
        if let locationCountry = entry.locationCountry { record["locationCountry"] = locationCountry as CKRecordValue }
        if let locationRegion = entry.locationRegion { record["locationRegion"] = locationRegion as CKRecordValue }
        if let locationCity = entry.locationCity { record["locationCity"] = locationCity as CKRecordValue }
        if let locationStreet = entry.locationStreet { record["locationStreet"] = locationStreet as CKRecordValue }
        if let quoteId = entry.quoteId { record["quoteId"] = quoteId as CKRecordValue }
        if let tzName = entry.tzName { record["tzName"] = tzName as CKRecordValue }
        // 图片只存 keys（元数据）：CKAsset 挂接随 P1 的媒体管线来。
        if let images = entry.images, !images.isEmpty { record["images"] = images as CKRecordValue }
        if let imgDims = entry.imgDims, !imgDims.isEmpty, let json = jsonString(for: imgDims) {
            record["imageDims"] = json as CKRecordValue
        }
        if let liveVideos = entry.liveVideos, !liveVideos.isEmpty, let json = jsonString(for: liveVideos) {
            record["liveVideos"] = json as CKRecordValue
        }
        if let videoKey = entry.videoKey { record["videoKey"] = videoKey as CKRecordValue }
        // videoPosterHash 存海报 key：内容寻址下 key 即字节 SHA-256（见
        // BearyCloudKitSync），真哈希与 key 是同一个值，不再另存。
        if let videoPosterKey = entry.videoPosterKey { record["videoPosterHash"] = videoPosterKey as CKRecordValue }
        if let videoDuration = entry.videoDuration { record["videoDuration"] = Int64(videoDuration) as CKRecordValue }
        if let voiceKey = entry.voiceKey { record["voiceKey"] = voiceKey as CKRecordValue }
        if let voiceDuration = entry.voiceDuration { record["voiceDuration"] = Int64(voiceDuration) as CKRecordValue }
        if let voiceFileExtension = entry.voiceFileExtension { record["voiceFileExtension"] = voiceFileExtension as CKRecordValue }
        // 暗格标记：archived=1 的篇照常同步（Li 2026-12-09 20:55 定）。
        if let archived = entry.archived, archived != 0 { record["archived"] = Int64(1) as CKRecordValue }
        if let archivedAt = entry.archivedAt { record["archivedAt"] = Int64(archivedAt) as CKRecordValue }
        // 上锁标记：照 archived 同款随 Entry 走（Li 2026-12-11 定：锁了换设备也锁）。
        if let faceLocked = entry.faceLocked, faceLocked != 0 { record["faceLocked"] = Int64(1) as CKRecordValue }
        if let faceLockedAt = entry.faceLockedAt { record["faceLockedAt"] = Int64(faceLockedAt) as CKRecordValue }
        // 原图视频 1.0 不同步：videoKey 在即原图待补；Entry 没有这个字段，
        // entry(from:) 不读它，标记只供别的设备识别。
        if entry.videoKey != nil { record["originalPending"] = Int64(1) as CKRecordValue }
    }

    /// CKRecord -> Entry。类型不对、entryId 缺失、createdAt 缺失时返回 nil。
    /// 只翻本文件写出的字段：作者／点赞／可见性等服务端旧字段不同步。
    static func entry(from record: CKRecord) -> Entry? {
        guard record.recordType == RecordType.entry,
              let entryId = string(record, "entryId"), !entryId.isEmpty,
              let rawCreatedAt = int64(record, "createdAt") else { return nil }
        // 存量修复：旧版发布误把可见性旗标 published（0／1）当
        // 毫秒时间写进 createdAt，篇沉到 1970 年看不见。字段
        // 不像毫秒时间戳时改用记录在云上的创建时间回正。
        let createdAt: Int64
        if rawCreatedAt > 1_000_000_000_000 {
            createdAt = rawCreatedAt
        } else if let recordCreated = record.creationDate {
            createdAt = Int64(recordCreated.timeIntervalSince1970 * 1000)
        } else {
            createdAt = rawCreatedAt
        }
        var dict: [String: Any] = ["id": entryId, "createdAt": createdAt]
        if let content = string(record, "content") { dict["content"] = content }
        if let title = string(record, "title") { dict["title"] = title }
        if let tags = stringArray(record, "tags") { dict["tags"] = tags }
        if let weather = string(record, "weather") { dict["weather"] = weather }
        if let temperatureC = int64(record, "temperatureC") { dict["temperatureC"] = temperatureC }
        if let locationName = string(record, "locationName") { dict["locationName"] = locationName }
        if let locationDistrict = string(record, "locationDistrict") { dict["locationDistrict"] = locationDistrict }
        if let locationLatitude = double(record, "locationLatitude") { dict["locationLatitude"] = locationLatitude }
        if let locationLongitude = double(record, "locationLongitude") { dict["locationLongitude"] = locationLongitude }
        if let locationCountry = string(record, "locationCountry") { dict["locationCountry"] = locationCountry }
        if let locationRegion = string(record, "locationRegion") { dict["locationRegion"] = locationRegion }
        if let locationCity = string(record, "locationCity") { dict["locationCity"] = locationCity }
        if let locationStreet = string(record, "locationStreet") { dict["locationStreet"] = locationStreet }
        if let quoteId = string(record, "quoteId") { dict["quoteId"] = quoteId }
        if let tzName = string(record, "tzName") { dict["tzName"] = tzName }
        if let updatedAt = int64(record, "updatedAt") {
            dict["updatedAt"] = updatedAt > 1_000_000_000_000 ? updatedAt : createdAt
        }
        if let images = stringArray(record, "images") { dict["images"] = images }
        if let imageDimsJSON = string(record, "imageDims"),
           let imgDims = decodeJSONDictionary(imageDimsJSON, as: [String: [Int]].self) {
            dict["imgDims"] = imgDims
        }
        if let liveVideosJSON = string(record, "liveVideos"),
           let liveVideos = decodeJSONDictionary(liveVideosJSON, as: [String: String].self) {
            dict["liveVideos"] = liveVideos
        }
        if let videoKey = string(record, "videoKey") { dict["videoKey"] = videoKey }
        if let videoPosterHash = string(record, "videoPosterHash") { dict["videoPosterKey"] = videoPosterHash }
        if let videoDuration = int64(record, "videoDuration") { dict["videoDuration"] = videoDuration }
        if let voiceKey = string(record, "voiceKey") { dict["voiceKey"] = voiceKey }
        if let voiceDuration = int64(record, "voiceDuration") { dict["voiceDuration"] = voiceDuration }
        if let voiceFileExtension = string(record, "voiceFileExtension") { dict["voiceFileExtension"] = voiceFileExtension }
        if let archived = int64(record, "archived") { dict["archived"] = archived }
        if let archivedAt = int64(record, "archivedAt") { dict["archivedAt"] = archivedAt }
        if let faceLocked = int64(record, "faceLocked") { dict["faceLocked"] = faceLocked }
        if let faceLockedAt = int64(record, "faceLockedAt") { dict["faceLockedAt"] = faceLockedAt }
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let entry = try? JSONDecoder().decode(Entry.self, from: data) else { return nil }
        return entry
    }

    // MARK: - 草稿 Draft

    /// 草稿 -> CKRecord。payload 编不出来时返回 nil。
    /// 字段与 BearyDraftSyncRecord 一一对应（deleted 恒 0；删草稿走墓碑记录，P2）。
    static func record(forDraft draft: BearyDraft, zoneID: CKRecordZone.ID = zoneID()) -> CKRecord? {
        guard let payload = BearyDraftSync.payloadJSON(for: draft) else { return nil }
        let record = CKRecord(
            recordType: RecordType.draft,
            recordID: CKRecord.ID(recordName: draftRecordName(draftId: draft.draftId), zoneID: zoneID))
        record["draftId"] = draft.draftId as CKRecordValue
        if let title = draft.title { record["title"] = title as CKRecordValue }
        record["content"] = draft.content as CKRecordValue
        record["payload"] = payload as CKRecordValue
        record["updatedAt"] = BearyDraftSync.updatedAtMs(of: draft) as CKRecordValue
        record["deleted"] = 0 as CKRecordValue
        return record
    }

    /// CKRecord -> 草稿（经 BearyDraftSyncRecord 中间层，复用现成转换）。
    static func draft(from record: CKRecord) -> BearyDraft? {
        guard record.recordType == RecordType.draft,
              let draftId = string(record, "draftId"),
              let content = string(record, "content"),
              let payload = string(record, "payload"),
              let updatedAt = int64(record, "updatedAt") else { return nil }
        let syncRecord = BearyDraftSyncRecord(
            draftId: draftId,
            title: string(record, "title"),
            content: content,
            payload: payload,
            updatedAt: updatedAt,
            deleted: int64(record, "deleted").map(Int.init) ?? 0)
        return BearyDraftSync.draft(from: syncRecord)
    }

    // MARK: - 日记本 DiaryBook

    /// 日记本 -> CKRecord（deleted 恒 0；删本走墓碑记录，P2）。
    static func record(for book: BearyDiaryBook, zoneID: CKRecordZone.ID = zoneID()) -> CKRecord {
        let record = CKRecord(
            recordType: RecordType.book,
            recordID: CKRecord.ID(recordName: bookRecordName(bookId: book.id), zoneID: zoneID))
        record["bookId"] = book.id as CKRecordValue
        record["name"] = book.name as CKRecordValue
        record["coverTheme"] = book.coverTheme as CKRecordValue
        // 封面字体 id；未选过不占字段，解回 nil 与未选同义。
        // 注意：生产 CloudKit schema 须先在 Dashboard 部署 coverFont
        // 字段，否则带此字段的保存会被生产环境拒（见 PR 说明）。
        if let coverFont = book.coverFont { record["coverFont"] = coverFont as CKRecordValue }
        record["sortOrder"] = book.sortOrder as CKRecordValue
        record["updatedAt"] = BearyBookSync.updatedAtMs(of: book) as CKRecordValue
        record["deleted"] = 0 as CKRecordValue
        return record
    }

    /// CKRecord -> 日记本（经 BearyBookSyncRecord 中间层，复用现成转换）。
    static func book(from record: CKRecord) -> BearyDiaryBook? {
        guard record.recordType == RecordType.book,
              let bookId = string(record, "bookId"),
              let name = string(record, "name"),
              let coverTheme = string(record, "coverTheme"),
              let sortOrder = int64(record, "sortOrder"),
              let updatedAt = int64(record, "updatedAt") else { return nil }
        let syncRecord = BearyBookSyncRecord(
            bookId: bookId,
            name: name,
            coverTheme: coverTheme,
            coverFont: string(record, "coverFont"),
            sortOrder: Int(sortOrder),
            updatedAt: updatedAt,
            deleted: int64(record, "deleted").map(Int.init) ?? 0)
        return BearyBookSync.book(from: syncRecord)
    }

    // MARK: - 归属 BookAssignment

    /// 归属改动 -> CKRecord。bookId 为 nil = 解绑：字段省略、deleted 记 1（墓碑）。
    static func record(forAssignment change: BearyBookAssignmentChange, zoneID: CKRecordZone.ID = zoneID()) -> CKRecord {
        let record = CKRecord(
            recordType: RecordType.assignment,
            recordID: CKRecord.ID(recordName: assignmentRecordName(entryId: change.entryId), zoneID: zoneID))
        record["entryId"] = change.entryId as CKRecordValue
        if let bookId = change.bookId { record["bookId"] = bookId as CKRecordValue }
        record["updatedAt"] = change.updatedAt as CKRecordValue
        record["deleted"] = (change.bookId == nil ? 1 : 0) as CKRecordValue
        return record
    }

    /// CKRecord -> 归属改动。deleted 非 0 即解绑（bookId 按 nil 解）。
    static func assignmentChange(from record: CKRecord) -> BearyBookAssignmentChange? {
        guard record.recordType == RecordType.assignment,
              let entryId = string(record, "entryId"),
              let updatedAt = int64(record, "updatedAt") else { return nil }
        let deleted = int64(record, "deleted") ?? 0
        let bookId: String? = deleted != 0 ? nil : string(record, "bookId")
        return BearyBookAssignmentChange(entryId: entryId, bookId: bookId, updatedAt: updatedAt)
    }

    // MARK: - 设置 Setting

    /// 设置项 -> CKRecord（key/value/updatedAtMs 三字段，与服务端同口径）。
    static func record(for setting: BearySettingsSyncEntry, zoneID: CKRecordZone.ID = zoneID()) -> CKRecord {
        let record = CKRecord(
            recordType: RecordType.setting,
            recordID: CKRecord.ID(recordName: settingRecordName(key: setting.key), zoneID: zoneID))
        record["key"] = setting.key as CKRecordValue
        record["value"] = setting.value as CKRecordValue
        record["updatedAtMs"] = setting.updatedAtMs as CKRecordValue
        return record
    }

    /// 已有记录就地更新（引擎推阶段用）：带 server change token；
    /// 字段全量重写，调用方只在本地更新时调。
    static func update(_ record: CKRecord, with setting: BearySettingsSyncEntry) {
        guard record.recordType == RecordType.setting else { return }
        record["key"] = setting.key as CKRecordValue
        record["value"] = setting.value as CKRecordValue
        record["updatedAtMs"] = setting.updatedAtMs as CKRecordValue
    }

    /// CKRecord -> 设置项。
    static func setting(from record: CKRecord) -> BearySettingsSyncEntry? {
        guard record.recordType == RecordType.setting,
              let key = string(record, "key"),
              let value = string(record, "value"),
              let updatedAtMs = int64(record, "updatedAtMs") else { return nil }
        return BearySettingsSyncEntry(key: key, value: value, updatedAtMs: updatedAtMs)
    }

    // MARK: - 收藏 Bookmark

    /// 收藏记录 -> CKRecord。entryId 为空时返回 nil（没有身份的收藏不同步）。
    static func record(forBookmark bookmark: BearyBookmarkSyncRecord, zoneID: CKRecordZone.ID = zoneID()) -> CKRecord? {
        guard !bookmark.entryId.isEmpty else { return nil }
        let record = CKRecord(
            recordType: RecordType.bookmark,
            recordID: CKRecord.ID(recordName: bookmarkRecordName(entryId: bookmark.entryId), zoneID: zoneID))
        record["entryId"] = bookmark.entryId as CKRecordValue
        record["bookmarkedAt"] = bookmark.bookmarkedAt as CKRecordValue
        record["deleted"] = Int64(bookmark.deleted) as CKRecordValue
        return record
    }

    /// 已有记录就地更新（引擎推阶段用）：带 server change token；
    /// 字段全量重写，调用方只在本地更新时调。
    static func update(_ record: CKRecord, with bookmark: BearyBookmarkSyncRecord) {
        guard record.recordType == RecordType.bookmark,
              !bookmark.entryId.isEmpty else { return }
        record["entryId"] = bookmark.entryId as CKRecordValue
        record["bookmarkedAt"] = bookmark.bookmarkedAt as CKRecordValue
        record["deleted"] = Int64(bookmark.deleted) as CKRecordValue
    }

    /// CKRecord -> 收藏记录。类型不对、entryId 缺失、bookmarkedAt 缺失时
    /// 返回 nil；deleted 缺省 0（已收藏）。
    static func bookmark(from record: CKRecord) -> BearyBookmarkSyncRecord? {
        guard record.recordType == RecordType.bookmark,
              let entryId = string(record, "entryId"), !entryId.isEmpty,
              let bookmarkedAt = int64(record, "bookmarkedAt") else { return nil }
        let deleted = int64(record, "deleted").map(Int.init) ?? 0
        return BearyBookmarkSyncRecord(entryId: entryId, bookmarkedAt: bookmarkedAt, deleted: deleted)
    }

    // MARK: - 回收站 TrashEntry（本地化批3 D）

    /// 回收站条目 -> CKRecord：整条 TrashItem 编 JSON 进 payload
    /// （字段增减靠 TrashItem 容缺解码）；只留本机标记与完整
    /// entrySnapshot 永不进同步腿，编码前剥掉。deletedAt 单独
    /// 存一份供排序/比对。
    static func record(forTrash item: TrashItem, zoneID: CKRecordZone.ID = zoneID()) -> CKRecord? {
        guard !item.id.isEmpty, !item.isDeviceOnly else { return nil }
        var stripped = item
        stripped.entrySnapshot = nil
        stripped.isDeviceOnly = false
        guard let payload = jsonString(for: stripped) else { return nil }
        let record = CKRecord(
            recordType: RecordType.trash,
            recordID: CKRecord.ID(recordName: trashRecordName(entryId: item.id), zoneID: zoneID))
        record["entryId"] = item.id as CKRecordValue
        record["deletedAt"] = Int64(item.deletedAt ?? 0) as CKRecordValue
        record["payload"] = payload as CKRecordValue
        return record
    }

    static func update(_ record: CKRecord, withTrash item: TrashItem) {
        guard record.recordType == RecordType.trash, !item.isDeviceOnly else { return }
        var stripped = item
        stripped.entrySnapshot = nil
        stripped.isDeviceOnly = false
        guard let payload = jsonString(for: stripped) else { return }
        record["entryId"] = item.id as CKRecordValue
        record["deletedAt"] = Int64(item.deletedAt ?? 0) as CKRecordValue
        record["payload"] = payload as CKRecordValue
    }

    /// CKRecord -> 回收站条目。类型不对/payload 解不出返回 nil
    /// （调用方整轮失败，绝不把坏记录当空回收站）。
    static func trashItem(from record: CKRecord) -> TrashItem? {
        guard record.recordType == RecordType.trash,
              let payload = string(record, "payload"),
              let data = payload.data(using: .utf8) else { return nil }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard var item = try? decoder.decode(TrashItem.self, from: data),
              !item.id.isEmpty else { return nil }
        item.entrySnapshot = nil
        item.isDeviceOnly = false
        return item
    }

    // MARK: - profile-assets

    /// 全集 -> CKRecord：整集编 JSON 字符串进 payload（字段增减靠
    /// BearyProfileAssetsSet 的容缺解码，不逐字段建列）；avatarHash
    /// 单独存一份供引擎判定要不要挂 asset／拉回后落哪份字节；
    /// emojiHashes/emojiAssets、commentHashes/commentAssets 两组
    /// 平行列表（同序同长）分别载表情与评论图字节。编不出来时返回 nil。
    static func record(forProfileAssets set: BearyProfileAssetsSet, zoneID: CKRecordZone.ID = zoneID()) -> CKRecord? {
        guard let payload = jsonString(for: set) else { return nil }
        let record = CKRecord(
            recordType: RecordType.profileAssets,
            recordID: CKRecord.ID(recordName: profileAssetsRecordName, zoneID: zoneID))
        record["payload"] = payload as CKRecordValue
        if let hash = set.avatar.hash { record["avatarHash"] = hash as CKRecordValue }
        record["avatarUpdatedAt"] = set.avatar.updatedAt as CKRecordValue
        let emojiHashes = set.liveEmojis.map { $0.hash }.sorted()
        if !emojiHashes.isEmpty { record["emojiHashes"] = emojiHashes as CKRecordValue }
        if !set.liveCommentImageHashes.isEmpty {
            record["commentHashes"] = set.liveCommentImageHashes as CKRecordValue
        }
        return record
    }

    /// 已有记录就地更新（带 server change token）：payload 全量重写；
    /// 头像变墓碑／空时清 avatarHash 与旧 asset，防旧字节残留被
    /// 另一台设备当现行头像落盘。asset 挂接由引擎在更新后做。
    static func update(_ record: CKRecord, withProfileAssets set: BearyProfileAssetsSet) {
        guard record.recordType == RecordType.profileAssets,
              let payload = jsonString(for: set) else { return }
        record["payload"] = payload as CKRecordValue
        if let hash = set.avatar.hash {
            record["avatarHash"] = hash as CKRecordValue
        } else {
            record["avatarHash"] = nil
        }
        record["avatarUpdatedAt"] = set.avatar.updatedAt as CKRecordValue
        if set.avatar.hash == nil { record["avatarAsset"] = nil }
        // emoji/comment 两组哈希／asset 的对齐与保全由引擎 attach 时做
        // （本机缺字节的表情要保留镜像上已有的 asset，不在这里清）。
    }

    /// CKRecord -> 全集。类型不对、payload 缺失／解不出时返回 nil。
    static func profileAssets(from record: CKRecord) -> BearyProfileAssetsSet? {
        guard record.recordType == RecordType.profileAssets,
              let payload = string(record, "payload") else { return nil }
        return decodeJSONDictionary(payload, as: BearyProfileAssetsSet.self)
    }

    // MARK: - 取值小工具

    static func string(_ record: CKRecord, _ key: String) -> String? {
        record[key] as? String
    }

    static func int64(_ record: CKRecord, _ key: String) -> Int64? {
        (record[key] as? NSNumber)?.int64Value
    }

    static func double(_ record: CKRecord, _ key: String) -> Double? {
        (record[key] as? NSNumber)?.doubleValue
    }

    static func stringArray(_ record: CKRecord, _ key: String) -> [String]? {
        record[key] as? [String]
    }

    /// 字典字段编 JSON 字符串（plain 编码器：不用 BearyJSON 的 snake_case 策略，
    /// 图片 key 里的下划线不能被改写）。
    static func jsonString<T: Encodable>(for value: T) -> String? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func decodeJSONDictionary<T: Decodable>(_ json: String, as type: T.Type) -> T? {
        guard let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}
