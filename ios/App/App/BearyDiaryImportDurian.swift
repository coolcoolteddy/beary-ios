import Foundation
import SQLite3

/// 榴莲日记导入（.lld）：ZIP 根下 app_database.db（SQLite）＋ image/ 文件夹。
/// 只读库表，不改库；照片按 image 表的 name 到 ZIP 内 image/ 取字节。
/// 叠在 PR-A（feature/diary-import）上：检测在 BearyDiaryImport.parseZip
/// 最先试，命中即停；解析结果走 PR-A 的 ImportEntry／预览页／导入管线，
/// 去重与照片口径与 PR-A 完全一致（imp_ id、每篇最多 9 张、空篇跳过）。
///
/// 字段映射（2026-12-10 对真实导出文件核实）：
/// - diary 表：title（本包全空，有值也照取）／content（纯文本）／
///   create_time（毫秒）／address（短地名）／location（较长地址串）／
///   deleted（=0 才导）／book_id（本包只有默认一本，不映射日记本）。
/// - image 表：diary_id＋name，name 与 ZIP 内 image/ 文件名一一对应
///   （实测 46/46 命中），按 create_time 排序取前 9 张。
/// - tag 表＋relation_diary_tag：标签按篇挂上（超 20 字丢弃，PR-A 同款）。
/// - weather／mood：榴莲的 weather 是未公开映射的整型代码、mood
///   样本全 -1，不猜映射；有非默认值的篇计未导明说（条10）。
/// - book_id：book 表有名字且不止默认一本时经集合映射日记本；
///   comment／attachment 两表非空按行计未导（条10）。
/// - images_grid 不是 JSON，不用；image 表是图片的唯一依据。
///
/// 时区口径（2026-12-10 对真实导出文件核实，见 verify_durian.py）：
/// create_time 是真 UTC 毫秒——46 张图的 image.create_time 按
/// Asia/Shanghai 解出的墙钟，与文件名里嵌的时间戳（yyyyMMddHHmmss）
/// 全在 2 秒内，UTC 墙钟则差约 8 小时。写库时的本地时区就是
/// Asia/Shanghai，所以 tzName 固定 "Asia/Shanghai"；日键按它算。
extension BearyDiaryImport {

    static func parseDurian(files: [ZipReader.FileEntry]) -> ParseResult? {
        do {
            return try readDurian(files: files)
        } catch {
            return ParseResult(kind: .durian, entries: [], skippedEntries: 0,
                               skippedMedia: 0, durianReadFailed: true)
        }
    }

