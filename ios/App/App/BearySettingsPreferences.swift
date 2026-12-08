import Network
import UIKit

// ===== 设置页重组（2026-11-19 Li 定版，七组）：新偏好集中存放 =====
// 铁律：新功能都要真功能，不能写死假值。本文件只存偏好键与读取口径，
// 真实行为由各调用点实现（图片加载、GIF、实况、定位/天气、语言、主题）。

/// 流量节省程序（数据用量页，总开关，默认关）。
/// 开了之后：时间线与详情的图片只加载缩略图（见卡片/详情渲染点）、
/// 不预加载后面的图片（见 BearyImagePrefetcher）、GIF 只显示第一帧
/// （见 BearyInlineGIFOverlay）、实况照片不自动播（见 BearyLivePhotoView）。
enum BearyDataSaver {
    private static let key = "beary_data_saver_enabled"

    static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: key)
    }

    static func setEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: key)
        BearySettingsSync.shared.noteLocalChange(key: key)
    }
}

/// 局域网同步开关（局域网同步页，总开关，默认关）。
/// 本机偏好，不同设备各开各的：不记 BearySettingsSync、不调服务端
/// （开关本身不同步；设置同步白名单也不收它）。开后局域网同步页起停
/// BearyLANSync 会话；启动时接线（冷启动/登录后起会话）归路由片。
enum BearyLANSyncEnabled {
    private static let key = "beary_lan_sync_enabled"
    static let didChangeNotification = Notification.Name("bearyLANSyncEnabledDidChange")

    static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: key)
    }

    static func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        UserDefaults.standard.set(enabled, forKey: key)
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }
}

/// 高画质图片（数据用量页）：在什么网络下拉原图。
/// cellularOrWifi = 使用蜂窝或无线网络；wifiOnly = 仅无线网络；off = 关闭。
/// 关闭时时间线/详情只下缩略图（与流量节省程序同款缩略图路径），点开大图也不下原图。
enum BearyHiResImagePolicy: String {
    case cellularOrWifi = "cellular_or_wifi"
    case wifiOnly = "wifi_only"
    case off = "off"

    private static let key = "beary_hires_image_policy"

    static var current: BearyHiResImagePolicy {
        guard let raw = UserDefaults.standard.string(forKey: key),
              let value = BearyHiResImagePolicy(rawValue: raw) else { return .cellularOrWifi }
        return value
    }

    static func setCurrent(_ value: BearyHiResImagePolicy) {
        UserDefaults.standard.set(value.rawValue, forKey: key)
        BearySettingsSync.shared.noteLocalChange(key: key)
    }

    /// 当前网络下是否允许拉原图（只看网络类型，不看流量节省程序；
    /// 调用点先判流量节省程序，再判本策略）。
    static var allowsOriginalOnCurrentNetwork: Bool {
        switch current {
        case .cellularOrWifi:
            return true
        case .wifiOnly:
            return BearyNetworkReachability.isOnWiFi
        case .off:
            return false
        }
    }
}

/// 上传画质（数据用量页）：新图与新视频按此档定上传方式。照片原图人人可用
///（2026-12-08 Li 定去掉 Plus 门）；原图视频仍走 Plus 门（见 wantsOriginalVideo）。
/// 单张原图超 5MB 仍自动按压缩上传，单段原图视频超 100MB 仍自动按 720p 压缩上传。
/// 默认压缩；设置同步会把它同步到服务端（2026-12-07），多设备保持一致。
enum BearyUploadQuality: String {
    case original = "original"
    case compressed = "compressed"

    private static let key = "beary_upload_quality"

    static var current: BearyUploadQuality {
        guard let raw = UserDefaults.standard.string(forKey: key),
              let value = BearyUploadQuality(rawValue: raw) else { return .compressed }
        return value
    }

    static func setCurrent(_ value: BearyUploadQuality) {
        UserDefaults.standard.set(value.rawValue, forKey: key)
        BearySettingsSync.shared.noteLocalChange(key: key)
    }

    /// 新图与旧草稿未定方式的图按此档定上传方式。
    static var modeForNewImage: BearyUploadMode {
        current == .original ? .original : .compressed
    }
}

/// 图片排版（通用组，2026-12-07 Li 定全局生效）：多图日记在时间线／卡片／
/// 详情里按此档排版，含以前发的日记。横列＝现行横向图片条；九宫格＝3×3
/// 网格直接嵌在正文下方；轮播＝一次只显示一张、撑满卡片宽，左右横滑切图、
/// 下方小圆点指示当前页（2026-12-07 Li 定加第三档）。默认横列。
/// 切档后发广播，各页当场重刷（时间线／个人页重载行、详情重绘图片区）；
/// 档位经 BearySettingsSync 同步（服务端白名单已含 beary_image_layout）。
enum BearyImageLayout: String {
    case row = "row"
    case grid = "grid"
    case carousel = "carousel"

