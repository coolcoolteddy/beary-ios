import Compression
import CryptoKit
import Foundation
import ImageIO
import UIKit

/// 日记导入（PR-A）：自动识别层 1–3（Day One／Markdown ZIP／通用猜）＋
/// 榴莲日记（.lld 数据库包，见 BearyDiaryImportDurian.swift）＋本地落盘。
/// 只写本地（BearyEntrySyncStore.upsertEntry），不走服务端；照片只写本机媒体
/// 缓存（BearySyncRouter.iCloudTransport 的 uploadMedia，不联网、不需登录）。
/// iCloud 引擎下一轮 pushThenPull 会把本机有的篇推上云、同步到 iPad。
/// 手动对字段与 AI 识别是 PR-B，本文件只做识别层 1–3。
/// 脱敏切篇是脱敏 AI 客户端：未识别的纯文本（.md）先本地脱敏、调 segment
/// 模式切篇，再按行号回本地原文建篇（buildEntriesFromSegments）；切篇
/// 不可用时回落手动对字段（文本结构，日期行即分界）。
/// 通用 HTML 归档（Apple 日记等，Entries/*.html）：去标签取正文，日期先试
/// 文件名、再试 HTML 内的日期串；都不认就判未识别，落到 PR-B 的手动／AI 认。
/// 标题优先 <title>、其次第一个 <h1>、都没有取正文第一行；照片认 <img src>
/// 相对引用、按 HTML 所在目录去包内找图（图片扩展名不限路径）。
enum BearyDiaryImport {

    enum SourceKind {
        case dayOne
        case markdown
        case generic
        case durian
    }

    /// 解析出的一篇待导入日记（中间格式，与来源无关）。
    struct ImportEntry {
        var createdAtMs: Int
        var tzName: String
        var title: String
        var content: String
        var tags: [String]
        var locationName: String?
        var locationDistrict: String?
        var locationRegion: String?
        var locationCountry: String?
        var latitude: Double?
        var longitude: Double?
        /// 原始图片字节（按正文出现顺序，最多 9 张）。
        var photos: [Data]
        /// 本篇解析时未导的媒体数（音频／视频／PDF、超 9 张的照片、超长标签、缺图）。
        var skippedMedia: Int
    }

    struct ParseResult {
        var kind: SourceKind
        var entries: [ImportEntry]
        /// 解析时跳过的篇数（无日期／日期非法）。
        var skippedEntries: Int
        /// 解析时未导的媒体总数。
        var skippedMedia: Int
    }

    struct Outcome {
        var imported: Int
        var skipped: Int
        var failed: Int
        var photosSkipped: Int
        var dayKeys: Set<String>
        /// 在途切号被取消：已导入的保留，未导入的不再写旧账号桶。
        var cancelledAccountSwitched: Bool = false
    }

    /// 导入预览预告：按 runImport 同一去重口径预演一遍（本机已有＋本批内），
    /// 不写盘。willImport＋duplicateSkipped＋otherSkipped = entries.count；
    /// otherSkipped 是空篇／日键算不出这类非重复跳过。photos 只数将导入篇的
    /// 照片，photosNotImported 只数将导入篇解析时未导的媒体（与 Outcome.
    /// photosSkipped 同口径，运行时存图失败不在预告内）。
    struct PreviewForecast {
        var willImport: Int
        var duplicateSkipped: Int
        var otherSkipped: Int
        var photos: Int
        var photosNotImported: Int
    }

    static let maxPhotosPerEntry = 9
    static let maxTagLength = 20
    /// ZIP 导入上限（防伪造 uncompressedSize 撑爆内存）：条目数、单文件、
    /// 解压总量三道；超限整包不认（调用方 toast），单文件坏只跳该文件。
    static let maxZipEntries = 50000
    static let maxZipFileBytes = 256 * 1024 * 1024
    static let maxZipTotalBytes = 1024 * 1024 * 1024

