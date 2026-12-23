import CoreLocation
import UIKit
import WidgetKit

// ===== 设置页重组（2026-11-19 Li 定版，七组）：新偏好集中存放 =====
// 铁律：新功能都要真功能，不能写死假值。本文件只存偏好键与读取口径，
// 真实行为由各调用点实现（图片加载、GIF、实况、定位/天气、语言、主题）。

/// 上传方式标记（挂 ComposerImageItem 上，并持久化进草稿）：
/// nil＝未确认。原确认 sheet 已删（死代码，旧 Plus 门／5MB 文案
/// 与原图人人可用定版冲突），枚举随画质偏好留在此处。
enum BearyUploadMode: String, Codable {
    case original
    case compressed
}

/// 上传画质（数据用量页）：新图／新视频按此档定方式。原画质
/// 定版（2026-12-14 Li 定）：默认原图（副标题「支持 HDR」，
/// 发布时什么样以后看就什么样）；压缩为用户主动选的省空间档
/// （副标题「省空间」，默认关），不选绝不降质。
/// 设置同步会把它同步到服务端（2026-12-07），多设备保持一致。
enum BearyUploadQuality: String {
    case original = "original"
    case compressed = "compressed"

    private static let key = "beary_upload_quality"

    static var current: BearyUploadQuality {
        guard let raw = UserDefaults.standard.string(forKey: key),
              let value = BearyUploadQuality(rawValue: raw) else { return .original }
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

/// 图片排版（通用组，2026-12-07 Li 定全局生效）：日记在时间线／卡片／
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
        BearyBroadcast.post(name: didChangeNotification, object: nil)
    }
}

/// 自动播放实况（数据用量页，默认关）。
/// 开了之后时间线卡片与详情页里的实况照片就绪后自动播一次；
/// 关了只走长按播放（现行行为）。
enum BearyLivePhotoAutoplay {
    private static let key = "beary_live_photo_autoplay_enabled"

    static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: key)
    }

    static func setEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: key)
        BearySettingsSync.shared.noteLocalChange(key: key)
    }

    /// 实际是否自动播：开关开且未开减动效才自动播。
    static var shouldAutoplay: Bool {
        isEnabled && !UIAccessibility.isReduceMotionEnabled
    }
}

/// 自动获取定位（隐私页，默认开，现行行为不变）。
/// 关了之后定位流程不再发 GPS 请求（天气回落走 IP 链路，
/// 地点选择器“当前位置”行隐藏，搜地名仍可用）。
enum BearyAutoFetch {
    private static let locationKey = "beary_auto_fetch_location_enabled"
    private static let weatherKey = "beary_auto_fetch_weather_enabled"

    /// 未写过档时默认开（现行行为）；写过档按档走。
    /// 系统定位权限被撤（已拒绝/受限）时偏好自动关（2026-12-21 Li 定）：
    /// 只写本机档、不记同步账——系统权限是本机概念，不连带关掉其他
    /// 设备；恢复权限不自动复活，须回隐私页再开。未决定（还没问过）
    /// 不动偏好。读口统一对账，编辑器/隐私页/同步快照读到的都是关后值。
    static var isLocationEnabled: Bool {
        let enabled = UserDefaults.standard.bool(forKey: locationKey, defaultValue: true)
        guard enabled else { return false }
        switch CLLocationManager().authorizationStatus {
        case .denied, .restricted:
            UserDefaults.standard.set(false, forKey: locationKey)
            return false
        default:
            return true
        }
    }

    static func setLocationEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: locationKey)
        BearySettingsSync.shared.noteLocalChange(key: locationKey)
    }

    /// 自动获取天气（隐私页，默认开）：关了编辑器不自动填天气，
    /// 只手动选（点天气 chip 弹选择器）。
    static var isWeatherEnabled: Bool {
        UserDefaults.standard.bool(forKey: weatherKey, defaultValue: true)
    }

    static func setWeatherEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: weatherKey)
        BearySettingsSync.shared.noteLocalChange(key: weatherKey)
    }
}

/// 主题（个性化 → 主题选择框）：跟随系统（默认开）＋浅色/深色。
/// 与旧三段滑块同款持久化与应用路径（beary_theme_mode + 窗口 override）。
enum BearyTheme {
    static let defaultsKey = "beary_theme_mode"

    static var mode: String {
        UserDefaults.standard.string(forKey: defaultsKey) ?? "system"
    }

    static func apply(mode: String, window: UIWindow?) {
        UserDefaults.standard.set(mode, forKey: defaultsKey)
        // 本地化批4支18：主题入设置分桶记账，服务端白名单已部署，
        // 正常同步上传。
        // 远端／分桶载入走同一入口，靠 BearySettingsSync 的抑制标记
        // 不重复记本地改动；启动恢复不走本函数（SceneDelegate 直读），
        // 不会每次启动刷新时间戳。
        BearySettingsSync.shared.noteLocalChange(key: defaultsKey)
        // 与 SceneDelegate.bearyUserInterfaceStyle 同款映射（该函数是
        // SceneDelegate 私有，本文件内联同一份三行映射，不另起口径）。
        let style: UIUserInterfaceStyle
        switch mode {
        case "light": style = .light
        case "dark": style = .dark
        default: style = .unspecified
        }
        window?.overrideUserInterfaceStyle = style
    }

