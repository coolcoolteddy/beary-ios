import Foundation
import UIKit

/// Device preferences. Only explicit full backup and restore use these versions.
final class BearySettingsSync {
    static let shared = BearySettingsSync()

    private static let metaDefaultsKey = "beary_settings_sync_meta"
    private var restoringKey: String?

    private init() {}

    func noteLocalChange(key: String) {
        guard BearySettingsSyncKeys.isBucketed(key) else { return }
        if Thread.isMainThread && restoringKey == key { return }
        stampMeta(key: key, updatedAtMs: Self.nowMs())
    }

    /// 记账 meta 读：键上有值却不是 [String: Double] 时隔离
    /// 原值保留并用 last-good 自愈，恢复不了回空表（原值在
    /// 隔离键，不被下一次记账整表覆盖）。
    private static func loadMeta() -> [String: Double] {
        guard let value = UserDefaults.standard.object(forKey: Self.metaDefaultsKey) else { return [:] }
        if let meta = value as? [String: Double] { return meta }
        BearyAuxStoreGuard.quarantineDefaultsValue(forKey: Self.metaDefaultsKey)
        let backupKey = BearyAuxStoreGuard.lastGoodKey(forKey: Self.metaDefaultsKey)
        if let backup = UserDefaults.standard.object(forKey: backupKey) as? [String: Double] {
            UserDefaults.standard.set(backup, forKey: Self.metaDefaultsKey)
            return backup
        }
        if UserDefaults.standard.object(forKey: backupKey) != nil {
            BearyAuxStoreGuard.quarantineDefaultsValue(forKey: backupKey)
        }
        return [:]
    }

    /// 最近改动一行（D9 增量）：记账 meta 里时间戳最大的一项；
    /// 没有记账（从未改过）回 nil。只读既有记账，不新记一份。
    static func mostRecentLocalChange() -> (key: String, updatedAtMs: Int64)? {
        guard let latest = loadMeta().max(by: { $0.value < $1.value }), latest.value > 0 else { return nil }
        return (latest.key, Int64(latest.value))
    }

    /// 记账 meta 写：同存 last-good 供损坏自愈。
    private static func saveMeta(_ meta: [String: Double]) {
        UserDefaults.standard.set(meta, forKey: Self.metaDefaultsKey)
        UserDefaults.standard.set(meta, forKey: BearyAuxStoreGuard.lastGoodKey(forKey: Self.metaDefaultsKey))
    }

    private static func currentAccountId() -> Int? {
        if let userId = SessionManager.shared.currentUser?.id { return userId }
        guard SessionManager.shared.identityResolved else { return nil }
        return SessionManager.localAccountId
    }

    @discardableResult
    private static func applyLocal(_ entry: BearySettingsSyncEntry) -> Bool {
        switch entry.key {
        case "beary_upload_quality":
            guard let value = BearyUploadQuality(rawValue: entry.value) else { return false }
            BearyUploadQuality.setCurrent(value)
            return true
        case "beary_live_photo_autoplay_enabled":
            guard let enabled = boolValue(entry.value) else { return false }
            BearyLivePhotoAutoplay.setEnabled(enabled)
            return true
        case "beary_auto_fetch_location_enabled":
            guard let enabled = boolValue(entry.value) else { return false }
            BearyAutoFetch.setLocationEnabled(enabled)
            return true
        case "beary_auto_fetch_weather_enabled":
            guard let enabled = boolValue(entry.value) else { return false }
            BearyAutoFetch.setWeatherEnabled(enabled)
            return true
        case "beary_app_language":
            guard let mode = BearyAppLanguage.Mode(rawValue: entry.value) else { return false }
            return BearyAppLanguage.setMode(mode)
        case "beary.localNotifications.dailyReminder":
            return applyNotification(entry, kind: .dailyReminder)
        case "beary.localNotifications.pastDay":
            return applyNotification(entry, kind: .pastDay)
        case "beary.localNotifications.trashExpiry":
            return applyNotification(entry, kind: .trashExpiry)
        case "beary_sound_enabled":
            guard let enabled = boolValue(entry.value) else { return false }
            BearySoundPlayer.setEnabled(enabled)
            return true
        case "beary_haptics_enabled":
            guard let enabled = boolValue(entry.value) else { return false }
            BearyHaptics.setEnabled(enabled)
            return true
        case "beary_image_layout":
            guard let value = BearyImageLayout(rawValue: entry.value) else { return false }
            BearyImageLayout.setCurrent(value)
            return true
        case BearySettingsSyncKeys.themeKey:
            guard entry.value == "system" || entry.value == "light" || entry.value == "dark" else { return false }
            BearyTheme.applyToKeyWindow(mode: entry.value)
            return true
        default:
            // 未知键（服务端白名单先行、App 尚未落地）：不应用。
            return false
        }
    }

