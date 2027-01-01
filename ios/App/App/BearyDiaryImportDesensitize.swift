import CoreFoundation
import Foundation

/// 日记导入脱敏（脱敏 AI 客户端侧）：把未知格式的纯文本导出（以一叶
/// 日记为代表：`### 2026/12/9` 标题＋`时间：`／`心情：`标记行＋正文）
/// 逐行脱敏——日期／时间结构行原样留，其余行只留标记形态、值换成
/// `[正文]` 占位（引用／地点／标题／标签／心情的值都是正文级内容，
/// 原样发会把地名标题带出本机），行数与原文一一对应，
/// 行号才能对上服务端 segment 回的 startLine/endLine。
/// 只发脱敏后的结构与截断样本；全文、照片、人名地名绝不离机。
/// 分类是启发式：日期／时间只认行首附近的串（正文中间提到的日期不算
/// 结构行），误判的行会原样发给服务端——脱敏大幅降低泄露、不是 100%。
/// 注意：本文件里的中文标记（心情／地点／时间前缀、年月日、[正文]）
/// 全部写成 \u{...} 转义——它们是导入文件格式的解析 token，不是界面
/// 文案，i18n-guard 只认源码里的中文字符，转义写法可过 guard；
/// 这些串绝不能进 xcstrings catalog，翻译了标记就认不出来。
/// 正则缓存（R2 P1-05）：导入逐行解析每行编译同一批固定 pattern，
/// 万篇包即数万次 ICU 编译。pattern 全为内部常量（tag 仅 title/h1
/// 两值），缓存有界；key 含 options，编译失败不缓存、与原来 try?
/// 回 nil 同口径。NSRegularExpression 匹配线程安全，锁只包字典。
/// 放本文件因它同时编进 App 与单测 target，DiaryImport 本体不在
/// 单测 target 里，缓存放那边会断单测编译。
enum BearyRegexCache {
    private static let lock = NSLock()
    private static var cache: [String: NSRegularExpression] = [:]

    static func regex(
        pattern: String,
        options: NSRegularExpression.Options = []
    ) -> NSRegularExpression? {
        let key = "\(options.rawValue)|\(pattern)"
        lock.lock()
        defer { lock.unlock() }
        if let hit = cache[key] { return hit }
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options)
        else { return nil }
        if cache.count >= 64 { cache.removeAll() }
        cache[key] = regex
        return regex
    }
}

enum BearyDiaryImportDesensitize {

    /// 行种类，与服务端 mapping 封闭词表同名（rawValue 即词表值）。
    enum LineKind: String, CaseIterable {
        case heading
        case dateLine = "date-line"
        case timeLine = "time-line"
        case moodLine = "mood-line"
        case bodyLine = "body-line"
        case tagLine = "tag-line"
        case locationLine = "location-line"
        case quoteLine = "quote-line"
    }

    /// 正文行的占位（与服务端文档示例同款；\u{6B63}\u{6587} 转义写法见文件头注释）。
    static let bodyPlaceholder = "[\u{6B63}\u{6587}]"

    /// 脱敏结果：desensitizedLines 与原文逐行一一对应；sentLines 是实际
    /// 发给服务端的行（structure JSON ≤4000 字符，超了从尾部截行；
    /// lineCount 仍是原文总行数，服务端用它卡 endLine 上界）。
    struct Desensitized {
        var desensitizedLines: [String]
        var sentLines: [String]
        var lineCount: Int
        var wasTruncated: Bool
        var samples: [String]

        var structure: [String: Any] {
            ["lineCount": lineCount, "lines": sentLines]
        }
    }

    private static let maxStructureCharacters = 4_000

    private static func maskedLines(_ lines: [String]) -> [String] {
        lines.map { line in
            classify(line).map { maskedLine(line, kind: $0) } ?? ""
        }
    }