    private static let key = "beary_image_layout"
    static let didChangeNotification = Notification.Name("bearyImageLayoutDidChange")

    static var current: BearyImageLayout {
        guard let raw = UserDefaults.standard.string(forKey: key),
              let value = BearyImageLayout(rawValue: raw) else { return .row }
        return value
    }

    static func setCurrent(_ value: BearyImageLayout) {
        guard value != current else { return }
        UserDefaults.standard.set(value.rawValue, forKey: key)
        BearySettingsSync.shared.noteLocalChange(key: key)
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }
}

/// 当前是否 Wi-Fi（只读系统状态，不写档）。
/// NWPathMonitor 在主线程外回调，状态经串行队列同步读；首报未到前按非 Wi-Fi
/// 保守处理（流量策略向省取严）。
enum BearyNetworkReachability {
    private static let monitor = NWPathMonitor()
    private static let queue = DispatchQueue(label: "com.beary.network-reachability")
    private static var started = false
    private static var onWiFi = false

    static func startIfNeeded() {
        queue.sync {
            guard !started else { return }
            started = true
            monitor.pathUpdateHandler = { path in
                queue.async { onWiFi = path.usesInterfaceType(.wifi) }
            }
            monitor.start(queue: queue)
        }
    }

    static var isOnWiFi: Bool {
        startIfNeeded()
        return queue.sync { onWiFi }
    }
}

/// 自动播放实况（数据用量页，默认关）。
/// 开了之后时间线卡片与详情页里的实况照片就绪后自动播一次；
/// 关了只走长按播放（现行行为）。流量节省程序开了时强制不自动播。
enum BearyLivePhotoAutoplay {
    private static let key = "beary_live_photo_autoplay_enabled"

    static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: key)
    }

    static func setEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: key)
        BearySettingsSync.shared.noteLocalChange(key: key)
    }

    /// 实际是否自动播：开关开且流量节省程序关。
    static var shouldAutoplay: Bool {
        isEnabled && !BearyDataSaver.isEnabled
    }
}

/// 自动获取定位 / 自动获取天气（隐私页，默认开，现行行为不变）。
/// 关了之后：天气钮不再自动取数（只开选择器手动选）；定位流程不再发 GPS
/// 请求（天气回落走 IP 链路，地点选择器“当前位置”行隐藏，搜地名仍可用）。
enum BearyAutoFetch {
    private static let locationKey = "beary_auto_fetch_location_enabled"
    private static let weatherKey = "beary_auto_fetch_weather_enabled"

    /// 未写过档时默认开（现行行为）；写过档按档走。
    static var isLocationEnabled: Bool {
        UserDefaults.standard.object(forKey: locationKey) as? Bool ?? true
    }

    static var isWeatherEnabled: Bool {
        UserDefaults.standard.object(forKey: weatherKey) as? Bool ?? true
    }

    static func setLocationEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: locationKey)
        BearySettingsSync.shared.noteLocalChange(key: locationKey)
    }

    static func setWeatherEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: weatherKey)
        BearySettingsSync.shared.noteLocalChange(key: weatherKey)
    }
}

/// 搜索归档日记（通用组，2026-12-07）：开时搜索结果包含已归档日记，关时不出现；
/// 默认开（未写过档时按开算，与 BearyAutoFetch 的 object(forKey:) as? Bool ?? true
/// 同款口径）。只门控搜索结果展示，不动搜索索引本身；日历不受开关影响。
/// 开关状态走设置同步通道（服务端白名单已加 beary_search_archived_enabled）。
enum BearySearchArchived {
    static let key = "beary_search_archived_enabled"

    /// 未写过档时默认开；写过档按档走。
    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }

    static func setEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: key)
        BearySettingsSync.shared.noteLocalChange(key: key)
    }
}

/// 定位地址精度（隐私页，六档，默认区县）。
/// 档位按精度级别叫，国外按当地同级对应（区县档国外对应郡/区，街道档对应街名）。
/// 精度只在写日记取定位时限制：后端写时按精度截断存储；展示一律按
/// 入库值原样显示，不再按精度封顶（2026-12-01 Li 定，见服务端 diff）。
enum BearyLocationPrecision: String, CaseIterable {
    /// 地区/大洲：只显示大区一级（省/州）。
    case region = "region"
    /// 国家：只显示国家。
    case country = "country"
    /// 城市：只显示城市。
    case city = "city"
    /// 区县：只显示到区县（默认）。
    case district = "district"
    /// 街道：只显示到街道（街名）。
    case street = "street"
    /// 详细地址：完整地点名。
    case detail = "detail"

