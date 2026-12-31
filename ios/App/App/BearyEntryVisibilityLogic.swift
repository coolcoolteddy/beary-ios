import Foundation

/// 条目可见性纯判定（2026-12-20 专家审计 15 主要 4／6）：
/// MCP 出口与引用搜索的过滤原先埋在 BearyMCPInboxSync／
/// BearyComposerQuote 里，两文件都进不了无宿主单测 target，
/// 「暗格／上锁／只留本机原文不得出现」零守卫。本文件只依赖
/// Entry 模型（BearyAPIModels 已在单测 target），进 App＋单测
/// target 钉过滤口径；调用方组装数据后走这里，行为不变。
/// 改日期挪移不在这里：main 已收口 BearyMCPDateMove（严／宽
/// 两路原语义），本支原 BearyDateMoveLogic 变基时去掉。

/// MCP 可见篇口径（定版）：仅本机（deviceOnly）、暗格
/// （archived）、上锁（faceLocked）、示例、占位篇对 MCP 一律不可见，
/// 查／改／删／评论／快照／计数全走同一入口，与不存在不可区分。
enum BearyMCPEntryVisibility {
    static func isVisible(_ entry: Entry, sampleEntryIds: Set<String>) -> Bool {
        // 占位篇（私密占位）同样不可见：isContentExposable 全排除
        // 暗格/上锁/示例/占位（R3-05-03，此前占位漏进 MCP 计数）。
        !entry.isDeviceOnly && entry.isContentExposable
            && !sampleEntryIds.contains(entry.id ?? "")
    }

    /// 可见篇按 createdAt 倒序（与 MCP search／list 原口径一致）。
    static func visibleEntries(from entries: [Entry],
                               sampleEntryIds: Set<String>) -> [Entry] {
        entries
            .filter { isVisible($0, sampleEntryIds: sampleEntryIds) }
            .sorted { ($0.createdAt ?? 0) > ($1.createdAt ?? 0) }
    }
}

/// 引用搜索口径（2026-12-20 Li 点头）：搜全部可见日记，滤
/// 暗格／上锁／排除本篇（与默认最近列表同口径），标题／正文／
/// 标签大小写＋去音符命中即入选（与高亮同口径，评论不搜，
/// 标签命中行内显标签名），标题命中加权（D8）排前、同档显式
/// 新到旧排序、不依赖加载序（调用方取前 50 渲染）。
/// 只留本机篇是本人本地引用，不在此滤（与 MCP 出口口径不同）。
enum BearyQuoteSearchLogic {
    static func canPreview(_ entry: Entry) -> Bool {
        entry.isContentVisible && !entry.isPlaceholder && entry.id?.isEmpty == false && entry.content != nil
    }

    static func candidates(from entries: [Entry], excludingId: String?) -> [Entry] {
        entries.filter { canPreview($0) && $0.id != excludingId }
    }

    static func hits(in candidates: [Entry], query: String) -> [Entry] {
        candidates.filter { entry in
            let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
            return (entry.title ?? "").range(of: query, options: options) != nil
                || (entry.content ?? "").range(of: query, options: options) != nil
                || (entry.tags ?? []).contains { $0.range(of: query, options: options) != nil }
        }.sorted { lhs, rhs in
            let lhsTitle = (lhs.title ?? "").range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            let rhsTitle = (rhs.title ?? "").range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            if lhsTitle != rhsTitle { return lhsTitle }
            return (lhs.createdAt ?? 0) > (rhs.createdAt ?? 0)
        }
    }
}

/// 回顾聚合未来截断唯一判据（专家 D 11-N1）：未来日期篇仍留在
/// 时间线，但不进回顾聚合（年份切换、入口计数、写作统计、年度
/// 回顾数据、年报胶囊、记忆回访共用此处，不再各写一份）。
/// 判据与年报胶囊／回访池既有口径一致：createdAt 不晚于 now。
/// 无日期篇不冒充未来，由各聚合原口径处理（年份归属处自然排除）。
enum BearyReviewCutoff {
    static func includes(_ entry: Entry, now: Date) -> Bool {
        guard let createdAt = entry.createdAt else { return true }
        return Date(millisecondsSince1970: createdAt) <= now
    }