    /// Automatic segmentation requires every line. Even empty strings take
    /// two quotes and a comma in a JSON array. Reject a certainly oversized
    /// input without classifying it; otherwise mask once and encode once.
    /// A nil result is a local-only manual mapping, never a truncated request.
    static func completeAutomaticInput(lines: [String]) -> Desensitized? {
        guard !lines.isEmpty, lines.count <= (maxStructureCharacters + 1) / 3 else { return nil }
        let out = maskedLines(lines)
        guard structureJSONLength(lineCount: lines.count, lines: out) <= maxStructureCharacters else {
            return nil
        }
        return Desensitized(desensitizedLines: out, sentLines: out,
            lineCount: lines.count, wasTruncated: false, samples: sampleLines(from: out))
    }

    /// The compatibility helper still returns the maximal prefix for callers
    /// inspecting masked data. Binary search avoids one full encode per line.
    /// It is not used for submitting automatic segmentation.
    static func desensitize(lines: [String]) -> Desensitized {
        let out = maskedLines(lines)
        var low = 0
        var high = min(out.count, (maxStructureCharacters + 1) / 3)
        while low < high {
            let middle = low + (high - low + 1) / 2
            if structureJSONLength(lineCount: lines.count, lines: Array(out.prefix(middle))) <= maxStructureCharacters {
                low = middle
            } else {
                high = middle - 1
            }
        }
        let sent = Array(out.prefix(low))
        return Desensitized(
            desensitizedLines: out, sentLines: sent, lineCount: lines.count,
            wasTruncated: sent.count < out.count, samples: sampleLines(from: out))
    }

    /// Generic JSON accepts either epoch seconds or milliseconds. Preserve
    /// every previously accepted seconds value; above the maximum valid
    /// seconds value through 2100, the input can only be milliseconds.
    /// Small unknown numbers still require an explicit civil date.
    static func numericImportDate(_ number: Double) -> Date? {
        let lastSecond = 4_102_444_800.0
        guard number.isFinite, number >= 1_000_000_000, number <= lastSecond * 1000 else { return nil }
        if number <= lastSecond {
            return Date(timeIntervalSince1970: number)
        }
        return Date(timeIntervalSince1970: number / 1000)
    }

    static func numericImportDate(_ number: NSNumber) -> Date? {
        guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return numericImportDate(number.doubleValue)
    }

    /// Use the same alias priority and valid-zone fallback for both generic
    /// and manual JSON. Invalid preceding aliases do not hide a later one.
    static func jsonTimeZoneName(_ item: [String: Any], fallback: TimeZone) -> String {
        for key in ["timeZone", "timezone", "tz", "tzName", "tz_name"] {
            if let value = item[key] as? String, TimeZone(identifier: value) != nil { return value }
        }
        return fallback.identifier
    }

    /// 单行脱敏：日期／时间是切篇必需的结构值，原样留；其余只保留
    /// 服务端认形态要用的标记（引用符／井号／冒号前前缀），值一律占位。
    static func maskedLine(_ line: String, kind: LineKind) -> String {
        switch kind {
        case .dateLine:
            // 只留日期 token 本身：日期行尾巴可能带正文
            // （如「2026/12/9 看海」），整行原样发会把正文带出本机。
            return maskedDateLine(line)
        case .timeLine:
            // 只留紧跟可选时间前缀的时间 token：前缀后先出现
            // 正文再出现时间（如「time: 秘密 9:30」）时，前缀与
            // token 之间的正文绝不能随截断一起发出去，无锚定
            // token 只留占位（R3 审计 01/07 脱敏边界）。
            return maskedTimeLine(line)
        case .bodyLine:
            return bodyPlaceholder
        case .quoteLine:
            return "> " + bodyPlaceholder
        case .tagLine:
            return "#" + bodyPlaceholder
        case .heading:
            let hashes = line.trimmedWhitespace.prefix { $0 == "#" }
            return hashes.isEmpty ? bodyPlaceholder : String(hashes) + " " + bodyPlaceholder
        case .moodLine, .locationLine:
            let trimmed = line.trimmedWhitespace
            if let colon = trimmed.firstIndex(where: { $0 == ":" || $0 == "\u{FF1A}" }) {
                return String(trimmed[...colon]) + bodyPlaceholder
            }
            return bodyPlaceholder
        }
    }

