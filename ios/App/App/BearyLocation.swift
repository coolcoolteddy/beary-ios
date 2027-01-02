import Foundation
import UIKit
import CoreLocation
import MapKit

// ===== 日记位置（批 E，2026-10-30）=====
// 口径（预览 v2 + v3，方案 A；经纬度口径 2026-11-14 Li 改版，见下）：
// - 日记行存两段文本＋经纬度：location_name（精确地点文本）、location_district（区级文本）、
//   location_lat / location_lng（2026-11-14 Li 定，推翻方案 A“只存地点文字、不存经纬度”口径）。
// - 显示层以入库地名为准，不再二次逆地理编码覆盖（2026-12-14 定位街道不准修：
//   二次反解会把入库时选对的地名改成隔壁街）；只有坐标、无地名文本的篇
//   才在显示层反解补名（见 BearyLocationDisplayNames）。
// - 地图渲染时优先用存量经纬度直接落钉；无坐标的旧日记仍按文本现场地理编码
//   （见 BearyDiaryMapViewController，缓存只在内存、随页销毁）。
// - 展示口径（2026-12-09 Li 定删精度设置）：定位一律最细，不再按精度截断入库；
//   展示一律按入库值原样显示。作者本人看自己的日记原样显示；他人视角
//   仍按服务端脱敏（精确经纬度不外泄，精确名仅当区级非空才示）。
// - 作者本人看自己的公开篇也原样显示（2026-12-01 重做覆盖了 2026-11-10
//   “与他人视角一致”那条；“不另附提示行”不变）。
// - 他人视角 fail-closed：只有精确名、没有地域文本时，他人行直接不显示位置行，
//   绝不把精确名当地域文本兜底露出。

/// 编辑器/草稿/发布共用的位置值（两段文本＋经纬度）。
struct DiaryLocation: Equatable {
    var name: String?
    var district: String?
    /// 2026-11-19 七组版：定位地址精度分级字段（发布时随地点一起存，
    /// 取自 placemark；缺字段时显示层向粗回退，绝不拿精确名凑数）。
    /// country：国家；region：省/州（地区/大洲档）；city：城市；
    /// street：街道名（街名，不含门牌号）。
    var country: String?
    var region: String?
    var city: String?
    var street: String?
    /// 2026-11-14 Li 定：地点改存经纬度（推翻方案 A 只存文本口径）；写路径下坐标
    /// 恒随文本一起存（定位／搜索结果自带坐标）；显示层按当前语言逆地理编码取地名。
    var latitude: Double?
    var longitude: Double?

    /// 是否有可上图的位置：文本任一字段非空，或坐标齐全可用。
    /// 只有坐标、无文本的篇（旧数据/导入）也要上图，不能被 isEmpty 静默丢掉。
    var hasLocation: Bool { !isEmpty || hasCoordinates }

    var isEmpty: Bool {
        // 2026-11-19 七组版：精度分级字段也是位置——只剩国家/地区时仍算有位置。
        let fields = [name, district, country, region, city, street]
        return fields.allSatisfy { ($0 ?? "").trimmed.isEmpty }
    }

    /// 坐标是否齐全可用：写路径下坐标恒随文本一起存，旧日记无坐标时为 false；
    /// (0,0) 不是真实地点，按无效处理。
    var hasCoordinates: Bool {
        guard let lat = latitude, let lng = longitude else { return false }
        return (-90...90).contains(lat) && (-180...180).contains(lng) && (lat != 0 || lng != 0)
    }

    init(name: String?, district: String?, latitude: Double? = nil, longitude: Double? = nil, country: String? = nil, region: String? = nil, city: String? = nil, street: String? = nil) {
        let n = (name ?? "").trimmed
        let d = (district ?? "").trimmed
        self.name = n.nilIfEmpty
        self.district = d.nilIfEmpty
        func clean(_ value: String?) -> String? {
            let t = (value ?? "").trimmed
            return t.nilIfEmpty
        }
        self.country = clean(country)
        self.region = clean(region)
        self.city = clean(city)
        self.street = clean(street)
        self.latitude = latitude
        self.longitude = longitude
    }

    init(entry: Entry) {
        self.init(name: entry.locationName, district: entry.locationDistrict, latitude: entry.locationLatitude, longitude: entry.locationLongitude, country: entry.locationCountry, region: entry.locationRegion, city: entry.locationCity, street: entry.locationStreet)
    }
}

enum BearyLocationDisplay {
    /// 作者本人判定：服务端 isMine 为真，或作者 id 等于当前登录用户 id。
    /// isMine 缺失且未登录时一律按他人算（fail-closed，不凭空给精确值）。
    static func viewerIsAuthor(entry: Entry) -> Bool {
        if entry.isMine == true || entry.authorId == SessionManager.localAccountId { return true }
        if let authorId = entry.authorId, let viewerId = SessionManager.shared.currentUser?.id {
            return authorId == viewerId
        }
        return false
    }

    /// 卡片/详情/时间线/地图列表共用的位置行文案。
    /// 返回 nil = 不显示位置行（无位置、或他人视角下只有精确名无地域文本）。
    /// 口径（2026-12-01 Li 定重做）：展示一律按入库值原样显示，不再按精度
    /// 封顶——作者本人看自己的日记原样（精确名也显示）；他人看入库的最细
    /// 地域文本（精确名不进他人行，服务端已按此脱敏）。
    static func display(entry: Entry) -> String? {
        return display(
            location: DiaryLocation(entry: entry),
            viewerIsAuthor: viewerIsAuthor(entry: entry)
        )
    }

    static func display(location: DiaryLocation, viewerIsAuthor: Bool) -> String? {
        if location.isEmpty { return nil }
        if viewerIsAuthor {
            // 作者本人：入库值原样，最细字段优先（精确名也在内）。
            return location.name ?? location.street ?? location.district ?? location.city ?? location.region ?? location.country
        }
        // 非作者：入库的最细地域文本（细→粗：街道／区县／城市／地区／国家）；
        // 精确名不进他人行（与旧口径一致）。
        return location.street ?? location.district ?? location.city ?? location.region ?? location.country
    }

    /// 区级文本派生（逆地理编码/搜索 placemark 共用）：
    /// 中国地址 subAdministrativeArea 即区/县；缺失时退市级、再退省级，
    /// 绝不把街道/POI 名当区级用。
    static func district(from placemark: CLPlacemark) -> String? {
        for candidate in [placemark.subAdministrativeArea, placemark.locality, placemark.administrativeArea] {
            if let value = candidate?.trimmed, !value.isEmpty {
                return value
            }
        }
        return nil
    }

    /// 年度回顾/报告城市榜归一：只认市级名，精确地点（街道门牌、社区、
    /// 店名）绝不进城市榜。locationCity 来自 placemark.locality 本应是市级，
    /// 但存量数据可能被精确名污染，含数字或地址/POI 标记的一律拒绝；
    /// 无 city 时仅当 locationName 整串本身是市/自治州/地区/盟级才采用。
    /// 返回规范名（去空白、去重复市尾缀），同城不同写法归一去重。
    static func normalizedCityName(city: String?, name: String?) -> String? {
        func clean(_ value: String?) -> String? {
            let t = (value ?? "").trimmed
            return t.nilIfEmpty
        }
        // 标记字面量用 unicode 转义：是匹配数据不是界面文案，不进本地化目录。
        let addressMarkers = ["\u{53F7}", "\u{5F04}", "\u{5DF7}", "\u{793E}\u{533A}", "\u{5C0F}\u{533A}", "\u{6751}", "\u{5E7F}\u{573A}", "\u{5927}\u{53A6}", "\u{5546}\u{573A}", "\u{5496}\u{5561}", "\u{9152}\u{5E97}", "\u{5B66}\u{6821}", "\u{533B}\u{9662}", "\u{516C}\u{56ED}", "\u{8F66}\u{7AD9}", "\u{673A}\u{573A}"]
        func looksLikeAddress(_ value: String) -> Bool {
            if value.contains(where: { $0.isNumber }) { return true }
            if addressMarkers.contains(where: { value.contains($0) }) { return true }
            if (value.contains("\u{8DEF}") || value.contains("\u{8857}")) && value.count > 4 { return true }
            if !value.hasSuffix("\u{5E02}") && ["\u{533A}", "\u{53BF}", "\u{8857}\u{9053}", "\u{4E61}", "\u{9053}", "\u{6BB5}"].contains(where: { value.hasSuffix($0) }) { return true }
            return false
        }
        func canonical(_ value: String) -> String {
            var result = value.replacingOccurrences(of: " ", with: "")
            while result.hasSuffix("\u{5E02}\u{5E02}") { result = String(result.dropLast()) }
            return result
        }
        if let city = clean(city), city.count <= 16, !looksLikeAddress(city) {
            return canonical(city)
        }
        if let name = clean(name), name.count <= 12, !looksLikeAddress(name),
           ["\u{5E02}", "\u{81EA}\u{6CBB}\u{5DDE}", "\u{5730}\u{533A}", "\u{76DF}"].contains(where: { name.hasSuffix($0) }) {
            return canonical(name)
        }
        return nil
    }