    /// 分桶载入／远端应用主题时用：落到当前 key window。
    static func applyToKeyWindow(mode: String) {
        apply(mode: mode, window: BearyKeyWindow.current())
    }
}

/// 语言（通用 → 语言选择框）：跟随系统 / 简体中文（强制）/ English（强制英文）。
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
    /// 小组件进程读不到主 App 的 UserDefaults，语言档同步写一份到
    /// App Group，小组件按同一档强制语言（05 主要 5）。
    static func syncModeToWidget() {
        UserDefaults(suiteName: "group.com.teddyhn.beary")?.set(mode.rawValue, forKey: key)
    }

    static func setMode(_ newMode: Mode) {
        guard newMode != mode else { return }
        UserDefaults.standard.set(newMode.rawValue, forKey: key)
        syncModeToWidget()
        WidgetCenter.shared.reloadAllTimelines()
        BearySettingsSync.shared.noteLocalChange(key: key)
        installBundleOverrideIfNeeded()
        BearyBroadcast.post(name: didChangeNotification, object: nil)
    }

    private static var bundleOverrideInstalled = false

    static func installBundleOverrideIfNeeded() {
        syncModeToWidget()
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

/// 小组件显示摘录（隐私页，默认关，2026-12-14 回顾三尺寸定版）。
/// 关时小组件快照根本不写标题／摘录／缩略图／篇 id，只写日期与篇数类；
/// 开时才写。纯本机偏好（小组件是本机表面），不走设置同步。
/// 变化立即重写快照并 reload（调用点在隐私页开关回调）。
enum BearyWidgetExcerpts {
    private static let key = "beary_widget_show_excerpts"

    static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: key)
    }

    static func setEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: key)
    }
}

/// 系统搜索显示日记（隐私页，默认关，2026-12-20 D11 Li 定 opt-in）。
/// 开时标题与日期进 Spotlight 索引（暗格/上锁/仅本机永不进），
/// 关时删全部索引（调用点在 BearySpotlightIndex.setEnabled）。
/// 纯本机偏好（索引是本机表面），不走设置同步，与小组件摘录同口径。
enum BearySpotlightIndexing {
    private static let key = "beary_spotlight_index_enabled"

    static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: key)
    }

    static func setEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: key)
    }
}

/// 编辑器设置（2026-12-22 Li 定）：首行缩进＋智能算法，默认都关。
/// 本机偏好不进同步（换设备可不同）；原文永不改，缩进只走段落样式、
/// 智能算法只派生汇总。字号/行距不做。
enum BearyEditorPrefs {
    private static let indentKey = "beary_editor_first_line_indent"
    private static let smartCalcKey = "beary_editor_smart_calc"
    static var firstLineIndent: Bool { UserDefaults.standard.bool(forKey: indentKey) }
    static func setFirstLineIndent(_ on: Bool) { UserDefaults.standard.set(on, forKey: indentKey) }
    static var smartCalc: Bool { UserDefaults.standard.bool(forKey: smartCalcKey) }
    static func setSmartCalc(_ on: Bool) { UserDefaults.standard.set(on, forKey: smartCalcKey) }

    /// 例外段不缩：引用/列表/标题/金额记账行/空行。
    static func indentExempt(_ line: String) -> Bool {
        let s = line.trimmingCharacters(in: .whitespaces)
        if s.isEmpty { return true }
        if s.hasPrefix(">") || s.hasPrefix("#") || s.hasPrefix("- ") || s.hasPrefix("* ")
            || s.hasPrefix("•") || s.hasPrefix("【") { return true }
        if s.range(of: #"^\d+[.、)]\s"#, options: .regularExpression) != nil { return true }
        if s.range(of: #"^[+\-]?[¥$€£]\s*[\d,.]+$"#, options: .regularExpression) != nil { return true }
        return false
    }

    /// 逐段落 firstLineHeadIndent=2em（显示样式，不插空格）；
    /// 保留原段落样式其余属性。关时清掉缩进。
    static func applyFirstLineIndent(_ attr: NSMutableAttributedString, font: UIFont) {
        let ns = attr.string as NSString
        var start = 0
        // 严格小于：文末无换行时 lineRange(文末) 返回最后一行整段，
        // <= 会多跑一轮且 start 不推进、无限循环（154 编辑器设置卡死根因）。
        while start < ns.length {
            let range = ns.lineRange(for: NSRange(location: start, length: 0))
            if range.length > 0 {
                let line = ns.substring(with: range)
                let base = (attr.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle)
                    ?? NSParagraphStyle.default
                let style = base.mutableCopy() as! NSMutableParagraphStyle
                style.firstLineHeadIndent = (firstLineIndent && !indentExempt(line)) ? font.pointSize * 2 : 0
                attr.addAttribute(.paragraphStyle, value: style, range: range)
            }
            let next = range.location + range.length
            guard next > start else { break }
            start = next
        }
    }
}