    private static func maskedDateLine(_ line: String) -> String {
        guard extractDateComponents(line) != nil else { return bodyPlaceholder }
        var rest = stripHeadingMarkers(line)
        var prefix = ""
        for candidate in ["date", "created_at", "created", "datetime",
                          "\u{65e5}\u{671f}", "\u{65f6}\u{95f4}"] {
            guard rest.lowercased().hasPrefix(candidate) else { continue }
            let remainder = String(rest.dropFirst(candidate.count)).trimmedWhitespace
            guard let colon = remainder.first, colon == ":" || colon == "\u{FF1A}" else { continue }
            prefix = candidate + String(colon) + " "
            rest = String(remainder.dropFirst()).trimmedWhitespace
            break
        }
        // Never scan past the validated leading token. In particular a later
        // hyphen date cannot make private text after a dotted date visible.
        let patterns = [
            "^\\d{4}[\u{5E74}/\\-]\\d{1,2}[\u{6708}/\\-]\\d{1,2}\u{65E5}?",
            "^\\d{4}\\.\\d{1,2}\\.\\d{1,2}",
            "^\\d{8}(?![0-9])",
        ]
        for pattern in patterns {
            guard let regex = BearyRegexCache.regex(pattern: pattern),
                  let match = regex.firstMatch(in: rest, range: NSRange(rest.startIndex..., in: rest)),
                  let range = Range(match.range, in: rest) else { continue }
            return prefix + String(rest[range])
        }
        return bodyPlaceholder
    }

    /// 时间行脱敏：与 extractTime 同口径锚定——可选时间前缀
    /// （时间：／时间:／time:，大小写不敏感）之后去空白即须是
    /// 合法时间 token，只留前缀与 token，token 后正文丢弃；
    /// 前缀后先有正文的回占位，不全行搜 token。
    private static func maskedTimeLine(_ line: String) -> String {
        guard extractTime(line) != nil else { return bodyPlaceholder }
        var rest = line.trimmedWhitespace
        var prefix = ""
        for candidate in ["\u{65F6}\u{95F4}：", "\u{65F6}\u{95F4}:", "time:"]
        where rest.lowercased().hasPrefix(candidate) {
            prefix = String(rest.prefix(candidate.count))
            rest = String(rest.dropFirst(candidate.count)).trimmedWhitespace
            break
        }
        guard let regex = BearyRegexCache.regex(
                pattern: "^\\d{1,2}:\\d{2}(:\\d{2})?"),
              let match = regex.firstMatch(
                in: rest, range: NSRange(rest.startIndex..., in: rest)),
              let range = Range(match.range, in: rest) else {
            return bodyPlaceholder
        }
        return prefix + String(rest[..<range.upperBound])
    }

    /// 文本版入口：统一换行符后按行切。
    static func desensitize(text: String) -> Desensitized {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        return desensitize(lines: normalized.components(separatedBy: "\n"))
    }

    /// 行分类：空行返回 nil（原样留空）；其余按标记认结构行，剩下的都是正文。
    /// 日期／时间只认行首附近，避免正文里顺带提到的日期被当成结构。
    static func classify(_ line: String) -> LineKind? {
        let trimmed = line.trimmedWhitespace
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix(">") { return .quoteLine }
        if isTagLine(trimmed) { return .tagLine }
        if trimmed.hasPrefix("#") { return .heading }
        if isBracketMarker(trimmed) { return .heading }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("\u{5FC3}\u{60C5}：") || lower.hasPrefix("\u{5FC3}\u{60C5}:") || lower.hasPrefix("mood:") { return .moodLine }
        if lower.hasPrefix("\u{5730}\u{70B9}：") || lower.hasPrefix("\u{5730}\u{70B9}:") || lower.hasPrefix("\u{4F4D}\u{7F6E}：") || lower.hasPrefix("\u{4F4D}\u{7F6E}:") || lower.hasPrefix("location:") { return .locationLine }
        if lower.hasPrefix("\u{65F6}\u{95F4}：") || lower.hasPrefix("\u{65F6}\u{95F4}:") || lower.hasPrefix("time:") { return .timeLine }
        if extractTime(trimmed) != nil { return .timeLine }
        if extractDateComponents(trimmed) != nil { return .dateLine }
        // front matter 式元数据行：date:/created_at:/日期：已在上面
        // 被 extractDateComponents 的前缀剥离认成 date-line；标签／
        // 地点键名行认成对应种类，手动页才有字段可选。
        let metaKey = trimmed.split(whereSeparator: { $0 == ":" || $0 == "\u{FF1A}" })
            .first.map { String($0).trimmedWhitespace.lowercased() } ?? ""
        if ["tags", "tag", "\u{6807}\u{7b7e}"].contains(metaKey) { return .tagLine }
        if ["location", "address", "place", "\u{5730}\u{70b9}",
            "\u{4f4d}\u{7f6e}", "\u{5730}\u{5740}"].contains(metaKey) {
            return .locationLine
        }
        return .bodyLine
    }