    private static func readDurian(files: [ZipReader.FileEntry]) throws -> ParseResult? {
        // 库可嵌套在文件夹里（整包再套一层）：取层级最浅的那个，
        // 避免误拿深层备份库；照片认库同目录的 image/，根目录 image/ 兜底。
        // 库文件名认 app_database.db 优先；新版若改名，包内任一
        // .db／.sqlite 只要有 diary 表也认（逐个试，浅层优先）。
        let dbCandidates = files.filter {
            let base = ($0.name.lowercased() as NSString).lastPathComponent
            return base == "app_database.db" || base.hasSuffix(".db") || base.hasSuffix(".sqlite")
        }.sorted {
            let a = ($0.name.lowercased() as NSString).lastPathComponent == "app_database.db" ? 0 : 1
            let b = ($1.name.lowercased() as NSString).lastPathComponent == "app_database.db" ? 0 : 1
            if a != b { return a < b }
            return $0.name.components(separatedBy: "/").count < $1.name.components(separatedBy: "/").count
        }
        var picked: (entry: ZipReader.FileEntry, database: DurianDatabase)?
        for candidate in dbCandidates {
            guard let database = DurianDatabase(entry: candidate) else { continue }
            let hasDiary = try? database.query(
                "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'diary'")?
                .isEmpty == false
            if hasDiary == true {
                picked = (candidate, database)
                break
            }
        }
        guard let (dbEntry, database) = picked else { return nil }
        let dbDir = (dbEntry.name.lowercased() as NSString).deletingLastPathComponent
        let imagePrefix = dbDir.isEmpty ? "image/" : dbDir + "/image/"
        var imageFiles: [String: PhotoSource] = [:]
        var imageByBasename: [String: PhotoSource] = [:]
        for file in files {
            let lower = file.name.lowercased()
            if lower.hasPrefix(imagePrefix) {
                imageFiles["image/" + String(lower.dropFirst(imagePrefix.count))] = file.photoSource
            } else if lower.hasPrefix("image/"), imageFiles[lower] == nil {
                imageFiles[lower] = file.photoSource
            }
            // 照片目录改名（images／photos 等）时按文件名兜底找。
            let base = (lower as NSString).lastPathComponent
            if imageByBasename[base] == nil {
                imageByBasename[base] = file.photoSource
            }
        }
        var tagNames: [String: String] = [:]
        for row in try database.query("SELECT id, name FROM tag") ?? [] {
            if let id = stringValue(row["id"]), let name = row["name"] as? String {
                tagNames[id] = name
            }
        }
        var diaryTags: [String: [String]] = [:]
        for row in try database.query("SELECT diary_id, tag_id FROM relation_diary_tag") ?? [] {
            guard let diaryId = stringValue(row["diary_id"]),
                  let tagId = stringValue(row["tag_id"]),
                  let name = tagNames[tagId] else { continue }
            diaryTags[diaryId, default: []].append(name)
        }
        var diaryPhotos: [String: [PhotoSource]] = [:]
        var diarySkippedMedia: [String: Int] = [:]
        let imageRows = try database.query("SELECT diary_id, name FROM image ORDER BY create_time ASC")
            ?? database.query("SELECT diary_id, name FROM image")
            ?? database.query("SELECT diary_id, file_name AS name FROM image")
            ?? database.query("SELECT diary_id, path AS name FROM image")
            ?? []
        for row in imageRows {
            guard let diaryId = stringValue(row["diary_id"]),
                  let name = row["name"] as? String else { continue }
            if diaryPhotos[diaryId, default: []].count >= maxPhotosPerEntry {
                diarySkippedMedia[diaryId, default: 0] += 1
                continue
            }
            let photo = imageFiles["image/" + name.lowercased()]
                ?? imageByBasename[(name.lowercased() as NSString).lastPathComponent]
            guard let photo = photo else {
                diarySkippedMedia[diaryId, default: 0] += 1
                continue
            }
            diaryPhotos[diaryId, default: []].append(photo)
        }
        var entries: [ImportEntry] = []
        var skippedEntries = 0
        // schema 容错：先读 diary 表列名再拼 SELECT。旧写法把
        // create_time／quill_json 等列名写死，新版改名（created_at
        // 等）时三条查询全备不出来、entries 为空，整包掉进手动
        // 对字段且 0 篇。列名只取 PRAGMA 回的真实列、别名映射到
        // 统一键；缺日期或正文列才判不是榴莲库（return nil 落
        // 其他识别），全删光则回空结果报「库里没可导的篇」。
        let columns = Set((try database.query("PRAGMA table_info(diary)") ?? [])
            .compactMap { $0["name"] as? String })
        func pick(_ aliases: [String]) -> String? {
            aliases.first { columns.contains($0) }
        }
        guard let dateColumn = pick(
                ["create_time", "created_at", "createTime", "createdAt",
                 "date", "time", "timestamp"]),
              pick(["content", "body", "text", "quill_json"]) != nil
        else { return nil }
        let aliasMap: [(column: String?, alias: String)] = [
            (pick(["id", "_id", "uuid", "diary_id"]), "id"),
            (pick(["title", "name"]), "title"),
            (pick(["content", "body", "text"]), "content"),
            (pick(["quill_json", "quill"]), "quill_json"),
            (dateColumn, "create_time"),
            (pick(["address"]), "address"),
            (pick(["location", "place"]), "location"),
            (pick(["deleted", "is_deleted", "isDeleted"]), "deleted"),
            (pick(["book_id", "bookId"]), "book_id"),
            (pick(["weather"]), "weather"),
            (pick(["mood"]), "mood"),
        ]
        let selectList = aliasMap.compactMap { item -> String? in
            guard let column = item.column else { return nil }
            return "\"" + column + "\" AS " + item.alias
        }.joined(separator: ", ")
        guard let diaryRows = try database.query(
            "SELECT " + selectList + " FROM diary") else { throw DurianDatabase.ReadError.failed }
        // 日记本映射（条10）：book 表读 id→名字。只有默认一本
        // （单本且名字是默认类）不映射、不计数（没有损失）；
        // 多本或名字非默认才建本＋指派，sourceEntryId 对回。
        var bookNames: [String: String] = [:]
        for row in try database.query("SELECT id, name FROM book")
            ?? database.query("SELECT id, title AS name FROM book") ?? [] {
            if let id = stringValue(row["id"]),
               let name = (row["name"] as? String)?.trimmed, !name.isEmpty {
                bookNames[id] = name
            }
        }
        let defaultBookNames: Set<String> = [
            "\u{9ed8}\u{8ba4}", "\u{9ed8}\u{8ba4}\u{65e5}\u{8bb0}\u{672c}",
            "\u{751f}\u{6d3b}", "default", "Default",
        ]
        let shouldMapBooks = bookNames.count > 1
            || (bookNames.count == 1
                && !defaultBookNames.contains(bookNames.values.first ?? ""))
        var bookAssignments: [BearyExportCollections.BookAssignment] = []
        var usedBookIds = Set<String>()
        var unmappedBookEntries = 0
        // comment／attachment 表非空按行计未导（批次级）。
        var batchSkipped = 0
        for table in ["comment", "attachment"] {
            if let rows = try database.query("SELECT COUNT(*) AS n FROM " + table),
               let count = rows.first.flatMap({ intValue($0["n"]) }) {
                batchSkipped += Int(count)
            }
        }
        for (rowIndex, row) in diaryRows.enumerated() {
            if isDeleted(row["deleted"]) { continue }
            guard let createdAtMs = durianDateMs(row["create_time"]) else {
                skippedEntries += 1
                continue
            }
            // 无 id 的篇用行号做不撞键：不与空字符串键共用图片／
            // 标签映射（旧逻辑无 id 直接跳过整篇，现保留篇本身）。
            let rawId = stringValue(row["id"]) ?? ""
            let id = rawId.isEmpty ? "\u{0}row-\(rowIndex)" : rawId
            let title = (row["title"] as? String ?? "").trimmed
            var content = (row["content"] as? String ?? "").trimmed
            // 富文本篇正文只在 quill_json 里时，抽 insert 文本段拼回。
            if content.isEmpty, let quill = row["quill_json"] as? String {
                content = quillText(quill).trimmed
            }
            var tags: [String] = []
            var entrySkipped = diarySkippedMedia[id] ?? 0
            for tag in diaryTags[id] ?? [] {
                if tag.count > maxTagLength {
                    entrySkipped += 1
                } else {
                    tags.append(tag)
                }
            }
            let address = (row["address"] as? String ?? "").trimmed
            let location = (row["location"] as? String ?? "").trimmed
            let locationName: String?
            if !address.isEmpty {
                locationName = address
            } else if !location.isEmpty {
                locationName = location
            } else {
                locationName = nil
            }
            // weather／mood 非默认值计未导（条10）：映射未公开，
            // 不猜键；-1／0 是样本默认，不计。
            if let weather = intValue(row["weather"]),
               weather != -1, weather != 0 {
                entrySkipped += 1
            }
            if let mood = intValue(row["mood"]), mood != -1 {
                entrySkipped += 1
            }
            var entry = ImportEntry(
                createdAtMs: Int(createdAtMs), tzName: "Asia/Shanghai", title: title, content: content,
                tags: tags, locationName: locationName, locationDistrict: nil, locationRegion: nil,
                locationCountry: nil, latitude: nil, longitude: nil,
                photos: diaryPhotos[id] ?? [], skippedMedia: entrySkipped)
            if shouldMapBooks, let bookId = stringValue(row["book_id"]) {
                if bookNames[bookId] != nil {
                    entry.sourceEntryId = id
                    usedBookIds.insert(bookId)
                    bookAssignments.append(
                        BearyExportCollections.BookAssignment(
                            entryId: id, bookId: "durian-book-" + bookId,
                            updatedAt: Int64(createdAtMs)))
                } else {
                    unmappedBookEntries += 1
                }
            }
            entries.append(entry)
        }
        entries.sort { $0.createdAtMs < $1.createdAtMs }
        var result = ParseResult(
            kind: .durian, entries: entries,
            skippedEntries: skippedEntries,
            skippedMedia: batchSkipped + unmappedBookEntries)
        if shouldMapBooks, !bookAssignments.isEmpty {
            var payload = BearyExportCollections.Payload()
            payload.books = usedBookIds.sorted().compactMap { bookId in
                guard let name = bookNames[bookId] else { return nil }
                return BearyDiaryBook(
                    id: "durian-book-" + bookId, name: name,
                    coverTheme: "none",
                    createdAt: Double(entries.first?.createdAtMs ?? 0) / 1000,
                    updatedAt: Double(entries.first?.createdAtMs ?? 0) / 1000,
                    sortOrder: 0)
            }
            payload.bookAssignments = bookAssignments
            result.collections = payload
        }
        return result
    }