    private static func applyNotification(_ entry: BearySettingsSyncEntry, kind: BearyLocalNotifications.Kind) -> Bool {
        guard let enabled = boolValue(entry.value) else { return false }
        // 值相同不重复调 setter（setEnabled 每次都重排提醒，免一次无谓重算）。
        guard BearyLocalNotifications.shared.isEnabled(kind) != enabled else { return true }
        BearyLocalNotifications.shared.setEnabled(enabled, for: kind)
        return true
    }

    private static func boolValue(_ value: String) -> Bool? {
        if value == "true" { return true }
        if value == "false" { return false }
        return nil
    }

    // MARK: - 真备份快照（D25）

    /// 备份专用键（只进真备份包，不进设置同步白名单、不分桶）：
    /// 纯本机显示／手感偏好，换机恢复应带过去，但不值得为它们
    /// 扩同步白名单（小组件摘录本就是纯本机口径）。
    private static let backupOnlyKeys: Set<String> = [
        "beary_festival_fall_enabled",
        "beary_widget_show_excerpts",
        "beary.sync.pref.wifiOnly",
        "beary_app_icon_name",
    ]

    /// 备份包里的设置段：分桶键全量＋备份专用键当前值，每键
    /// 带真实修改时刻（分桶键取 meta，备份专用键无 meta 记账、
    /// 以收集时刻为戳），恢复逐键 LWW 不回滚较新的设置。
    /// 不进备份的键与理由：生物识别锁／锁宽限／隐私遮罩（安全
    /// 类，换机须本人重新开启，不随包静默打开）；语音转录同意
    /// （账号类同意，须本人在本机重新同意）；iCloud／局域网／
    /// 同步开关（安全与同步状态，恢复不静默开同步）；诊断／开发者模式（本机状态）；游客备份提示
    /// 与最近同步时刻（本机记账）。
    static func backupSnapshot() -> [(key: String, value: String, updatedAtMs: Int64?)] {
        // 振动已进分桶键（bucketValues），不在此重复 append。
        let meta = loadMeta()
        let collectedAt = nowMs()
        var values: [(key: String, value: String, updatedAtMs: Int64?)] =
            bucketValues().map { entry in
                // meta 为 0＝从未改过：不带戳，恢复以 exportedAt
                // 为上界，换机首恢复照常带过去。
                let stamp = Int64(meta[entry.key] ?? 0)
                return (key: entry.key, value: entry.value,
                        updatedAtMs: stamp > 0 ? stamp : nil)
            }
        values.append(("beary_festival_fall_enabled",
                       BearyFestivalFallSettings.isEnabled ? "true" : "false",
                       collectedAt))
        values.append(("beary_widget_show_excerpts",
                       BearyWidgetExcerpts.isEnabled ? "true" : "false",
                       collectedAt))
        values.append(("beary.sync.pref.wifiOnly",
                       BearySyncPreferences.wifiOnly ? "true" : "false",
                       collectedAt))
        // App 图标：空串＝默认图标；圣诞帽是节日期间自动戴的，
        // 按默认图标记，恢复后由季节逻辑自行戴帽。
        // 备份收集在后台队列，图标名是 UIKit 状态，回主线程读。
        let iconName: String? = Thread.isMainThread
            ? UIApplication.shared.alternateIconName
            : DispatchQueue.main.sync { UIApplication.shared.alternateIconName }
        values.append(("beary_app_icon_name",
                       iconName == BearyChristmasHat.alternateIconName
                           ? "" : (iconName ?? ""), collectedAt))
        return values
    }

