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
        BearyLegacySyncLog.clearStoredEntries()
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

// MARK: - 旧同步日志清理

/// 同步日志（beary.sync.log）已删：每轮写、entries() 全仓零
/// 调用、反馈包也不带，属只写不读；诊断走 DiagFile／反馈包
/// 脱敏日志（另一支），不再双轨。存量键在同步成功时顺手清掉，
/// 不留磁盘堆积。路名 logName 随日志一并删除（无其他调用方）。
enum BearyLegacySyncLog {
    static func clearStoredEntries() {
        UserDefaults.standard.removeObject(forKey: "beary.sync.log")
    }
}

// MARK: - 游客备份提示

/// 游客备份提示轻卡判定（专家48第三批第4条，Li 2026-12-20 定版）：
/// 未登录且 iCloud 同步未真正开着（开关关，或设备没登 iCloud 账号）
/// 时，本地写满 10 篇在时间线顶部轻提示一次；关掉后到第 30 篇再现
/// 一次，第二次关掉永不再现（最多两次）。已登录或 iCloud 已在同步
/// 则不出现。纯判定与关闭记录都在这里，卡片与评估在时间线表头。
enum BearyGuestBackupPrompt {
    static let firstThreshold = 10
    static let secondThreshold = 30
    /// 首次关闭时已远超 30 篇（如后来才关 iCloud）：第二次至少再隔
    /// 20 篇，不关完立刻又弹。
    static let secondGapAfterLateDismissal = 20

    private static let dismissalCountKey = "beary.guestBackupPrompt.dismissalCount"
    private static let firstDismissedAtCountKey = "beary.guestBackupPrompt.firstDismissedAtCount"

    static var dismissalCount: Int {
        UserDefaults.standard.integer(forKey: dismissalCountKey)
    }

    static var firstDismissedAtCount: Int {
        UserDefaults.standard.integer(forKey: firstDismissedAtCountKey)
    }

    /// 关掉一次记一次；首次关闭同时记下当时篇数，供第二次阈值用。
    static func recordDismissal(entryCount: Int) {
        let next = dismissalCount + 1
        UserDefaults.standard.set(next, forKey: dismissalCountKey)
        if next == 1 {
            UserDefaults.standard.set(entryCount, forKey: firstDismissedAtCountKey)
        }
    }

    static func shouldShow(entryCount: Int, dismissalCount: Int,
                           firstDismissedAtCount: Int,
                           isLoggedIn: Bool, iCloudBackedUp: Bool) -> Bool {
        guard !isLoggedIn, !iCloudBackedUp else { return false }
        switch dismissalCount {
        case 0:
            return entryCount >= firstThreshold
        case 1:
            let threshold = firstDismissedAtCount >= secondThreshold
                ? firstDismissedAtCount + secondGapAfterLateDismissal
                : secondThreshold
            return entryCount >= threshold
        default:
            return false
        }
    }
}