    static func entries(_ entries: [Entry], now: Date = Date()) -> [Entry] {
        entries.filter { includes($0, now: now) }
    }
}

/// 回顾热力图投影：同一个日历日的篇数与最后一篇代表心情。
/// 上锁只计数，暗格／示例／占位不计；心情只在可露篇里竞选最新
/// （11-N3：最新篇上锁不抹掉同日较早未锁篇的心情），最新可露篇
/// 无回应时保留圆点。
enum BearyHeatmapProjection {
    static func make(from entries: [Entry],
                     responseKey: ((Entry) -> String?)? = nil)
        -> (dayCounts: [String: Int], dayEmoteKeys: [String: String]) {
        var counts: [String: Int] = [:]
        var latest: [String: Entry] = [:]
        for entry in entries {
            guard entry.isCountable, let id = entry.id, !id.isEmpty,
                  let ms = entry.createdAt,
                  let day = BearyBeijingDay.dayKey(ofMs: ms, tzName: entry.tzName) else { continue }
            counts[day, default: 0] += 1
            // 心情竞选先滤可露再取最新（11-N3）；计数仍全 countable。
            guard responseKey != nil, entry.isContentExposable else { continue }
            // 同毫秒以稳定 id 决胜，不取决于加载/同步顺序。
            if let old = latest[day],
               (old.createdAt ?? 0, old.id ?? "") >= (ms, id) { continue }
            latest[day] = entry
        }
        var emotes: [String: String] = [:]
        if let responseKey {
            for (day, entry) in latest {
                emotes[day] = responseKey(entry)
            }
        }
        return (counts, emotes)
    }
}

/// All structural import paths share the same fail-closed privacy decoding.
/// Unknown markers must never become an ordinary exposed diary.
struct BearyImportProtection: Equatable {
    var faceLocked = false
    var archived = false
    var deviceOnly = false

    private static func normalized(_ key: String) -> String {
        key.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    private static func boolean(_ value: Any?) -> Bool? {
        if let number = value as? NSNumber {
            if number.doubleValue == 1 { return true }
            if number.doubleValue == 0 { return false }
            return nil
        }
        guard let text = value as? String else { return nil }
        switch text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "true", "1", "yes": return true
        case "false", "0", "no": return false
        default: return nil
        }
    }

    private static let aliases = [
        "facelocked": "lock", "isfacelocked": "lock",
        "archived": "archive", "isarchived": "archive",
        "vaulted": "archive", "isvaulted": "archive",
        "deviceonly": "device", "isdeviceonly": "device",
        "\u{4e0a}\u{9501}": "lock", "\u{6697}\u{683c}": "archive",
        "\u{4ec5}\u{672c}\u{673a}": "device",
    ]

    private static func isProtectionKey(_ key: String) -> Bool {
        if aliases[key] != nil { return true }
        // Many foreign schemas add an "is" boolean prefix. Recognizing the
        // family does not authorize a mapping: unknown values/names are
        // rejected by resolve instead of guessing a local protection mode.
        let stem = key.hasPrefix("is") ? String(key.dropFirst(2)) : key
        switch stem {
        // Legacy dark/isDark has no trusted mapping in foreign schemas.
        // Reject the exact marker without treating darkMode as protection.
        case "visibility", "private", "hidden", "dark", "lock", "locked", "localonly",
             "secret", "security", "syncenabled", "syncdisabled", "synconly",
             "\u{9501}\u{5b9a}", "\u{5df2}\u{9501}\u{5b9a}", "\u{662f}\u{5426}\u{4e0a}\u{9501}",
             "\u{662f}\u{5426}\u{9501}\u{5b9a}", "\u{662f}\u{5426}\u{6697}\u{683c}",
             "\u{79c1}\u{5bc6}", "\u{9690}\u{79c1}", "\u{52a0}\u{5bc6}", "\u{662f}\u{5426}\u{52a0}\u{5bc6}",
             "\u{5bc6}\u{7801}", "\u{5bc6}\u{7801}\u{4fdd}\u{62a4}", "\u{4ec5}\u{672c}\u{5730}",
             "\u{4ec5}\u{6b64}\u{8bbe}\u{5907}", "\u{53ea}\u{7559}\u{672c}\u{673a}", "\u{9501}\u{5b9a}\u{72b6}\u{6001}":
            return true
        default:
            return ["facelock", "faceid", "archiv", "vault", "deviceonly", "localonly",
                    "encrypt", "password", "passcode", "protect", "privacy", "biometric",
                    "biometry", "lock", "security", "authentication", "authorization",
                    "requiresfaceid", "requiresauth", "requirespass", "passcode",
                    "privateflag", "privatemode", "privateentry", "hiddenflag",
                    "hiddenmode", "secretflag", "secretmode", "syncmode", "syncpolicy"]
                .contains { stem.hasPrefix($0) }
        }
    }

