import CloudKit
import CoreFoundation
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

// 旧版开启加密时敏感字段整包加密进 encPayload（Data，容器
// 格式见 BearySyncEncryption，AAD 绑 recordName）；2026-12-23
// 云端加密去掉后新写明文，旧 encPayload 只双读＋迁移。
// （及 profile-assets 的内容哈希，引擎判定挂 asset 用）；
// 新写一律明文字段；读侧双读旧 encPayload（有则解密取字段，
// 没有按明文字段读），旧密文由引擎一次性迁移重写为明文。
enum BearyCloudKitRecord {

    /// 加密载荷字段名（Data 容器）。
    static let encryptedPayloadField = "encPayload"
    // DiaryEntry.songMetadata is deployed in both environments (docs/cloudkit/SCHEMA.md).
    static let songSchemaVerified = true

    // A malformed or future payload has no comparable clock. Preserve both
    // copies until the mirror changes or a newer client can decode it.
    enum SongField {
        case absent, invalid
        case valid(BearyDiarySongSync)
    }

    static func songVersion(_ record: CKRecord) -> SongField {
        guard songSchemaVerified, record.recordType == RecordType.entry,
              !hasEncryptedPayload(record) else { return .invalid }
        guard let raw = record["songMetadata"] else { return .absent }
        guard let data = raw as? Data,
              let value = try? JSONDecoder().decode(BearyDiarySongSync.self, from: data),
              value.isValid else { return .invalid }
        return .valid(value)
    }

    /// encPayload 在位时仍可回落明文读的身份/排序字段白名单；
    /// 其余字段只认解密结果，防云端往加密记录里塞明文字段冒充。
    private static let plaintextIdentityFields: Set<String> = [
        "entryId", "draftId", "bookId", "key",
        "createdAt", "updatedAt", "updatedAtMs", "deleted", "deletedAt",
        "purgedAt", "attachmentId", "contentHash", "size",
        "templateId", "mediaHashes",
        "updatedAt",
        "avatarHash", "avatarUpdatedAt", "commentHashes", "coverHash",
    ]

    /// 字段明文写入并清 encPayload（2026-12-23 云端加密去掉，
    /// 新写一律明文；旧密文记录迁移重写时靠此把解密字段落回
    /// 明文字段）。读侧仍双读旧 encPayload，见 decryptedFields。
    private static func writeFields(_ fields: [String: Any], into record: CKRecord) {
        record[encryptedPayloadField] = nil
        for (key, value) in fields {
            // 显式转换：Any 里的 Int64/Double 动态转 CKRecordValue
            // 协议不走 NSNumber 桥接，会静默 nil 丢字段。解密回来的
            // 数字是 NSNumber，原样挂回。
            switch value {
            case let string as String:
                record[key] = string as CKRecordValue
            case let strings as [String]:
                record[key] = strings as CKRecordValue
            case let number as NSNumber:
                record[key] = number as CKRecordValue
            case let int as Int64:
                record[key] = NSNumber(value: int) as CKRecordValue
            case let double as Double:
                record[key] = NSNumber(value: double) as CKRecordValue
            default:
                record[key] = nil
            }
        }
    }

    /// 解密字段缓存：同一记录读侧逐字段取（entry 约 25 个字段），
    /// 不缓存会重复解密+读钥匙串。键含载荷哈希，记录更新自动失效。
    private static let decryptedCacheLock = NSLock()
    private static var decryptedCache: [String: [String: Any]] = [:]

    /// 记录的解密字段：无 encPayload 回 nil（旧明文记录）；
    /// 有但解不开回空字典（字段全缺失 -> 上层按坏条目处理，
    /// 不回落明文字段）。
    private static func decryptedFields(_ record: CKRecord) -> [String: Any]? {
        guard let sealed = record[encryptedPayloadField] as? Data else { return nil }
        let cacheKey = record.recordID.recordName + "|" + BearyCrypto.sha256Hex(sealed)
        if let cached = decryptedCacheLock.withLock({ decryptedCache[cacheKey] }) {
            return cached
        }
        let logicalPath = "icloud/\(record.recordID.recordName)/\(encryptedPayloadField)"
        let fields: [String: Any]
        if let json = try? BearySyncEncryption.decrypt(sealed, logicalPath: logicalPath),
           let parsed = try? JSONSerialization.jsonObject(with: json) as? [String: Any] {
            fields = parsed
        } else {
            fields = [:]
        }
        decryptedCacheLock.withLock {
            if decryptedCache.count > 512 { decryptedCache.removeAll() }
            decryptedCache[cacheKey] = fields
        }
        return fields
    }

    /// 加密载荷是否解得开（无载荷的旧明文记录恒 true）。归属
    /// 解绑的载荷只有 deleted 标记，靠此与解不开区分，防无密钥
    /// 时把绑定记录误读成解绑墓碑。
    private static func encryptedPayloadDecodable(_ record: CKRecord) -> Bool {
        guard let fields = decryptedFields(record) else { return true }
        return !fields.isEmpty
    }

    // MARK: - 旧加密启用标记与密文迁移（2026-12-23 加密去掉）

    /// 旧版云端启用标记的 Setting key（recordName `setting-__e2e__`）。
    /// 不再写入；引擎拉取后见到就删（见 reconcileLegacyEncryption
    /// AfterPull）。不在设置同步白名单内，设置腿双向都过滤。
    static let encryptionMarkerKey = "__e2e__"

    static func isEncryptionMarker(_ record: CKRecord) -> Bool {
        record.recordType == RecordType.setting
            && record.recordID.recordName == settingRecordName(key: encryptionMarkerKey)
    }

    /// 记录是否带非空加密载荷（空 Data 是旧版无密钥占位，不算
    /// 密文、也不迁移——占位从未发出，云端不应有，见到保持原样）。
    static func hasEncryptedPayload(_ record: CKRecord) -> Bool {
        guard let sealed = record[encryptedPayloadField] as? Data else { return false }
        return !sealed.isEmpty
    }

    /// 就地把旧密文记录的 encPayload 解密落回明文字段并清载荷
    /// （调用方传副本，发送失败镜像仍是密文原样、下轮重试）。
    /// 无载荷回 true（无事可做）；解不开（本机没密钥／密钥对
    /// 不上）回 false 且不改记录，等有密钥的设备迁，绝不拿
    /// 空字段覆盖云端密文。
    @discardableResult
    static func decryptRecordInPlace(_ record: CKRecord) -> Bool {
        guard hasEncryptedPayload(record) else { return true }
        guard let fields = decryptedFields(record), !fields.isEmpty else {
            return false
        }
        writeFields(fields, into: record)
        return !hasEncryptedPayload(record)
    }