    /// 写路径地名派生（搜索结果/逆地理编码/附近 POI 共用）：优先用
    /// placemark.name，缺失时拼路名＋门牌号；结果统一过地址去重
    /// （见 dedupedAddressName），不把重复段存进日记。
    static func name(from placemark: CLPlacemark) -> String? {
        if let name = placemark.name?.trimmed, !name.isEmpty {
            return dedupedAddressName(name)
        }
        let parts = [placemark.thoroughfare, placemark.subThoroughfare]
            .compactMap { $0?.trimmed }
            .filter { !$0.isEmpty }
        guard !parts.isEmpty else { return nil }
        return dedupedAddressName(parts.joined(separator: " "))
    }

    /// 当前位置地名（2026-12-13 Li 定优先级）：店名/POI、小区＋栋号、
    /// 街道门牌，取最细可得。街道门牌是最近沿街地址的插值，人在小区/
    /// 商场/店里时显示它就像「不是我所在的地方」，故 POI/小区名在前；
    /// 但候选须过过滤（与街道/区市同名或互为包含、街道式结尾的丢弃，
    /// 防 2026-12-11 附近 POI 挂错）。最近 POI 的距离印证在
    /// BearyCurrentPlaceResolver 里做，本函数只管 placemark 自带候选。
    static func nameForCurrentLocation(from placemark: CLPlacemark) -> String? {
        if let candidate = placeCandidate(from: placemark) {
            return candidate
        }
        let parts = [placemark.thoroughfare, placemark.subThoroughfare]
            .compactMap { $0?.trimmed }
            .filter { !$0.isEmpty }
        if !parts.isEmpty {
            return dedupedAddressName(parts.joined(separator: " "))
        }
        return nil
    }

    /// placemark 自带的 POI/小区候选：areasOfInterest 优先，其次
    /// placemark.name（小区＋栋号常在此，如「某某小区3栋」原样保留）。
    /// 与街道/门牌/区/市同名或互为包含的视为地址重复，丢弃。
    static func placeCandidate(from placemark: CLPlacemark) -> String? {
        let addressParts = [placemark.thoroughfare, placemark.subThoroughfare,
                            placemark.subLocality, placemark.locality,
                            placemark.subAdministrativeArea, placemark.administrativeArea]
            .compactMap { $0?.trimmed }
            .filter { !$0.isEmpty }
        for raw in (placemark.areasOfInterest ?? []) + [placemark.name].compactMap({ $0 }) {
            var candidate = raw.trimmed
            guard !candidate.isEmpty else { continue }
            // AOI 常带省/市/区/街道前缀（如「宁波市鄞州区万达广场」）：
            // 旧口径只要候选包含任一地址段就整条丢弃，场馆名被自己
            // 的前缀误杀、落回路名。改剥前缀：逐段去掉开头的地址段，
            // 剩下的才是场馆/小区名；剥完为空或与地址段完全相同才丢。
            for part in addressParts.sorted(by: { $0.count > $1.count }) {
                if candidate == part { candidate = ""; break }
                if candidate.hasPrefix(part) {
                    candidate = String(candidate.dropFirst(part.count))
                        .trimmed
                }
            }
            guard !candidate.isEmpty,
                  !addressParts.contains(where: { $0.contains(candidate) }) else { continue }
            return dedupedAddressName(candidate)
        }
        return nil
    }

    /// 地址去重（2026-11-18 定位重做）：同一段地址不得重复出现（如
    /// “朝晖路 248 弄 248 弄 21 号”里的“248 弄”）。只处理两种实测形态：
    /// 按空白分词后紧邻重复的词组、与无空白时紧邻重复的字符段；重复段
    /// 须含数字才删（防误删正常叠词），最多清两轮。
    static func dedupedAddressName(_ raw: String) -> String {
        var text = raw.trimmed
        for _ in 0..<2 {
            let deduped = dedupedAddressNameOnce(text)
            guard deduped != text else { break }
            text = deduped
        }
        return text
    }

    private static func dedupedAddressNameOnce(_ text: String) -> String {
        // 形态一：按空白分词，紧邻重复的词组（含数字才删，如“248 弄”）。
        let tokens = text.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        if tokens.count >= 2 {
            for count in (1...min(3, tokens.count / 2)).reversed() {
                for start in 0...(tokens.count - count * 2) {
                    let first = tokens[start..<(start + count)]
                    let second = tokens[(start + count)..<(start + count * 2)]
                    guard first.elementsEqual(second) else { continue }
                    let joined = first.joined(separator: " ")
                    guard joined.rangeOfCharacter(from: .decimalDigits) != nil else { continue }
                    var result = tokens
                    result.removeSubrange((start + count)..<(start + count * 2))
                    return result.joined(separator: " ")
                }
            }
        }
        // 形态二：无空白，紧邻重复的字符段（含数字才删、段长 ≥ 3，如“248弄”）。
        let chars = Array(text)
        if chars.count >= 6 {
            for length in (3...(chars.count / 2)).reversed() {
                for start in 0...(chars.count - length * 2) {
                    let first = chars[start..<(start + length)]
                    let second = chars[(start + length)..<(start + length * 2)]
                    guard first.elementsEqual(second) else { continue }
                    let segment = String(first)
                    guard segment.rangeOfCharacter(from: .decimalDigits) != nil else { continue }
                    var result = chars
                    result.removeSubrange((start + length)..<(start + length * 2))
                    return String(result)
                }
            }
        }
        return text
    }

    /// 编辑器定位行短名（单行显示）：名字里含区级时只留区级往后的部分
    /// （省市前缀去掉，如“浙江省宁波市鄞州区天童南路 123 号”→“鄞州区天童南路 123 号”）；
    /// 不含区级（店名/地名）或无区级时原样返回。去重口径与 dedupedAddressName 一致。
    static func shortenedAddressName(_ raw: String, district: String?) -> String {
        let text = dedupedAddressName(raw)
        guard let district = district?.trimmed, !district.isEmpty,
              let range = text.range(of: district) else { return text }
        return String(text[range.lowerBound...])
    }
}