    static func csv(columns: [String], row: [String]) -> Self? {
        resolve(columns.enumerated().map { index, name in
            (name, index < row.count ? row[index] as Any : nil)
        })
    }

    static func json(_ item: [String: Any], allowQuoteSharing: Bool = true) -> Self? {
        // Nested metadata has no supported protection schema. Reject rather
        // than silently ignoring markers that could apply to the whole row.
        // Only the historical, direct quote object has a sharing-visibility
        // field unrelated to the imported entry. Never apply that exception
        // to arbitrary nested metadata or similarly named nested containers.
        var pending: [(value: Any, directQuote: Bool)] = item.map {
            ($0.value, allowQuoteSharing && $0.key == "quote")
        }
        while let next = pending.popLast() {
            if let dict = next.value as? [String: Any] {
                guard !dict.contains(where: { key, value in
                    let name = normalized(key)
                    return isProtectionKey(name)
                        && !(next.directQuote && key == "visibility" && knownSharingValue(value))
                }) else { return nil }
                pending.append(contentsOf: dict.values.map { ($0, false) })
            } else if let list = next.value as? [Any] {
                pending.append(contentsOf: list.map { ($0, false) })
            }
        }
        return resolve(item.map { ($0.key, Optional($0.value)) })
    }

    static let rowKeys = ["entries", "diaries", "posts", "items"]

    /// Container protection scope is undefined for unknown imports. Ignore
    /// only the one recognized row array, not privacy-bearing metadata.
    static func wrapperAllowsRows(_ wrapper: [String: Any]) -> Bool {
        let rowArrays = rowKeys.filter { wrapper[$0] is [[String: Any]] }
        guard rowArrays.count == 1, let rowsKey = rowArrays.first else { return false }
        let metadata = wrapper.filter { $0.key != rowsKey }
        guard !metadata.keys.contains(where: { isProtectionKey(normalized($0)) }) else { return false }
        guard let protection = json(metadata, allowQuoteSharing: false) else { return false }
        return protection == Self()
    }