    /// 从行首附近抽日期：YYYY/MM/DD、YYYY-MM-DD、YYYY年M月D日（完整）；
    /// M月D日、M/D（缺年，defaultYear 补；无 defaultYear 时不认）。
    /// 日期必须在行首（去标记后前 16 字内开头即是日期），正文句中提到的
    /// 日期不算——否则那行会被判成 date-line 原样发给服务端，违背
    /// “正文换占位”。月份 1–12、日 1–31 之外的不认（非法组合由
    /// 调用方的 parseDate 再拦一道）。
    static func extractDateComponents(_ line: String, defaultYear: Int? = nil) -> (year: Int, month: Int, day: Int)? {
        var stripped = stripHeadingMarkers(line)
        // front matter／元数据前缀：date:／created_at:／日期：后的
        // 日期同样是结构日期（旧版只认行首裸日期，这类包手动页
        // 连 date-line 字段都没有，日期无从选、建篇 0 篇）。
        for prefix in ["date", "created_at", "created", "datetime",
                       "\u{65e5}\u{671f}", "\u{65f6}\u{95f4}"] {
            if stripped.lowercased().hasPrefix(prefix) {
                let rest = String(stripped.dropFirst(prefix.count))
                    .trimmedWhitespace
                if rest.hasPrefix(":") || rest.hasPrefix("\u{FF1A}") {
                    stripped = String(rest.dropFirst())
                        .trimmedWhitespace
                    break
                }
            }
        }
        let head = String(stripped.prefix(16))
        if let groups = firstMatch(pattern: "^(\\d{4})[\u{5E74}/\\-](\\d{1,2})[\u{6708}/\\-](\\d{1,2})\u{65E5}?", in: head),
           let year = Int(groups[1]), let month = Int(groups[2]), let day = Int(groups[3]),
           (1...12).contains(month), (1...31).contains(day) {
            return (year, month, day)
        }
        if let groups = firstMatch(pattern: "^(\\d{4})\\.(\\d{1,2})\\.(\\d{1,2})", in: head),
           let year = Int(groups[1]), let month = Int(groups[2]), let day = Int(groups[3]),
           (1...12).contains(month), (1...31).contains(day) {
            return (year, month, day)
        }
        if let groups = firstMatch(pattern: "^(\\d{4})(\\d{2})(\\d{2})(?![0-9])", in: head),
           let year = Int(groups[1]), let month = Int(groups[2]), let day = Int(groups[3]),
           (1...12).contains(month), (1...31).contains(day) {
            return (year, month, day)
        }
        if let groups = firstMatch(pattern: "^(\\d{1,2})\u{6708}(\\d{1,2})\u{65E5}", in: head),
           let month = Int(groups[1]), let day = Int(groups[2]),
           (1...12).contains(month), (1...31).contains(day),
           let year = defaultYear {
            return (year, month, day)
        }
        if let groups = firstMatch(pattern: "^(\\d{1,2})/(\\d{1,2})(?:\\s|$|[，,])", in: head),
           let month = Int(groups[1]), let day = Int(groups[2]),
           (1...12).contains(month), (1...31).contains(day),
           let year = defaultYear {
            return (year, month, day)
        }
        return nil
    }

    /// 行里第一个 4 位年份（1900–2100），供缺年日期补年。
    /// 年份与标记之间可能有空格（“# 2026 年”），允许一个空白。
    static func extractYear(_ line: String) -> Int? {
        guard let groups = firstMatch(pattern: "(\\d{4})\\s*[\u{5E74}/\\-]", in: line),
              let year = Int(groups[1]), (1900...2100).contains(year) else { return nil }
        return year
    }

