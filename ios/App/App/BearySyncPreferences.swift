import Foundation
import Network
import UserNotifications

// ===== 同步设置（Li 2026-12-19 精简）=====
//
// 只留「仅 WiFi」一个开关：启动同步／保存同步默认开不再给关，
// 未同步有待同步就显示不再给关，久未同步提醒去掉。全是本机
// 偏好（UserDefaults，不漫游）：开关只管自动轮次，手动
// 「立即同步」不受仅 WiFi 限制。默认保持现行行为：仅 WiFi 关。

enum BearySyncPreferences {
    private static let wifiOnlyKey = "beary.sync.pref.wifiOnly"
    private static let lastSyncKey = "beary.sync.pref.lastSyncAt"

    static var wifiOnly: Bool {
        get { UserDefaults.standard.bool(forKey: wifiOnlyKey) }
        set { UserDefaults.standard.set(newValue, forKey: wifiOnlyKey) }
    }

    /// 最近一次真跑完的同步轮次（任一路，syncing→synced 跳变时记）。
    static var lastSyncAt: Date? {
        let stamp = UserDefaults.standard.double(forKey: lastSyncKey)
        return stamp > 0 ? Date(timeIntervalSince1970: stamp) : nil
    }

    static func noteSyncCompleted() {
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: lastSyncKey)
        cancelLegacyStaleReminder()
    }

    /// 久未同步提醒已去掉（2026-12-19）：旧版开过提醒的用户
    /// 还挂着一条待发通知，回前台与同步成功时无条件撤掉，
    /// 不再新排，开关入口已删也不留无从关闭的提醒。
    static func cancelLegacyStaleReminder() {
        // 无宿主的测试进程主 bundle 不是 .app，没有 bundle proxy，
        // UNUserNotificationCenter.current() 会直接抛异常；真机 App
        // 进程恒为 .app，撤旧通知行为不变。
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        UNUserNotificationCenter.current()
            .removePendingNotificationRequests(withIdentifiers: ["beary.sync.staleReminder"])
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