    private static func isDeleted(_ value: Any?) -> Bool {
        if let number = value as? Int64 { return number != 0 }
        if let number = value as? Double { return number != 0 }
        if let text = value as? String {
            return ["1", "true", "yes"].contains(text.lowercased())
        }
        return false
    }

    /// create_time 可能是毫秒／秒数字，也可能是日期字符串。
    private static func durianDateMs(_ value: Any?) -> Int64? {
        if let ms = normalizedMs(intValue(value)) { return ms }
        if let text = value as? String,
           let date = parseDate(text, timeZone: TimeZone(identifier: "Asia/Shanghai") ?? .current) {
            return Int64(date.timeIntervalSince1970 * 1000)
        }
        return nil
    }

    private static func intValue(_ value: Any?) -> Int64? {
        if let number = value as? Int64 { return number }
        if let number = value as? Double { return number.safeInt64 }
        if let text = value as? String { return Int64(text) ?? Double(text)?.safeInt64 }
        return nil
    }

    /// id 列类型不一（TEXT／INTEGER 都见过）：统一成字符串再对表。
    private static func stringValue(_ value: Any?) -> String? {
        if let text = value as? String { return text }
        if let number = value as? Int64 { return String(number) }
        if let number = value as? Double { return number.safeInt64.map(String.init) }
        return nil
    }