/// 按当前系统语言重取地名（2026-11-14 Li 定，推翻方案 A“只存地点文字、不存经纬度”口径）：
/// 日记地点改存经纬度；显示层按当前语言逆地理编码取地名，切语言后地名跟着变；
/// 逆地理编码失败／离线时回退显示原存地名（调用方保留同步算出的原存文本行）；
/// 无经纬度的旧日记不解析，只显示原存地名。
/// 地名派生与写路径同口径（placemark.name + district(from:)），只差语言是当前的；
/// 可见性脱敏与同步 display 完全一致（公开→精度封顶后的地域文本、私密→精度封顶、他人→地域文本）。
enum BearyLocationDisplayNames {
    /// 坐标＋语言 → 解析出的（精确名，区级，国家，省/州，城市，街道）。
    /// 本地化批4支21：内存缓存落盘到按账号分桶的文件（冷启动／离线
    /// 直接命中、不再每次渲染都逆地理编码）；切语言后键里的语言变了，
    /// 旧缓存自然不再命中。上限 500 条，超了删最旧（按落盘时间）。
    /// 专家 C 组 L15-01（2026-12-25）：失败／无结果写负缓存（同桶
    /// 落盘、约 7 天 TTL、成功即清），自动渲染不再反复外发同一精确
    /// 坐标；自动定位开关关时不自动反解（闸判定见 BearyGeocodeGate），
    /// 用户点开详情的单次解析除外。位置行保留既有占位，不新增文案。
    private static var cache: [String: (name: String?, district: String?, country: String?, region: String?, city: String?, street: String?)] = [:]
    private static var loadedAccountId: Int?
    private static var savedAtByKey: [String: TimeInterval] = [:]
    /// 负缓存：键 → 最近一次失败／无结果时间，与成功缓存同文件同桶。
    private static var negativeCache: [String: TimeInterval] = [:]

    private struct DiskEntry: Codable {
        var name: String?
        var district: String?
        var country: String?
        var region: String?
        var city: String?
        var street: String?
        var savedAt: TimeInterval
        /// 负缓存条目标记（L15-01）：非空即失败记录，地名字段恒空；
        /// 旧落盘文件无此字段，可选解码兼容。
        var failedAt: TimeInterval?
    }

    private static func diskURL(accountId: Int) -> URL? {
        // 按账号分桶（16 一般9）：此前参数被忽略、恒写 -1 文件，
        // 精确坐标作键的地名缓存跨账号共享，注释口径与实现不符。
        BearyPaths.appSupport?
            .appendingPathComponent("beary_geocode_cache_\(accountId).json")
    }

    /// 按当前账号桶载入落盘缓存（调用方须在主线程，与本枚举既有口径
    /// 一致）：切号后旧号条目整表换掉，不跨号读地名。
    private static func loadDiskCacheIfNeeded() {
        // 未登录走 -1 游客桶（与日记桶同口径），不与登录账号混读。
        let accountId = BearyDraftStore.currentAccountId ?? -1
        guard loadedAccountId != accountId else { return }
        loadedAccountId = accountId
        cache = [:]
        savedAtByKey = [:]
        negativeCache = [:]
        guard let url = diskURL(accountId: accountId),
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([String: DiskEntry].self, from: data) else { return }
        for (key, entry) in decoded {
            if let failedAt = entry.failedAt {
                negativeCache[key] = failedAt
            } else {
                cache[key] = (entry.name, entry.district, entry.country, entry.region, entry.city, entry.street)
                savedAtByKey[key] = entry.savedAt
            }
        }
        negativeCache = BearyGeocodeGate.prunedNegativeCache(
            negativeCache, now: Date().timeIntervalSince1970)
    }

    private static func saveDiskCache() {
        guard let accountId = loadedAccountId, let url = diskURL(accountId: accountId) else { return }
        if cache.count + negativeCache.count > 500 {
            let overflow = cache.count + negativeCache.count - 500
            let stamps = savedAtByKey.map { ($0.key, $0.value) }
                + negativeCache.map { ($0.key, $0.value) }
            let oldest = stamps.sorted { $0.1 < $1.1 }.prefix(overflow).map { $0.0 }
            for key in oldest {
                cache[key] = nil
                savedAtByKey[key] = nil
                negativeCache[key] = nil
            }
        }
        var disk: [String: DiskEntry] = [:]
        for (key, names) in cache {
            disk[key] = DiskEntry(name: names.name, district: names.district, country: names.country,
                                  region: names.region, city: names.city, street: names.street,
                                  savedAt: savedAtByKey[key] ?? Date().timeIntervalSince1970,
                                  failedAt: nil)
        }
        for (key, failedAt) in negativeCache where disk[key] == nil {
            disk[key] = DiskEntry(name: nil, district: nil, country: nil,
                                  region: nil, city: nil, street: nil,
                                  savedAt: failedAt, failedAt: failedAt)
        }
        if let data = try? JSONEncoder().encode(disk) {
            try? data.writeAtomically(to: url)
        }
    }
    /// A map read may reuse an authorized coordinate hit, but must never seed
    /// another surface's disk cache or join an earlier map's in-flight work.
    final class MapLookups {
        fileprivate typealias Names = (name: String?, district: String?, country: String?, region: String?, city: String?, street: String?)
        fileprivate var submit: ((() -> Void) -> Bool)?

        init(submit: @escaping (() -> Void) -> Bool) {
            self.submit = submit
        }

        fileprivate var hits: [String: Names] = [:]
        fileprivate var failures: [String: TimeInterval] = [:]
        fileprivate var waiting: [String: [(Names?) -> Void]] = [:]
        fileprivate var tasks: [String: () -> Void] = [:]

        func cancel() {
            submit = nil
            waiting.removeAll()
            for cancelTask in tasks.values { cancelTask() }
            tasks.removeAll()
            hits.removeAll()
            failures.removeAll()
        }
    }

    /// 在途解析的回调表：同坐标同语言只发一次请求，多处共用回包。
    private static var pending: [String: [((name: String?, district: String?, country: String?, region: String?, city: String?, street: String?)?) -> Void]] = [:]

    private static func cacheKey(latitude: Double, longitude: Double) -> String {
        let lang = Locale.preferredLanguages.first ?? Locale.current.identifier
        return "\(latitude),\(longitude)|\(lang)"
    }

    /// 当前语言的地名（精确名，区级，国家，省/州，城市，街道）：有经纬度时逆地理编码取当语言地名；
    /// 失败／无经纬度／解析出空地名时回 nil，调用方保留原存文本。
    /// 回调总在主线程、总异步投递（缓存命中也不例外，调用方在 cellForRow 内调也安全）；
    /// 同一行重复渲染共用一次在途请求。调用方须在主线程调用。
    /// userInitiated 只认用户点开详情的单次解析；卡片滚动等自动面
    /// 传 false，过自动定位开关＋负缓存闸（L15-01）。
    static func resolvedNames(for entry: Entry, userInitiated: Bool = false, map: MapLookups? = nil, completion: @escaping ((name: String?, district: String?, country: String?, region: String?, city: String?, street: String?)?) -> Void) {
        // 入库已有地名文本即以入库为准，不二次反解覆盖（2026-12-14 修：
        // 入库时选对的街道会被显示层重新反解成隔壁街；手动选定的地点
        // 更不许覆盖）。只有坐标、无文本的篇才反解补名。
        guard DiaryLocation(entry: entry).isEmpty else {
            DispatchQueue.main.async { completion(nil) }
            return
        }
        guard let lat = entry.locationLatitude, let lng = entry.locationLongitude else {
            DispatchQueue.main.async { completion(nil) }
            return
        }
        resolvedNames(latitude: lat, longitude: lng,
                      userInitiated: userInitiated, map: map, completion: completion)
    }