    static let key = "beary_location_precision"

    static var current: BearyLocationPrecision {
        guard let raw = UserDefaults.standard.string(forKey: key) else { return .district }
        // 旧地球档已删（2026-12-01）：本地还存着 earth 时就近按最粗的地区/大洲算，
        // 与服务端 earth→region 迁移一致。
        if raw == "earth" { return .region }
        guard let value = BearyLocationPrecision(rawValue: raw) else { return .district }
        return value
    }

    static func setCurrent(_ value: BearyLocationPrecision) {
        UserDefaults.standard.set(value.rawValue, forKey: key)
        // 精度偏好须同步到服务端（后端写时按它截断存储）；
        // 离线/失败时只记本地，下次进隐私页重发（见隐私子页）。
        BearyAPI.shared.saveLocationPrecision(value.rawValue) { _ in }
    }

    var title: String {
        switch self {
        case .region: return "地区/大洲"
        case .country: return "国家"
        case .city: return "城市"
        case .district: return "区县"
        case .street: return "街道"
        case .detail: return "详细地址"
        }
    }

    /// 精度级别（越小越粗）：比较用。地区/大洲 0 … 详细地址 5。
    var level: Int {
        switch self {
        case .region: return 0
        case .country: return 1
        case .city: return 2
        case .district: return 3
        case .street: return 4
        case .detail: return 5
        }
    }

}

/// 语言（通用 → 语言子页）：跟随系统 / 中国大陆（强制简体中文）/ English（强制英文）。
/// 实现：Bundle 子类覆盖 localizedString，切换后重建根界面即时生效，
/// 不靠重启、不靠退出重进。String Catalog（.xcstrings）编译后走
/// Bundle.main 的字符串表，子类覆盖对其生效。
enum BearyAppLanguage {
    enum Mode: String {
        /// 跟随系统语言。
        case system = "system"
        /// 强制简体中文。
        case mainland = "zh-Hans"
        /// 强制英文。
        case english = "en"
    }

    private static let key = "beary_app_language"
    static let didChangeNotification = Notification.Name("bearyAppLanguageDidChange")

    static var mode: Mode {
        guard let raw = UserDefaults.standard.string(forKey: key),
              let value = Mode(rawValue: raw) else { return .system }
        return value
    }

    /// 强制语言对应的 bundle（跟随系统时为 nil，走系统默认）。
    static var forcedBundle: Bundle? {
        switch mode {
        case .system:
            return nil
        case .mainland:
            guard let path = Bundle.main.path(forResource: "zh-Hans", ofType: "lproj") else { return nil }
            return Bundle(path: path)
        case .english:
            guard let path = Bundle.main.path(forResource: "en", ofType: "lproj") else { return nil }
            return Bundle(path: path)
        }
    }

    /// 切语言：写档 → 换 Bundle.main 的类（只换一次）→ 发广播重建根界面。
    /// Bundle.main 的类只在首次调用时换（object_setClass 重复调用无害，
    /// 但只换一次更稳）；已换过类时只更新 forcedBundle 的读取（读 mode 实时算）。
    static func setMode(_ newMode: Mode) {
        guard newMode != mode else { return }
        UserDefaults.standard.set(newMode.rawValue, forKey: key)
        BearySettingsSync.shared.noteLocalChange(key: key)
        installBundleOverrideIfNeeded()
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }

    private static var bundleOverrideInstalled = false

    static func installBundleOverrideIfNeeded() {
        guard !bundleOverrideInstalled else { return }
        bundleOverrideInstalled = true
        object_setClass(Bundle.main, BearyLanguageBundle.self)
    }
}

/// Bundle.main 的语言覆盖子类：强制简体中文时走 zh-Hans.lproj，
/// 强制英文时走 en.lproj，否则走系统默认。只覆盖 localizedString 一个入口。
final class BearyLanguageBundle: Bundle {
    override func localizedString(forKey key: String, value: String?, table tableName: String?) -> String {
        if let forced = BearyAppLanguage.forcedBundle {
            return forced.localizedString(forKey: key, value: value, table: tableName)
        }
        return super.localizedString(forKey: key, value: value, table: tableName)
    }
}