    /// Call only after Foundation validates JSON syntax. Foundation discards
    /// duplicate object keys, so inspect the original bytes before trusting
    /// the decoded dictionary. Escaped-equivalent keys are compared decoded.
    static func uniqueJSONKeys(_ data: Data) -> Bool {
        var bytes = data
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) {
            bytes = Data(bytes.dropFirst(3))
        } else if bytes.starts(with: [0xFF, 0xFE]) || bytes.starts(with: [0xFE, 0xFF]) {
            guard let text = String(data: bytes, encoding: .utf16) else { return false }
            bytes = Data(text.utf8)
        }
        // Unsupported encodings cannot safely be inspected as UTF-8.
        guard !bytes.contains(0) else { return false }
        struct Frame {
            var keys: Set<String>? // nil denotes an array
            var expectsKey: Bool
        }
        var frames: [Frame] = []
        var cursor = bytes.startIndex
        while cursor < bytes.endIndex {
            let byte = bytes[cursor]
            switch byte {
            case 0x7B:
                guard frames.count < 256 else { return false }
                frames.append(Frame(keys: [], expectsKey: true))
            case 0x5B:
                guard frames.count < 256 else { return false }
                frames.append(Frame(keys: nil, expectsKey: false))
            case 0x7D, 0x5D:
                guard !frames.isEmpty else { return false }
                frames.removeLast()
            case 0x2C:
                if !frames.isEmpty, frames[frames.count - 1].keys != nil {
                    frames[frames.count - 1].expectsKey = true
                }
            case 0x22:
                let start = cursor
                cursor += 1
                while cursor < bytes.endIndex, bytes[cursor] != 0x22 {
                    if bytes[cursor] == 0x5C { cursor += 1 }
                    cursor += 1
                }
                guard cursor < bytes.endIndex else { return false }
                if let frame = frames.indices.last, frames[frame].expectsKey {
                    let token = Data(bytes[start...cursor])
                    guard let key = (try? JSONSerialization.jsonObject(with: token, options: [.fragmentsAllowed])) as? String,
                          frames[frame].keys?.contains(key) == false else { return false }
                    frames[frame].keys?.insert(key)
                    frames[frame].expectsKey = false
                }
            default: break
            }
            cursor += 1
        }
        return frames.isEmpty
    }

    /// JSON Lines is currently only supported by the text fallback, which
    /// has no privacy fields. Refuse structural rows that need that schema.
    static func jsonLineAllowsTextFallback(_ line: String) -> Bool {
        let leading = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}"))
        let value = line.trimmingCharacters(in: leading)
        if value.isEmpty { return true }
        guard value.hasPrefix("{") || value.hasPrefix("[") else { return false }
        let data = Data(value.utf8)
        guard uniqueJSONKeys(data),
              let object = try? JSONSerialization.jsonObject(with: data) else { return false }
        if let rows = object as? [[String: Any]] {
            return rows.allSatisfy { json($0) == Self() }
        }
        guard let dict = object as? [String: Any] else { return false }
        let rows = rowKeys.compactMap { dict[$0] as? [[String: Any]] }
        if !rows.isEmpty {
            return wrapperAllowsRows(dict) && rows.allSatisfy { $0.allSatisfy { json($0) == Self() } }
        }
        return json(dict) == Self()
    }

    static func rejectedJSONLineCount(_ text: String) -> Int {
        text.components(separatedBy: .newlines).filter {
            !jsonLineAllowsTextFallback($0)
        }.count
    }

    private static func knownSharingValue(_ raw: Any?) -> Bool {
        guard let value = raw as? String else { return false }
        return ["private", "public", "friends"].contains(value.lowercased())
    }

    private static func resolve(_ fields: [(String, Any?)]) -> Self? {
        var values: [String: Bool] = [:]
        var timestamps: Set<String> = []
        for (name, raw) in fields {
            let key = normalized(name)
            if let role = aliases[key] {
                guard let flag = boolean(raw), values[role].map({ $0 == flag }) ?? true else { return nil }
                values[role] = flag
            } else if key == "facelockedat" || key == "archivedat" {
                if let value = raw as? String, value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
                guard raw != nil, !(raw is NSNull) else { return nil }
                timestamps.insert(key == "facelockedat" ? "lock" : "archive")
            } else if key == "visibility" {
                // Historical sharing values are not Beary lock/archival flags.
                guard knownSharingValue(raw) else { return nil }
            } else if isProtectionKey(key) {
                // An unrecognized protection schema cannot safely map to a
                // specific local protection mode, even with a false marker.
                return nil
            }
        }
        guard timestamps.allSatisfy({ values[$0] == true }) else { return nil }
        return Self(faceLocked: values["lock"] ?? false,
                    archived: values["archive"] ?? false,
                    deviceOnly: values["device"] ?? false)
    }

    /// Structural cloud analysis is optional. Keep the entire original
    /// mapping local if any row is protected or has unverifiable markers.
    /// This also prevents an ambiguous row from contributing schema keys.
    static func allowsCloudAnalysis(columns: [String], rows: [[String]]) -> Bool {
        rows.allSatisfy { csv(columns: columns, row: $0) == Self() }
    }

    static func allowsCloudAnalysis(items: [[String: Any]]) -> Bool {
        items.allSatisfy { json($0) == Self() }
    }

    /// A duplicate must not receive protected attachments or sidecar records
    /// while its existing content is less protected. Never silently change
    /// an existing diary's security settings as part of a duplicate import.
    func permitsMerge(into existing: Entry) -> Bool {
        (!faceLocked || existing.isFaceLocked)
            && (!archived || existing.isArchived)
            && (!deviceOnly || existing.isDeviceOnly)
    }
}