    /// 字段原始值：加密记录先查解密字典，身份字段可回落明文；
    /// 明文记录直读字段。
    private static func fieldValue(_ record: CKRecord, _ key: String) -> Any? {
        if let fields = decryptedFields(record) {
            if let value = fields[key] { return value }
            guard plaintextIdentityFields.contains(key) else { return nil }
        }
        return record[key]
    }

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
        static let purge = "EntryPurge"
        static let attachment = "EntryAttachment"
        static let template = "DiaryTemplate"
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
    static func purgeRecordName(entryId: String) -> String { "purge-\(entryId)" }
    // Old mirrorKind dispatches by record name BEFORE decoding the attachment.
    // Keep library identities outside attach-; ordinary placement PDFs stay v1.
    static let shelfNamespace = "library-v1-"
    static func attachmentRecordName(attachmentId: String) -> String {
        (attachmentId.hasPrefix(BearyDiaryAttachmentStore.shelfPrefix) ? shelfNamespace : "attach-") + attachmentId
    }

    // Only a fully validated owner-bound shelf can be skipped. Malformed
    // records are not proof of foreign ownership or absence.
    static func scopedAttachment(_ record: CKRecord, account: Int) throws -> BearyAttachmentSyncRecord? {
        guard let row = attachment(from: record) else { throw URLError(.cannotDecodeContentData) }
        if acceptsLibraryRow(row, account: account) { return row }
        guard record.recordID.recordName == shelfNamespace + row.attachmentId,
              let item = BearyDiaryAttachmentStore.shelfItem(row),
              let owner = BearyDiaryAttachmentStore.shelfAccount(item, entry: row.entryId),
              owner != account else { throw URLError(.cannotDecodeContentData) }
        return nil
    }

    static func acceptsLibraryRow(_ row: BearyAttachmentSyncRecord, account: Int) -> Bool {
        guard row.attachmentId.hasPrefix(BearyDiaryAttachmentStore.shelfPrefix)
                || row.storedName.hasPrefix("stlib1.") else { return true }
        guard DiaryStamp.enabled, let item = BearyDiaryAttachmentStore.shelfItem(row) else { return false }
        return BearyDiaryAttachmentStore.shelfAccount(item, entry: row.entryId) == account
    }
    static func templateRecordName(templateId: String) -> String { "template-\(templateId)" }
    // One optional avatar-only singleton. Legacy readers ignore this name.
    static let avatarRecordName = "profile-avatar-v1"