    /// 坐标级收口：条目反解与地图文本编码坐标补层级共用同一份
    /// 成功缓存、负缓存与外发闸，不再各发各的（L15-01 横扫）。
    /// 调用方须在主线程调用，回调总在主线程异步投递。
    static func resolvedNames(latitude lat: Double, longitude lng: Double, userInitiated: Bool = false, map: MapLookups? = nil, completion: @escaping ((name: String?, district: String?, country: String?, region: String?, city: String?, street: String?)?) -> Void) {
        guard (-90...90).contains(lat), (-180...180).contains(lng), (lat != 0 || lng != 0) else {
            DispatchQueue.main.async { completion(nil) }
            return
        }
        loadDiskCacheIfNeeded()
        let key = cacheKey(latitude: lat, longitude: lng)
        if let cached = map?.hits[key] ?? cache[key] {
            DispatchQueue.main.async { completion(cached) }
            return
        }
        // 在途请求共用回包，不新发外发面，开关中途关掉也不拦加入。
        if let map {
            if map.waiting[key] != nil {
                map.waiting[key]?.append(completion)
                return
            }
        } else if pending[key] != nil {
            pending[key]?.append(completion)
            return
        }
        // 外发闸（L15-01）：自动面开关关／负缓存未过期不新发请求，
        // 调用方保留既有占位行；点开详情的单次解析放行。
        guard BearyGeocodeGate.shouldRequest(
            autoLocationEnabled: BearyAutoFetch.isLocationEnabled,
            userInitiated: userInitiated,
            negativeFailedAt: map?.failures[key] ?? negativeCache[key],
            now: Date().timeIntervalSince1970) else {
            DispatchQueue.main.async { completion(nil) }
            return
        }
        // 记下请求所属账号桶：回包时已切号则不落盘，防坐标键串桶。
        let requestAccountId = loadedAccountId
        let geocoder = CLGeocoder()
        if let map {
            map.waiting[key] = [completion]
            map.tasks[key] = { geocoder.cancelGeocode() }
        } else {
            pending[key] = [completion]
        }
        let location = CLLocation(latitude: lat, longitude: lng)
        let receive: CLGeocodeCompletionHandler = { placemarks, _ in
            DispatchQueue.main.async {
                let callbacks: [(MapLookups.Names?) -> Void]
                if let map {
                    guard map.tasks.removeValue(forKey: key) != nil else { return }
                    callbacks = map.waiting.removeValue(forKey: key) ?? []
                } else {
                    callbacks = pending.removeValue(forKey: key) ?? []
                }
                loadDiskCacheIfNeeded()
                let sameAccount = loadedAccountId == requestAccountId
                func failed() {
                    if let map {
                        map.failures[key] = Date().timeIntervalSince1970
                    } else if sameAccount {
                        negativeCache[key] = Date().timeIntervalSince1970
                        saveDiskCache()
                    }
                    callbacks.forEach { $0(nil) }
                }
                guard let placemark = placemarks?.first else { failed(); return }
                // 只有坐标无文本时才走到这里补名：同当前位置口径取最细可得。
                let name = BearyLocationDisplay.nameForCurrentLocation(from: placemark)
                let district = BearyLocationDisplay.district(from: placemark)
                // 精度分级字段随同一份 placemark 一起取（显示按入库值原样，
                // 缺字段向粗回退；与发布时存库的四字段同口径）。
                let resolved = DiaryLocation(name: name, district: district, latitude: lat, longitude: lng,
                                             country: placemark.country, region: placemark.administrativeArea,
                                             city: placemark.locality, street: placemark.thoroughfare)
                guard !resolved.isEmpty else { failed(); return }
                let names = (name, district, placemark.country, placemark.administrativeArea, placemark.locality, placemark.thoroughfare)
                if let map {
                    map.hits[key] = names
                } else if sameAccount {
                    cache[key] = names
                    savedAtByKey[key] = Date().timeIntervalSince1970
                    negativeCache[key] = nil
                    saveDiskCache()
                }
                callbacks.forEach { $0(names) }
            }
        }
        let start = { geocoder.reverseGeocodeLocation(location, completionHandler: receive) }
        if let map {
            guard map.submit?(start) == true else {
                map.tasks[key] = nil
                map.waiting[key] = nil
                return
            }
        } else {
            start()
        }
    }

    /// 当前语言的位置行：有经纬度时逆地理编码取当语言地名，成功即按显示口径算行文；
    /// 失败／无经纬度时回 nil，调用方保留原存文本行。回调总在主线程、总异步投递。
    static func displayLine(for entry: Entry, userInitiated: Bool = false, map: MapLookups? = nil, completion: @escaping (String?) -> Void) {
        resolvedNames(for: entry, userInitiated: userInitiated, map: map) { names in
            guard let names = names else {
                completion(nil)
                return
            }
            let line = BearyLocationDisplay.display(
                location: DiaryLocation(name: names.name, district: names.district, latitude: entry.locationLatitude, longitude: entry.locationLongitude,
                                        country: names.country, region: names.region, city: names.city, street: names.street),
                viewerIsAuthor: BearyLocationDisplay.viewerIsAuthor(entry: entry))
            completion(line)
        }
    }

    /// 同步取缓存的地名行：当前语言的解析缓存已命中时直接返回按显示口径算出的行文
    /// （脱敏与 displayLine 完全一致）；未命中返回 nil，调用方走原存文本＋异步回包。
    /// 只读缓存，不触发解析；切语言后键里的语言变了，旧缓存自然不再命中。
    /// 调用方须在主线程调用。
    static func cachedDisplayLine(for entry: Entry) -> String? {
        loadDiskCacheIfNeeded()
        guard let lat = entry.locationLatitude, let lng = entry.locationLongitude,
              (-90...90).contains(lat), (-180...180).contains(lng), (lat != 0 || lng != 0) else { return nil }
        guard let names = cache[cacheKey(latitude: lat, longitude: lng)] else { return nil }
        return BearyLocationDisplay.display(
            location: DiaryLocation(name: names.name, district: names.district, latitude: lat, longitude: lng,
                                    country: names.country, region: names.region, city: names.city, street: names.street),
            viewerIsAuthor: BearyLocationDisplay.viewerIsAuthor(entry: entry))
    }
}

/// 卡片与详情共用的底行（地址＋天气）渲染：位置行刷新与底行显隐。
/// 两处原先各写一套，流程逐字相同，只差标签／行视图标识符与异步回包的
/// id 守卫（卡片凭 cellEntryId，详情凭 entry.id）；抽成 helper 后标签与
/// 行视图作参数传入，id 守卫与弱引用各留调用方。
/// BearyLocationDisplay.display 与 BearyLocationDisplayNames 本已共享，不动。
enum BearyBottomRow {
    /// 底行（地址＋天气）显隐：地址与天气任一有内容即显，全无即整行隐藏、
    /// 不占位；无地址时地址组与间隔同藏，天气顶到左边缘。
    static func updateVisibility(locationLabel: UILabel, locationIconView: UIView, weatherSpacer: UIView, locationStack: UIView, weatherWrapLabel: UILabel, weatherNameLabel: UILabel, weatherTempLabel: UILabel) {
        let hasLocation = !(locationLabel.text ?? "").isEmpty
        let hasWeather = !weatherWrapLabel.isHidden || !weatherNameLabel.isHidden || !weatherTempLabel.isHidden
        // 空格占位（坐标篇反解中/失败保留行高）：图标只淡出不藏——藏掉会
        // 收掉图标宽与间距、天气组横移；alpha 0 保宽保位，真实行文回来恢复。
        locationIconView.alpha = locationLabel.text == " " ? 0 : 1
        locationIconView.isHidden = !hasLocation
        locationLabel.isHidden = !hasLocation
        weatherSpacer.isHidden = !hasLocation
        locationStack.isHidden = !hasLocation && !hasWeather
    }

    /// 位置行刷新（同步部分）：文案与脱敏全走 BearyLocationDisplay.display；
    /// display 返回 nil 时清文＋刷新显隐；缓存命中时首帧直接用解析后的行文，
    /// 不等异步回包，天气组首帧即在终位。返回 true 表示缓存未命中、调用方
    /// 仍需走 BearyLocationDisplayNames.displayLine 异步回包（回包应用见
    /// applyResolvedLine，id 守卫由调用方在闭包里先做）。
    @discardableResult
    static func refreshLocationRow(entry: Entry, locationLabel: UILabel, updateVisibility: () -> Void) -> Bool {
        guard let line = BearyLocationDisplay.display(entry: entry) else {
            // 只有坐标、无地名文本：仍走异步反解补名（2026-12-14 修，
            // 此前直接返回 false，坐标篇永远补不上地名）。布局跳动批 13：
            // 首帧预留一行高（空格占位），反解回来同高换文，不顶动下方内容；
            // 反解失败由调用方 retainLocationPlaceholder 保留占位高（见下）。
            if DiaryLocation(entry: entry).hasCoordinates {
                locationLabel.text = " "
                updateVisibility()
                return true
            }
            locationLabel.text = nil
            updateVisibility()
            return false
        }
        locationLabel.text = line
        updateVisibility()
        // 跳动审计第 12 条：缓存命中时首帧直接用解析后的行文，不等异步回包，
        // 天气组首帧即在终位；缓存未命中才走异步回包。
        if let cached = BearyLocationDisplayNames.cachedDisplayLine(for: entry) {
            locationLabel.text = cached
            updateVisibility()
            return false
        }
        return true
    }

