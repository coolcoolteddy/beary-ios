import Foundation
import Network
import UserNotifications

// ===== 同步设置（榴莲式，轻量版，Li 2026-12-14 定）=====
//
// 启动同步／保存同步／仅 WiFi／同步日志／未同步提示／久未同步提醒。
// 全是本机偏好（UserDefaults，不漫游）：开关只管自动轮次，手动
// 「立即同步」不受仅 WiFi 与启动/保存开关限制。默认保持现行行为：
// 启动开、保存开、仅 WiFi 关、未同步提示开、久未提醒关。

enum BearySyncPreferences {
    private static let launchKey = "beary.sync.pref.launchSync"
    private static let saveKey = "beary.sync.pref.saveSync"
    private static let wifiOnlyKey = "beary.sync.pref.wifiOnly"
    private static let badgeKey = "beary.sync.pref.unsyncedBadge"
    private static let staleReminderKey = "beary.sync.pref.staleReminder"
    private static let lastSyncKey = "beary.sync.pref.lastSyncAt"

    static var launchSync: Bool {
        get { UserDefaults.standard.object(forKey: launchKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: launchKey) }
    }

    static var saveSync: Bool {
        get { UserDefaults.standard.object(forKey: saveKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: saveKey) }
    }

    static var wifiOnly: Bool {
        get { UserDefaults.standard.bool(forKey: wifiOnlyKey) }
        set { UserDefaults.standard.set(newValue, forKey: wifiOnlyKey) }
    }

    static var unsyncedBadge: Bool {
        get { UserDefaults.standard.object(forKey: badgeKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: badgeKey) }
    }

    static var staleReminder: Bool {
        get { UserDefaults.standard.bool(forKey: staleReminderKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: staleReminderKey)
            if newValue {
                requestNotificationPermission()
                scheduleStaleReminder()
            } else {
                cancelStaleReminder()
            }
        }
    }

    /// 最近一次真跑完的同步轮次（任一路，syncing→synced 跳变时记）。
    static var lastSyncAt: Date? {
        let stamp = UserDefaults.standard.double(forKey: lastSyncKey)
        return stamp > 0 ? Date(timeIntervalSince1970: stamp) : nil
    }

    static func noteSyncCompleted() {
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: lastSyncKey)
        if staleReminder { scheduleStaleReminder() }
    }

    // MARK: - 仅 WiFi

    /// 当前是否走蜂窝（WiFi/有线/未知都放行：宁可多同步一轮，
    /// 不因路径判读失败把同步饿死；只拦明确的蜂窝）。
    /// 常驻路径监控（首读即启动；currentPath 在启动前恒 unsatisfied，
    /// 临时建一个读会永远判不出蜂窝）。
    private static let pathMonitor: NWPathMonitor = {
        let monitor = NWPathMonitor()
        monitor.start(queue: DispatchQueue(label: "beary.sync.path-monitor"))
        return monitor
    }()

    static func isOnCellular() -> Bool {
        let path = pathMonitor.currentPath
        return path.status == .satisfied && path.usesInterfaceType(.cellular)
            && !path.usesInterfaceType(.wifi) && !path.usesInterfaceType(.wiredEthernet)
    }

    /// 自动轮次是否被仅 WiFi 拦下（手动同步不走这里）。
    static func autoSyncBlockedByWifiOnly() -> Bool {
        wifiOnly && isOnCellular()
    }

    // MARK: - 久未同步提醒（本地通知，上次同步后 3 天）

    private static let staleReminderId = "beary.sync.staleReminder"
    static let staleReminderDays: TimeInterval = 3 * 24 * 3600

    private static func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func scheduleStaleReminder() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [staleReminderId])
        let base = lastSyncAt ?? Date()
        let interval = base.addingTimeInterval(staleReminderDays).timeIntervalSinceNow
        guard interval > 60 else { return }
        let content = UNMutableNotificationContent()
        content.title = NSLocalizedString("settings.sync_prefs.stale_reminder_notification_title", comment: "")
        content.body = NSLocalizedString("settings.sync_prefs.stale_reminder_notification_body", comment: "")
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
        center.add(UNNotificationRequest(identifier: staleReminderId, content: content, trigger: trigger))
    }

    static func cancelStaleReminder() {
        UNUserNotificationCenter.current()
            .removePendingNotificationRequests(withIdentifiers: [staleReminderId])
    }
}

// MARK: - 同步日志

/// 一轮同步的落点记录（只记路/结果/时间，不记日记内容）。
struct BearySyncLogEntry: Codable, Equatable {
    var at: TimeInterval
    var road: String
    var succeeded: Bool
}

enum BearySyncLog {
    private static let key = "beary.sync.log"
    private static let cap = 50
    private static let lock = NSLock()

    static func record(road: BearySyncTransportKind, succeeded: Bool) {
        lock.lock()
        defer { lock.unlock() }
        var entries = loadLocked()
        entries.insert(BearySyncLogEntry(at: Date().timeIntervalSince1970,
                                         road: road.logName, succeeded: succeeded), at: 0)
        if entries.count > cap { entries = Array(entries.prefix(cap)) }
        if let data = try? JSONEncoder().encode(entries) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    static func entries() -> [BearySyncLogEntry] {
        lock.lock()
        defer { lock.unlock() }
        return loadLocked()
    }

    private static func loadLocked() -> [BearySyncLogEntry] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let entries = try? JSONDecoder().decode([BearySyncLogEntry].self, from: data) else {
            return []
        }
        return entries
    }
}

extension BearySyncTransportKind {
    /// 日志/展示用的路名（不本地化存储，展示时再映射）。
    var logName: String {
        switch self {
        case .dropbox: return "dropbox"
        case .webdav: return "webdav"
        case .iCloud: return "icloud"
        case .lan: return "lan"
        case .cloud: return "server"
        case .local: return "local"
        }
    }
}