    static func avatarOnly(from record: CKRecord) -> BearyAvatarSyncRecord? {
        let fields: Set<String> = ["payload", encryptedPayloadField, "avatarHash", "avatarAsset", "avatarUpdatedAt"]
        guard record.recordID.recordName == avatarRecordName,
              Set(record.allKeys()).isSubset(of: fields),
              let set = profileAssets(from: record), set.isAvatarOnly,
              string(record, "avatarHash") == set.avatar.hash,
              (record["avatarAsset"] as? CKAsset != nil) == (set.avatar.hash != nil)
        else { return nil }
        return set.avatar
    }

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
        for key in ["content", encryptedPayloadField, "title", "tags", "weather", "temperatureC",
                    "locationName", "locationDistrict", "locationLatitude", "locationLongitude",
                    "locationCountry", "locationRegion", "locationCity", "locationStreet",
                    "quoteId", "tzName", "images", "imageDims", "liveVideos",
                    "videoKey", "videoPosterHash", "videoDuration",
                    "voiceKey", "voiceDuration", "voiceFileExtension",
                    "archived", "archivedAt", "faceLocked", "faceLockedAt", "originalPending",
                    "pinned", "pinnedAt", "emotes", "transcriptText"] {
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

    // Receipt-only defaults from writeEntryFields. Never normalize the two
    // local primaries: their full saved representations must still agree.
    static func refetchDefaults(_ value: Entry) -> Entry {
        var entry = value
        if entry.tags?.isEmpty == true { entry.tags = nil }
        if entry.images?.isEmpty == true { entry.images = nil }
        if entry.imgDims?.isEmpty == true { entry.imgDims = nil }
        if entry.liveVideos?.isEmpty == true { entry.liveVideos = nil }
        if entry.archived == 0 { entry.archived = nil }
        if entry.faceLocked == 0 { entry.faceLocked = nil }
        return entry
    }

    static func refetchProjection(_ original: Entry) -> Entry {
        var expected = refetchDefaults(original)
        expected.content = original.content ?? ""
        expected.authorId = nil
        expected.authorName = nil
        expected.authorHandle = nil
        expected.isMine = nil
        expected.isPublic = nil
        expected.visibility = nil
        expected.localOrigin = nil
        expected.deviceOnly = nil
        return expected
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
        // 其余字段整包：未开启逐字段明文（与现行布局一致），开启
        // 整包加密进 encPayload（正文/标题/标签/位置/媒体 key 全走）。
        var fields: [String: Any] = ["content": entry.content ?? ""]
        if let title = entry.title { fields["title"] = title }
        if let tags = entry.tags, !tags.isEmpty { fields["tags"] = tags }
        if let weather = entry.weather { fields["weather"] = weather }
        if let temperatureC = entry.temperatureC { fields["temperatureC"] = Int64(temperatureC) }
        if let locationName = entry.locationName { fields["locationName"] = locationName }
        if let locationDistrict = entry.locationDistrict { fields["locationDistrict"] = locationDistrict }
        if let locationLatitude = entry.locationLatitude { fields["locationLatitude"] = locationLatitude }
        if let locationLongitude = entry.locationLongitude { fields["locationLongitude"] = locationLongitude }
        if let locationCountry = entry.locationCountry { fields["locationCountry"] = locationCountry }
        if let locationRegion = entry.locationRegion { fields["locationRegion"] = locationRegion }
        if let locationCity = entry.locationCity { fields["locationCity"] = locationCity }
        if let locationStreet = entry.locationStreet { fields["locationStreet"] = locationStreet }
        if let quoteId = entry.quoteId { fields["quoteId"] = quoteId }
        if let tzName = entry.tzName { fields["tzName"] = tzName }
        // 图片只存 keys（元数据）：CKAsset 挂接随 P1 的媒体管线来。
        if let images = entry.images, !images.isEmpty { fields["images"] = images }
        if let imgDims = entry.imgDims, !imgDims.isEmpty, let json = jsonString(for: imgDims) {
            fields["imageDims"] = json
        }
        if let liveVideos = entry.liveVideos, !liveVideos.isEmpty, let json = jsonString(for: liveVideos) {
            fields["liveVideos"] = json
        }
        if let videoKey = entry.videoKey { fields["videoKey"] = videoKey }
        // videoPosterHash 存海报 key：内容寻址下 key 即字节 SHA-256（见
        // BearyCloudKitSync），真哈希与 key 是同一个值，不再另存。
        if let videoPosterKey = entry.videoPosterKey { fields["videoPosterHash"] = videoPosterKey }
        if let videoDuration = entry.videoDuration { fields["videoDuration"] = Int64(videoDuration) }
        if let voiceKey = entry.voiceKey { fields["voiceKey"] = voiceKey }
        if let voiceDuration = entry.voiceDuration { fields["voiceDuration"] = Int64(voiceDuration) }
        if let voiceFileExtension = entry.voiceFileExtension { fields["voiceFileExtension"] = voiceFileExtension }
        // 暗格标记：archived=1 的篇照常同步（Li 2026-12-09 20:55 定）。
        if let archived = entry.archived, archived != 0 { fields["archived"] = Int64(1) }
        if let archivedAt = entry.archivedAt { fields["archivedAt"] = Int64(archivedAt) }
        // 上锁标记：照 archived 同款随 Entry 走（Li 2026-12-11 定：锁了换设备也锁）。
        if let faceLocked = entry.faceLocked, faceLocked != 0 { fields["faceLocked"] = Int64(1) }
        if let faceLockedAt = entry.faceLockedAt { fields["faceLockedAt"] = Int64(faceLockedAt) }
        // 原图视频 1.0 不同步：videoKey 在即原图待补；Entry 没有这个字段，
        // entry(from:) 不读它，标记只供别的设备识别。
        if entry.videoKey != nil { fields["originalPending"] = Int64(1) }
        // 置顶／小熊回应／语音转录随篇同步（摆设审计第 3 条）：
        // 非 nil 才写，显式 0／空列表／空串照写——取消置顶、取消
        // 回应、清空转录靠显式值传播，缺字段只表示旧版没带。
        // 注意：生产 schema 须先部署 DiaryEntry 的 pinned／
        // pinnedAt／emotes／transcriptText 四字段（只加不改），
        // 未部署时带这些字段的保存会被生产环境拒（见 PR 说明）；
        // 旧版读到新字段忽略、写回时清掉，
        // 本机保值（saveDay）兜底不丢。
        if let pinned = entry.pinned { fields["pinned"] = Int64(pinned) }
        // 取消置顶原子清 pinnedAt：pinned==0 时不带旧时刻，
        // 对端读回 pinnedAt=nil，不残留脏排序键。
        if entry.pinned != 0, let pinnedAt = entry.pinnedAt {
            fields["pinnedAt"] = Int64(pinnedAt)
        }
        if let emotes = entry.emotes, let json = jsonString(for: emotes) {
            fields["emotes"] = json
        }
        if let transcriptText = entry.transcriptText {
            fields["transcriptText"] = transcriptText
        }
        writeFields(fields, into: record)
    }

    /// CKRecord -> Entry。类型不对、entryId 缺失、createdAt 缺失时返回 nil。
    /// 只翻本文件写出的字段：作者／点赞／可见性等服务端旧字段不同步。
    static func entry(from record: CKRecord) -> Entry? {
        guard record.recordType == RecordType.entry,
              let entryId = string(record, "entryId"), !entryId.isEmpty,
              let rawCreatedAt = int64(record, "createdAt") else { return nil }
        // 加密记录解不开时 content 缺失：回 nil 按坏条目隔离，
        // 绝不翻出只有 id/时间戳的空心篇进收尾盖掉本机正文。
        if record[encryptedPayloadField] != nil, string(record, "content") == nil {
            return nil
        }
        // This record schema writes milliseconds. Do not infer seconds
        // from magnitude: early diary dates are legitimate milliseconds.
        // The known legacy bug wrote the published boolean (0/1) instead.
        // Preserve the existing correction only for those exact sentinels.
        let earliestCivilMs: Int64 = -62_135_596_800_000
        guard rawCreatedAt >= earliestCivilMs else { return nil }
        let createdAt: Int64
        if (rawCreatedAt == 0 || rawCreatedAt == 1), let recordCreated = record.creationDate {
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
            guard updatedAt >= earliestCivilMs else { return nil }
            dict["updatedAt"] = updatedAt == 0 || updatedAt == 1 ? createdAt : updatedAt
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
        if let pinned = int64(record, "pinned") { dict["pinned"] = pinned }
        if let pinnedAt = int64(record, "pinnedAt") { dict["pinnedAt"] = pinnedAt }
        if let emotesJSON = string(record, "emotes"),
           let emotes = decodeJSONDictionary(emotesJSON, as: [EmoteCount].self) {
            // 经 JSON 往返进 dict：EmoteCount 不是 JSONSerialization
            // 原生类型，先编回字典数组再塞。
            if let data = try? JSONEncoder().encode(emotes),
               let objects = try? JSONSerialization.jsonObject(with: data) {
                dict["emotes"] = objects
            }
        }
        if let transcriptText = string(record, "transcriptText") {
            dict["transcriptText"] = transcriptText
        }
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let entry = try? JSONDecoder().decode(Entry.self, from: data) else { return nil }
        return BearyClockClamp.entry(entry)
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
        record["updatedAt"] = BearyDraftSync.updatedAtMs(of: draft) as CKRecordValue
        record["deleted"] = 0 as CKRecordValue
        // 草稿媒体字节腿（摆设审计第 4 条）：mediaHashes 明文
        // 身份字段供引擎判定挂 mediaAssets 平行列表（同
        // commentHashes 口径）；生产 schema 须先部署 Draft 的
        // mediaHashes／mediaAssets 两字段，未部署保存被拒、
        // 草稿腿失败重试，本地草稿不丢。
        let mediaHashes = BearyDraftSync.mediaHashes(inPayload: payload)
        record["mediaHashes"] = mediaHashes.isEmpty
            ? nil : mediaHashes as CKRecordValue
        var fields: [String: Any] = ["content": draft.content, "payload": payload]
        if let title = draft.title { fields["title"] = title }
        writeFields(fields, into: record)
        return record
    }

    /// CKRecord -> 草稿（经 BearyDraftSyncRecord 中间层，复用现成转换）。
    static func draft(from record: CKRecord) -> BearyDraft? {
        guard let syncRecord = draftRecord(from: record) else { return nil }
        return BearyDraftSync.draft(from: syncRecord)
    }

    /// 草稿同步记录 -> CKRecord（含墓碑：deleted=1、content/payload
    /// 占位空串/{}；敏感字段经 writeFields 整包加密同正文口径）。
    static func record(forDraftRecord draft: BearyDraftSyncRecord, zoneID: CKRecordZone.ID = zoneID()) -> CKRecord {
        let record = CKRecord(
            recordType: RecordType.draft,
            recordID: CKRecord.ID(recordName: draftRecordName(draftId: draft.draftId), zoneID: zoneID))
        update(record, withDraftRecord: draft)
        return record
    }

    /// 已有草稿记录就地更新（引擎推阶段用，带 server change token）。
    static func update(_ record: CKRecord, withDraftRecord source: BearyDraftSyncRecord) {
        let draft = BearyDraftSync.referenceOnlyRecord(source)
        guard record.recordType == RecordType.draft else { return }
        record["draftId"] = draft.draftId as CKRecordValue
        record["updatedAt"] = draft.updatedAt as CKRecordValue
        record["deleted"] = Int64(draft.deleted) as CKRecordValue
        let mediaHashes = draft.deleted != 0
            ? [] : BearyDraftSync.mediaHashes(inPayload: draft.payload)
        record["mediaHashes"] = mediaHashes.isEmpty
            ? nil : mediaHashes as CKRecordValue
        if draft.deleted != 0 { record["mediaAssets"] = nil }
        var fields: [String: Any] = ["content": draft.content, "payload": draft.payload]
        if let title = draft.title { fields["title"] = title }
        writeFields(fields, into: record)
    }

    /// CKRecord -> 草稿同步记录（墓碑 content/payload 可缺省）。
    static func draftRecord(from record: CKRecord) -> BearyDraftSyncRecord? {
        guard record.recordType == RecordType.draft,
              let draftId = string(record, "draftId"),
              let updatedAt = int64(record, "updatedAt") else { return nil }
        let deleted = int64(record, "deleted").map(Int.init) ?? 0
        guard let content = string(record, "content"),
              let payload = string(record, "payload") else {
            guard deleted != 0 else { return nil }
            return BearyClockClamp.draftRecord(BearyDraftSyncRecord(
                draftId: draftId, title: nil, content: "", payload: "{}",
                updatedAt: updatedAt, deleted: deleted))
        }
        return BearyClockClamp.draftRecord(BearyDraftSyncRecord(
            draftId: draftId,
            title: string(record, "title"),
            content: content,
            payload: payload,
            updatedAt: updatedAt,
            deleted: deleted))
    }

    // MARK: - 自定义模板 DiaryTemplate（摆设审计第 9 条）

    /// 模板同步记录 -> CKRecord（含删除墓碑：deleted=1、
    /// payload 内正文已剥空；payload 经 writeFields 整包加密
    /// 同正文口径）。注意：生产 CloudKit schema 须先部署
    /// DiaryTemplate 类型（templateId/updatedAt/deleted/
    /// payload/encPayload），否则保存会被生产环境拒、模板腿
    /// 失败重试（本地模板不丢，LAN 不受影响）。
    static func record(forTemplateRecord template: BearyTemplateSyncRecord, zoneID: CKRecordZone.ID = zoneID()) -> CKRecord {
        let record = CKRecord(
            recordType: RecordType.template,
            recordID: CKRecord.ID(recordName: templateRecordName(templateId: template.templateId), zoneID: zoneID))
        update(record, withTemplateRecord: template)
        return record
    }

    static func update(_ record: CKRecord, withTemplateRecord template: BearyTemplateSyncRecord) {
        guard record.recordType == RecordType.template else { return }
        record["templateId"] = template.templateId as CKRecordValue
        record["updatedAt"] = template.updatedAt as CKRecordValue
        record["deleted"] = Int64(template.deleted) as CKRecordValue
        writeFields(["payload": template.payload], into: record)
    }

    /// CKRecord -> 模板同步记录（payload 缺失即坏条目，墓碑
    /// 亦然：墓碑 payload 含 id/时刻，缺了无法判胜负）。
    static func templateRecord(from record: CKRecord) -> BearyTemplateSyncRecord? {
        // Missing/fractional/boolean marker is not a live version or deletion.
        func exactInteger(_ key: String) -> Int64? {
            guard let value = fieldValue(record, key) as? NSNumber,
                  CFGetTypeID(value) != CFBooleanGetTypeID() else { return nil }
            let integer = value.int64Value
            guard value == NSNumber(value: integer) else { return nil }
            return integer
        }
        guard record.recordType == RecordType.template,
              let templateId = string(record, "templateId"),
              record.recordID.recordName == templateRecordName(templateId: templateId),
              let updatedAt = exactInteger("updatedAt"),
              let deleted = exactInteger("deleted"), deleted == 0 || deleted == 1,
              let payload = string(record, "payload") else { return nil }
        let result = BearyTemplateSyncRecord(templateId: templateId, updatedAt: updatedAt,
                                            deleted: Int(deleted), payload: payload)
        return BearyTemplateSync.template(from: result) == nil ? nil : result
    }

    // MARK: - 日记本 DiaryBook

    /// 日记本 -> CKRecord（deleted 恒 0；删本走墓碑记录，P2）。
    static func record(for book: BearyDiaryBook, zoneID: CKRecordZone.ID = zoneID()) -> CKRecord {
        let record = CKRecord(
            recordType: RecordType.book,
            recordID: CKRecord.ID(recordName: bookRecordName(bookId: book.id), zoneID: zoneID))
        record["bookId"] = book.id as CKRecordValue
        record["updatedAt"] = BearyBookSync.updatedAtMs(of: book) as CKRecordValue
        record["deleted"] = 0 as CKRecordValue
        // 封面字体 id；未选过不占字段，解回 nil 与未选同义。
        // 注意：生产 CloudKit schema 须先在 Dashboard 部署 coverFont
        // 字段，否则带此字段的保存会被生产环境拒（见 PR 说明）。
        var fields: [String: Any] = [
            "name": book.name, "coverTheme": book.coverTheme,
            "sortOrder": Int64(book.sortOrder),
        ]
        if let coverFont = book.coverFont { fields["coverFont"] = coverFont }
        if let coverImageKey = book.customCoverImageKey { fields["coverImageKey"] = coverImageKey }
        if let coverColorHex = book.customCoverColorHex { fields["coverColorHex"] = coverColorHex }
        writeFields(fields, into: record)
        return record
    }

    /// 本同步记录 -> CKRecord（含删本墓碑；封面字节由引擎挂
    /// coverAsset，coverHash 明文身份字段供引擎判定挂接，
    /// 其余敏感字段经 writeFields 整包加密同正文口径）。
    static func record(forBookRecord book: BearyBookSyncRecord, zoneID: CKRecordZone.ID = zoneID()) -> CKRecord {
        let record = CKRecord(
            recordType: RecordType.book,
            recordID: CKRecord.ID(recordName: bookRecordName(bookId: book.bookId), zoneID: zoneID))
        update(record, withBookRecord: book)
        return record
    }

    static func update(_ record: CKRecord, withBookRecord book: BearyBookSyncRecord) {
        guard record.recordType == RecordType.book else { return }
        record["bookId"] = book.bookId as CKRecordValue
        record["updatedAt"] = book.updatedAt as CKRecordValue
        record["deleted"] = Int64(book.deleted) as CKRecordValue
        record["coverHash"] = book.coverHash as CKRecordValue?
        var fields: [String: Any] = [
            "name": book.name, "coverTheme": book.coverTheme,
            "sortOrder": Int64(book.sortOrder),
        ]
        if let coverFont = book.coverFont { fields["coverFont"] = coverFont }
        if let coverImageKey = book.coverImageKey { fields["coverImageKey"] = coverImageKey }
        if let coverColorHex = book.coverColorHex { fields["coverColorHex"] = coverColorHex }
        if let coverHash = book.coverHash { fields["coverHash"] = coverHash }
        writeFields(fields, into: record)
    }

    /// CKRecord -> 本同步记录（墓碑 name/coverTheme 可缺省）。
    static func bookRecord(from record: CKRecord) -> BearyBookSyncRecord? {
        guard record.recordType == RecordType.book,
              let bookId = string(record, "bookId"),
              let updatedAt = int64(record, "updatedAt") else { return nil }
        let deleted = int64(record, "deleted").map(Int.init) ?? 0
        guard let name = string(record, "name"),
              let coverTheme = string(record, "coverTheme"),
              let sortOrder = int64(record, "sortOrder") else {
            guard deleted != 0 else { return nil }
            return BearyClockClamp.bookRecord(BearyBookSyncRecord(
                bookId: bookId, name: "", coverTheme: "", sortOrder: 0,
                updatedAt: updatedAt, deleted: deleted))
        }
        return BearyClockClamp.bookRecord(BearyBookSyncRecord(
            bookId: bookId, name: name, coverTheme: coverTheme,
            coverImageKey: string(record, "coverImageKey"),
            coverColorHex: string(record, "coverColorHex"),
            coverFont: string(record, "coverFont"),
            coverHash: string(record, "coverHash"),
            sortOrder: Int(sortOrder), updatedAt: updatedAt, deleted: deleted))
    }

    /// Strict admission for the actual sync mirror, not just its receipt.
    /// A failed encrypted payload or invalid deleted flag may never become
    /// a persistent local tombstone. Existing legacy plain live records
    /// lacking the deleted field still decode as live.
    static func verifiedBookMirrorRecord(_ record: CKRecord, expectedId: String) -> BearyBookSyncRecord? {
        guard !expectedId.isEmpty, record.recordType == RecordType.book,
              record.recordChangeTag != nil,
              record.recordID.recordName == bookRecordName(bookId: expectedId),
              encryptedPayloadDecodable(record),
              let rawStamp = int64(record, "updatedAt"), rawStamp > 0,
              let book = bookRecord(from: record), book.bookId == expectedId else { return nil }
        if let rawFlag = record["deleted"] {
            guard let flag = rawFlag as? NSNumber,
                  flag.doubleValue == 0 || flag.doubleValue == 1,
                  book.deleted == flag.intValue else { return nil }
        } else if book.deleted != 0 { return nil }
        return book
    }

    /// A clock-clamped projection cannot prove the raw remote version.
    static func verifiedBookVersionStamp(_ record: CKRecord, book: BearyBookSyncRecord) -> Int64? {
        guard verifiedBookMirrorRecord(record, expectedId: book.bookId) == book,
              let stamp = int64(record, "updatedAt"), stamp == book.updatedAt else { return nil }
        return stamp
    }

    /// 归属记录 -> CKRecord（含解绑墓碑）。
    static func record(forAssignmentRecord assignment: BearyBookAssignmentRecord, zoneID: CKRecordZone.ID = zoneID()) -> CKRecord {
        let record = CKRecord(
            recordType: RecordType.assignment,
            recordID: CKRecord.ID(recordName: assignmentRecordName(entryId: assignment.entryId), zoneID: zoneID))
        update(record, withAssignmentRecord: assignment)
        return record
    }

    static func update(_ record: CKRecord, withAssignmentRecord assignment: BearyBookAssignmentRecord) {
        guard record.recordType == RecordType.assignment else { return }
        record["entryId"] = assignment.entryId as CKRecordValue
        record["updatedAt"] = assignment.updatedAt as CKRecordValue
        record["deleted"] = Int64(assignment.deleted) as CKRecordValue
        var fields: [String: Any] = ["deleted": Int64(assignment.deleted)]
        if let bookId = assignment.bookId { fields["bookId"] = bookId }
        writeFields(fields, into: record)
    }

    /// CKRecord -> 归属记录。
    static func assignmentRecord(from record: CKRecord) -> BearyBookAssignmentRecord? {
        guard record.recordType == RecordType.assignment,
              encryptedPayloadDecodable(record),
              let entryId = string(record, "entryId"),
              let updatedAt = int64(record, "updatedAt") else { return nil }
        let deleted = int64(record, "deleted").map(Int.init) ?? 0
        return BearyClockClamp.assignmentRecord(BearyBookAssignmentRecord(
            entryId: entryId,
            bookId: deleted != 0 ? nil : string(record, "bookId"),
            updatedAt: updatedAt, deleted: deleted))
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
            coverImageKey: string(record, "coverImageKey"),
            coverColorHex: string(record, "coverColorHex"),
            coverFont: string(record, "coverFont"),
            coverHash: string(record, "coverHash"),
            sortOrder: Int(sortOrder),
            updatedAt: updatedAt,
            deleted: int64(record, "deleted").map(Int.init) ?? 0)
        return BearyBookSync.book(from: BearyClockClamp.bookRecord(syncRecord))
    }

    // MARK: - 归属 BookAssignment

    /// 归属改动 -> CKRecord。bookId 为 nil = 解绑：字段省略、deleted 记 1（墓碑）。
    static func record(forAssignment change: BearyBookAssignmentChange, zoneID: CKRecordZone.ID = zoneID()) -> CKRecord {
        let record = CKRecord(
            recordType: RecordType.assignment,
            recordID: CKRecord.ID(recordName: assignmentRecordName(entryId: change.entryId), zoneID: zoneID))
        record["entryId"] = change.entryId as CKRecordValue
        record["updatedAt"] = change.updatedAt as CKRecordValue
        record["deleted"] = (change.bookId == nil ? 1 : 0) as CKRecordValue
        var fields: [String: Any] = ["deleted": Int64(change.bookId == nil ? 1 : 0)]
        if let bookId = change.bookId { fields["bookId"] = bookId }
        writeFields(fields, into: record)
        return record
    }

    /// CKRecord -> 归属改动。deleted 非 0 即解绑（bookId 按 nil 解）。
    static func assignmentChange(from record: CKRecord) -> BearyBookAssignmentChange? {
        guard record.recordType == RecordType.assignment,
              encryptedPayloadDecodable(record),
              let entryId = string(record, "entryId"),
              let updatedAt = int64(record, "updatedAt") else { return nil }
        let deleted = int64(record, "deleted") ?? 0
        let bookId: String? = deleted != 0 ? nil : string(record, "bookId")
        return BearyBookAssignmentChange(
            entryId: entryId, bookId: bookId,
            updatedAt: BearyClockClamp.clampMs(
                updatedAt, kind: "assignment", id: entryId,
                field: "updatedAt"))
    }

    // MARK: - 设置 Setting

    /// 设置项 -> CKRecord（key/value/updatedAtMs 三字段，与服务端同口径）。
    static func record(for setting: BearySettingsSyncEntry, zoneID: CKRecordZone.ID = zoneID()) -> CKRecord {
        let record = CKRecord(
            recordType: RecordType.setting,
            recordID: CKRecord.ID(recordName: settingRecordName(key: setting.key), zoneID: zoneID))
        record["key"] = setting.key as CKRecordValue
        record["updatedAtMs"] = setting.updatedAtMs as CKRecordValue
        writeFields(["value": setting.value], into: record)
        return record
    }

    /// 已有记录就地更新（引擎推阶段用）：带 server change token；
    /// 字段全量重写，调用方只在本地更新时调。
    static func update(_ record: CKRecord, with setting: BearySettingsSyncEntry) {
        guard record.recordType == RecordType.setting else { return }
        record["key"] = setting.key as CKRecordValue
        record["updatedAtMs"] = setting.updatedAtMs as CKRecordValue
        writeFields(["value": setting.value], into: record)
    }

    /// CKRecord -> 设置项。
    static func setting(from record: CKRecord) -> BearySettingsSyncEntry? {
        guard record.recordType == RecordType.setting,
              let key = string(record, "key"),
              let value = string(record, "value"),
              let updatedAtMs = int64(record, "updatedAtMs") else { return nil }
        return BearyClockClamp.setting(BearySettingsSyncEntry(
            key: key, value: value, updatedAtMs: updatedAtMs))
    }

    // MARK: - 收藏 Bookmark

    /// 收藏记录 -> CKRecord。entryId 为空时返回 nil（没有身份的收藏不同步）。
    static func record(forBookmark bookmark: BearyBookmarkSyncRecord, zoneID: CKRecordZone.ID = zoneID()) -> CKRecord? {
        guard !bookmark.entryId.isEmpty else { return nil }
        let record = CKRecord(
            recordType: RecordType.bookmark,
            recordID: CKRecord.ID(recordName: bookmarkRecordName(entryId: bookmark.entryId), zoneID: zoneID))
        record["entryId"] = bookmark.entryId as CKRecordValue
        writeFields(["bookmarkedAt": bookmark.bookmarkedAt,
                     "deleted": Int64(bookmark.deleted)], into: record)
        return record
    }

    /// 已有记录就地更新（引擎推阶段用）：带 server change token；
    /// 字段全量重写，调用方只在本地更新时调。
    static func update(_ record: CKRecord, with bookmark: BearyBookmarkSyncRecord) {
        guard record.recordType == RecordType.bookmark,
              !bookmark.entryId.isEmpty else { return }
        record["entryId"] = bookmark.entryId as CKRecordValue
        writeFields(["bookmarkedAt": bookmark.bookmarkedAt,
                     "deleted": Int64(bookmark.deleted)], into: record)
    }

    /// CKRecord -> 收藏记录。类型不对、entryId 缺失、bookmarkedAt 缺失时
    /// 返回 nil；deleted 缺省 0（已收藏）。
    static func bookmark(from record: CKRecord) -> BearyBookmarkSyncRecord? {
        guard record.recordType == RecordType.bookmark,
              let entryId = string(record, "entryId"), !entryId.isEmpty,
              let bookmarkedAt = int64(record, "bookmarkedAt") else { return nil }
        let deleted = int64(record, "deleted").map(Int.init) ?? 0
        return BearyClockClamp.bookmark(BearyBookmarkSyncRecord(
            entryId: entryId, bookmarkedAt: bookmarkedAt, deleted: deleted))
    }

    // MARK: - 回收站 TrashEntry（本地化批3 D）

    /// 回收站条目 -> CKRecord：整条 TrashItem 编 JSON 进 payload
    /// （字段增减靠 TrashItem 容缺解码）。完整 entrySnapshot
    /// 随同步腿走（摆设审计第 6 条：跨设备恢复靠它还原标签／
    /// 天气／地点／视频／语音／引用／置顶／回应／转录；旧加密时
    /// payload 整包进 encPayload）。只留本机条目整条不进腿
    /// （isSyncable 门）；快照里的 deviceOnly／localOrigin
    /// 纯本地标记剥掉，暗格／上锁标记保留（与日记腿同口径，
    /// 恢复后仍是暗格／上锁）。deletedAt 单独存一份供排序/比对。
    static func record(forTrash item: TrashItem, zoneID: CKRecordZone.ID = zoneID(),
                          quoteProof: BearyEntrySync.DiaryAdmission? = nil) -> CKRecord? {
        guard !item.id.isEmpty, item.isSyncable else { return nil }
        var stripped = item
        stripped.entrySnapshot = outgoingTrashSnapshot(item.entrySnapshot, proof: quoteProof)
        stripped.isDeviceOnly = false
        guard let payload = jsonString(for: stripped) else { return nil }
        let record = CKRecord(
            recordType: RecordType.trash,
            recordID: CKRecord.ID(recordName: trashRecordName(entryId: item.id), zoneID: zoneID))
        record["entryId"] = item.id as CKRecordValue
        record["deletedAt"] = Int64(item.deletedAt ?? 0) as CKRecordValue
        writeFields(["payload": payload], into: record)
        return record
    }

    /// 同步用快照清洗：纯本地标记不外发，其余全字段保留。
    private static func sanitizedSnapshot(_ snapshot: Entry?) -> Entry? {
        guard var snapshot = snapshot else { return nil }
        snapshot.deviceOnly = nil
        snapshot.localOrigin = nil
        snapshot.serverBaselineFingerprint = nil
        // 已删社交残留不借快照侧信道外发/复活。
        snapshot.visibility = nil
        snapshot.isPublic = nil
        snapshot.mentionedUserId = nil
        snapshot.mentionedName = nil
        snapshot.authorId = nil
        snapshot.authorName = nil
        snapshot.authorAvatar = nil
        snapshot.authorHandle = nil
        snapshot.snippet = nil
        snapshot.authorCover = nil
        snapshot.videoUrl = nil
        snapshot.videoPosterUrl = nil
        snapshot.publishedAt = nil
        return snapshot
    }

    // A reference is not a second copy of its source. Use the same proved
    // owners as the dependent sync legs; never serialize the embedded Quote.
    static func outgoingTrashSnapshot(_ value: Entry?,
                                              proof: BearyEntrySync.DiaryAdmission?) -> Entry? {
        guard var row = sanitizedSnapshot(value) else { return nil }
        row.quote = nil
        if let id = row.quoteId, proof?.permitsQuoteReference(id) != true { row.quoteId = nil }
        return row
    }

    /// Check the exact queued payload, not an already-redacted replica.
    /// Old in-memory CKRecords must not bypass the new projection on retry.
    static func admitsTrashPayload(_ record: CKRecord, proof: BearyEntrySync.DiaryAdmission?) -> Bool {
        guard let proof, let row = trashItem(from: record, verifyingIdentity: true),
              row.isSyncable, proof.permitsTrash(row.id),
              row.entrySnapshot?.quote == nil else { return false }
        if let id = row.entrySnapshot?.quoteId { return proof.permitsQuoteReference(id) }
        return proof.current
    }

    /// The same local snapshot can be returned as a reference-only projection.
    /// Compare the exact projected snapshot before preserving our existing
    /// copy at merge. No remote marker, and no source text is newly imported.
    static func isTrashProjectionEcho(_ remote: TrashItem, local: TrashItem,
                                      proof: BearyEntrySync.DiaryAdmission?) -> Bool {
        guard let proof, proof.permitsTrash(local.id),
              remote.id == local.id, remote.deletedAt != nil, remote.deletedAt == local.deletedAt,
              let old = local.entrySnapshot, old.id == local.id,
              old.quote != nil || old.quoteId != nil,
              let incoming = remote.entrySnapshot, incoming.id == local.id,
              incoming.quote == nil,
              let projected = outgoingTrashSnapshot(old, proof: proof) else { return false }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let original = try? encoder.encode(projected),
              let returned = try? encoder.encode(incoming) else { return false }
        return original == returned && proof.current
    }

    @discardableResult
    static func update(_ record: CKRecord, withTrash item: TrashItem,
                       quoteProof: BearyEntrySync.DiaryAdmission? = nil) -> Bool {
        guard record.recordType == RecordType.trash, item.isSyncable else { return false }
        var stripped = item
        stripped.entrySnapshot = outgoingTrashSnapshot(item.entrySnapshot, proof: quoteProof)
        stripped.isDeviceOnly = false
        guard let payload = jsonString(for: stripped) else { return false }
        record["entryId"] = item.id as CKRecordValue
        record["deletedAt"] = Int64(item.deletedAt ?? 0) as CKRecordValue
        writeFields(["payload": payload], into: record)
        return true
    }

    /// CKRecord -> 回收站条目。类型不对/payload 解不出返回 nil
    /// （调用方整轮失败，绝不把坏记录当空回收站）。
    static func trashItem(from record: CKRecord) -> TrashItem? {
        trashItem(from: record, verifyingIdentity: false)
    }

    static func trashItem(from record: CKRecord, verifyingIdentity: Bool) -> TrashItem? {
        guard record.recordType == RecordType.trash,
              let payload = string(record, "payload"),
              let data = payload.data(using: .utf8) else { return nil }
        let decoder = BearyJSON.decoder
        guard var item = try? decoder.decode(TrashItem.self, from: data),
              !item.id.isEmpty else { return nil }
        if verifyingIdentity {
            guard record.recordID.recordName == trashRecordName(entryId: item.id),
                  record["entryId"] as? String == item.id,
                  item.entrySnapshot == nil || item.entrySnapshot?.id == item.id else { return nil }
        }
        // 快照 id 与条目 id 对不上即毒记录：摘掉快照按残篇走，
        // 不让对端快照冒充另一篇恢复。旧版 payload 无快照，
        // 解出 nil 照常（恢复走残篇拼装，存量不崩）。
        if item.entrySnapshot?.id != item.id {
            item.entrySnapshot = nil
        } else {
            item.entrySnapshot = sanitizedSnapshot(item.entrySnapshot)
        }
        item.isDeviceOnly = false
        return BearyClockClamp.trashItem(item)
    }

    // MARK: - 彻底删除墓碑 EntryPurge（2026-12-20 严重2）

    /// 墓碑 -> CKRecord。entryId/purgedAt 明文身份（引擎拉到
    /// 即判恒胜，不依赖解密），deviceId 经 writeFields 整包
    /// 加密。生产 schema 须先部署 EntryPurge 类型（与
    /// EntryAttachment 同批），否则保存被生产环境拒。
    static func record(forPurge purge: BearyPurgeSyncRecord,
                       zoneID: CKRecordZone.ID = zoneID()) -> CKRecord? {
        guard !purge.entryId.isEmpty else { return nil }
        let record = CKRecord(
            recordType: RecordType.purge,
            recordID: CKRecord.ID(
                recordName: purgeRecordName(entryId: purge.entryId),
                zoneID: zoneID))
        update(record, withPurge: purge)
        return record
    }

    static func update(_ record: CKRecord, withPurge purge: BearyPurgeSyncRecord) {
        guard record.recordType == RecordType.purge,
              !purge.entryId.isEmpty else { return }
        record["entryId"] = purge.entryId as CKRecordValue
        record["purgedAt"] = purge.purgedAt as CKRecordValue
        writeFields(["deviceId": purge.deviceId], into: record)
    }

    /// CKRecord -> 墓碑。deviceId 解不出不拦恒胜判定（身份
    /// 字段明文在位即可），回空设备名。entryId／purgedAt
    /// 字段缺失或解不出时用 recordName `purge-<entryId>`
    /// 兜底（purgedAt 取字段或 0）：墓碑 id 绝不因坏字段
    /// 被丢弃，丢了离线副本就会复活。
    static func purge(from record: CKRecord) -> BearyPurgeSyncRecord? {
        guard record.recordType == RecordType.purge else { return nil }
        let name = record.recordID.recordName
        let nameId = name.hasPrefix("purge-")
            ? String(name.dropFirst("purge-".count)) : ""
        let fieldId = string(record, "entryId") ?? ""
        let entryId = fieldId.isEmpty ? nameId : fieldId
        guard !entryId.isEmpty else { return nil }
        return BearyClockClamp.purge(BearyPurgeSyncRecord(
            entryId: entryId, purgedAt: int64(record, "purgedAt") ?? 0,
            deviceId: string(record, "deviceId") ?? ""))
    }

    // MARK: - 文件附件 EntryAttachment（2026-12-20 严重3）

    /// 附件记录 -> CKRecord。身份字段明文（attachmentId/
    /// entryId/contentHash/size/updatedAt/deleted，引擎判
    /// 缺字节与墓碑不依赖解密），fileName/storedName/
    /// mimeType 经 writeFields 整包加密；字节挂 asset 由
    /// 引擎 attach（旧密文容器同媒体腿）。生产 schema
    /// 须先部署 EntryAttachment 类型（与 EntryPurge 同批）。
    /// 内容哈希判定（64 位十六进制，与媒体腿 isContentHash
    /// 同口径；本文件进测试 target，不引引擎文件）。
    private static func isAttachmentContentHash(_ hash: String) -> Bool {
        hash.count == 64 && hash.allSatisfy { $0.isHexDigit }
    }

    static func record(forAttachment attachment: BearyAttachmentSyncRecord,
                       zoneID: CKRecordZone.ID = zoneID()) -> CKRecord? {
        guard !attachment.attachmentId.isEmpty,
              !attachment.entryId.isEmpty else { return nil }
        if attachment.attachmentId.hasPrefix(BearyDiaryAttachmentStore.shelfPrefix) || attachment.storedName.hasPrefix("stlib1.") {
            guard BearyDiaryAttachmentStore.isValidSyncRecord(attachment) else { return nil }
        }
        // 活项字段必须齐全合法：空/坏哈希的 live 记录推上云
        // 会让对端按空哈希判缺字节、覆盖本地 meta。墓碑
        // 允许缺省（身份字段在位即可判删）。
        if attachment.deleted == 0 {
            guard isAttachmentContentHash(attachment.contentHash),
                  !attachment.fileName.isEmpty,
                  !attachment.storedName.isEmpty,
                  attachment.size >= 0 else { return nil }
        }
        let record = CKRecord(
            recordType: RecordType.attachment,
            recordID: CKRecord.ID(
                recordName: attachmentRecordName(
                    attachmentId: attachment.attachmentId),
                zoneID: zoneID))
        update(record, withAttachment: attachment)
        return record
    }

    static func update(_ record: CKRecord,
                       withAttachment attachment: BearyAttachmentSyncRecord) {
        guard record.recordType == RecordType.attachment,
              !attachment.attachmentId.isEmpty else { return }
        record["attachmentId"] = attachment.attachmentId as CKRecordValue
        record["entryId"] = attachment.entryId as CKRecordValue
        record["contentHash"] = attachment.contentHash as CKRecordValue
        record["size"] = attachment.size as CKRecordValue
        record["updatedAt"] = attachment.updatedAt as CKRecordValue
        record["deleted"] = Int64(attachment.deleted) as CKRecordValue
        var fields: [String: Any] = [
            "fileName": attachment.fileName,
            "storedName": attachment.storedName,
        ]
        if let mimeType = attachment.mimeType {
            fields["mimeType"] = mimeType
        }
        writeFields(fields, into: record)
        if attachment.deleted != 0 {
            record["asset"] = nil
        }
    }

    /// CKRecord -> 附件记录。墓碑 fileName 可缺省（加密
    /// 解不出时身份字段仍判墓碑）；活项字段缺失/非法一律
    /// 回 nil（解密失败或坏记录绝不降级成空哈希 live，
    /// 否则会覆盖本地 meta、按空哈希判缺字节丢数据）。
    static func attachment(from record: CKRecord)
        -> BearyAttachmentSyncRecord? {
        guard record.recordType == RecordType.attachment,
              let attachmentId = string(record, "attachmentId"),
              !attachmentId.isEmpty,
              let entryId = string(record, "entryId"), !entryId.isEmpty,
              let updatedAt = int64(record, "updatedAt") else { return nil }
        let deleted = int64(record, "deleted").map(Int.init) ?? 0
        let contentHash = string(record, "contentHash") ?? ""
        let fileName = string(record, "fileName") ?? ""
        let storedName = string(record, "storedName") ?? ""
        let size = int64(record, "size") ?? 0
        if deleted == 0 {
            guard isAttachmentContentHash(contentHash),
                  !fileName.isEmpty, !storedName.isEmpty,
                  int64(record, "size") != nil, size >= 0
            else { return nil }
        }
        // 路径穿越共享判定（09 主要3）：id／storedName 不合
        // 白名单整条丢弃，不进合并集、不落盘、不再传播。
        let candidate = BearyClockClamp.attachment(BearyAttachmentSyncRecord(
            attachmentId: attachmentId, entryId: entryId,
            contentHash: contentHash,
            fileName: fileName,
            storedName: storedName,
            size: size,
            mimeType: string(record, "mimeType"),
            updatedAt: updatedAt, deleted: deleted))
        if record.recordID.recordName.hasPrefix(shelfNamespace) || attachmentId.hasPrefix(BearyDiaryAttachmentStore.shelfPrefix) {
            guard record.recordID.recordName == attachmentRecordName(attachmentId: attachmentId) else { return nil }
        }
        guard BearyDiaryAttachmentStore.isValidSyncRecord(candidate)
        else { return nil }
        return candidate
    }

    // MARK: - profile-assets

    /// 全集 -> CKRecord：整集编 JSON 字符串进 payload（字段增减靠
    /// BearyProfileAssetsSet 的容缺解码，不逐字段建列）；avatarHash
    /// 单独存一份供引擎判定要不要挂 asset／拉回后落哪份字节；
    /// commentHashes/commentAssets 平行列表（同序同长）载评论图字节。
    /// 编不出来时返回 nil。
    static func record(forProfileAssets set: BearyProfileAssetsSet, zoneID: CKRecordZone.ID = zoneID()) -> CKRecord? {
        guard let payload = jsonString(for: set) else { return nil }
        let record = CKRecord(
            recordType: RecordType.profileAssets,
            recordID: CKRecord.ID(recordName: profileAssetsRecordName, zoneID: zoneID))
        writeFields(["payload": payload], into: record)
        if let hash = set.avatar.hash { record["avatarHash"] = hash as CKRecordValue }
        record["avatarUpdatedAt"] = set.avatar.updatedAt as CKRecordValue
        if !set.liveCommentImageHashes.isEmpty {
            record["commentHashes"] = set.liveCommentImageHashes as CKRecordValue
        }
        return record
    }

    // Old readers share one JSON object. Keep even unknown remote fields and
    // the original (unclamped) avatar timestamp. Never assign avatar CKAssets.
    static func replaceComments(in record: CKRecord, with set: BearyProfileAssetsSet) -> Bool {
        guard record.recordType == RecordType.profileAssets,
              record.recordID.recordName == profileAssetsRecordName,
              decryptRecordInPlace(record), profileAssets(from: record) != nil,
              let payload = string(record, "payload"),
              var fields = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any],
              let encoded = try? JSONEncoder().encode(set.comments),
              let comments = try? JSONSerialization.jsonObject(with: encoded) else { return false }
        fields.updateValue(comments, forKey: "comments")
        guard let bytes = try? JSONSerialization.data(withJSONObject: fields),
              let updated = String(data: bytes, encoding: .utf8) else { return false }
        writeFields(["payload": updated], into: record)
        return true
    }