    /// 位置行异步回包应用（布局跳动批 13）：已有真实行文时不当场换文顶动
    /// 天气组/下方内容——反解结果已进缓存，下次刷新首帧经 cachedDisplayLine
    /// 生效；只有空格占位（坐标篇预留行高）或空行时才同高换文。
    static func applyResolvedLine(_ resolved: String, locationLabel: UILabel, locationLineRow: UIView, updateVisibility: () -> Void, animateTransition: Bool = true) {
        let current = locationLabel.text ?? ""
        guard current.isEmpty || current == " " else { return }
        guard resolved != current else { return }
        locationLabel.text = resolved
        updateVisibility()
    }

    /// 反解失败保留占位（布局补修）：空格占位不清、整行不塌——清掉会让
    /// 下方内容当场上跳一行。占位行高保留、图标经 updateVisibility 淡出
    /// 保宽，天气组位置不动；真实行文（非占位）本就不走这里、不动。
    /// 下次刷新若反解成功（缓存/重试），同高换真实行文、图标恢复。
    static func retainLocationPlaceholder(locationLabel: UILabel, updateVisibility: () -> Void) {
        guard locationLabel.text == " " else { return }
        updateVisibility()
    }
}

/// 地图聚合组：本人按精确地点名 + 区级聚合（同名换区拆成不同组；
/// 只有地点名的记录单独成组，不猜它属于哪个区），他人按区级聚合。
/// 聚合是 Entry 列表的纯函数（不另建缓存、不轮询），可见性翻转/删除/
 /// 回收站/注销的同步由调用方重拉列表后重算自然达成，不存在过期地图缓存。
struct BearyLocationMapGroup {
    /// 稳定组 ID（P1-6）：本人组 = 名 + 区（同名换区是不同 ID）、
    /// 只有地点名时 ID 只有名、无名退区级；他人组恒为区级。
    /// n:/d: 前缀防名-only 与区-only 同文本撞 ID（如地点名恰好
    /// 等于某区级文本）。查组、缓存键、编码查询一律按 id；
    /// key 只作展示文本，不作身份——同名不同区的两组 key 可以相同。
    let id: String
    /// 展示文本：本人 = 精确地点名（无名退区级），他人 = 区级。
    let key: String
    let entries: [Entry]
    /// 他人组恒为真（键已是区级）；本人组为假（键是精确文本，见方案 A 漂移说明）。
    let isDistrictOnly: Bool

    var count: Int { entries.count }
}

enum BearyLocationMap {
    /// 聚合入口。过滤规则（与展示层同口径）：
    /// - 无位置（名与区双空）不进地图、不留空点；
    /// - 暗格、上锁、示例与私密占位不进；
    /// - 他人视角：只进有效公开篇，且必须有区级（无区级不进不计入）；
    /// - 本人视角：私密 + 公开都进。
    private static func groupDescriptor(entry: Entry, viewerIsAuthor: Bool) -> (id: String, key: String, districtOnly: Bool)? {
        guard entry.isMapEligible else { return nil }
        let location = DiaryLocation(entry: entry)
        guard location.hasLocation else { return nil }
        if viewerIsAuthor {
            if let name = location.name {
                if let district = location.district, district != name {
                    return ("n:\(name)\u{1F}d:\(district)", name, false)
                }
                return ("n:\(name)", name, false)
            }
            if let district = location.district ?? location.city ?? location.region ?? location.country {
                return ("d:\(district)", district, false)
            }
            if location.hasCoordinates, let lat = location.latitude, let lng = location.longitude {
                return (String(format: "c:%.3f,%.3f", lat, lng),
                        NSLocalizedString("map.unnamed_place", comment: ""), false)
            }
            return nil
        }
        guard entry.isPublic == true, let district = location.district else { return nil }
        return ("d:\(district)", district, true)
    }

    /// Use the same eligibility and grouping rules without building and sorting
    /// the whole map just to decide whether its entry should be shown.
    static func hasGroups(entries: [Entry], viewerIsAuthor: Bool) -> Bool {
        entries.contains { groupDescriptor(entry: $0, viewerIsAuthor: viewerIsAuthor) != nil }
    }

    static func groups(entries: [Entry], viewerIsAuthor: Bool) -> [BearyLocationMapGroup] {
        var buckets: [String: [Entry]] = [:]
        var displayKeys: [String: String] = [:]
        var districtOnlyIds = Set<String>()
        for entry in entries {
            guard let group = groupDescriptor(entry: entry, viewerIsAuthor: viewerIsAuthor) else { continue }
            buckets[group.id, default: []].append(entry)
            displayKeys[group.id] = group.key
            if group.districtOnly { districtOnlyIds.insert(group.id) }
        }
        return buckets.map { id, list in
            BearyLocationMapGroup(id: id, key: displayKeys[id] ?? id, entries: list, isDistrictOnly: districtOnlyIds.contains(id))
        }.sorted { a, b in
            if a.count != b.count { return a.count > b.count }
            if a.key != b.key { return a.key < b.key }
            return a.id < b.id
        }
    }
}

/// 定位图标铁律（Li 2026-10-30 新令）：一律用 beary-ui 官方包，不许自绘、不用 SF Symbol
/// 做主图标顶替。本函数只返回官方 icon_location，不设任何回退：资产缺失时返回 nil，
/// 调用方按占位处理（按钮保留可点 + VoiceOver 文案，不画替代图、不上线替代视觉）。
/// 已核验：基线 Assets 内确有 icon_location.imageset（@1x/@2x/@3x、template 渲染，
/// 单线手绘定位针），故本批实际不缺图标，nil 分支只是防资产被误删的 fail-safe。
enum BearyLocationIcon {
    static func image(pointSize: CGFloat) -> UIImage? {
        return BearyIconImages.image(named: "icon_location", pointSize: pointSize)
    }
}


/// 当前位置解析（2026-12-13 定位不准修）：逆地理编码与最近 POI 并行，
/// 显示优先级 店名/POI（距离印证过）→ 小区＋栋号（placemark 候选）→
/// 街道门牌。大场馆 POI（商场/大学/医院等）优先于路名：其钉常在
/// 场馆中心，人在场内边缘距钉可达百米，且场内小店密集会让普通 POI
/// 的唯一性门槛永远过不了、落回路名（2026-12-16 Li 在万达广场被定
/// 成路名）。故大场馆距坐标 ≤150 米且与第二近大场馆拉开 ≥30 米即
/// 采纳，不受小店干扰。普通 POI 门槛不变：距坐标 ≤25 米且与第二近
/// 拉开 ≥15 米（密集商业区最近点易是隔壁店，无唯一性不采纳）。
/// POI 请求 2.5 秒
/// 未回先按 placemark 结算，不阻塞。粗定位权限下不采纳店名/门牌，
/// 只给区级（坐标是公里级，细名必错）。
enum BearyCurrentPlaceResolver {
    /// 大场馆类别（MapKit 无商场类别，商场靠名字标记识别）：占地大、钉在中心、人在里面是常态，名字就是
    /// 人所在的地方（商场最典型）；小店/餐厅不在此列，仍走严格门槛。
    private static let largeVenueCategories: Set<MKPointOfInterestCategory> = [
        .university, .hospital, .museum, .stadium, .hotel,
        .amusementPark, .airport, .zoo, .aquarium, .nationalPark,
        .store, .publicTransport,
    ]