    /// 备份专用键的应用（恢复时逐键走这里，不走同步 applyLocal，
    /// 远端同步永远带不进这些键）。未知值跳过回 false。
    private static func applyBackupOnly(_ entry: BearySettingsSyncEntry) -> Bool {
        switch entry.key {
        case "beary_festival_fall_enabled":
            guard let enabled = boolValue(entry.value) else { return false }
            BearyFestivalFallSettings.setEnabled(enabled)
            return true
        case "beary_widget_show_excerpts":
            // Only the device's explicit privacy switch may enable excerpts.
            guard entry.value == "false", BearyWidgetExcerpts.isEnabled else { return false }
            BearyWidgetExcerpts.setEnabled(false)
            // 与隐私页开关同口径：立即重写快照，关时旧摘录当场剥离。
            BearyWidgetSnapshotWriter.refresh()
            return true
        case "beary.sync.pref.wifiOnly":
            guard let enabled = boolValue(entry.value) else { return false }
            BearySyncPreferences.wifiOnly = enabled
            return true
        default:
            return false
        }
    }

    private static func backupValue(_ key: String) -> String? {
        switch key {
        case "beary_festival_fall_enabled": return String(BearyFestivalFallSettings.isEnabled)
        case "beary_widget_show_excerpts": return String(BearyWidgetExcerpts.isEnabled)
        case "beary.sync.pref.wifiOnly": return String(BearySyncPreferences.wifiOnly)
        case "beary_app_icon_name":
            let icon = UIApplication.shared.alternateIconName
            return icon == BearyChristmasHat.alternateIconName ? "" : (icon ?? "")
        default: return bucketValues(only: key).first?.value
        }
    }