    /// 已有记录就地更新（带 server change token）：payload 全量重写；
    /// 头像变墓碑／空时清 avatarHash 与旧 asset，防旧字节残留被
    /// 另一台设备当现行头像落盘。asset 挂接由引擎在更新后做。
    static func update(_ record: CKRecord, withProfileAssets set: BearyProfileAssetsSet) {
        guard record.recordType == RecordType.profileAssets,
              let payload = jsonString(for: set) else { return }
        writeFields(["payload": payload], into: record)
        if let hash = set.avatar.hash {
            record["avatarHash"] = hash as CKRecordValue
        } else {
            record["avatarHash"] = nil
        }
        record["avatarUpdatedAt"] = set.avatar.updatedAt as CKRecordValue
        if set.avatar.hash == nil { record["avatarAsset"] = nil }
        // 已删自定义表情的旧云端字段就地清掉，不留残留字节。
        record["emojiHashes"] = nil
        record["emojiAssets"] = nil
        // comment 哈希／asset 的对齐与保全由引擎 attach 时做。
    }

    /// CKRecord -> 全集。类型不对、payload 缺失／解不出时返回 nil。
    static func profileAssets(from record: CKRecord) -> BearyProfileAssetsSet? {
        guard record.recordType == RecordType.profileAssets,
              let payload = string(record, "payload") else { return nil }
        guard let set = decodeJSONDictionary(
            payload, as: BearyProfileAssetsSet.self) else { return nil }
        return BearyClockClamp.profileAssets(set)
    }

    // MARK: - 取值小工具

    static func string(_ record: CKRecord, _ key: String) -> String? {
        fieldValue(record, key) as? String
    }

    static func int64(_ record: CKRecord, _ key: String) -> Int64? {
        (fieldValue(record, key) as? NSNumber)?.int64Value
    }

    static func double(_ record: CKRecord, _ key: String) -> Double? {
        (fieldValue(record, key) as? NSNumber)?.doubleValue
    }

    static func stringArray(_ record: CKRecord, _ key: String) -> [String]? {
        fieldValue(record, key) as? [String]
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