    /// POI 候选里挑采纳名（纯函数，距离单位米）：先大场馆、后普通 POI，
    /// 门槛见枚举头注释；都不合格回 nil，调用方落回 placemark 候选/路名。
    static func adoptedPOIName(candidates: [(name: String, distance: CLLocationDistance, isLargeVenue: Bool)], accuracy: Double) -> String? {
        // 同一 POI 可能被两个请求都拉回：按名去重（留最近距离、大场馆标记取或），
        // 否则自己和自己比唯一性、永远拉不开。
        var byName: [String: (name: String, distance: CLLocationDistance, isLargeVenue: Bool)] = [:]
        for candidate in candidates {
            if let existing = byName[candidate.name] {
                byName[candidate.name] = (candidate.name, min(existing.distance, candidate.distance),
                                          existing.isLargeVenue || candidate.isLargeVenue)
            } else {
                byName[candidate.name] = candidate
            }
        }
        let deduped = Array(byName.values)
        let venues = deduped.filter { $0.isLargeVenue }.sorted { $0.distance < $1.distance }
        // 定位误差越大、采纳半径越收，但场馆钉在中心、人在场内边缘
        // 距钉本就可达百米：半径给到 180-误差、下限 100 米（旧口径
        // 150-误差下限 80，室内误差 65 米时只认 85 米内，人在商场里
        // 却认不出商场）。唯一性间隔 30 米不变，防认错隔壁场馆。
        let venueLimit = max(100, 180 - accuracy)
        if let nearest = venues.first, nearest.distance <= venueLimit,
           venues.count == 1 || venues[1].distance >= nearest.distance + 30 {
            return BearyLocationDisplay.dedupedAddressName(nearest.name)
        }
        let ranked = deduped.sorted { $0.distance < $1.distance }
        // 普通 POI：定位够准（误差 ≤15 米）时半径放宽到 40 米、间隔
        // 10 米（店钉常在门口/中心，25 米门槛在小区/街区里太苛刻）；
        // 误差大时维持旧严格门槛，防挂错隔壁店。
        let ordinaryLimit: CLLocationDistance = accuracy <= 15 ? 40 : 25
        let ordinaryGap: CLLocationDistance = accuracy <= 15 ? 10 : 15
        if let nearest = ranked.first, nearest.distance <= ordinaryLimit,
           ranked.count == 1 || ranked[1].distance >= nearest.distance + ordinaryGap {
            return BearyLocationDisplay.dedupedAddressName(nearest.name)
        }
        return nil
    }

    /// accuracy 为定位结算时的 horizontalAccuracy（米），分档降级
    /// （2026-12-18 Li 报地点不精细）：街道门牌只认误差 ≤50 米（粗
    /// 坐标冒充街道会写错街，2026-12-14 教训）；但大场馆 POI 在
    /// 误差 ≤150 米时仍可采纳——室内/商场里 GPS 误差常 65–141 米，
    /// 旧口径一刀切只给区级，人在商场里只剩「鄞州区」。普通小店
    /// POI 仍只在街道档采纳。accuracy 必传（防漏传误放行）；负数
    /// 视为无效误差，只给区级。
    static func resolve(latitude: Double, longitude: Double, accuracy: Double,
                        completion: @escaping (DiaryLocation?) -> Void) {
        let coordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        let reduced = CLLocationManager().accuracyAuthorization == .reducedAccuracy
        let streetLevelAllowed = !reduced && accuracy >= 0 && accuracy <= 50
        let venueLevelAllowed = !reduced && accuracy >= 0 && accuracy <= 150
        var placemark: CLPlacemark?
        var geocodeDone = false
        var poiName: String?
        var poiDone = !venueLevelAllowed
        var finished = false
        func finishIfReady() {
            guard !finished, geocodeDone, poiDone else { return }
            finished = true
            guard let placemark else { completion(nil); return }
            let district = BearyLocationDisplay.district(from: placemark)
            // 街道档：POI/小区/门牌全可用；场馆档（误差 50–150 米）：
            // 只采纳大场馆 POI 名（poiName 在该档已过滤为场馆），
            // placemark 候选与门牌不用，防粗坐标写错街。
            let name = streetLevelAllowed
                ? (poiName ?? BearyLocationDisplay.nameForCurrentLocation(from: placemark))
                : poiName
            let place = DiaryLocation(
                name: name, district: district, latitude: latitude, longitude: longitude,
                country: placemark.country, region: placemark.administrativeArea,
                city: placemark.locality,
                street: streetLevelAllowed ? placemark.thoroughfare : nil)
            completion(place.isEmpty ? nil : place)
        }
        CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: latitude, longitude: longitude)) { placemarks, _ in
            DispatchQueue.main.async {
                placemark = placemarks?.first
                geocodeDone = true
                finishIfReady()
            }
        }
        guard venueLevelAllowed else { return }
        // 两个 POI 请求并行：普通请求（150 米区，店名严格门槛）＋大场馆
        // 过滤请求（600 米区，只拉商场/大学/医院等大类）。只扩普通请求
        // 区域会被场内小店把返回列表截断、商场本体反而拉不回来。
        var poiCandidates: [(name: String, distance: CLLocationDistance, isLargeVenue: Bool)] = []
        var poiPending = 2
        var searches: [MKLocalSearch] = []
        func poiSearchFinished() {
            poiPending -= 1
            guard poiPending == 0, !poiDone else { return }
            poiDone = true
            poiName = adoptedPOIName(candidates: streetLevelAllowed ? poiCandidates
                                        : poiCandidates.filter { $0.isLargeVenue },
                                        accuracy: accuracy)
            finishIfReady()
        }
        func startPOISearch(regionMeters: CLLocationDistance, filter: MKPointOfInterestFilter?) {
            let region = MKCoordinateRegion(center: coordinate, latitudinalMeters: regionMeters, longitudinalMeters: regionMeters)
            let request = MKLocalPointsOfInterestRequest(coordinateRegion: region)
            request.pointOfInterestFilter = filter
            let search = MKLocalSearch(request: request)
            searches.append(search)
            search.start { response, _ in
                DispatchQueue.main.async {
                    guard !poiDone else { return }
                    let origin = CLLocation(latitude: latitude, longitude: longitude)
                    poiCandidates += (response?.mapItems ?? [])
                        .compactMap { item -> (name: String, distance: CLLocationDistance, isLargeVenue: Bool)? in
                            guard let name = item.name?.trimmed,
                                  !name.isEmpty else { return nil }
                            let loc = CLLocation(latitude: item.placemark.coordinate.latitude,
                                                 longitude: item.placemark.coordinate.longitude)
                            // 国内 POI 类别常缺失/粗糙：商场式名字也算大场馆
                            // （标记用 unicode 转义，是匹配数据不是界面文案；
                            // 不含「广场」，城市广场/楼盘名太泛）。
                            let mallMarkers = ["\u{8D2D}\u{7269}\u{4E2D}\u{5FC3}", "\u{5546}\u{573A}", "\u{767E}\u{8D27}", "\u{5546}\u{4E1A}\u{4E2D}\u{5FC3}", "\u{8D2D}\u{7269}\u{516C}\u{56ED}", "\u{751F}\u{6D3B}\u{4E2D}\u{5FC3}", "\u{8D2D}\u{7269}\u{5E7F}\u{573A}"]
                            let isLargeVenue = (item.pointOfInterestCategory.map { largeVenueCategories.contains($0) } ?? false)
                                || mallMarkers.contains(where: { name.contains($0) })
                            return (name, origin.distance(from: loc), isLargeVenue)
                        }
                    poiSearchFinished()
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            guard !poiDone else { return }
            searches.forEach { $0.cancel() }
            poiDone = true
            poiName = adoptedPOIName(candidates: streetLevelAllowed ? poiCandidates
                                        : poiCandidates.filter { $0.isLargeVenue },
                                        accuracy: accuracy)
            finishIfReady()
        }
        startPOISearch(regionMeters: 300, filter: nil)
        startPOISearch(regionMeters: 600, filter: MKPointOfInterestFilter(including: Array(largeVenueCategories)))
    }
}