    // Keep the existing icon whitelist and Plus gate. Wait for UIKit's
    // readback before counting the change or committing its timestamp.
    private static func applyBackupAppIcon(name: String, completion: @escaping (Bool) -> Void) {
        let freeNames: Set<String> = ["", "AppIconCrayon"]
        let plusNames: Set<String> = [
            "AppIconBlueprint", "AppIconPixel",
            "AppIconDoodle", "AppIconKids", "AppIconSticker",
        ]
        let app = UIApplication.shared
        guard freeNames.contains(name) || (plusNames.contains(name)
            && BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser)) else {
            completion(false)
            return
        }
        let started = BearySettingsIconChange.shared.start(
            target: name.isEmpty ? nil : name, current: { app.alternateIconName },
            canChange: app.supportsAlternateIcons,
            request: { target, reply in app.setAlternateIconName(target, completionHandler: reply) }
        ) { completion($0 == .changed) }
        if !started { completion(false) }
    }

    /// Restore only a unique winner. Check the same restore scope at each
    /// side effect, including after a language rebuild or system icon prompt.
    static func applyBackupSnapshot(
        _ entries: [(key: String, value: String, updatedAtMs: Int64?)],
        exportedAtMs: Int64?, accountId: Int, isCurrent: @escaping () -> Bool,
        completion: @escaping (_ changed: Int, _ failed: Int, _ cancelled: Bool) -> Void
    ) {
        dispatchPrecondition(condition: .onQueue(.main))
        let session = SessionManager.shared.currentSessionGeneration
        let epoch = SessionManager.shared.currentAuthEpoch
        func current() -> Bool {
            isCurrent() && currentAccountId() == accountId
                && SessionManager.shared.currentSessionGeneration == session
                && SessionManager.shared.currentAuthEpoch == epoch
        }
        var changed = 0, failed = 0
        let winners = BearySettingsBackupMerge.winners(
            entries.filter { backupOnlyKeys.contains($0.key) || BearySettingsSyncKeys.isBucketed($0.key) },
            exportedAtMs: exportedAtMs, latestAllowedMs: nowMs() + BearyClockClamp.toleranceMs)
        // Check the asynchronous icon request last, after any synchronous
        // setter that could change the current owner or receipt.
        let iconKey = "beary_app_icon_name"
        for entry in winners.filter({ $0.key != iconKey }) + winners.filter({ $0.key == iconKey }) {
            guard current() else { completion(changed, failed, true); return }
            let key = entry.key
            guard let previous = backupValue(key),
                  let local = Int64(exactly: loadMeta()[key] ?? 0), local >= 0 else { continue }
            if key == "beary_widget_show_excerpts" {
                // A valid opt-out wins even over a newer local opt-in. Never
                // promote an archived opt-in to device-local permission.
                guard entry.value == "false" else { continue }
            } else if BearySettingsBackupMerge.stampToApply(
                localUpdatedAtMs: local, entryUpdatedAtMs: entry.updatedAtMs,
                exportedAtMs: exportedAtMs) == nil { continue }
            guard current() else { completion(changed, failed, true); return }
            if previous == entry.value {
                // A matching value acknowledges its version without a setter.
                shared.stampMeta(key: key, updatedAtMs: entry.updatedAtMs)
                continue
            }
            if key == iconKey {
                applyBackupAppIcon(name: entry.value) { success in
                    guard current() else { completion(changed, failed, true); return }
                    guard success else { completion(changed, failed + 1, false); return }
                    BearyChristmasHat.noteManualIconSelection()
                    shared.stampMeta(key: key, updatedAtMs: entry.updatedAtMs)
                    completion(changed + 1, failed, false)
                }
                return
            }
            let backupOnly = backupOnlyKeys.contains(key)
            let success: Bool
            if backupOnly {
                success = applyBackupOnly(entry)
            } else {
                let prior = shared.restoringKey
                shared.restoringKey = key
                defer { shared.restoringKey = prior }
                success = applyLocal(entry)
            }
            guard current() else { completion(changed, failed, true); return }
            guard success, backupValue(key) == entry.value else { failed += 1; continue }
            guard current() else { completion(changed, failed, true); return }
            shared.stampMeta(key: key, updatedAtMs: entry.updatedAtMs)
            changed += 1
        }
        completion(changed, failed, !current())
    }

    // MARK: - 本地快照与记账

    private static func bucketValues(only key: String? = nil) -> [(key: String, value: String)] {
        var values: [(key: String, value: String)] = []
        func add(_ name: String, _ value: @autoclosure () -> String) {
            if key == nil || key == name { values.append((name, value())) }
        }
        add("beary_upload_quality", BearyUploadQuality.current.rawValue)
        add("beary_live_photo_autoplay_enabled", BearyLivePhotoAutoplay.isEnabled ? "true" : "false")
        add("beary_auto_fetch_location_enabled", BearyAutoFetch.isLocationEnabled ? "true" : "false")
        add("beary_auto_fetch_weather_enabled", BearyAutoFetch.isWeatherEnabled ? "true" : "false")
        add("beary_app_language", BearyAppLanguage.mode.rawValue)
        add("beary.localNotifications.dailyReminder", BearyLocalNotifications.shared.isEnabled(.dailyReminder) ? "true" : "false")
        add("beary.localNotifications.pastDay", BearyLocalNotifications.shared.isEnabled(.pastDay) ? "true" : "false")
        add("beary.localNotifications.trashExpiry", BearyLocalNotifications.shared.isEnabled(.trashExpiry) ? "true" : "false")
        add("beary_sound_enabled", BearySoundPlayer.isEnabled ? "true" : "false")
        add("beary_haptics_enabled", BearyHaptics.isEnabled ? "true" : "false")
        add("beary_image_layout", BearyImageLayout.current.rawValue)
        add(BearySettingsSyncKeys.themeKey, BearyTheme.mode)
        return values
    }

    private func stampMeta(key: String, updatedAtMs: Int64) {
        let session = SessionManager.shared.currentSessionGeneration
        let epoch = SessionManager.shared.currentAuthEpoch
        let write = {
            guard SessionManager.shared.currentSessionGeneration == session,
                  SessionManager.shared.currentAuthEpoch == epoch else { return }
            var meta = Self.loadMeta()
            guard Double(updatedAtMs) > (meta[key] ?? 0) else { return }
            meta[key] = Double(updatedAtMs)
            Self.saveMeta(meta)
        }
        if Thread.isMainThread { write() }
        else { DispatchQueue.main.async(execute: write) }
    }

    private static func nowMs() -> Int64 {
        Int64(Date.nowMs)
    }
}