    /// create_time 毫秒为主；量级像秒（< 10^11）时按秒放大，不猜微秒。
    private static func normalizedMs(_ value: Int64?) -> Int64? {
        return value?.normalizedMsFromSecondsIfNeeded
    }

    /// Quill delta JSON 抽纯文本：ops 里 insert 为字符串的段顺序拼接。
    private static func quillText(_ json: String) -> String {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) else { return "" }
        let ops: [[String: Any]]
        if let dict = object as? [String: Any], let list = dict["ops"] as? [[String: Any]] {
            ops = list
        } else if let list = object as? [[String: Any]] {
            ops = list
        } else {
            return ""
        }
        return ops.compactMap { $0["insert"] as? String }.joined()
    }
}

/// 榴莲数据库只读打开器：ZIP 解压产物已有临时文件时直接
/// SQLITE_OPEN_READONLY 打开（不整库读进内存再写一份）；只有内存
/// 字节来源才先写临时文件。释放时关闭，自建临时文件一并删，解压
/// 临时目录归 ParseResult 清理。库本身绝不写入。
private final class DurianDatabase {
    private var db: OpaquePointer?
    private let tempURL: URL?

    init?(entry: BearyDiaryImport.ZipReader.FileEntry) {
        let url: URL
        if let fileURL = entry.fileURL {
            url = fileURL
            tempURL = nil
        } else {
            let temp = BearyPaths.temporary
                .appendingPathComponent("durian-import-\(UUID().uuidString).db")
            do {
                try entry.data.write(to: temp)
            } catch {
                return nil
            }
            url = temp
            tempURL = temp
        }
        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              let opened = handle else {
            sqlite3_close(handle)
            if let tempURL = tempURL {
                try? FileManager.default.removeItem(at: tempURL)
            }
            return nil
        }
        db = opened
    }

    deinit {
        if let db = db {
            sqlite3_close(db)
        }
        if let tempURL = tempURL {
            try? FileManager.default.removeItem(at: tempURL)
        }
    }

    enum ReadError: Error { case failed }

    /// 表／列缺失时返回 nil 兼容旧版；只有正常读完才能返回行（包括空数组）。
    /// 中途失败必须抛出，避免可选表的 ?? [] 吞掉错误。
    func query(_ sql: String) throws -> [[String: Any]]? {
        guard let db = db else { throw ReadError.failed }
        var stmt: OpaquePointer?
        let status = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        if status == SQLITE_ERROR { return nil }
        guard status == SQLITE_OK, let statement = stmt else { throw ReadError.failed }
        defer { sqlite3_finalize(statement) }
        var rows: [[String: Any]] = []
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { return rows }
            guard step == SQLITE_ROW else { throw ReadError.failed }
            var row: [String: Any] = [:]
            for index in 0..<sqlite3_column_count(statement) {
                guard let nameC = sqlite3_column_name(statement, index) else { throw ReadError.failed }
                let name = String(cString: nameC)
                switch sqlite3_column_type(statement, index) {
                case SQLITE_TEXT:
                    guard let textC = sqlite3_column_text(statement, index) else { throw ReadError.failed }
                    row[name] = String(cString: textC)
                case SQLITE_INTEGER:
                    row[name] = sqlite3_column_int64(statement, index)
                case SQLITE_FLOAT:
                    row[name] = sqlite3_column_double(statement, index)
                default:
                    break
                }
            }
            rows.append(row)
        }
    }
}