// MARK: - 天气 GPS 一次定位（2026-11-04）

/// 一次定位结果：只给调用方经纬度数值，不暴露 CLLocation 类型；
/// denied = 用户拒绝/受限（不再弹系统框）；unavailable = 定位失败/超时。
enum BearyOneShotLocationResult {
    /// accuracy 为结算 fix 的 horizontalAccuracy（米），供地名解析
    /// 判断能不能出街道级地名（见 BearyCurrentPlaceResolver）。
    case coordinate(latitude: Double, longitude: Double, accuracy: Double)
    case denied
    case unavailable
}

/// 定位诊断（2026-12-14 街道不准修）：最近一次一次定位的模式、结算
/// 路径与误差，只活在内存，开发者模式页读它显示，方便真机对。
enum BearyLocationDiagnostics {
    private(set) static var lastSummary: String?

    static func record(mode: BearyOneShotLocationMode, path: String, accuracy: Double?) {
        let modeText = mode == .precise ? "precise" : "fast"
        let accuracyText = accuracy.map { String(format: "%.0fm", $0) } ?? "-"
        let time = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        lastSummary = "\(time) · \(modeText) · \(path) · \(accuracyText)"
    }
}

/// 一次定位用途（2026-12-11 定位不准修）：天气/地图居中只要大概位置，
/// 走百米快路；挂日记地点/选地点要地名对，走精确模式。
enum BearyOneShotLocationMode {
    /// 百米级、误差 ≤200 米即结算、10 秒超时 ≤1000 米兜底（现行口径）。
    case fast
    /// GPS 级、误差 ≤30 米即结算；最多等约 10 秒用最好位置结算，
    /// 误差 >200 米判失败；50–200 米兜底结算只给区级地名
    /// （解析器按 accuracy 降级，不出街道，2026-12-14 修）。
    case precise
}

/// 天气钮／选地点共用的一次定位：复用地点气泡同款权限流程（未决定→请求授权，
/// 已允许→持续取位置，拒绝/受限→直接回落），不持续定位、不缓存坐标、不碰日记。
/// 完成回调恰好一次：成功、拒绝、失败、定位阶段超时（10 秒）任一先到即结算；
/// 实例靠静态表自持到结算，调用方无需持有。
/// 取位置策略（2026-11-30 定位慢／不准修）：
/// - 精度只要百米级（desiredAccuracy = hundredMeters）：日记只要区级＋3 公里内
///   附近地点＋天气，GPS 级精度没必要；默认 best 会让冷启动／室内等足 10 秒。
/// - 流式取位置（startUpdatingLocation）＋逐个验 fix：只认新鲜（30 秒内）且
///   误差合格的位置；先到的缓存旧位置／几公里粗位置不再直接当结果用。
/// - 新鲜且 ≤200 米即结算（常见 1–3 秒内）；系统已有新鲜位置时直接用，不等新 fix。
/// - 10 秒超时仍有可用位置（新鲜且 ≤1000 米）时按该位置结算，不再一律判失败。
/// - 大致位置权限下系统只给公里级位置，等不到 200 米：首个新鲜位置即结算，
///   不烧满 10 秒；这是用户选的精度上限，不是 bug。
/// - 瞬时 kCLErrorLocationUnknown 不再直接判失败（冷启动常见，先有错后有位置，
///   见 #1671），等超时再结算；拒绝才立即结算 .denied。
/// 精确模式（2026-12-11 Li 报定位不准）：百米口径对天气够、对日记地点名
/// 不够——200 米外逆地理编码出的街道/店名就是错的。挂地点/选地点改
/// desiredAccuracy = best（不用 nearestTenMeters：那是「十米够用」的提示，
/// 系统可能停在十几米不再细化；best 让 GPS 持续收敛，30 米门槛一到即结算，
/// 常见不比百米慢多少），误差 ≤30 米结算；未达标继续等、留最好 fix，
/// 约 10 秒后用最好位置结算，>200 米判 .unavailable。
/// R22 #11：授权等待与定位等待分阶段计时——等用户答权限框时不计时，授权通过
/// 后发出定位请求时才启动 10 秒定位超时；弹窗里停留再久，同意后本次
/// 仍走 GPS，不直接回落 IP。拒绝/受限仍立即结算 .denied。
final class BearyOneShotLocation: NSObject, CLLocationManagerDelegate {
    private static var active = [BearyOneShotLocation]()
    /// 定位阶段超时：两路均 10 秒。精确模式旧口径 6 秒，室内 GPS
    /// 还没收敛就超时结算粗坐标、地名降级区级（2026-12-18 Li 报
    /// 不精细）；达标 fix 本就提前结算，拉长只影响等不到准 fix 的
    /// 场景，那时多等几秒换场馆级地名值得。
    private var timeout: TimeInterval { 10 }
    /// 结算门槛：快路新鲜且误差 ≤200 米即够用（区级＋天气）；精确 ≤30 米
    /// 才结算（街道级地名要这个量级）。
    private var goodAccuracy: CLLocationDistance { mode == .precise ? 30 : 200 }
    /// 超时兜底门槛：快路 ≤1000 米仍可用；精确 >200 米不作位置结果。
    private var fallbackAccuracy: CLLocationDistance { mode == .precise ? 200 : 1000 }
    private let mode: BearyOneShotLocationMode
    /// 位置新鲜度：超过 30 秒的位置视为缓存旧位置，不直接当当前位置。
    private static let maxAge: TimeInterval = 30
    /// 大致位置权限下结算时调用一次（调用方决定如何提示，如 toast；默认 nil
    /// 不提示；调用在主线程）。编辑器在 viewDidLoad 挂提示、deinit 摘掉。
    static var onReducedAccuracy: (() -> Void)?

    private let manager = CLLocationManager()
    private var completion: ((BearyOneShotLocationResult) -> Void)?
    private var finished = false
    /// R22 #11：定位阶段是否已启动（定位请求 + 超时计时只做一次）。
    private var locationPhaseStarted = false
    /// 本次见过的最好位置（新鲜且误差最小）；超时兜底用。
    private var bestLocation: CLLocation?
    /// 精确模式收敛窗口是否已启动（首个达标 fix 后只开一次）。
    private var graceStarted = false

    static func request(mode: BearyOneShotLocationMode = .fast,
                        completion: @escaping (BearyOneShotLocationResult) -> Void) {
        let req = BearyOneShotLocation(mode: mode, completion: completion)
        active.append(req)
        req.start()
    }

    private init(mode: BearyOneShotLocationMode,
                 completion: @escaping (BearyOneShotLocationResult) -> Void) {
        self.mode = mode
        self.completion = completion
        super.init()
    }

    private func start() {
        manager.delegate = self
        switch CLLocationManager.authorizationStatus() {
        case .notDetermined:
            // R22 #11：只等授权，不启动超时计时——用户读权限说明再久，
            // 同意后仍进定位阶段；计时见 beginLocationPhase()。
            manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            beginLocationPhase()
        case .denied, .restricted:
            finish(with: .denied, path: "denied")
        @unknown default:
            finish(with: .unavailable, path: "unavailable")
        }
    }