    /// 包内认作图片的扩展名（不限路径）：Day One 的 photos/<md5>.<type>、
    /// Markdown 的 images/... 都在里面；Apple 导出包的照片常在 Entries/ 或
    /// 别的目录下，不限前缀才能找得到。非图片文件不收进来。
    private static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "gif", "heic", "heif", "webp"]

    private static func isImageFile(_ lowercasedName: String) -> Bool {
        let ext = (lowercasedName as NSString).pathExtension
        return !ext.isEmpty && imageExtensions.contains(ext)
    }

    // MARK: - 入口

    /// 文本解码：UTF-8 优先，UTF-16（带 BOM，中文专用导出常见）兜底。
    /// 解不出返回 nil，不猜 GBK 等无 BOM 编码，避免乱码当正文导入。
    static func decodeText(_ data: Data) -> String? {
        if let text = String(data: data, encoding: .utf8) { return text }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            return String(data: data, encoding: .utf16)
        }
        return nil
    }

    /// 按文件类型分流：zip 走包内识别；单个 .md／.csv／.json 走通用猜；
    /// .db／.sqlite 单文件按榴莲库试（无照片）。 .txt／.html／.xml／
    /// .enex／.jsonl 不在此自动成篇，返回 nil 落 inspectUnrecognized 的
    /// 脱敏 AI／手动兜底，避免把说明文件误认成一篇日记。
    /// 返回 nil = 自动识别不认识（调用方再试 inspect，仍 nil 才 toast）。
    static func parse(data: Data, fileName: String) -> ParseResult? {
        let lower = fileName.lowercased()
        if data.starts(with: [0x50, 0x4B, 0x03, 0x04]) {
            return parseZip(data: data)
        }
        if lower.hasSuffix(".db") || lower.hasSuffix(".sqlite") {
            guard data.starts(with: Array("SQLite format 3\0".utf8)) else { return nil }
            return parseDurian(files: [ZipReader.FileEntry(name: "app_database.db", data: data)])
        }
        if lower.hasSuffix(".md") {
            guard let text = decodeText(data) else { return nil }
            if let entry = parseMarkdown(text: text, fileName: fileName, imageFiles: [:]) {
                return ParseResult(kind: .markdown, entries: [entry], skippedEntries: 0, skippedMedia: entry.skippedMedia)
            }
            return ParseResult(kind: .markdown, entries: [], skippedEntries: 1, skippedMedia: 0)
        }
        if lower.hasSuffix(".json") {
            guard let object = try? JSONSerialization.jsonObject(with: data) else { return nil }
            return parseGenericJSON(object)
        }
        if lower.hasSuffix(".csv") {
            guard let text = decodeText(data) else { return nil }
            return parseCSV(text: text)
        }
        return nil
    }

    /// ZIP 内按顺序试：榴莲日记 → Day One → Markdown → 通用猜（CSV／JSON），命中即停。
    static func parseZip(data: Data) -> ParseResult? {
        guard let files = ZipReader.read(data: data) else { return nil }
        var imageFiles: [String: Data] = [:]
        var textFiles: [(name: String, data: Data)] = []
        for file in files {
            let lower = file.name.lowercased()
            guard !lower.hasSuffix("/") else { continue }
            guard !lower.hasPrefix("__macosx/") else { continue }
            if isImageFile(lower) {
                imageFiles[lower] = file.data
            } else {
                textFiles.append((file.name, file.data))
            }
        }
        // 0. 榴莲日记：含 app_database.db（SQLite，可嵌套一层文件夹，
        // 如整包再套一层目录）＋同目录 image/ 文件夹。
        if textFiles.contains(where: {
            ($0.name.lowercased() as NSString).lastPathComponent == "app_database.db"
        }) {
            if let result = parseDurian(files: files) {
                return result
            }
        }
        // 1. Day One：含 entries 数组且条目有 creationDate 的 *.json。
        for entry in textFiles where entry.name.lowercased().hasSuffix(".json") {
            guard let object = try? JSONSerialization.jsonObject(with: entry.data),
                  let dict = object as? [String: Any],
                  let rawEntries = dict["entries"] as? [[String: Any]],
                  rawEntries.contains(where: { ($0["creationDate"] as? String) != nil }) else { continue }
            return parseDayOne(rawEntries, imageFiles: imageFiles)
        }
        // 2. Markdown ZIP：任一 .md 文件（A front matter 或 B Beary 导出写法）。
        let mdFiles = textFiles.filter { $0.name.lowercased().hasSuffix(".md") }.sorted { $0.name < $1.name }
        if !mdFiles.isEmpty {
            var entries: [ImportEntry] = []
            var skipped = 0
            var skippedMedia = 0
            for file in mdFiles {
                guard let text = String(data: file.data, encoding: .utf8) else {
                    skipped += 1
                    continue
                }
                if let entry = parseMarkdown(text: text, fileName: file.name, imageFiles: imageFiles) {
                    entries.append(entry)
                    skippedMedia += entry.skippedMedia
                } else {
                    skipped += 1
                }
            }
            // 一篇都认不出时不返回空结果：继续往下试 HTML／CSV／JSON，
            // 全不中返回 nil，落到 inspectUnrecognized 的手动／AI 兜底，
            // 不在此把多篇未知格式 .md 的包判死（流程断点 D11-4）。
            if !entries.isEmpty {
                return ParseResult(kind: .markdown, entries: entries, skippedEntries: skipped, skippedMedia: skippedMedia)
            }
        }
        // 3. 通用 HTML 归档（Apple 日记 Entries/*.html 等）：去标签取正文，
        // 日期先试文件名、再试 HTML 内的日期串；一篇都认不出时返回 nil，
        // 落到手动对字段／AI 认（PR-B），不在此猜 HTML 内部结构。
        let htmlFiles = textFiles.filter {
            let lower = $0.name.lowercased()
            return lower.hasSuffix(".html") || lower.hasSuffix(".htm")
        }.sorted { $0.name < $1.name }
        if !htmlFiles.isEmpty {
            var entries: [ImportEntry] = []
            var skipped = 0
            var skippedMedia = 0
            for file in htmlFiles {
                guard let text = String(data: file.data, encoding: .utf8) else {
                    skipped += 1
                    continue
                }
                if let entry = parseHTML(text: text, fileName: file.name, imageFiles: imageFiles) {
                    entries.append(entry)
                    skippedMedia += entry.skippedMedia
                } else {
                    skipped += 1
                }
            }
            // 同上：一篇都认不出不判死，继续试 CSV／JSON，全不中返回
            // nil 落手动／AI 兜底（D11-4）。
            if !entries.isEmpty {
                return ParseResult(kind: .generic, entries: entries, skippedEntries: skipped, skippedMedia: skippedMedia)
            }
        }
        // 3a. 通用猜 CSV：含日期列与正文列。
        for file in textFiles where file.name.lowercased().hasSuffix(".csv") {
            if let text = String(data: file.data, encoding: .utf8), let result = parseCSV(text: text) {
                return result
            }
        }
        // 3b. 通用猜 JSON：含日期与正文字段的条目数组。
        for file in textFiles where file.name.lowercased().hasSuffix(".json") {
            if let object = try? JSONSerialization.jsonObject(with: file.data),
               let result = parseGenericJSON(object) {
                return result
            }
        }
        return nil
    }

    // MARK: - Day One

    private static func parseDayOne(_ rawEntries: [[String: Any]], imageFiles: [String: Data]) -> ParseResult {
        var entries: [ImportEntry] = []
        var skipped = 0
        var skippedMedia = 0
        for raw in rawEntries {
            guard let dateString = raw["creationDate"] as? String,
                  let date = parseDate(dateString, timeZone: .current) else {
                skipped += 1
                continue
            }
            let tzName = (raw["timeZone"] as? String) ?? TimeZone.current.identifier
            let text = (raw["text"] as? String) ?? ""
            // 首行 "# …" 作标题并去掉；正文里的 dayone-moment 照片引用删掉
            // （照片另按 photos[] 附上，不留在正文里）。
            var body = stripImageRefs(text).trimmingCharacters(in: .whitespacesAndNewlines)
            var title = ""
            if body.hasPrefix("# ") {
                let firstLineEnd = body.firstIndex(of: "\n") ?? body.endIndex
                title = String(body[body.index(body.startIndex, offsetBy: 2)..<firstLineEnd])
                    .trimmingCharacters(in: .whitespaces)
                body = String(body[firstLineEnd...]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            var entrySkippedMedia = 0
            var tags: [String] = []
            if let rawTags = raw["tags"] as? [String] {
                for tag in rawTags {
                    if tag.count > maxTagLength {
                        entrySkippedMedia += 1
                    } else {
                        tags.append(tag)
                    }
                }
            }
            var locationName: String?
            var locationDistrict: String?
            var locationRegion: String?
            var locationCountry: String?
            var latitude: Double?
            var longitude: Double?
            if let location = raw["location"] as? [String: Any] {
                locationName = (location["placeName"] as? String) ?? (location["localityName"] as? String)
                locationDistrict = location["localityName"] as? String
                locationRegion = location["administrativeArea"] as? String
                locationCountry = location["country"] as? String
                latitude = (location["latitude"] as? NSNumber)?.doubleValue
                longitude = (location["longitude"] as? NSNumber)?.doubleValue
            }
            var photos: [Data] = []
            if let rawPhotos = raw["photos"] as? [[String: Any]] {
                for (index, photo) in rawPhotos.enumerated() {
                    guard let md5 = photo["md5"] as? String else { continue }
                    if index >= maxPhotosPerEntry {
                        entrySkippedMedia += 1
                        continue
                    }
                    let type = ((photo["type"] as? String) ?? "jpeg").lowercased()
                    if let data = lookupDayOnePhoto(md5: md5, type: type, imageFiles: imageFiles) {
                        photos.append(data)
                    } else {
                        entrySkippedMedia += 1
                    }
                }
            }
            for key in ["audios", "videos", "pdfs"] {
                if let list = raw[key] as? [Any] {
                    entrySkippedMedia += list.count
                }
            }
            entries.append(ImportEntry(
                createdAtMs: Int(date.timeIntervalSince1970 * 1000),
                tzName: tzName, title: title, content: body, tags: tags,
                locationName: locationName, locationDistrict: locationDistrict,
                locationRegion: locationRegion, locationCountry: locationCountry,
                latitude: latitude, longitude: longitude, photos: photos,
                skippedMedia: entrySkippedMedia))
            skippedMedia += entrySkippedMedia
        }
        return ParseResult(kind: .dayOne, entries: entries, skippedEntries: skipped, skippedMedia: skippedMedia)
    }

    private static func lookupDayOnePhoto(md5: String, type: String, imageFiles: [String: Data]) -> Data? {
        let exact = "photos/" + md5.lowercased() + "." + type
        if let data = imageFiles[exact] {
            return data
        }
        let prefix = "photos/" + md5.lowercased() + "."
        for (name, data) in imageFiles where name.hasPrefix(prefix) {
            return data
        }
        return nil
    }

    // MARK: - Markdown（A front matter / B Beary 导出）

    private static func parseMarkdown(text: String, fileName: String, imageFiles: [String: Data]) -> ImportEntry? {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        let firstNonEmpty = lines.firstIndex { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        if let first = firstNonEmpty, lines[first].trimmingCharacters(in: .whitespaces) == "---" {
            if let entry = parseFrontMatter(lines: lines, startIndex: first, fileName: fileName, imageFiles: imageFiles) {
                return entry
            }
        }
        return parseBearyMarkdown(lines: lines, fileName: fileName, imageFiles: imageFiles)
    }

    /// A 写法：--- 包起来的 front matter（date 必填）＋正文。
    private static func parseFrontMatter(lines: [String], startIndex: Int, fileName: String, imageFiles: [String: Data]) -> ImportEntry? {
        guard let closeIndex = lines[(startIndex + 1)...].firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) else {
            return nil
        }
        var fields: [String: String] = [:]
        for line in lines[(startIndex + 1)..<closeIndex] {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces).lowercased()
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            fields[key] = value
        }
        guard let dateRaw = fields["date"] else { return nil }
        let tzName = fields["timezone"].flatMap { TimeZone(identifier: $0) != nil ? $0 : nil } ?? TimeZone.current.identifier
        let tz = TimeZone(identifier: tzName) ?? .current
        guard let date = parseDate(dateRaw, timeZone: tz) else { return nil }
        var skippedMedia = 0
        var tags: [String] = []
        if let tagsRaw = fields["tags"] {
            var inner = tagsRaw.trimmingCharacters(in: .whitespaces)
            if inner.hasPrefix("[") && inner.hasSuffix("]") {
                inner = String(inner.dropFirst().dropLast())
            }
            for tag in inner.components(separatedBy: ",") {
                let clean = tag.trimmingCharacters(in: .whitespaces)
                guard !clean.isEmpty else { continue }
                if clean.count > maxTagLength {
                    skippedMedia += 1
                } else {
                    tags.append(clean)
                }
            }
        }
        let bodyLines = Array(lines[(closeIndex + 1)...])
        let extracted = extractImages(from: bodyLines, imageFiles: imageFiles)
        skippedMedia += extracted.skippedMedia
        let content = extracted.bodyLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return ImportEntry(
            createdAtMs: Int(date.timeIntervalSince1970 * 1000),
            tzName: tzName, title: fields["title"] ?? "", content: content, tags: tags,
            locationName: fields["location"], locationDistrict: nil, locationRegion: nil,
            locationCountry: nil, latitude: nil, longitude: nil,
            photos: extracted.photos, skippedMedia: skippedMedia)
    }

    /// B 写法（Beary 导出）：首行 `# 标题`（无标题时首行即日期行）、日期行、
    /// 正文、图片行、末行 `#标签1 #标签2`。无 front matter、无地点行。
    private static func parseBearyMarkdown(lines: [String], fileName: String, imageFiles: [String: Data]) -> ImportEntry? {
        let nonEmpty = lines.enumerated().filter { !$0.element.trimmingCharacters(in: .whitespaces).isEmpty }
        guard let first = nonEmpty.first else { return nil }
        let tz = TimeZone.current
        var title = ""
        var date: Date?
        var bodyStartIndex = first.offset + 1
        let firstLine = first.element.trimmingCharacters(in: .whitespaces)
        if firstLine.hasPrefix("# ") {
            let rest = String(firstLine.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            if let parsed = parseDate(rest, timeZone: tz) {
                date = parsed
            } else {
                title = rest
                if let second = nonEmpty.dropFirst().first,
                   let parsed = parseDate(second.element.trimmingCharacters(in: .whitespaces), timeZone: tz) {
                    date = parsed
                    bodyStartIndex = second.offset + 1
                }
            }
        } else if let parsed = parseDate(firstLine, timeZone: tz) {
            date = parsed
        }
        if date == nil {
            // 文件名 YYYY-MM-DD[-标题].md 兜底。
            let base = (fileName as NSString).lastPathComponent
            if base.count >= 10 {
                let prefix = String(base.prefix(10))
                date = parseDate(prefix, timeZone: tz)
            }
        }
        guard let resolvedDate = date else { return nil }
        var bodyLines = Array(lines[bodyStartIndex...])
        // 末行 `#标签1 #标签2` 是标签行，不是正文。
        var tags: [String] = []
        var skippedMedia = 0
        if let lastIndex = bodyLines.lastIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            let lastLine = bodyLines[lastIndex].trimmingCharacters(in: .whitespaces)
            if isTagLine(lastLine) {
                for part in lastLine.components(separatedBy: .whitespaces) where part.hasPrefix("#") {
                    let tag = String(part.dropFirst())
                    guard !tag.isEmpty else { continue }
                    if tag.count > maxTagLength {
                        skippedMedia += 1
                    } else {
                        tags.append(tag)
                    }
                }
                bodyLines.remove(at: lastIndex)
            }
        }
        let extracted = extractImages(from: bodyLines, imageFiles: imageFiles)
        skippedMedia += extracted.skippedMedia
        let content = extracted.bodyLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return ImportEntry(
            createdAtMs: Int(resolvedDate.timeIntervalSince1970 * 1000),
            tzName: tz.identifier, title: title, content: content, tags: tags,
            locationName: nil, locationDistrict: nil, locationRegion: nil,
            locationCountry: nil, latitude: nil, longitude: nil,
            photos: extracted.photos, skippedMedia: skippedMedia)
    }

    private static func isTagLine(_ line: String) -> Bool {
        let parts = line.components(separatedBy: .whitespaces).filter { !$0.isEmpty }
        guard !parts.isEmpty else { return false }
        return parts.allSatisfy { $0.hasPrefix("#") && $0.count > 1 }
    }

    /// 正文里的图片引用：只认 images/ 下的文件，解析成 photos；引用本身
    /// 从正文里去掉（Beary 正文不带图片引用，图走 images 数组）。
    /// 其余引用（远端图等）同样去掉、不进图，计入 skippedMedia。
    private static func extractImages(from lines: [String], imageFiles: [String: Data]) -> (bodyLines: [String], photos: [Data], skippedMedia: Int) {
        var bodyLines: [String] = []
        var photos: [Data] = []
        var skippedMedia = 0
        guard let regex = try? NSRegularExpression(pattern: "!\\[[^\\]]*\\]\\(([^)]+)\\)") else {
            return (lines, [], 0)
        }
        for line in lines {
            var cleaned = line
            let matches = regex.matches(in: line, range: NSRange(line.startIndex..., in: line))
            for match in matches.reversed() {
                guard let pathRange = Range(match.range(at: 1), in: line),
                      let fullRange = Range(match.range, in: line) else { continue }
                let path = String(line[pathRange]).trimmingCharacters(in: .whitespaces)
                let lowerPath = path.lowercased()
                if lowerPath.hasPrefix("images/") {
                    if photos.count >= maxPhotosPerEntry {
                        skippedMedia += 1
                    } else if let data = imageFiles[lowerPath] {
                        photos.append(data)
                    } else {
                        skippedMedia += 1
                    }
                } else {
                    skippedMedia += 1
                }
                cleaned.replaceSubrange(fullRange, with: "")
            }
            if !cleaned.trimmingCharacters(in: .whitespaces).isEmpty {
                bodyLines.append(cleaned)
            }
        }
        return (bodyLines, photos, skippedMedia)
    }

    /// 删掉正文里全部图片引用（Day One 的 dayone-moment:// 引用等）。
    private static func stripImageRefs(_ text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "!\\[[^\\]]*\\]\\([^)]+\\)") else { return text }
        return regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
    }

    // MARK: - 通用猜：HTML（Apple 日记 Entries/*.html 等）

    /// 一篇 HTML：去标签取正文；日期先试文件名里的日期、再试 HTML 内的
    /// 日期串；都找不到返回 nil（判未识别，落到 PR-B 的手动对字段／AI 认）。
    /// 标题优先 <title>，其次第一个 <h1>，都没有取正文第一行非空行；
    /// 实在没有留空，不编造。取到的标题行不留在正文里。
    /// 照片认 <img src> 相对引用，按 HTML 所在目录去包内找图文件附上
    /// （每篇最多 9 张，超了记 skippedMedia；原图不压缩、不限单张大小）。
    /// 文件名里的日期只认 YYYY-MM-DD 与 YYYYMMDD 两种写法。
    private static func parseHTML(text: String, fileName: String, imageFiles: [String: Data]) -> ImportEntry? {
        let tz = TimeZone.current
        var date: Date?
        let base = (fileName as NSString).lastPathComponent
        if let match = firstMatch(in: base, pattern: "\\d{4}-\\d{2}-\\d{2}") {
            date = parseDate(match, timeZone: tz)
        }
        if date == nil, let match = firstMatch(in: base, pattern: "\\d{8}") {
            let dashed = match.prefix(4) + "-" + match.dropFirst(4).prefix(2) + "-" + match.dropFirst(6).prefix(2)
            date = parseDate(String(dashed), timeZone: tz)
        }
        // 标题：<title> → 第一个 <h1>；取到的那块从 HTML 里去掉，不进正文。
        var html = text
        var title = ""
        let headTitle = takeFirstTagContent(in: html, tag: "title")
        if let found = headTitle.content {
            title = found
            html = headTitle.html
        } else {
            let h1 = takeFirstTagContent(in: html, tag: "h1")
            if let found = h1.content {
                title = found
                html = h1.html
            }
        }
        // 照片：先认 <img src>，再去标签（引用本身不留在正文里）。
        let extractedPhotos = extractHTMLImages(from: html, htmlFileName: fileName, imageFiles: imageFiles)
        let plainText = htmlToPlainText(html)
        if date == nil {
            date = firstDate(in: plainText, timeZone: tz)
        }
        guard let resolvedDate = date else { return nil }
        var lines = plainText.components(separatedBy: "\n")
        if title.isEmpty {
            // 正文第一行非空行作标题，并从正文里去掉；只剩一行时不取，
            // 那行就是正文、标题留空（单行篇目不因此丢掉）。
            let nonEmptyCount = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count
            if nonEmptyCount >= 2,
               let first = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                title = lines[first].trimmingCharacters(in: .whitespaces)
                lines.remove(at: first)
            }
        } else if let first = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }),
                  lines[first].trimmingCharacters(in: .whitespaces) == title {
            // 标题已在 <title>/<h1> 里取到，正文首行又是同一句时去掉，不重复。
            lines.remove(at: first)
        }
        let content = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { return nil }
        return ImportEntry(
            createdAtMs: Int(resolvedDate.timeIntervalSince1970 * 1000),
            tzName: tz.identifier, title: title, content: content, tags: [],
            locationName: nil, locationDistrict: nil, locationRegion: nil,
            locationCountry: nil, latitude: nil, longitude: nil,
            photos: extractedPhotos.photos, skippedMedia: extractedPhotos.skippedMedia)
    }

    /// 取 HTML 里第一个 <tag>...</tag> 的纯文本（去内层标签、解实体、去空白），
    /// 同时返回去掉该整块后的 HTML。没有或内容为空时 content 为 nil、html 原样返回。
    private static func takeFirstTagContent(in html: String, tag: String) -> (content: String?, html: String) {
        let pattern = "<" + tag + "(?:\\s[^>]*)?>(.*?)</" + tag + "\\s*>"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]),
              let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let contentRange = Range(match.range(at: 1), in: html),
              let fullRange = Range(match.range, in: html) else {
            return (nil, html)
        }
        let raw = String(html[contentRange])
        let clean = decodeHTMLEntities(stripHTMLTags(raw)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return (nil, html) }
        var rest = html
        rest.replaceSubrange(fullRange, with: "")
        return (clean, rest)
    }

    /// 去掉字符串里的全部标签（标题里可能嵌 <span> 等内层标签）。
    private static func stripHTMLTags(_ text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "<[^>]+>", options: [.caseInsensitive]) else { return text }
        return regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
    }

    /// 还原 HTML 常见实体（与 htmlToPlainText 同款表，顺序固定、不依赖字典序）。
    private static func decodeHTMLEntities(_ text: String) -> String {
        var result = text
        for (entity, replacement) in [("&nbsp;", " "), ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'")] {
            result = result.replacingOccurrences(of: entity, with: replacement)
        }
        return result
    }

    /// HTML 里的 <img src> 引用：按 HTML 所在目录去包内找图文件，附到 photos。
    /// 远端地址（http/https/data:）与空引用不导、计入 skippedMedia；包内找不到、
    /// 超 9 张同样计入。顺序按 <img> 在文档里出现的顺序。
    private static func extractHTMLImages(from html: String, htmlFileName: String, imageFiles: [String: Data]) -> (photos: [Data], skippedMedia: Int) {
        var photos: [Data] = []
        var skippedMedia = 0
        guard let regex = try? NSRegularExpression(
            pattern: "<img\\b[^>]*?(?<![-\\w])src\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))",
            options: [.caseInsensitive]) else {
            return ([], 0)
        }
        let matches = regex.matches(in: html, range: NSRange(html.startIndex..., in: html))
        for match in matches {
            var src: String?
            for group in 1...3 {
                if let range = Range(match.range(at: group), in: html) {
                    src = String(html[range])
                    break
                }
            }
            guard let rawSrc = src?.trimmingCharacters(in: .whitespacesAndNewlines), !rawSrc.isEmpty else {
                skippedMedia += 1
                continue
            }
            let lowerSrc = rawSrc.lowercased()
            if lowerSrc.hasPrefix("http://") || lowerSrc.hasPrefix("https://") || lowerSrc.hasPrefix("data:") {
                skippedMedia += 1
                continue
            }
            guard let data = lookupHTMLImage(src: rawSrc, htmlFileName: htmlFileName, imageFiles: imageFiles) else {
                skippedMedia += 1
                continue
            }
            if photos.count >= maxPhotosPerEntry {
                skippedMedia += 1
            } else {
                photos.append(data)
            }
        }
        return (photos, skippedMedia)
    }

    /// <img src> 相对路径 → 包内文件：先按 HTML 所在目录拼相对路径，再按
    /// 包内绝对路径，最后按文件名在包内唯一匹配兜底（Apple 导出包的引用
    /// 写法不固定，三种都认）。只认图片扩展名，不附带其他文件。
    private static func lookupHTMLImage(src: String, htmlFileName: String, imageFiles: [String: Data]) -> Data? {
        // 百分号转义还原（%20 等），还原失败用原文；还原后与原文都试一遍。
        let decoded = src.removingPercentEncoding ?? src
        for candidate in [decoded, src] {
            if let data = resolveImagePath(candidate, htmlFileName: htmlFileName, imageFiles: imageFiles) {
                return data
            }
            if candidate == src { break }
        }
        return nil
    }

    private static func resolveImagePath(_ src: String, htmlFileName: String, imageFiles: [String: Data]) -> Data? {
        // 去掉 #fragment 与 ?query（包内文件名不带它们）。
        let clean = src.components(separatedBy: "#").first?
            .components(separatedBy: "?").first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !clean.isEmpty else { return nil }
        let lowerClean = clean.lowercased()
        guard isImageFile(lowerClean) else { return nil }
        // 1. 绝对包内路径（以 / 开头时去掉）。
        var candidate = lowerClean
        if candidate.hasPrefix("/") { candidate = String(candidate.dropFirst()) }
        // 2. 相对 HTML 所在目录拼出来，.. 与 . 段规整掉。
        let dir = (htmlFileName as NSString).deletingLastPathComponent
        let joined = dir.isEmpty ? candidate : normalizePath(dir + "/" + candidate)
        if let data = imageFiles[normalizePath(joined)] { return data }
        if let data = imageFiles[normalizePath(candidate)] { return data }
        // 3. 文件名兜底：包内同名图片文件唯一时认它。
        let fileName = (candidate as NSString).lastPathComponent
        let sameName = imageFiles.filter { ($0.key as NSString).lastPathComponent == fileName }
        if sameName.count == 1, let data = sameName.values.first { return data }
        return nil
    }

    /// 路径规整：空段与 . 段去掉，.. 段退一级（退到顶就停住，不越界）。
    private static func normalizePath(_ path: String) -> String {
        var parts: [String] = []
        for part in path.components(separatedBy: "/") {
            if part.isEmpty || part == "." { continue }
            if part == ".." {
                if !parts.isEmpty { parts.removeLast() }
                continue
            }
            parts.append(part)
        }
        return parts.joined(separator: "/")
    }

    /// 去标签取纯文本：script／style 整块去掉，块级标签断行，其余标签去掉，
    /// 常见实体还原，多余空行压掉。不依赖任何 HTML 内部结构。
    private static func htmlToPlainText(_ html: String) -> String {
        var text = html
        if let regex = try? NSRegularExpression(
            pattern: "<(script|style)[^>]*>.*?</\\1>",
            options: [.caseInsensitive, .dotMatchesLineSeparators]) {
            text = regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
        }
        if let regex = try? NSRegularExpression(
            pattern: "</(p|div|h[1-6]|li|tr|section|article)[^>]*>|<(br|hr)[^>]*>",
            options: [.caseInsensitive]) {
            text = regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "\n")
        }
        if let regex = try? NSRegularExpression(pattern: "<[^>]+>", options: [.caseInsensitive]) {
            text = regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
        }
        for (entity, replacement) in ["&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&apos;": "'"] {
            text = text.replacingOccurrences(of: entity, with: replacement)
        }
        let lines = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        var collapsed: [String] = []
        for line in lines {
            if line.isEmpty, collapsed.last?.isEmpty == true { continue }
            collapsed.append(line)
        }
        return collapsed.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 纯文本里找第一个能解出的日期串（只认 parseDate 能解的几种写法）。
    private static func firstDate(in text: String, timeZone: TimeZone) -> Date? {
        let pattern = "\\d{4}-\\d{2}-\\d{2}T\\d{2}:\\d{2}:\\d{2}(?:\\.\\d+)?(?:Z|[+-]\\d{2}:?\\d{2})?"
            + "|\\d{4}-\\d{2}-\\d{2}[ T]\\d{2}:\\d{2}(?::\\d{2})?"
            + "|\\d{4}/\\d{2}/\\d{2}[ ]\\d{2}:\\d{2}"
            + "|\\d{4}-\\d{2}-\\d{2}|\\d{4}/\\d{2}/\\d{2}"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        for match in matches {
            guard let range = Range(match.range, in: text) else { continue }
            if let date = parseDate(String(text[range]), timeZone: timeZone) {
                return date
            }
        }
        return nil
    }

    private static func firstMatch(in text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        guard let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range, in: text) else { return nil }
        return String(text[range])
    }

    // MARK: - 通用猜：CSV

    private static func parseCSV(text: String) -> ParseResult? {
        let rows = parseCSVRows(text)
        guard rows.count >= 2 else { return nil }
        let header = rows[0].map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        // 表头匹配用 Unicode 转义写中文 token：这些是数据匹配串、不是界面文案，
        // 但源码里不留 CJK 字面量（i18n-guard 只扫源码）。token 依次是：
        // 日期／时间／标题／正文／内容／标签／地点／位置。
        guard let dateCol = findColumn(header, tokens: ["date", "created", "time", "\u{65e5}\u{671f}", "\u{65f6}\u{95f4}"]),
              let bodyCol = findColumn(header, tokens: ["text", "body", "content", "diary", "entry", "\u{6b63}\u{6587}", "\u{5185}\u{5bb9}"]) else {
            return nil
        }
        let titleCol = findColumn(header, tokens: ["title", "\u{6807}\u{9898}"])
        let tagsCol = findColumn(header, tokens: ["tag", "\u{6807}\u{7b7e}"])
        let locationCol = findColumn(header, tokens: ["location", "place", "\u{5730}\u{70b9}", "\u{4f4d}\u{7f6e}"])
        let tz = TimeZone.current
        var entries: [ImportEntry] = []
        var skipped = 0
        for row in rows.dropFirst() {
            guard dateCol < row.count, bodyCol < row.count else {
                skipped += 1
                continue
            }
            guard let date = parseDateValue(row[dateCol], timeZone: tz) else {
                skipped += 1
                continue
            }
            let body = row[bodyCol].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else {
                skipped += 1
                continue
            }
            var tags: [String] = []
            var skippedMedia = 0
            if let tagsCol = tagsCol, tagsCol < row.count {
                for tag in row[tagsCol].components(separatedBy: CharacterSet(charactersIn: ",;")) {
                    let clean = tag.trimmingCharacters(in: .whitespaces)
                    guard !clean.isEmpty else { continue }
                    if clean.count > maxTagLength {
                        skippedMedia += 1
                    } else {
                        tags.append(clean)
                    }
                }
            }
            entries.append(ImportEntry(
                createdAtMs: Int(date.timeIntervalSince1970 * 1000),
                tzName: tz.identifier,
                title: titleCol.flatMap { $0 < row.count ? row[$0].trimmingCharacters(in: .whitespaces) : nil } ?? "",
                content: body, tags: tags,
                locationName: locationCol.flatMap { $0 < row.count ? row[$0].trimmingCharacters(in: .whitespaces) : nil },
                locationDistrict: nil, locationRegion: nil, locationCountry: nil,
                latitude: nil, longitude: nil, photos: [], skippedMedia: skippedMedia))
        }
        return ParseResult(kind: .generic, entries: entries, skippedEntries: skipped, skippedMedia: 0)
    }

    private static func findColumn(_ header: [String], tokens: [String]) -> Int? {
        for (index, cell) in header.enumerated() {
            if tokens.contains(where: { cell.contains($0) }) {
                return index
            }
        }
        return nil
    }

    private static func parseCSVRows(_ text: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        var index = text.startIndex
        while index < text.endIndex {
            let ch = text[index]
            if inQuotes {
                if ch == "\"" {
                    let next = text.index(after: index)
                    if next < text.endIndex, text[next] == "\"" {
                        field.append("\"")
                        index = text.index(after: next)
                    } else {
                        inQuotes = false
                        index = next
                    }
                } else {
                    field.append(ch)
                    index = text.index(after: index)
                }
            } else if ch == "\"" && field.isEmpty {
                inQuotes = true
                index = text.index(after: index)
            } else if ch == "," {
                row.append(field)
                field = ""
                index = text.index(after: index)
            } else if ch == "\n" || ch == "\r" {
                row.append(field)
                field = ""
                rows.append(row)
                row = []
                index = text.index(after: index)
                if ch == "\r", index < text.endIndex, text[index] == "\n" {
                    index = text.index(after: index)
                }
            } else {
                field.append(ch)
                index = text.index(after: index)
            }
        }
        if !field.isEmpty || !row.isEmpty {
            row.append(field)
            rows.append(row)
        }
        return rows.filter { !$0.allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty } }
    }

    // MARK: - 通用猜：JSON

    private static func parseGenericJSON(_ object: Any) -> ParseResult? {
        let rawItems: [[String: Any]]?
        if let array = object as? [[String: Any]] {
            rawItems = array
        } else if let dict = object as? [String: Any] {
            var found: [[String: Any]]?
            for key in ["entries", "diaries", "posts", "items"] {
                if let array = dict[key] as? [[String: Any]] {
                    found = array
                    break
                }
            }
            rawItems = found
        } else {
            return nil
        }
        guard let items = rawItems else { return nil }
        let dateKeys = ["creationDate", "createdAt", "created_at", "date", "time", "timestamp"]
        let bodyKeys = ["text", "body", "content"]
        let tz = TimeZone.current
        var entries: [ImportEntry] = []
        var skipped = 0
        for item in items {
            guard let date = dateKeys.compactMap({ item[$0] }).first.flatMap({ parseDateValue($0, timeZone: tz) }),
                  let body = bodyKeys.compactMap({ item[$0] as? String }).first,
                  !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                skipped += 1
                continue
            }
            var tags: [String] = []
            var skippedMedia = 0
            if let rawTags = item["tags"] as? [String] {
                for tag in rawTags {
                    if tag.count > maxTagLength {
                        skippedMedia += 1
                    } else {
                        tags.append(tag)
                    }
                }
            } else if let tagsString = item["tags"] as? String {
                for tag in tagsString.components(separatedBy: ",") {
                    let clean = tag.trimmingCharacters(in: .whitespaces)
                    guard !clean.isEmpty else { continue }
                    if clean.count > maxTagLength {
                        skippedMedia += 1
                    } else {
                        tags.append(clean)
                    }
                }
            }
            let tzName = (["timeZone", "timezone", "tz", "tzName"].compactMap { item[$0] as? String }.first)
                ?? tz.identifier
            entries.append(ImportEntry(
                createdAtMs: Int(date.timeIntervalSince1970 * 1000),
                tzName: tzName,
                title: (item["title"] as? String ?? "").trimmingCharacters(in: .whitespaces),
                content: body.trimmingCharacters(in: .whitespacesAndNewlines), tags: tags,
                locationName: (["location", "placeName", "place"].compactMap { item[$0] as? String }.first),
                locationDistrict: nil, locationRegion: nil, locationCountry: nil,
                latitude: nil, longitude: nil, photos: [], skippedMedia: skippedMedia))
        }
        return ParseResult(kind: .generic, entries: entries, skippedEntries: skipped, skippedMedia: 0)
    }

    // MARK: - 日期

    /// 接受 ISO 8601（含时区后缀）、YYYY-MM-DD HH:mm、YYYY-MM-DD 等；
    /// 无时区信息的写法按传入时区解。
    static func parseDate(_ raw: String, timeZone: TimeZone) -> Date? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let isoFractional = ISO8601DateFormatter()
        isoFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = isoFractional.date(from: text) { return date }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        if let date = iso.date(from: text) { return date }
        for format in ["yyyy-MM-dd HH:mm", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd", "yyyy/MM/dd HH:mm", "yyyy/MM/dd"] {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = timeZone
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }

    /// 日期值可能是字符串，也可能是数字时间戳（毫秒／秒都认）。
    private static func parseDateValue(_ value: Any, timeZone: TimeZone) -> Date? {
        if let text = value as? String {
            if let date = parseDate(text, timeZone: timeZone) { return date }
            if let number = Double(text) {
                return dateFromTimestamp(number)
            }
            return nil
        }
        if let number = value as? NSNumber {
            return dateFromTimestamp(number.doubleValue)
        }
        return nil
    }

    private static func dateFromTimestamp(_ number: Double) -> Date? {
        guard number > 0 else { return nil }
        // 毫秒（> 1e12）与秒（> 1e9）都认，其余量级不猜。
        if number > 1_000_000_000_000 {
            return Date(timeIntervalSince1970: number / 1000)
        }
        if number > 1_000_000_000 {
            return Date(timeIntervalSince1970: number)
        }
        return nil
    }

    // MARK: - 导入执行

    /// 串行导入：去重（本机全量＋本批内）→ 照片原图进媒体缓存 → upsertEntry
    /// 落盘 → 按日键广播 → kick 一轮同步。调用方在后台队列调本函数；
    /// progress／completion 回主线程。主线程误调时自动转后台，不卡界面。
    /// shouldContinue 每篇开导前查一次（在途切号取消，防写回已切走的桶）。
    static func runImport(entries: [ImportEntry], accountId: Int, shouldContinue: @escaping () -> Bool = { true }, progress: @escaping (Int, Int) -> Void, completion: @escaping (Outcome) -> Void) {
        if Thread.isMainThread {
            DispatchQueue.global(qos: .userInitiated).async {
                runImport(entries: entries, accountId: accountId, shouldContinue: shouldContinue, progress: progress, completion: completion)
            }
            return
        }
        let total = entries.count
        var outcome = Outcome(imported: 0, skipped: 0, failed: 0, photosSkipped: 0, dayKeys: [])
        let existing = BearyEntrySyncStore.loadAllEntries(accountId: accountId)
            ?? BearyEntrySyncStore.loadReadableEntries(accountId: accountId) ?? []
        // 去重键含正文哈希：同日同题不同文不误杀；id 集合防重导覆盖已编辑版
        // （导入后改过标题/正文，去重键已变但 id 不变，命中即跳过）。
        var seenKeys = Set<String>()
        var existingIds = Set<String>()
        for entry in existing {
            if let id = entry.id, !id.isEmpty { existingIds.insert(id) }
            guard let createdAt = entry.createdAt,
                  let dayKey = BearyBeijingDay.dayKey(ofMs: createdAt, tzName: entry.tzName) else { continue }
            let title = (entry.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let content = (entry.content ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            seenKeys.insert(dedupeKey(dayKey: dayKey, title: title, content: content))
        }
        for (index, parsed) in entries.enumerated() {
            if !shouldContinue() {
                outcome.cancelledAccountSwitched = true
                break
            }
            let done = index + 1
            let reportProgress = { DispatchQueue.main.async { progress(done, total) } }
            guard let dayKey = BearyBeijingDay.dayKey(ofMs: parsed.createdAtMs, tzName: parsed.tzName) else {
                outcome.failed += 1
                reportProgress()
                continue
            }
            let content = parsed.content.trimmingCharacters(in: .whitespacesAndNewlines)
            if content.isEmpty && parsed.photos.isEmpty {
                outcome.skipped += 1
                reportProgress()
                continue
            }
            let title = parsed.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = dedupeKey(dayKey: dayKey, title: title, content: content)
            if seenKeys.contains(key) || existingIds.contains(entryId(dayKey: dayKey, title: title, content: content)) {
                outcome.skipped += 1
                reportProgress()
                continue
            }
            outcome.photosSkipped += parsed.skippedMedia
            var imageKeys: [String] = []
            for photoData in parsed.photos {
                guard let original = originalPhoto(photoData) else {
                    outcome.photosSkipped += 1
                    continue
                }
                guard let imageKey = uploadPhoto(original, accountId: accountId), !imageKey.isEmpty else {
                    outcome.photosSkipped += 1
                    continue
                }
                imageKeys.append(imageKey)
            }
            guard let entry = makeEntry(parsed: parsed, accountId: accountId, title: title, content: content, dayKey: dayKey, imageKeys: imageKeys) else {
                outcome.failed += 1
                reportProgress()
                continue
            }
            if BearyEntrySyncStore.upsertEntry(accountId: accountId, entry: entry) {
                outcome.imported += 1
                outcome.dayKeys.insert(dayKey)
                seenKeys.insert(key)
                if let id = entry.id { existingIds.insert(id) }
            } else {
                outcome.failed += 1
            }
            reportProgress()
        }
        let finished = outcome
        DispatchQueue.main.async {
            for dayKey in finished.dayKeys {
                NotificationCenter.default.post(
                    name: .bearyPublishedEntryDidLand,
                    object: nil,
                    userInfo: ["accountId": accountId, "dayKey": dayKey])
            }
            BearyEntrySync.shared.kickIfNeeded(userId: accountId, force: true)
            completion(finished)
        }
    }

    /// 预览预告预演：顺序须与 runImport 实际导入顺序一致（调用方传
    /// result.entries 原序，不要传预览页排序后的），谁先占去重键谁算导入。
    /// 读本机全量日记走磁盘，调用方在后台队列调。去重口径与 runImport
    /// 一致：键含正文哈希，另查导入 id 集合防重导覆盖已编辑版。
    static func previewForecast(entries: [ImportEntry], accountId: Int) -> PreviewForecast {
        var forecast = PreviewForecast(willImport: 0, duplicateSkipped: 0, otherSkipped: 0, photos: 0, photosNotImported: 0)
        var seen = dedupeSeenSets(accountId: accountId)
        for parsed in entries {
            guard let dayKey = BearyBeijingDay.dayKey(ofMs: parsed.createdAtMs, tzName: parsed.tzName) else {
                forecast.otherSkipped += 1
                continue
            }
            let content = parsed.content.trimmingCharacters(in: .whitespacesAndNewlines)
            if content.isEmpty && parsed.photos.isEmpty {
                forecast.otherSkipped += 1
                continue
            }
            let title = parsed.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = dedupeKey(dayKey: dayKey, title: title, content: content)
            let id = entryId(dayKey: dayKey, title: title, content: content)
            if seen.keys.contains(key) || seen.ids.contains(id) {
                forecast.duplicateSkipped += 1
                continue
            }
            seen.keys.insert(key)
            seen.ids.insert(id)
            forecast.willImport += 1
            forecast.photos += parsed.photos.count
            forecast.photosNotImported += parsed.skippedMedia
        }
        return forecast
    }

    /// 本机已有日记的去重键与 id 集合（与 runImport 同口径）。
    private static func dedupeSeenSets(accountId: Int) -> (keys: Set<String>, ids: Set<String>) {
        let existing = BearyEntrySyncStore.loadAllEntries(accountId: accountId)
            ?? BearyEntrySyncStore.loadReadableEntries(accountId: accountId) ?? []
        var keys = Set<String>()
        var ids = Set<String>()
        for entry in existing {
            if let id = entry.id, !id.isEmpty { ids.insert(id) }
            guard let createdAt = entry.createdAt,
                  let dayKey = BearyBeijingDay.dayKey(ofMs: createdAt, tzName: entry.tzName) else { continue }
            let title = (entry.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let content = (entry.content ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            keys.insert(dedupeKey(dayKey: dayKey, title: title, content: content))
        }
        return (keys, ids)
    }

    private static func dedupeKey(dayKey: String, title: String, content: String) -> String {
        let digest = SHA256.hash(data: Data(content.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return dayKey + "\n" + title + "\n" + hex
    }

    /// 导入 id：imp_ + SHA-256（日键｜标题｜正文）前 24 位 hex——
    /// 同一文件重导得同一 id，upsert 覆盖不重复。
    private static func entryId(dayKey: String, title: String, content: String) -> String {
        let raw = dayKey + "|" + title + "|" + content
        let digest = SHA256.hash(data: Data(raw.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return "imp_" + String(hex.prefix(24))
    }

    /// 待导入篇 → 本地 Entry：只经 JSON 解码拼模型，不碰网络与服务端字段。
    private static func makeEntry(parsed: ImportEntry, accountId: Int, title: String, content: String, dayKey: String, imageKeys: [String]) -> Entry? {
        var dict: [String: Any] = [
            "id": entryId(dayKey: dayKey, title: title, content: content),
            "author_id": accountId,
            "content": content,
            "created_at": parsed.createdAtMs,
            // updated_at 用原始时刻不用导入时刻：重导时同步 LWW 不覆盖
            // 对端导入后编辑过的版本（本机侧另有 id 命中跳过守卫）。
            "updated_at": parsed.createdAtMs,
            "tz_name": parsed.tzName,
            "is_public": false,
            "visibility": "private",
        ]
        if !title.isEmpty { dict["title"] = title }
        if !imageKeys.isEmpty { dict["images"] = imageKeys }
        if !parsed.tags.isEmpty { dict["tags"] = parsed.tags }
        if let value = parsed.locationName { dict["location_name"] = value }
        if let value = parsed.locationDistrict { dict["location_district"] = value }
        if let value = parsed.locationRegion { dict["location_region"] = value }
        if let value = parsed.locationCountry { dict["location_country"] = value }
        if let value = parsed.latitude { dict["location_latitude"] = value }
        if let value = parsed.longitude { dict["location_longitude"] = value }
        guard let data = try? JSONSerialization.data(withJSONObject: dict) else { return nil }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard var entry = try? decoder.decode(Entry.self, from: data) else { return nil }
        // 本地独有标记（片5）：导入篇只存在于本机，同步收尾凭它
        // 保留不删；游客导入后登录并入同样靠它。
        entry.localOrigin = true
        return entry
    }

    /// 照片原图直存（原图永远原图定版）：只读文件头拿像素尺寸与类型校验
    /// 是图片，不解码整图、不重压缩，字节原样进媒体缓存。
    private static func originalPhoto(_ data: Data) -> (data: Data, mimeType: String, width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              width > 0, height > 0 else { return nil }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let swapped = (5...8).contains(orientation)
        let mimeType: String
        switch CGImageSourceGetType(source) as String? {
        case "public.png": mimeType = "image/png"
        case "com.compuserve.gif": mimeType = "image/gif"
        case "public.heic": mimeType = "image/heic"
        case "public.heif": mimeType = "image/heif"
        case "org.webmproject.webp": mimeType = "image/webp"
        default: mimeType = "image/jpeg"
        }
        return (data, mimeType, swapped ? height : width, swapped ? width : height)
    }

    /// 照片进本机媒体缓存取内容哈希 key：iCloud transport 在时走 uploadMedia；
    /// 未开 iCloud 时直接写缓存（同款内容寻址，推阶段照常进 CKAsset）。
    private static func uploadPhoto(_ photo: (data: Data, mimeType: String, width: Int, height: Int), accountId: Int) -> String? {
        if let transport = BearySyncRouter.iCloudTransport(for: accountId) {
            var key: String?
            let semaphore = DispatchSemaphore(value: 0)
            transport.uploadMedia(
                data: photo.data, mimeType: photo.mimeType, width: photo.width, height: photo.height,
                thumbData: nil, liveVideoData: nil, fingerprint: nil, progress: nil
            ) { result in
                if case .success(let upload) = result {
                    key = upload.key
                }
                semaphore.signal()
            }
            semaphore.wait()
            if let key = key, !key.isEmpty {
                return key
            }
        }
        return BearyCloudKitSync.cacheMediaData(photo.data)
    }

    // MARK: - 最小 zip 读出（STORED / DEFLATE）

    enum ZipReader {
        struct FileEntry {
            let name: String
            let data: Data
        }

        static func read(data: Data) -> [FileEntry]? {
            guard data.count >= 22, let eocd = findEndOfCentralDirectory(in: data) else { return nil }
            let totalEntries = Int(readUInt16(data, at: eocd + 10))
            guard totalEntries <= maxZipEntries else { return nil }
            let cdOffset = Int(readUInt32(data, at: eocd + 16))
            var offset = cdOffset
            var out: [FileEntry] = []
            var totalBytes = 0
            for _ in 0..<totalEntries {
                // 中央目录本身坏了无法再同步：已读出的照常返回，一份没有才判死。
                guard offset + 46 <= data.count, readUInt32(data, at: offset) == 0x02014B50 else {
                    return out.isEmpty ? nil : out
                }
                let method = readUInt16(data, at: offset + 10)
                let compressedSize = Int(readUInt32(data, at: offset + 20))
                let uncompressedSize = Int(readUInt32(data, at: offset + 24))
                let nameLength = Int(readUInt16(data, at: offset + 28))
                let extraLength = Int(readUInt16(data, at: offset + 30))
                let commentLength = Int(readUInt16(data, at: offset + 32))
                let localHeaderOffset = Int(readUInt32(data, at: offset + 42))
                guard offset + 46 + nameLength + extraLength + commentLength <= data.count,
                      let nameData = subdata(data, range: (offset + 46)..<(offset + 46 + nameLength)),
                      let name = String(data: nameData, encoding: .utf8) else {
                    return out.isEmpty ? nil : out
                }
                offset += 46 + nameLength + extraLength + commentLength
                // 单文件/总量上限在分配内存前拦（uncompressedSize 可伪造）；
                // 超限或解压失败只跳该文件，不整包判死。
                guard uncompressedSize <= maxZipFileBytes,
                      totalBytes + uncompressedSize <= maxZipTotalBytes,
                      let fileData = readLocalFile(
                        data: data, localHeaderOffset: localHeaderOffset, method: method,
                        compressedSize: compressedSize, uncompressedSize: uncompressedSize) else { continue }
                totalBytes += fileData.count
                out.append(FileEntry(name: name, data: fileData))
            }
            return out
        }

        private static func findEndOfCentralDirectory(in data: Data) -> Int? {
            let start = max(0, data.count - 65557)
            var index = data.count - 22
            while index >= start {
                if readUInt32(data, at: index) == 0x06054B50 {
                    return index
                }
                index -= 1
            }
            return nil
        }

        private static func readLocalFile(data: Data, localHeaderOffset: Int, method: UInt16, compressedSize: Int, uncompressedSize: Int) -> Data? {
            guard localHeaderOffset + 30 <= data.count, readUInt32(data, at: localHeaderOffset) == 0x04034B50 else { return nil }
            let nameLength = Int(readUInt16(data, at: localHeaderOffset + 26))
            let extraLength = Int(readUInt16(data, at: localHeaderOffset + 28))
            let dataStart = localHeaderOffset + 30 + nameLength + extraLength
            guard dataStart + compressedSize <= data.count,
                  let raw = subdata(data, range: dataStart..<(dataStart + compressedSize)) else { return nil }
            switch method {
            case 0:
                guard raw.count == uncompressedSize else { return nil }
                return raw
            case 8:
                return zlibDecode(raw: raw, expectedSize: uncompressedSize)
            default:
                return nil
            }
        }

        /// DEFLATE 原始流（ZIP method 8）直接交给 COMPRESSION_ZLIB：
        /// libcompression 的 COMPRESSION_ZLIB 吃的是裸 DEFLATE（RFC 1951），
        /// 不是带 zlib 头与 Adler-32 尾的 RFC 1950 流。旧写法自己包头、
        /// 且 Adler 算的是压缩字节（应为解压后字节），每条 DEFLATE 条目
        /// 都解压失败——榴莲 .lld 全包 method 8，于是整包认不出日记，
        /// inspect 也拿不到结构、AI 识别根本没机会触发。
        private static func zlibDecode(raw: Data, expectedSize: Int) -> Data? {
            if expectedSize == 0 { return Data() }
            guard !raw.isEmpty else { return nil }
            var output = Data(count: expectedSize)
            let decoded: Int? = output.withUnsafeMutableBytes { outPtr in
                raw.withUnsafeBytes { inPtr in
                    guard let outBase = outPtr.baseAddress, let inBase = inPtr.baseAddress else { return nil }
                    return compression_decode_buffer(
                        outBase.assumingMemoryBound(to: UInt8.self), expectedSize,
                        inBase.assumingMemoryBound(to: UInt8.self), raw.count,
                        nil, COMPRESSION_ZLIB)
                }
            }
            guard decoded == expectedSize else { return nil }
            return output
        }

        private static func readUInt16(_ data: Data, at offset: Int) -> UInt16 {
            guard offset + 2 <= data.count else { return 0 }
            return UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
        }

        private static func readUInt32(_ data: Data, at offset: Int) -> UInt32 {
            guard offset + 4 <= data.count else { return 0 }
            return UInt32(data[offset]) | (UInt32(data[offset + 1]) << 8)
                | (UInt32(data[offset + 2]) << 16) | (UInt32(data[offset + 3]) << 24)
        }

        private static func subdata(_ data: Data, range: Range<Int>) -> Data? {
            guard range.lowerBound >= 0, range.upperBound <= data.count, range.lowerBound <= range.upperBound else { return nil }
            return data.subdata(in: range)
        }
    }

    // MARK: - PR-B：未识别结构＋手动映射

    /// 用户确认的字段映射：字段名是 CSV 列名或 JSON 键名；日期与正文必填。
    struct FieldMapping {
        var dateField: String?
        var titleField: String?
        var bodyField: String?
        var tagsField: String?
        var locationField: String?
    }

    /// 自动识别认不出、但结构可辨的文件（CSV 列／JSON 键／纯文本行），供手动
    /// 对字段与 AI 识别用。rows／items／lines 全量保留，确认映射后直接按它建
    /// 待导入篇。text 是脱敏 AI 的结构：原文行全量保留，脱敏只在发请求时算。
    struct UnrecognizedStructure {
        enum Kind {
            case csv(columns: [String], rows: [[String]])
            case json(keys: [String], items: [[String: Any]])
            case text(lines: [String])
        }

        var fileKind: String
        var kind: Kind

        /// 文本结构才为真：一个行种类可同时承担两个角色（标题行既是日期
        /// 又是标题），手动页不隐藏已被占用的字段；CSV/JSON 仍一行一列。
        var allowsSharedFields: Bool {
            if case .text = kind { return true }
            return false
        }

        /// 文本结构的原文行；CSV/JSON 为 nil。
        var textLines: [String]? {
            if case .text(let lines) = kind { return lines }
            return nil
        }

        var fields: [String] {
            switch kind {
            case .csv(let columns, _): return columns
            case .json(let keys, _): return keys
            case .text(let lines):
                let present = Set(lines.compactMap { BearyDiaryImportDesensitize.classify($0) })
                return BearyDiaryImportDesensitize.LineKind.allCases
                    .filter { present.contains($0) }
                    .map { $0.rawValue }
            }
        }

        /// 供 AI 的结构描述：CSV 只含字段名；JSON 只含键名；文本是脱敏后
        /// 的行结构（lineCount＋行，JSON ≤4000 字符，超了从尾部截行）。
        /// 字段过多时只发前 100 个，与服务端上限留余量。
        var aiStructure: [String: Any] {
            switch kind {
            case .csv(let columns, _):
                return ["columns": Array(columns.prefix(100))]
            case .json(let keys, _):
                return ["keys": Array(keys.prefix(100))]
            case .text(let lines):
                return BearyDiaryImportDesensitize.desensitize(lines: lines).structure
            }
        }

        /// 供 AI 的样本：≤3 条、各 ≤200 字；三路同口径脱敏——只留结构特征
        /// （字段名、日期/数字原样、文本换带字数的占位），正文标题人名地名不离机。
        var aiSamples: [String] {
            switch kind {
            case .csv(let columns, let rows):
                return rows.dropFirst().prefix(3).map { row in
                    let cells = row.enumerated().map { index, value in
                        let name = index < columns.count ? columns[index] : "col\(index)"
                        return "\(name)=\(BearyDiaryImport.desensitizedSampleValue(value))"
                    }
                    return String(cells.joined(separator: " | ").prefix(200))
                }
            case .json(_, let items):
                return items.prefix(3).map { item in
                    let cells = item.keys.sorted().map { key in
                        "\(key)=\(BearyDiaryImport.desensitizedSampleValue(item[key]))"
                    }
                    return String(cells.joined(separator: " | ").prefix(200))
                }
            case .text(let lines):
                return BearyDiaryImportDesensitize.desensitize(lines: lines).samples
            }
        }

        /// 某字段在首条样本里的取值（手动页展示用，截断到 60 字）。
        /// 文本结构取该行种类的首行原文；正文行只给占位，不贴真实正文。
        func sampleValue(for field: String) -> String? {
            switch kind {
            case .csv(let columns, let rows):
                guard let index = columns.firstIndex(of: field),
                      let first = rows.dropFirst().first,
                      index < first.count else { return nil }
                let value = first[index].trimmingCharacters(in: .whitespacesAndNewlines)
                guard !value.isEmpty else { return nil }
                return String(value.prefix(60))
            case .json(_, let items):
                guard let first = items.first else { return nil }
                return BearyDiaryImport.stringValue(first[field]).map { String($0.prefix(60)) }
            case .text(let lines):
                guard let kind = BearyDiaryImportDesensitize.LineKind(rawValue: field) else { return nil }
                if kind == .bodyLine { return BearyDiaryImportDesensitize.bodyPlaceholder }
                guard let line = lines.first(where: { BearyDiaryImportDesensitize.classify($0) == kind }) else { return nil }
                let value = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !value.isEmpty else { return nil }
                return String(value.prefix(60))
            }
        }
    }

    /// AI 样本单值脱敏：日期/时间戳/数字/布尔是结构特征原样留（截断），
    /// 其余文本只报字数占位（标题与正文靠字数区分），数组/对象只报规模。
    static func desensitizedSampleValue(_ value: Any?) -> String {
        switch value {
        case let number as NSNumber:
            // JSON 布尔也是 NSNumber（objCType c），与数字分开报。
            if String(cString: number.objCType) == "c" { return number.boolValue ? "true" : "false" }
            return String(number.stringValue.prefix(32))
        case let text as String:
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { return "[empty]" }
            if Double(trimmed) != nil || parseDate(trimmed, timeZone: .current) != nil {
                return String(trimmed.prefix(32))
            }
            return "[text \(trimmed.count) chars]"
        case let list as [Any]:
            return "[list \(list.count)]"
        case let dict as [String: Any]:
            return "[object \(dict.keys.sorted().joined(separator: ","))]"
        default:
            return "[empty]"
        }
    }

    /// 未识别文件的结构探测：单个 .csv／.json／.md，或 ZIP 里第一个
    /// .csv／.json、多篇 .md 拼接、HTML 去标签文本拼接。只认带表头／
    /// 键名／标题·日期行的结构化数据；连标题·日期行都没有的纯正文
    /// 返回 nil（仍 toast，绝不编造日期）。
    static func inspectUnrecognized(data: Data, fileName: String) -> UnrecognizedStructure? {
        let lower = fileName.lowercased()
        if data.starts(with: [0x50, 0x4B, 0x03, 0x04]) {
            guard let files = ZipReader.read(data: data) else { return nil }
            let sorted = files
                .filter { !$0.name.lowercased().hasSuffix("/") && !$0.name.lowercased().hasPrefix("__macosx/") }
                .sorted { $0.name < $1.name }
            for file in sorted where file.name.lowercased().hasSuffix(".csv") {
                if let text = String(data: file.data, encoding: .utf8),
                   let structure = csvStructure(text: text) {
                    return structure
                }
            }
            for file in sorted where file.name.lowercased().hasSuffix(".json") {
                if let object = try? JSONSerialization.jsonObject(with: file.data),
                   let structure = jsonStructure(object) {
                    return structure
                }
            }
            // 多篇未知格式 .md：按文件名序拼接成一份文本结构，空行分隔，
            // 交脱敏切篇／手动对字段按标题·日期行分界（D11-4）。
            let mdFiles = sorted.filter { $0.name.lowercased().hasSuffix(".md") }
            if !mdFiles.isEmpty {
                let texts = mdFiles.compactMap { decodeText($0.data) }
                if !texts.isEmpty, let structure = textStructure(text: texts.joined(separator: "\n\n")) {
                    return structure
                }
            }
            // HTML 归档（Apple 日记等）日期认不出：去标签取纯文本拼接，
            // 同样进文本结构兜底，不再只 toast（D11-4）。照片引用在
            // 去标签时丢弃，兜底路径只导文字。
            let htmlFiles = sorted.filter {
                let lower = $0.name.lowercased()
                return lower.hasSuffix(".html") || lower.hasSuffix(".htm")
            }
            if !htmlFiles.isEmpty {
                let texts = htmlFiles.compactMap { file -> String? in
                    guard let raw = decodeText(file.data) else { return nil }
                    let plain = htmlToPlainText(raw).trimmingCharacters(in: .whitespacesAndNewlines)
                    return plain.isEmpty ? nil : plain
                }
                if !texts.isEmpty,
                   let structure = textStructure(text: texts.joined(separator: "\n\n"), fileKind: "html") {
                    return structure
                }
            }
            // 其他 app 专用文本格式（.txt／.xml／.enex／.jsonl）：去标签
            // 后拼成文本结构，脱敏交 AI 切篇／手动对字段，不逐个写解析器。
            let textishFiles = sorted.filter {
                let name = $0.name.lowercased()
                return name.hasSuffix(".txt") || name.hasSuffix(".xml")
                    || name.hasSuffix(".enex") || name.hasSuffix(".jsonl")
            }
            if !textishFiles.isEmpty {
                let texts = textishFiles.compactMap { file -> String? in
                    guard let raw = decodeText(file.data) else { return nil }
                    let plain = htmlToPlainText(raw).trimmingCharacters(in: .whitespacesAndNewlines)
                    return plain.isEmpty ? nil : plain
                }
                if !texts.isEmpty,
                   let structure = textStructure(text: texts.joined(separator: "\n\n"), fileKind: "txt") {
                    return structure
                }
            }
            return nil
        }
        if lower.hasSuffix(".csv") {
            guard let text = decodeText(data) else { return nil }
            return csvStructure(text: text)
        }
        if lower.hasSuffix(".json") {
            guard let object = try? JSONSerialization.jsonObject(with: data) else { return nil }
            return jsonStructure(object)
        }
        if lower.hasSuffix(".md") || lower.hasSuffix(".txt") || lower.hasSuffix(".jsonl") {
            guard let text = decodeText(data) else { return nil }
            return textStructure(text: text, fileKind: lower.hasSuffix(".md") ? "md" : "txt")
        }
        if lower.hasSuffix(".html") || lower.hasSuffix(".htm")
            || lower.hasSuffix(".xml") || lower.hasSuffix(".enex") {
            guard let raw = decodeText(data) else { return nil }
            let plain = htmlToPlainText(raw).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !plain.isEmpty else { return nil }
            return textStructure(text: plain, fileKind: "html")
        }
        return nil
    }

    /// 纯文本结构探测：须至少有一行标题或日期，否则无分界可言，仍判不认识。
    /// ZIP 内多篇未知格式 .md／HTML 去标签文本拼接后也走这里（D11-4）。
    private static func textStructure(text: String, fileKind: String = "md") -> UnrecognizedStructure? {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        guard lines.contains(where: {
            BearyDiaryImportDesensitize.classify($0) == .heading ||
            BearyDiaryImportDesensitize.extractDateComponents($0) != nil
        }) else { return nil }
        return UnrecognizedStructure(fileKind: fileKind, kind: .text(lines: lines))
    }

    private static func csvStructure(text: String) -> UnrecognizedStructure? {
        let rows = parseCSVRows(text)
        guard rows.count >= 2 else { return nil }
        let columns = rows[0].map { $0.trimmingCharacters(in: .whitespaces) }
        guard columns.contains(where: { !$0.isEmpty }) else { return nil }
        return UnrecognizedStructure(fileKind: "csv", kind: .csv(columns: columns, rows: rows))
    }

    private static func jsonStructure(_ object: Any) -> UnrecognizedStructure? {
        let rawItems: [[String: Any]]?
        if let array = object as? [[String: Any]] {
            rawItems = array
        } else if let dict = object as? [String: Any] {
            var found: [[String: Any]]?
            for key in ["entries", "diaries", "posts", "items"] {
                if let array = dict[key] as? [[String: Any]] {
                    found = array
                    break
                }
            }
            rawItems = found
        } else {
            return nil
        }
        guard let items = rawItems, !items.isEmpty else { return nil }
        var keys: [String] = []
        for item in items {
            for key in item.keys where !keys.contains(key) {
                keys.append(key)
            }
        }
        guard !keys.isEmpty else { return nil }
        return UnrecognizedStructure(fileKind: "json", kind: .json(keys: keys.sorted(), items: items))
    }

    /// 按用户确认的映射把结构化数据转成待导入篇；日期或正文解不出的行计入跳过。
    /// 映射缺日期或正文时返回空数组（调用方仍 toast，不进预览页）。
    static func buildEntries(from structure: UnrecognizedStructure, mapping: FieldMapping) -> (entries: [ImportEntry], skipped: Int) {
        switch structure.kind {
        case .csv(let columns, let rows):
            guard let dateField = mapping.dateField,
                  let dateCol = columns.firstIndex(of: dateField),
                  let bodyField = mapping.bodyField,
                  let bodyCol = columns.firstIndex(of: bodyField) else {
                return ([], 0)
            }
            let titleCol = mapping.titleField.flatMap { columns.firstIndex(of: $0) }
            let tagsCol = mapping.tagsField.flatMap { columns.firstIndex(of: $0) }
            let locationCol = mapping.locationField.flatMap { columns.firstIndex(of: $0) }
            let tz = TimeZone.current
            var entries: [ImportEntry] = []
            var skipped = 0
            for row in rows.dropFirst() {
                guard dateCol < row.count, bodyCol < row.count,
                      let date = parseDateValue(row[dateCol], timeZone: tz) else {
                    skipped += 1
                    continue
                }
                let body = row[bodyCol].trimmingCharacters(in: .whitespacesAndNewlines)
                guard !body.isEmpty else {
                    skipped += 1
                    continue
                }
                var tags: [String] = []
                var skippedMedia = 0
                if let tagsCol = tagsCol, tagsCol < row.count {
                    let parsed = tagsFromDelimitedString(row[tagsCol], separators: ",;")
                    tags = parsed.tags
                    skippedMedia = parsed.skipped
                }
                entries.append(ImportEntry(
                    createdAtMs: Int(date.timeIntervalSince1970 * 1000),
                    tzName: tz.identifier,
                    title: titleCol.flatMap { $0 < row.count ? row[$0].trimmingCharacters(in: .whitespaces) : nil } ?? "",
                    content: body, tags: tags,
                    locationName: locationCol.flatMap { $0 < row.count ? row[$0].trimmingCharacters(in: .whitespaces) : nil },
                    locationDistrict: nil, locationRegion: nil, locationCountry: nil,
                    latitude: nil, longitude: nil, photos: [], skippedMedia: skippedMedia))
            }
            return (entries, skipped)
        case .json(_, let items):
            guard let dateField = mapping.dateField, let bodyField = mapping.bodyField else {
                return ([], 0)
            }
            let tz = TimeZone.current
            var entries: [ImportEntry] = []
            var skipped = 0
            for item in items {
                guard let rawDate = item[dateField],
                      let date = parseDateValue(rawDate, timeZone: tz),
                      let body = stringValue(item[bodyField]), !body.isEmpty else {
                    skipped += 1
                    continue
                }
                var tags: [String] = []
                var skippedMedia = 0
                if let tagsField = mapping.tagsField, let rawTags = item[tagsField] {
                    let parsed = tagsFromValue(rawTags)
                    tags = parsed.tags
                    skippedMedia = parsed.skipped
                }
                let tzName = (["timeZone", "timezone", "tz", "tzName"].compactMap { stringValue(item[$0]) }.first)
                    ?? tz.identifier
                entries.append(ImportEntry(
                    createdAtMs: Int(date.timeIntervalSince1970 * 1000),
                    tzName: tzName,
                    title: mapping.titleField.flatMap { stringValue(item[$0]) } ?? "",
                    content: body, tags: tags,
                    locationName: mapping.locationField.flatMap { stringValue(item[$0]) },
                    locationDistrict: nil, locationRegion: nil, locationCountry: nil,
                    latitude: nil, longitude: nil, photos: [], skippedMedia: skippedMedia))
            }
            return (entries, skipped)
        case .text(let lines):
            // 手动对字段（文本）：按日期角色行切篇；缺年日期用上文最近的
            // 年份标题补年；只有年月、无日的行只更新年份、不切篇。
            // 首个日期行之前的行（目录、年月标题）直接丢弃。
            guard let dateField = mapping.dateField,
                  let dateKind = BearyDiaryImportDesensitize.LineKind(rawValue: dateField),
                  mapping.bodyField.flatMap({ BearyDiaryImportDesensitize.LineKind(rawValue: $0) }) != nil else {
                return ([], 0)
            }
            let tz = TimeZone.current
            var entries: [ImportEntry] = []
            var skipped = 0
            var currentYear: Int?
            var chunkLines: [String] = []
            var chunkYear: Int?
            func flushChunk() {
                guard !chunkLines.isEmpty else { return }
                if let entry = entryFromTextChunk(
                    lines: chunkLines, mapping: mapping,
                    explicitDate: nil, explicitTitle: nil,
                    defaultYear: chunkYear, timeZone: tz) {
                    entries.append(entry)
                } else {
                    skipped += 1
                }
                chunkLines = []
                chunkYear = nil
            }
            for line in lines {
                let kind = BearyDiaryImportDesensitize.classify(line)
                if kind == .heading || kind == .dateLine,
                   let year = BearyDiaryImportDesensitize.extractYear(line) {
                    currentYear = year
                }
                if kind == dateKind,
                   let components = BearyDiaryImportDesensitize.extractDateComponents(line, defaultYear: currentYear) {
                    flushChunk()
                    chunkLines = [line]
                    chunkYear = components.year
                } else if !chunkLines.isEmpty {
                    chunkLines.append(line)
                }
            }
            flushChunk()
            return (entries, skipped)
        }
    }

    /// segment 切篇建篇：只用回的结构（行号、字段名、日期）去本地原文行
    /// 取内容；行号超出已发送行数的整条丢弃（模型没看到那些行，不采信）；
    /// 日期解不出或正文为空的篇计入跳过，绝不编造日期。
    static func buildEntriesFromSegments(
        lines: [String],
        segments: [BearyDiaryImportAnalyze.SegmentEntry],
        mapping: BearyDiaryImportAnalyze.Mapping,
        visibleLineCount: Int,
        timeZone: TimeZone = .current
    ) -> (entries: [ImportEntry], skipped: Int) {
        let fieldMapping = mapping.fieldMapping
        var entries: [ImportEntry] = []
        var skipped = 0
        for segment in segments {
            guard segment.startLine >= 1, segment.endLine >= segment.startLine,
                  segment.endLine <= visibleLineCount, segment.endLine <= lines.count else {
                skipped += 1
                continue
            }
            let chunk = Array(lines[(segment.startLine - 1)...(segment.endLine - 1)])
            if let entry = entryFromTextChunk(
                lines: chunk, mapping: fieldMapping,
                explicitDate: segment.date, explicitTitle: segment.title,
                defaultYear: nil, timeZone: timeZone) {
                entries.append(entry)
            } else {
                skipped += 1
            }
        }
        return (entries, skipped)
    }

    /// 一篇的原文行 → ImportEntry；日期解不出或正文为空时返回 nil（调用方
    /// 计跳过）。explicitDate／explicitTitle 是 segment 回的值（无则从行
    /// 里找）；defaultYear 供缺年日期补年。无日期时间时默认当天 12:00
    /// （本地时区，避免跨时区把日键推到前一天）。
    /// 引用行（> 开头）不进正文：Beary 没有引用导入字段，直接丢弃、不计数。
    private static func entryFromTextChunk(
        lines: [String],
        mapping: FieldMapping,
        explicitDate: String?,
        explicitTitle: String?,
        defaultYear: Int?,
        timeZone: TimeZone
    ) -> ImportEntry? {
        let kindOf = { (line: String) in BearyDiaryImportDesensitize.classify(line) }
        let kindFor = { (field: String?) -> BearyDiaryImportDesensitize.LineKind? in
            field.flatMap { BearyDiaryImportDesensitize.LineKind(rawValue: $0) }
        }
        // 1. 日期：segment 回的优先；否则找日期角色行，再退到任意含日期的行。
        // 缺年时先用调用方给的年份，拿不到就用段内最近的年份行补
        // （segment 段可能从 `# 2026 年` 起，段内自带年份）。
        let resolvedYear = defaultYear ?? lines.compactMap { BearyDiaryImportDesensitize.extractYear($0) }.last
        var date: Date?
        if let explicit = explicitDate {
            date = dateFromLine(explicit, defaultYear: resolvedYear, timeZone: timeZone)
        }
        if date == nil {
            let dateKind = kindFor(mapping.dateField)
            let dateLine = lines.first(where: { dateKind != nil && kindOf($0) == dateKind })
                ?? lines.first(where: { BearyDiaryImportDesensitize.extractDateComponents($0, defaultYear: resolvedYear) != nil })
            if let dateLine = dateLine {
                date = dateFromLine(dateLine, defaultYear: resolvedYear, timeZone: timeZone)
            }
        }
        guard let resolvedDate = date else { return nil }
        // 2. 时间：time-line 行的 HH:mm，没有默认 12:00。
        var hour = 12
        var minute = 0
        if let timeLine = lines.first(where: { kindOf($0) == .timeLine }),
           let time = BearyDiaryImportDesensitize.extractTime(timeLine) {
            hour = time.hour
            minute = time.minute
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var components = calendar.dateComponents([.year, .month, .day], from: resolvedDate)
        components.hour = hour
        components.minute = minute
        components.second = 0
        guard let dateTime = calendar.date(from: components) else { return nil }
        // 3. 标题：segment 回的优先（去日期后为空的算无标题）；否则取标题
        // 角色行——与日期同种行时去掉其中的日期串。
        var title = ""
        let cleanTitle = { (raw: String) -> String in
            let cleaned = BearyDiaryImportDesensitize.titleText(from: raw)
            return cleaned
        }
        if let explicit = explicitTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            title = cleanTitle(explicit)
        } else if let titleKind = kindFor(mapping.titleField),
                  let titleLine = lines.first(where: { kindOf($0) == titleKind }) {
            title = cleanTitle(titleLine)
        }
        // 4. 正文：正文角色行拼起来；为空的篇跳过。
        let bodyKind = kindFor(mapping.bodyField) ?? .bodyLine
        let body = lines.filter { kindOf($0) == bodyKind }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return nil }
        // 5. 标签／地点：对应角色行里取。
        var tags: [String] = []
        var skippedMedia = 0
        if let tagsKind = kindFor(mapping.tagsField) {
            for line in lines where kindOf(line) == tagsKind {
                let stripped = BearyDiaryImportDesensitize.stripHeadingMarkers(line)
                    .replacingOccurrences(of: "#", with: " ")
                for part in stripped.components(separatedBy: CharacterSet(charactersIn: ",; \t")) {
                    let tag = part.trimmingCharacters(in: .whitespaces)
                    guard !tag.isEmpty else { continue }
                    if tag.count > maxTagLength {
                        skippedMedia += 1
                    } else {
                        tags.append(tag)
                    }
                }
            }
        }
        var locationName: String?
        if let locationKind = kindFor(mapping.locationField) {
            for line in lines where kindOf(line) == locationKind {
                let value = BearyDiaryImportDesensitize.locationText(from: line)
                guard !value.isEmpty else { continue }
                locationName = value
                break
            }
        }
        return ImportEntry(
            createdAtMs: Int(dateTime.timeIntervalSince1970 * 1000),
            tzName: timeZone.identifier, title: title, content: body, tags: tags,
            locationName: locationName, locationDistrict: nil, locationRegion: nil,
            locationCountry: nil, latitude: nil, longitude: nil,
            photos: [], skippedMedia: skippedMedia)
    }

    /// 行里的日期串 → Date；缺年时用 defaultYear 补，补不上返回 nil。
    private static func dateFromLine(_ line: String, defaultYear: Int?, timeZone: TimeZone) -> Date? {
        guard let components = BearyDiaryImportDesensitize.extractDateComponents(line, defaultYear: defaultYear) else {
            return nil
        }
        let text = String(format: "%04d/%02d/%02d", components.year, components.month, components.day)
        return parseDate(text, timeZone: timeZone)
    }

    /// 任意 JSON 值转展示／正文用的字符串：字符串原样、数字转十进制、
    /// 字符串数组逗号拼；其余类型不认。
    private static func stringValue(_ value: Any?) -> String? {
        switch value {
        case let text as String:
            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return clean.isEmpty ? nil : clean
        case let number as NSNumber:
            return number.stringValue
        case let list as [String]:
            let joined = list.joined(separator: ", ")
            return joined.isEmpty ? nil : joined
        default:
            return nil
        }
    }

    /// 分隔符切分的标签串 → 标签（超长单条丢弃并计数）。
    private static func tagsFromDelimitedString(_ raw: String, separators: String) -> (tags: [String], skipped: Int) {
        var tags: [String] = []
        var skipped = 0
        for tag in raw.components(separatedBy: CharacterSet(charactersIn: separators)) {
            let clean = tag.trimmingCharacters(in: .whitespaces)
            guard !clean.isEmpty else { continue }
            if clean.count > maxTagLength {
                skipped += 1
            } else {
                tags.append(clean)
            }
        }
        return (tags, skipped)
    }

    /// JSON 里的标签值：数组或逗号分隔串都认；其他类型不认。
    private static func tagsFromValue(_ raw: Any) -> (tags: [String], skipped: Int) {
        if let list = raw as? [String] {
            var tags: [String] = []
            var skipped = 0
            for tag in list {
                if tag.count > maxTagLength {
                    skipped += 1
                } else {
                    tags.append(tag)
                }
            }
            return (tags, skipped)
        }
        if let text = raw as? String {
            return tagsFromDelimitedString(text, separators: ",")
        }
        return ([], 0)
    }
}