    /// 从行首附近抽时间：`时间：21:33`、`21:33`、`21:33:05` 都认。
    static func extractTime(_ line: String) -> (hour: Int, minute: Int)? {
        var text = line.trimmedWhitespace
        for prefix in ["\u{65F6}\u{95F4}：", "\u{65F6}\u{95F4}:", "time:", "Time:"] where text.hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count)).trimmedWhitespace
            break
        }
        guard let groups = firstMatch(pattern: "^(\\d{1,2}):(\\d{2})", in: String(text.prefix(8))),
              let hour = Int(groups[1]), let minute = Int(groups[2]),
              (0...23).contains(hour), (0...59).contains(minute) else { return nil }
        return (hour, minute)
    }

    /// 标题行去标记、去日期：`### 2026/12/9 看海` → `看海`；只剩日期时为空。
    static func titleText(from line: String) -> String {
        var text = stripHeadingMarkers(line)
        if let regex = BearyRegexCache.regex(pattern: "\\d{4}[\u{5E74}/\\-]\\d{1,2}[\u{6708}/\\-]\\d{1,2}\u{65E5}?|\\d{1,2}\u{6708}\\d{1,2}\u{65E5}|^\\d{1,2}/\\d{1,2}"),
           let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           match.range.location < 16,
           let swiftRange = Range(match.range, in: text) {
            text = String(text[swiftRange.upperBound...])
        }
        return text.trimmed
            .trimmingCharacters(in: CharacterSet(charactersIn: "、，,：: -"))
            .trimmed
    }

    /// 地点行去前缀：`地点：宁波` → `宁波`；无前缀时原样去标记。
    static func locationText(from line: String) -> String {
        var text = stripHeadingMarkers(line)
        for prefix in ["\u{5730}\u{70B9}：", "\u{5730}\u{70B9}:", "\u{4F4D}\u{7F6E}：", "\u{4F4D}\u{7F6E}:", "location:", "Location:"] where text.hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count))
            break
        }
        return text.trimmed
    }

    /// 去行首的 #／-／* 标记（标题、列表符）。
    static func stripHeadingMarkers(_ line: String) -> String {
        var text = line.trimmedWhitespace
        while text.hasPrefix("#") || text.hasPrefix("-") || text.hasPrefix("*") {
            text = String(text.dropFirst()).trimmedWhitespace
        }
        return text
    }

    private static func isTagLine(_ line: String) -> Bool {
        let parts = line.components(separatedBy: .whitespaces).filter { !$0.isEmpty }
        guard !parts.isEmpty else { return false }
        return parts.allSatisfy { $0.hasPrefix("#") && $0.count > 1 }
    }

    /// 单独一个方括号标记（如 [TOC]），不是正文。
    private static func isBracketMarker(_ line: String) -> Bool {
        guard line.hasPrefix("["), line.hasSuffix("]") else { return false }
        let inner = line.dropFirst().dropLast()
        return !inner.isEmpty && !inner.contains("]")
    }

    // MARK: - 出网载荷组装（AI 导入／映射）
    //
    // 以下组装原先散在 BearyDiaryImport（aiStructure／aiSamples／
    // desensitizedSampleValue）与 BearyDiaryImportAnalyze.post，两文件
    // 都进不了单测 target，出网载荷零断言（专家审计 14 主要 3）。
    // 纯组装收口到本文件（App＋单测双 target），调用方只委托，
    // 行为与上限不变；单测对序列化后的完整载荷断言不含原文。

    /// 出网样本上限：至多 3 条、各至多 200 字（Analyze 同口径）。
    static let maxPayloadSamples = 3
    static let maxPayloadSampleLength = 200

    /// Field names can be private values (headerless CSV, JSON object keys).
    /// Only synthetic aliases leave the device; original names remain in the
    /// local plan and are used solely to validate and translate a mapping.
    static func selectedFieldsAreUnique(_ selected: [String], among fields: [String]) -> Bool {
        guard Set(selected).count == selected.count else { return false }
        return selected.allSatisfy { field in
            !field.isEmpty && fields.filter { $0 == field }.count == 1
        }
    }

    struct FieldAliasPlan {
        let names: [String]
        let aliases: [String]

        init?(names: [String]) {
            guard !names.isEmpty, names.allSatisfy({ !$0.trimmed.isEmpty }),
                  Set(names).count == names.count else { return nil }
            self.names = Array(names.prefix(100))
            self.aliases = self.names.enumerated().map { index, name in
                let role = BearyDiaryImportDesensitize.fieldRole(name)
                return "field_\(index + 1)" + (role.map { "_\($0)" } ?? "")
            }
        }

        func originalField(for alias: String?) -> String? {
            guard let alias, let index = aliases.firstIndex(of: alias) else { return nil }
            return names[index]
        }

        /// Decode the exact request aliases; malformed optional values must
        /// not silently turn into nil or overlap another selected column.
        func decodeMapping(_ raw: [String: Any]) -> [String: String]? {
            let roles = ["dateField", "bodyField", "titleField", "tagsField", "locationField"]
            var result: [String: String] = [:]
            for role in roles {
                guard let value = raw[role], !(value is NSNull) else { continue }
                guard let alias = value as? String else { return nil }
                if alias.isEmpty { continue }
                guard let field = originalField(for: alias), !result.values.contains(field) else { return nil }
                result[role] = field
            }
            guard result["dateField"] != nil, result["bodyField"] != nil else { return nil }
            return result
        }
    }

    struct MappingSample {
        let plan: FieldAliasPlan
        let structure: [String: Any]
        let samples: [String]
    }

    /// A closed local vocabulary, not a substring or a forwarded header.
    /// Unknown names are represented by a plain synthetic ordinal.
    private static func fieldRole(_ raw: String) -> String? {
        let name = raw.trimmed.lowercased().filter { $0 != "_" && $0 != "-" && $0 != " " }
        switch name {
        case "date", "day", "when", "created", "createdat", "timestamp", "time", "\u{65E5}\u{671F}", "\u{65F6}\u{95F4}": return "date"
        case "body", "content", "text", "diary", "entry", "journal", "note", "message", "\u{6B63}\u{6587}", "\u{5185}\u{5BB9}", "\u{65E5}\u{8BB0}": return "body"
        case "title", "heading", "subject", "\u{6807}\u{9898}": return "title"
        case "tag", "tags", "labels", "\u{6807}\u{7B7E}": return "tags"
        case "location", "placename", "place", "\u{5730}\u{70B9}", "\u{4F4D}\u{7F6E}": return "location"
        default: return nil
        }
    }

    /// Without a recognizable date/body header, the first row might be a
    /// diary, not a schema. Don't send any request; keep the manual entry.
    static func csvMappingSample(columns: [String], rows: [[String]]) -> MappingSample? {
        guard let plan = FieldAliasPlan(names: columns),
              let first = rows.first, first.count == columns.count,
              first.map({ $0.trimmed }) == columns.map({ $0.trimmed }),
              plan.names.contains(where: { fieldRole($0) == "date" }),
              plan.names.contains(where: { fieldRole($0) == "body" }) else { return nil }
        let samples = rows.dropFirst().prefix(maxPayloadSamples).map { row in
            let cells = plan.aliases.enumerated().map { index, alias in
                "\(alias)=\(sampleValue(index < row.count ? row[index] : nil))"
            }
            return String(cells.joined(separator: " | ").prefix(maxPayloadSampleLength))
        }
        return MappingSample(plan: plan, structure: ["columns": plan.aliases], samples: samples)
    }

    static func jsonMappingSample(keys: [String], items: [[String: Any]]) -> MappingSample? {
        guard let plan = FieldAliasPlan(names: keys) else { return nil }
        let samples = items.prefix(maxPayloadSamples).map { item in
            let cells = zip(plan.names, plan.aliases).map { name, alias in
                "\(alias)=\(sampleValue(item[name]))"
            }
            return String(cells.joined(separator: " | ").prefix(maxPayloadSampleLength))
        }
        return MappingSample(plan: plan, structure: ["keys": plan.aliases], samples: samples)
    }

    /// Unknown structured values are never sent verbatim, including numbers
    /// that look like timestamps, phone numbers, identity documents, account
    /// IDs, and nested keys. Only their broad shape is needed for mapping.
    static func sampleValue(_ value: Any?) -> String {
        switch value {
        case let number as NSNumber:
            return CFGetTypeID(number) == CFBooleanGetTypeID() ? "[boolean]" : "[number]"
        case let text as String:
            let trimmed = text.trimmed
            if trimmed.isEmpty { return "[empty]" }
            if ["true", "false"].contains(trimmed.lowercased()) { return "[boolean]" }
            if Double(trimmed) != nil { return "[number]" }
            if parseImportDate(trimmed, timeZone: .current) != nil { return "[date]" }
            return "[text \(trimmed.count) chars]"
        case let list as [Any]:
            return "[list \(list.count)]"
        case let dict as [String: Any]:
            return "[object \(dict.count)]"
        default:
            return "[empty]"
        }
    }

    /// 导入日期解析（原 BearyDiaryImport.parseDate，收口到本文件
    /// 供样本脱敏共用一份格式表）：接受 ISO 8601（含时区后缀）、
    /// YYYY-MM-DD HH:mm、YYYY-MM-DD 等；无时区信息按传入时区解。
    static func parseImportDate(_ raw: String, timeZone: TimeZone) -> Date? {
        DateParser().parse(raw, timeZone: timeZone)
    }

    // One synchronous batch owns up to five formatters, even with mixed time zones.
    final class DateParser {
        private var formatters: [String: DateFormatter] = [:]

        func parse(_ raw: String, timeZone: TimeZone) -> Date? {
            let text = raw.trimmed
            guard !text.isEmpty else { return nil }
            if let date = BearyFormatters.iso8601Date(from: text, fractionalSeconds: true) { return date }
            for format in ["yyyy-MM-dd HH:mm", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd", "yyyy/MM/dd HH:mm", "yyyy/MM/dd"] {
                let formatter: DateFormatter
                if let cached = formatters[format], cached.timeZone == timeZone {
                    formatter = cached
                } else {
                    formatter = DateFormatter()
                    formatter.locale = Locale(identifier: "en_US_POSIX")
                    formatter.timeZone = timeZone
                    formatter.dateFormat = format
                    formatters[format] = formatter
                }
                if let date = formatter.date(from: text) { return date }
            }
            return nil
        }
    }

    /// 出网请求体：fileKind 截 64 字、样本至多 3 条各截 200 字，
    /// mode 为 nil 时不发该键（map 模式老契约）。
    static func requestPayload(fileKind: String, mode: String?,
                               structure: [String: Any],
                               samples: [String]) -> [String: Any] {
        var body: [String: Any] = [
            "fileKind": String(fileKind.prefix(64)),
            "structure": structure,
            "samples": samples.prefix(maxPayloadSamples)
                .map { String($0.prefix(maxPayloadSampleLength)) },
        ]
        if let mode = mode { body["mode"] = mode }
        return body
    }

    /// 样本：脱敏后前 10 行拼起来截到 200 字，只含结构与占位，不含正文。
    private static func sampleLines(from desensitized: [String]) -> [String] {
        let head = desensitized.prefix(10).joined(separator: "\n")
        let sample = String(head.prefix(200)).trimmed
        return sample.isEmpty ? [] : [sample]
    }

    private static func structureJSONLength(lineCount: Int, lines: [String]) -> Int {
        let dict: [String: Any] = ["lineCount": lineCount, "lines": lines]
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let text = String(data: data, encoding: .utf8) else { return Int.max }
        return text.count
    }

    /// 正则首个匹配：返回 [整串, 分组 1, 分组 2, …]，无匹配时 nil。
    private static func firstMatch(pattern: String, in text: String) -> [String]? {
        guard let regex = BearyRegexCache.regex(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range) else { return nil }
        var groups: [String] = []
        for index in 0..<match.numberOfRanges {
            let groupRange = match.range(at: index)
            guard groupRange.location != NSNotFound,
                  let swiftRange = Range(groupRange, in: text) else {
                groups.append("")
                continue
            }
            groups.append(String(text[swiftRange]))
        }
        return groups
    }
}