    /// 定位阶段：百米精度＋流式取位置，并从此刻起 10 秒无合格结果即按
    /// 最好位置／失败结算。只启动一次（授权回调可能多次触发）。
    private func beginLocationPhase() {
        guard !locationPhaseStarted else { return }
        locationPhaseStarted = true
        manager.desiredAccuracy = mode == .precise
            ? kCLLocationAccuracyBest
            : kCLLocationAccuracyHundredMeters
        // 系统已有缓存位置：快路新鲜够准直接用；精确模式只认 10 秒内
        // 且误差 ≤15 米的缓存（30 秒前的缓存可能已不在原地、隔壁楼
        // 也算「够准」），其余新鲜缓存只作初始最好 fix，等新 fix 收敛。
        // The weather/fast path already accepts a fresh reduced-accuracy
        // fix from the delegate. Accept the same legitimate cached fix without
        // requesting another one; never apply this to the precise place path.
        if mode == .fast, manager.accuracyAuthorization == .reducedAccuracy,
           let cached = manager.location, CLLocationCoordinate2DIsValid(cached.coordinate),
           abs(cached.timestamp.timeIntervalSinceNow) <= Self.maxAge,
           Self.isUsable(cached, accuracyLimit: .greatestFiniteMagnitude) {
            DispatchQueue.main.async { Self.onReducedAccuracy?() }
            finish(with: .coordinate(latitude: cached.coordinate.latitude, longitude: cached.coordinate.longitude,
                                     accuracy: cached.horizontalAccuracy), path: "reduced-cache")
            return
        }
        if let cached = manager.location, Self.isUsable(cached, accuracyLimit: goodAccuracy) {
            if mode == .fast || (-cached.timestamp.timeIntervalSinceNow <= 10 && cached.horizontalAccuracy <= 15) {
                finish(with: .coordinate(latitude: cached.coordinate.latitude, longitude: cached.coordinate.longitude, accuracy: cached.horizontalAccuracy), path: "cache")
                return
            }
            bestLocation = cached
        }
        manager.startUpdatingLocation()
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
            self?.finishByTimeout()
        }
    }

    /// fix 是否可用：误差有效（≥0）＋新鲜（30 秒内）＋误差在门槛内。
    private static func isUsable(_ location: CLLocation, accuracyLimit: CLLocationDistance) -> Bool {
        guard location.horizontalAccuracy >= 0 else { return false }
        let age = -location.timestamp.timeIntervalSinceNow
        guard age <= maxAge else { return false }
        return location.horizontalAccuracy <= accuracyLimit
    }

    /// 超时结算：有可用兜底位置（新鲜且 ≤1000 米）即按它结算，否则判失败。
    private func finishByTimeout() {
        guard !finished else { return }
        if let best = bestLocation, Self.isUsable(best, accuracyLimit: fallbackAccuracy) {
            finish(with: .coordinate(latitude: best.coordinate.latitude, longitude: best.coordinate.longitude, accuracy: best.horizontalAccuracy), path: "timeout-fallback")
        } else {
            finish(with: .unavailable, path: "timeout-unavailable")
        }
    }

    private func finish(with result: BearyOneShotLocationResult, path: String) {
        guard !finished else { return }
        finished = true
        if case let .coordinate(_, _, accuracy) = result {
            BearyLocationDiagnostics.record(mode: mode, path: path, accuracy: accuracy)
        } else {
            BearyLocationDiagnostics.record(mode: mode, path: path, accuracy: nil)
        }
        manager.delegate = nil
        manager.stopUpdatingLocation()
        Self.active.removeAll { $0 === self }
        completion?(result)
        completion = nil
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard !finished else { return }
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            beginLocationPhase()
        case .denied, .restricted:
            finish(with: .denied, path: "denied")
        default:
            break
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard !finished else { return }
        for location in locations {
            // 误差无效／过期缓存先跳过（旧位置可能在几公里外，不能当当前位置）。
            guard location.horizontalAccuracy >= 0,
                  -location.timestamp.timeIntervalSinceNow <= Self.maxAge else { continue }
            // 留一份最好的，超时兜底用。但只比误差不比时间会结算到
            // 几秒前的位置（人已走出几十米）：新 fix 明显更新且误差
            // 不差太多时以新为准。
            if let best = bestLocation {
                let muchNewer = location.timestamp.timeIntervalSince(best.timestamp) > 2
                if location.horizontalAccuracy < best.horizontalAccuracy
                    || (muchNewer && location.horizontalAccuracy <= max(30, best.horizontalAccuracy * 2)) {
                    bestLocation = location
                }
            } else {
                bestLocation = location
            }
            // 大致位置权限下系统只给公里级位置：首个新鲜位置即结算，不等更好位置。
            // 提示一次（见 onReducedAccuracy）：位置是大概的，精确位置须在设置里开。
            if manager.accuracyAuthorization == .reducedAccuracy {
                DispatchQueue.main.async { Self.onReducedAccuracy?() }
                finish(with: .coordinate(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude, accuracy: location.horizontalAccuracy), path: "reduced")
                return
            }
            if location.horizontalAccuracy <= goodAccuracy {
                // 精确模式首个达标 fix 不立即结算：误差估算不等于真实
                // 误差，室内偏差可达几十米。再等 1.5 秒收敛窗口取更准
                // fix（≤10 米立即结算），窗口到点按最好 fix 结算。
                if mode == .precise, location.horizontalAccuracy > 10, !graceStarted {
                    graceStarted = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                        guard let self = self, !self.finished, let best = self.bestLocation else { return }
                        self.finish(with: .coordinate(latitude: best.coordinate.latitude,
                                                      longitude: best.coordinate.longitude,
                                                      accuracy: best.horizontalAccuracy), path: "grace-window")
                    }
                    return
                }
                if mode == .precise, location.horizontalAccuracy > 10, graceStarted {
                    return
                }
                finish(with: .coordinate(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude, accuracy: location.horizontalAccuracy), path: "accurate")
                return
            }
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard !finished else { return }
        // 拒绝即结算；冷启动瞬时 kCLErrorLocationUnknown 不判失败，等超时结算
        // （见 #1671：先报错后出位置是常见形态）。
        if let clError = error as? CLError, clError.code == .denied {
            finish(with: .denied, path: "denied")
        }
    }
}


/// 天气预取（2026-12-23 Li 定）：打开 App／回前台时后台取位置＋天气
/// 进最近缓存，进编辑器直接用缓存立刻显示，不等网络。口径：自动获取
/// 天气开关关不预取；定位开关关或未授权不发 GPS（未决定不弹权限框，
/// 预取不抢首问），天气走 IP 回落；坐标请求前 0.1° 取整（取数层）。
/// 节流：缓存 TTL 内新鲜不取、在途不重入、5 分钟内不重复尝试
/// （通知中心上下拉等 becomeActive 不刷请求）。
enum BearyWeatherPrefetch {
    private static var inFlight = false
    private static var lastAttempt: Date?

    static func kick() {
        guard BearyAutoFetch.isWeatherEnabled, !inFlight else { return }
        if BearyAPI.cachedWeatherForInstantDisplay() != nil { return } // local-first: allow 天气预取复用既有天气接口，开关关不发，坐标 0.1°
        if let lastAttempt = lastAttempt, Date().timeIntervalSince(lastAttempt) < 300 { return } // beary-lint: allow（预取节流 5 分钟）
        lastAttempt = Date()
        inFlight = true
        let finish = { inFlight = false }
        let authorized = CLLocationManager().authorizationStatus == .authorizedWhenInUse
            || CLLocationManager().authorizationStatus == .authorizedAlways
        guard BearyAutoFetch.isLocationEnabled, authorized else {
            BearyAPI.shared.fetchLocalWeather(latitude: nil, longitude: nil) { _ in // local-first: allow 天气预取复用既有天气接口，开关关不发，坐标 0.1°
                DispatchQueue.main.async { finish() }
            }
            return
        }
        BearyOneShotLocation.request { result in
            DispatchQueue.main.async {
                switch result {
                case .coordinate(let latitude, let longitude, _):
                    BearyAPI.shared.fetchLocalWeather(latitude: latitude, longitude: longitude) { _ in // local-first: allow 天气预取复用既有天气接口，开关关不发，坐标 0.1°
                        DispatchQueue.main.async { finish() }
                    }
                case .denied, .unavailable:
                    BearyAPI.shared.fetchLocalWeather(latitude: nil, longitude: nil) { _ in // local-first: allow 天气预取复用既有天气接口，开关关不发，坐标 0.1°
                        DispatchQueue.main.async { finish() }
                    }
                }
            }
        }
    }
}
