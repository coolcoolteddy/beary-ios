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
/// - weather／mood：榴莲的 weather 是未公开映射的整型代码、mood 全 -1，
///   不猜映射，不导；comment／attachment 两表本包为空，不导。
/// - images_grid 不是 JSON，不用；image 表是图片的唯一依据。
///
/// 时区口径（2026-12-10 对真实导出文件核实，见 verify_durian.py）：
/// create_time 是真 UTC 毫秒——46 张图的 image.create_time 按
/// Asia/Shanghai 解出的墙钟，与文件名里嵌的时间戳（yyyyMMddHHmmss）
/// 全在 2 秒内，UTC 墙钟则差约 8 小时。写库时的本地时区就是
/// Asia/Shanghai，所以 tzName 固定 "Asia/Shanghai"；日键按它算。
extension BearyDiaryImport {

    static func parseDurian(files: [ZipReader.FileEntry]) -> ParseResult? {
        // 库可嵌套在文件夹里（整包再套一层）：取层级最浅的那个，
        // 避免误拿深层备份库；照片认库同目录的 image/，根目录 image/ 兜底。
        let dbCandidates = files.filter {
            ($0.name.lowercased() as NSString).lastPathComponent == "app_database.db"
        }.sorted {
            $0.name.components(separatedBy: "/").count < $1.name.components(separatedBy: "/").count
        }
        guard let dbEntry = dbCandidates.first,
              let database = DurianDatabase(entry: dbEntry) else { return nil }
        let dbDir = (dbEntry.name.lowercased() as NSString).deletingLastPathComponent
        let imagePrefix = dbDir.isEmpty ? "image/" : dbDir + "/image/"
        var imageFiles: [String: PhotoSource] = [:]
        for file in files {
            let lower = file.name.lowercased()
            if lower.hasPrefix(imagePrefix) {
                imageFiles["image/" + String(lower.dropFirst(imagePrefix.count))] = file.photoSource
            } else if lower.hasPrefix("image/"), imageFiles[lower] == nil {
                imageFiles[lower] = file.photoSource
            }
        }
        var tagNames: [String: String] = [:]
        for row in database.query("SELECT id, name FROM tag") ?? [] {
            if let id = row["id"] as? String, let name = row["name"] as? String {
                tagNames[id] = name
            }
        }
        var diaryTags: [String: [String]] = [:]
        for row in database.query("SELECT diary_id, tag_id FROM relation_diary_tag") ?? [] {
            guard let diaryId = row["diary_id"] as? String,
                  let tagId = row["tag_id"] as? String,
                  let name = tagNames[tagId] else { continue }
            diaryTags[diaryId, default: []].append(name)
        }
        var diaryPhotos: [String: [PhotoSource]] = [:]
        var diarySkippedMedia: [String: Int] = [:]
        for row in database.query("SELECT diary_id, name FROM image ORDER BY create_time ASC") ?? [] {
            guard let diaryId = row["diary_id"] as? String,
                  let name = row["name"] as? String else { continue }
            if diaryPhotos[diaryId, default: []].count >= maxPhotosPerEntry {
                diarySkippedMedia[diaryId, default: 0] += 1
                continue
            }
            guard let photo = imageFiles["image/" + name.lowercased()] else {
                diarySkippedMedia[diaryId, default: 0] += 1
                continue
            }
            diaryPhotos[diaryId, default: []].append(photo)
        }
        var entries: [ImportEntry] = []
        var skippedMedia = 0
        // query 返回 nil = SQL 备不出来（缺列），空数组 = 真没行；
        // 只有缺列才退核心列，全删光时绝不把已删篇捞回来。
        let diaryRows = database.query(
            "SELECT id, title, content, create_time, address, location FROM diary " +
            "WHERE deleted = 0 ORDER BY create_time ASC")
            ?? database.query(
                "SELECT id, title, content, create_time FROM diary ORDER BY create_time ASC")
            ?? []
        for row in diaryRows {
            guard let id = row["id"] as? String,
                  let createdAtMs = intValue(row["create_time"]) else { continue }
            let title = (row["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let content = (row["content"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            var tags: [String] = []
            var entrySkipped = diarySkippedMedia[id] ?? 0
            for tag in diaryTags[id] ?? [] {
                if tag.count > maxTagLength {
                    entrySkipped += 1
                } else {
                    tags.append(tag)
                }
            }
            let address = (row["address"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let location = (row["location"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let locationName: String?
            if !address.isEmpty {
                locationName = address
            } else if !location.isEmpty {
                locationName = location
            } else {
                locationName = nil
            }
            entries.append(ImportEntry(
                createdAtMs: Int(createdAtMs), tzName: "Asia/Shanghai", title: title, content: content,
                tags: tags, locationName: locationName, locationDistrict: nil, locationRegion: nil,
                locationCountry: nil, latitude: nil, longitude: nil,
                photos: diaryPhotos[id] ?? [], skippedMedia: entrySkipped))
            skippedMedia += entrySkipped
        }
        return ParseResult(kind: .durian, entries: entries, skippedEntries: 0, skippedMedia: skippedMedia)
    }

    private static func intValue(_ value: Any?) -> Int64? {
        if let number = value as? Int64 { return number }
        if let text = value as? String { return Int64(text) }
        return nil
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
            let temp = FileManager.default.temporaryDirectory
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

    /// 只读查询：返回行字典（TEXT→String，INTEGER→Int64，REAL→Double）。
    /// nil = SQL 备不出来（表／列缺失），与真没行（空数组）分开。
    func query(_ sql: String) -> [[String: Any]]? {
        guard let db = db else { return nil }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK,
              let statement = stmt else { return nil }
        defer { sqlite3_finalize(statement) }
        var rows: [[String: Any]] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            var row: [String: Any] = [:]
            for index in 0..<sqlite3_column_count(statement) {
                guard let nameC = sqlite3_column_name(statement, index) else { continue }
                let name = String(cString: nameC)
                switch sqlite3_column_type(statement, index) {
                case SQLITE_TEXT:
                    if let textC = sqlite3_column_text(statement, index) {
                        row[name] = String(cString: textC)
                    }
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
        return rows
    }
}
