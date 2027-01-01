import Foundation

/// Single language/region decision for the phone app, widget and shared
/// presentation models. Both shipped catalogs are selected explicitly:
/// unsupported FIRST language falls back to English (never a secondary
/// preferred language), and all Chinese scripts use the Simplified catalog.
enum BearyLanguageResolver {
    static let defaultsKey = "beary_app_language"
    static let appGroupID = "group.com.teddyhn.beary"

    struct Selection: Equatable {
        let languageIdentifier: String
        let regionIdentifier: String
        var locale: Locale { Locale(identifier: "\(languageIdentifier)_\(regionIdentifier)") }
        var isChinese: Bool { languageIdentifier == "zh-Hans" }
    }

    static func selection(modeRawValue: String?, preferredLanguages: [String],
                          regionCode: String?) -> Selection {
        let language: String
        switch modeRawValue {
        case "zh-Hans": language = "zh-Hans"
        case "en": language = "en"
        default:
            let primary = preferredLanguages.first ?? "en"
            language = Locale(identifier: primary).languageCode == "zh" ? "zh-Hans" : "en"
        }
        return Selection(languageIdentifier: language,
                         regionIdentifier: modeRawValue == "zh-Hans" ? "CN" : (regionCode ?? "US"))
    }

    static func selection(defaults: UserDefaults?, preferredLanguages: [String] = Locale.preferredLanguages,
                          regionCode: String? = Locale.current.regionCode) -> Selection {
        selection(modeRawValue: defaults?.string(forKey: defaultsKey),
                  preferredLanguages: preferredLanguages, regionCode: regionCode)
    }

    static func languageIdentifier(modeRawValue: String?, preferredLanguages: [String]) -> String {
        selection(modeRawValue: modeRawValue, preferredLanguages: preferredLanguages,
                  regionCode: nil).languageIdentifier
    }

    static var currentSelection: Selection { selection(defaults: .standard) }
    static var currentLanguageIdentifier: String { currentSelection.languageIdentifier }
    static var isChinese: Bool { currentSelection.isChinese }

    /// Resource bundles are immutable for the process. Cache only explicitly
    /// identified resource folders, not the selected mode/locale. An absent
    /// key/catalog is exceptional: try the source catalog and explicit Base,
    /// then preserve the caller's default-value/key convention. Never ask the
    /// root Bundle to negotiate another preferred language.
    struct Catalogs {
        private let chinese: Bundle?
        private let english: Bundle?
        private let base: Bundle?
        private static let missing = "__beary_missing_localization_\(UUID().uuidString)__"

        init(root: Bundle) {
            func bundle(_ language: String) -> Bundle? {
                let url = root.bundleURL.appendingPathComponent("\(language).lproj", isDirectory: true)
                return Bundle(url: url)
            }
            chinese = bundle("zh-Hans")
            english = bundle("en")
            base = bundle("Base")
        }

        /// Final return value for both Bundle.main overrides. No caller needs
        /// a second lookup or a system fallback when both catalogs are absent.
        func localizedString(forKey key: String, value: String? = nil, table: String?,
                             selection: Selection) -> String {
            func lookup(_ bundle: Bundle?) -> String? {
                guard let bundle else { return nil }
                let value = bundle.localizedString(forKey: key, value: Self.missing, table: table)
                return value == Self.missing ? nil : value
            }
            let localized = selection.isChinese ? lookup(chinese) : (lookup(english) ?? lookup(chinese))
            if let localized = localized ?? lookup(base) { return localized }
            // NSBundle's missing-key convention: nil or empty default uses
            // the original key, while nonempty caller-supplied text is kept.
            if let value, !value.isEmpty { return value }
            return key
        }
    }

    /// Display a Gregorian month/day in the selected app language and region.
    /// UTC avoids shifting a civil date and the reference leap year preserves Feb 29.
    static func monthDayText(year: Int = 2000, month: Int, day: Int,
                             selection: Selection = currentSelection) -> String? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        guard let date = calendar.date(from: DateComponents(year: year, month: month, day: day)),
              calendar.component(.year, from: date) == year,
              calendar.component(.month, from: date) == month,
              calendar.component(.day, from: date) == day else { return nil }
        let style = Date.FormatStyle(date: .omitted, time: .omitted,
                                     locale: selection.locale, calendar: calendar,
                                     timeZone: calendar.timeZone)
        return date.formatted(style.month(.wide).day())
    }

    static let mainCatalogs = Catalogs(root: .main)
}

enum BearyAppLanguage {
    enum Mode: String {
        /// 跟随系统语言。
        case system = "system"
        /// 强制简体中文。
        case mainland = "zh-Hans"
        /// 强制英文。
        case english = "en"
    }

    // Readback verifies process-visible preferences, not crash durability.
    static func setMode(_ requested: Mode, phone: UserDefaults, widget: UserDefaults?,
                        reload: () -> Void, didChange: () -> Void) -> Bool {
        let key = BearyLanguageResolver.defaultsKey
        let current = phone.string(forKey: key).flatMap(Mode.init(rawValue:)) ?? .system
        if requested != current {
            phone.set(requested.rawValue, forKey: key)
            guard phone.string(forKey: key) == requested.rawValue else { return false }
        }
        // The phone owns the preference. Retry a stale mirror even on same-mode selection.
        if let widget, widget.string(forKey: key) != requested.rawValue {
            widget.set(requested.rawValue, forKey: key)
            if widget.string(forKey: key) == requested.rawValue { reload() }
        }
        if requested != current { didChange() }
        return true
    }
}
