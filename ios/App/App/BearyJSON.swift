import Foundation

/// snake_case JSON 编解码共享入口：落盘 JSON 与服务端字段口径只剩一处说了算。
///
/// 此前 BearyEntrySyncStore／BearyTrashSyncStore 各自手写
/// makeEncoder／makeDecoder 工厂（逐字相同），BearyAPI init 里另有一份 inline 版，
/// 现全部改走这里。编码用 convertToSnakeCase、解码用 convertFromSnakeCase，
/// 与 BearyAPI 解码端配对，往返不丢字段。
///
/// 裸解码器／编码器各处不动——各有用途，显式 CodingKeys 的类型
/// 不用 snake_case 转换，一刀切会改坏。只带 snake_case 策略的编解码一律走这里，不再各处
/// 手写两行新建＋设策略；唯一例外是 BearyProfileAssetsSync 的编码器
/// 还带 sortedKeys 输出格式，保留本地新建。
///
/// 本文件须同时编进 App 与 BearyCoreTests 两个 target：测试 target 不带宿主 App、
/// 不走 @testable，直接编文件；BearyNativeCommon.swift 不在测试 target 里，
/// 所以共享入口不能放那里（见 #938 教训）。
enum BearyJSON {
    /// snake_case 解码器（convertFromSnakeCase）。
    /// 配置后不再改动，共享实例可多处共用。
    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    /// snake_case 编码器（convertToSnakeCase）。
    /// 配置后不再改动，共享实例可多处共用。
    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        return encoder
    }()
}

// MARK: - 本地 store schema 版本（D23）
//
// 本地文件此前无 schema 版本：新版加字段后降级旧版读不懂的字段会被
// 解码静默剥掉、再整表写回永久丢失；数组文件一条坏记录拖垮整份。
// 现行口径（轻量、数据安全优先）：
// - 落盘带 schemaVersion（当前版 = 1）：对象型 store 在顶层对象里
//   并入该键，数组型 store 包一层 {"schemaVersion":1,"items":[...]}；
// - 读侧兼容无版本旧格式（裸数组／无该键对象按版本 0 读）；
// - 见到高于当前版的文件：只读不写——内容照常尽力解码展示，
//   一切覆盖写／删文件在写前守卫处拒绝，原文件原样保留，
//   等升级回新版再写（未知字段不会被本版剥掉落盘）；
// - 数组逐条容错：单条解码失败只隔离该条原始 JSON（写到同目录
//   <文件名>.bad-<哈希>.json，内容寻址、重复读不重复写），
//   其余条目照常返回；全条皆坏才按整份损坏回 nil。
// 本文件进 App 与 BearyCoreTests 双 target，助手只碰 Foundation。
enum BearyStoreSchema {
    /// 当前版能写的 schema 版本。将来改落盘结构时 +1：
    /// 旧版见高版本即只读不写（见 mayWrite），不会剥字段写回。
    static let currentVersion = 1

    /// 顶层 schemaVersion（兼容 schema_version 写法）；无键／
    /// 非对象／裸数组回 nil（= 版本 0 的旧格式）。
    static func version(in data: Data) -> Int? {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let dict = object as? [String: Any] else { return nil }
        if let value = dict["schemaVersion"] as? NSNumber { return value.intValue }
        if let value = dict["schema_version"] as? NSNumber { return value.intValue }
        return nil
    }

    /// 数据是否来自更高版本（本版只读不写）。
    static func isNewerThanSupported(_ data: Data) -> Bool {
        (version(in: data) ?? 0) > currentVersion
    }

    /// 写前守卫：目标文件已存在且版本高于当前版时拒绝覆盖／删除。
    /// 文件不存在或版本不高于当前版（旧格式含）放行。
    /// 本版写的信封 schemaVersion 恒在文件头，先只读文件头判版，
    /// 免得每次写日文件都整份解析；文件头判不出再整份读兜底
    /// （兼容别处写的键序）。
    static func mayWrite(to url: URL) -> Bool {
        if let handle = try? FileHandle(forReadingFrom: url) {
            defer { try? handle.close() }
            if let head = try? handle.read(upToCount: 256), !head.isEmpty,
               let found = version(inHead: head) {
                return found <= currentVersion
            }
        }
        guard let data = try? Data(contentsOf: url) else { return true }
        return !isNewerThanSupported(data)
    }

    /// 文件头判版：找 "schemaVersion"／"schema_version" 后的整数；
    /// 头里没有该键回 nil（由调用方整份兜底）。
    private static func version(inHead head: Data) -> Int? {
        // 只认文件头部的顶层键（本版信封恒写在最前）；正文里出现
        // 同名字符串不算版本，判不出回 nil 走整份顶层解析兜底。
        let text = String(decoding: head, as: UTF8.self)
            .drop { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" }
        for key in ["{\"schemaVersion\":", "{\"schema_version\":"] {
            guard text.hasPrefix(key) else { continue }
            let digits = text.dropFirst(key.count)
                .drop { $0 == " " || $0 == "\t" }
                .prefix { $0.isNumber }
            if let value = Int(digits) { return value }
        }
        return nil
    }

    /// UserDefaults 型 store 同款守卫（Data 值）。
    static func mayWrite(defaultsData data: Data?) -> Bool {
        guard let data else { return true }
        return !isNewerThanSupported(data)
    }

    /// 对象型 store 落盘编码：原对象顶层并入 schemaVersion（恒在
    /// 文件头，写前守卫只读头即可判版）。只拼字节、不重序列化
    /// 载荷，字段精度与键序与原编码逐字一致。编码结果不是顶层
    /// 对象时回 nil（调用方按写失败处理，不落裸数据）。
    static func encodeObject<T: Encodable>(_ value: T, encoder: JSONEncoder) -> Data? {
        guard let raw = try? encoder.encode(value),
              raw.first == UInt8(ascii: "{") else { return nil }
        if raw.count == 2 {
            return Data("{\"schemaVersion\":\(currentVersion)}".utf8)
        }
        var data = Data("{\"schemaVersion\":\(currentVersion),".utf8)
        data.append(raw.dropFirst())
        return data
    }

    /// 数组型 store 落盘编码：{"schemaVersion":1,"items":[...]}，
    /// 同样只拼字节、不重序列化载荷。
    static func encodeArray<T: Encodable>(_ items: [T], encoder: JSONEncoder) -> Data? {
        guard let raw = try? encoder.encode(items),
              raw.first == UInt8(ascii: "[") else { return nil }
        var data = Data("{\"schemaVersion\":\(currentVersion),\"items\":".utf8)
        data.append(raw)
        data.append(Data("}".utf8))
        return data
    }

    private struct ArrayEnvelope<T: Decodable>: Decodable { var items: [T] }

    /// 数组解码结果：好条目 + 被隔离的坏条原始 JSON。
    struct DecodedArray<T> {
        var items: [T]
        var badRawItems: [Any]
        var version: Int
    }

    /// 数组型 store 解码：兼容裸数组旧格式与信封新格式，逐条容错。
    /// 顶层不是数组／信封 items 不是数组回 nil（整份损坏）；
    /// 单条失败进 badRawItems，其余照常返回（全坏时 items 为空、
    /// badRawItems 非空，调用方按整份损坏处理并隔离坏条）。
    static func decodeArray<T: Decodable>(
        _ type: T.Type, from data: Data, decoder: JSONDecoder
    ) -> DecodedArray<T>? {
        // 快路：整份能解码时直解（不逐条重序列化，精度与速度同旧口径）；
        // 整份失败才走逐条容错慢路。
        if let envelope = try? decoder.decode(ArrayEnvelope<T>.self, from: data) {
            return DecodedArray(items: envelope.items, badRawItems: [],
                                version: version(in: data) ?? 0)
        }
        if let bare = try? decoder.decode([T].self, from: data) {
            return DecodedArray(items: bare, badRawItems: [], version: 0)
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) else { return nil }
        let rawItems: [Any]
        let foundVersion: Int
        if let array = object as? [Any] {
            rawItems = array
            foundVersion = 0
        } else if let dict = object as? [String: Any],
                  let array = dict["items"] as? [Any] {
            rawItems = array
            foundVersion = version(in: data) ?? 0
        } else {
            return nil
        }
        var items: [T] = []
        var bad: [Any] = []
        for rawItem in rawItems {
            // 包一层数组再序列化：字符串／数字等片段条目也能往返。
            guard let itemData = try? JSONSerialization.data(withJSONObject: [rawItem]),
                  let wrapped = try? decoder.decode([T].self, from: itemData),
                  let item = wrapped.first else {
                bad.append(rawItem)
                continue
            }
            items.append(item)
        }
        return DecodedArray(items: items, badRawItems: bad, version: foundVersion)
    }

    /// 严格版数组解码：有任一坏条回 nil（迁移／清库复核等
    /// 不许拿部分数据当整份的场合用；兼容裸数组与信封）。
    static func decodeArrayStrict<T: Decodable>(
        _ type: T.Type, from data: Data, decoder: JSONDecoder
    ) -> [T]? {
        guard let decoded = decodeArray(type, from: data, decoder: decoder),
              decoded.badRawItems.isEmpty else { return nil }
        return decoded.items
    }

    /// Complete export cannot claim a lossless backup when a newer format
    /// may contain fields this version cannot represent. Ordinary reads and
    /// migrations retain their existing compatible decoding behavior.
    static func decodeArrayForCompleteExport<T: Decodable>(
        _ type: T.Type, from data: Data, decoder: JSONDecoder
    ) -> [T]? {
        guard let decoded = decodeArray(type, from: data, decoder: decoder),
              decoded.badRawItems.isEmpty,
              decoded.version <= currentVersion else { return nil }
        return decoded.items
    }

    /// 隔离坏条：原始 JSON 写到源文件同目录
    /// <文件名>.bad-<内容哈希>.json（带 schemaVersion 与来源名）。
    /// 内容寻址：同一批坏条重复读只写一份；写失败回 false，
    /// 调用方据此决定是否中止覆盖写（坏条只在原文件里时不许盖）。
    @discardableResult
    static func quarantineBadItems(_ badRawItems: [Any], beside url: URL) -> Bool {
        guard !badRawItems.isEmpty else { return true }
        let payload: [String: Any] = [
            "schemaVersion": currentVersion,
            "sourceFile": url.lastPathComponent,
            "items": badRawItems,
        ]
        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(
                  withJSONObject: payload, options: [.sortedKeys]) else { return false }
        // FNV-1a 64 位内容哈希只作文件名去重，不作安全用途。
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in data {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        let name = "\(url.lastPathComponent).bad-\(String(hash, radix: 16)).json"
        let target = url.deletingLastPathComponent().appendingPathComponent(name)
        if let existing = try? Data(contentsOf: target) {
            if existing == data { return true }
            // 哈希撞名但内容不同：换 UUID 名另存，绝不覆盖已有隔离文件。
            let fallback = url.deletingLastPathComponent()
                .appendingPathComponent("\(url.lastPathComponent).bad-\(UUID().uuidString).json")
            return (try? data.writeAtomically(to: fallback)) != nil
        }
        do {
            try FileManager.ensureDirectory(at: target.deletingLastPathComponent())
            try data.writeAtomically(to: target)
            return true
        } catch {
            return false
        }
    }
}

/// ISO8601 与数字格式化共享入口：同配置的 formatter 只剩一处说了算。
///
/// 放本文件的原因同 BearyJSON：BearyAPIMCP／BearyDiaryImportDesensitize／
/// BearyLANDiscovery 同时编进 BearyCoreTests，共享入口须在双 target 文件里，
/// 不新造文件免 pbxproj。每次调用现构造 formatter（与原各处相同），
/// locale 等默认配置按调用时刻取，不缓存、不改行为。
///
/// 未收进来的两处配置不同、各自保留：BearyAccountingParser.formatCents
/// 写死 groupingSeparator ","；年报 CountUpAnimator 写死 locale en_US
/// 且已是类内 static 共享。
enum BearyFormatters {
    /// ISO8601 解析（withInternetDateTime）：fractionalSeconds 为真时
    /// 先试带小数秒、再试不带（原 MCP parseTime／导入 parseImportDate
    /// 两处同序）；为假时只试不带。
    static func iso8601Date(from text: String, fractionalSeconds: Bool) -> Date? {
        if fractionalSeconds {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = formatter.date(from: text) { return date }
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }

    /// ISO8601 解析（默认配置、不设 formatOptions）：原局域网
    /// expires_at 解码就是裸默认 formatter，照原样保留，不与
    /// withInternetDateTime 版合并论证等价。
    static func iso8601DefaultDate(from text: String) -> Date? {
        ISO8601DateFormatter().date(from: text)
    }

    /// ISO8601 字符串（默认配置）：导出 exported_at 与恢复诊断时间共用。
    static func iso8601String(from date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }

    /// 已知 Entry/Quote 毫秒字段的 JSON 导出格式（P19-17）。
    /// 保留 UTC 及三位小数秒；2001 年前的有效毫秒也不猜秒单位。
    private static let diaryISOFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'"
        return formatter
    }()

    static func diaryISO8601String(milliseconds: Int?) -> String? {
        guard let value = milliseconds, value > 0 else { return nil }
        return diaryISOFormatter.string(from: Date(millisecondsSince1970: value))
    }

    /// 千分位整数（decimal、locale 默认）：个人页字数与回顾字数共用。
    /// 回 Optional，失败回退文案仍由调用方决定。
    static func decimalString(_ value: Int) -> String? {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        return formatter.string(from: NSNumber(value: value))
    }

    /// 一位小数（decimal、min/maxFractionDigits 均为 1、locale 默认）：
    /// 年报／回顾／Plus 永久档年数共用。回 Optional，各处原回退
    /// （%.1f／"\(value)"／localizedString）保留在调用方。
    static func oneDecimalString(_ value: Double) -> String? {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 1
        formatter.maximumFractionDigits = 1
        return formatter.string(from: NSNumber(value: value))
    }
}
