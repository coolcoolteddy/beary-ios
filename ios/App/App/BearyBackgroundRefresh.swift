import BackgroundTasks
import Foundation
import UserNotifications

/// 后台刷新（第三轮审计 ④）：BGAppRefreshTask 从零注册。
/// 根因：此前 BGAppRefreshTask / BGTaskScheduler 全仓 0 命中，根本没注册，
/// 系统从不会在后台唤醒 App 刷新；本地通知那半是活的
/// （BearyLocalNotifications），死的是后台刷新那半。
/// 本地版：广场与私信已删，后台刷新只剩一件事——重算已有本地提醒
/// （21:00 写日记提醒等，见 BearyLocalNotifications.refreshAll）。
/// 不碰 sceneDidBecomeActive 的通知逻辑；不碰 SceneDelegate 里
/// UIBackgroundTaskIdentifier 的退后台草稿补存（短时任务，不是 BG 任务）。
enum BearyBackgroundRefresh {
    static let taskIdentifier = "com.teddyhn.beary.app-refresh"

    /// 排程下限：最早 4 小时后（10 一般 11）。后台只剩重算
    /// 21:00 提醒一件事，15 分钟唤醒全量重算是固定税；4 小时
    /// 一轮足够在提醒前对齐，系统仍按电量/习惯自行节流。
    private static let refreshInterval: TimeInterval = 4 * 3600
    /// 后台任务预算约 30 秒：25 秒看门狗，超时即标记失败收尾，不挂起。
    private static let watchdogInterval: TimeInterval = 25

    /// lastRun 埋点总闸（C3）：默认开；关掉则不记、不在设置页显示。
    static var lastRunTelemetryEnabled = true

    /// lastRun 埋点（C3）：上次跑完的一轮记三键 UserDefaults（轻量、无新依赖，
    /// 与 BearyLocalNotifications 的 beary.localNotifications.* 同口径）。
    /// 只在本地提醒重算有定论时记：以系统待发送回执为准（已删头条功能，旧键保留兼容）；
    /// 切号放弃与超时取消不记——前者根本没跑，后者没跑完，旧记录仍代表
    /// “上次跑完的一轮”，不拿未完成的结果覆盖它。
    private static let lastRunAtKey = "beary.backgroundRefresh.lastRunAt"
    private static let lastRunSucceededKey = "beary.backgroundRefresh.lastRunSucceeded"
    private static let lastRunHadNewHeadlineKey = "beary.backgroundRefresh.lastRunHadNewHeadline"

    /// 上次跑完的一轮；从未跑完过为 nil。
    struct LastRun {
        let date: Date
        let succeeded: Bool
        let hadNewHeadline: Bool
    }

    static var lastRun: LastRun? {
        guard lastRunTelemetryEnabled else { return nil }
        guard let date = UserDefaults.standard.object(forKey: lastRunAtKey) as? Date else { return nil }
        return LastRun(
            date: date,
            succeeded: UserDefaults.standard.bool(forKey: lastRunSucceededKey),
            hadNewHeadline: UserDefaults.standard.bool(forKey: lastRunHadNewHeadlineKey))
    }

    private static func recordLastRun(succeeded: Bool, hadNewHeadline: Bool) {
        guard lastRunTelemetryEnabled else { return }
        UserDefaults.standard.set(Date(), forKey: lastRunAtKey)
        UserDefaults.standard.set(succeeded, forKey: lastRunSucceededKey)
        UserDefaults.standard.set(hadNewHeadline, forKey: lastRunHadNewHeadlineKey)
    }

    /// 启动时调一次：注册 + 排下一次。注册失败（标识未进 plist 的
    /// BGTaskSchedulerPermittedIdentifiers 等）只记日志，不阻塞启动。
    static func registerAndSchedule() {
        let registered = BGTaskScheduler.shared.register(
            forTaskWithIdentifier: taskIdentifier, using: nil, launchHandler: handle)
        if !registered {
            BearyLog.debug(tag: "BearyBackgroundRefresh", "register failed: %@", taskIdentifier)
            return
        }
        schedule()
    }

    /// 排下一轮。重复提交同一标识会抛错（已排过时），静默记日志——
    /// 下一轮仍在，不中断链。
    static func schedule() {
        let request = BGAppRefreshTaskRequest(identifier: taskIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: refreshInterval)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            BearyLog.debug(tag: "BearyBackgroundRefresh", "schedule failed: %@", error.localizedDescription)
        }
    }

    private static func handle(task: BGTask) {
        guard let refreshTask = task as? BGAppRefreshTask else {
            task.setTaskCompleted(success: false)
            return
        }
        // 先排下一轮：本轮成败都不中断链。
        schedule()
        // setTaskCompleted 只调一次（过期回调与完成回调可能同时到达）。
        // 取消态与完成态共用一把锁：超时（系统过期回调或 25 秒看门狗）
        // 先置取消态再收尾，取消态只进不出；晚到的回包经 runOnce 的
        // isCancelled 复核，不再写缓存、不发通知、不重算提醒。
        let lock = NSLock()
        var finished = false
        var cancelled = false
        let finish: (BearyLocalNotifications.RefreshResult) -> Void = { result in
            lock.lock()
            guard !finished else { lock.unlock(); return }
            finished = true
            let success = !cancelled && result == .succeeded
            // A cancelled/superseded task must not replace the last
            // completed result. A determined failure does replace it.
            if !cancelled && result != .abandoned {
                recordLastRun(succeeded: success, hadNewHeadline: false)
            }
            lock.unlock()
            refreshTask.expirationHandler = nil
            refreshTask.setTaskCompleted(success: success)
        }
        let cancel: () -> Void = {
            lock.lock()
            guard !finished else { lock.unlock(); return }
            cancelled = true
            lock.unlock()
            finish(.abandoned)
        }
        let isCancelled: () -> Bool = {
            lock.lock()
            defer { lock.unlock() }
            return cancelled
        }
        refreshTask.expirationHandler = { cancel() }
        // 看门狗：通知中心回调挂起时不等系统过期，先收尾。
        let watchdog = DispatchWorkItem { cancel() }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + watchdogInterval, execute: watchdog)
        runOnce(isCancelled: isCancelled) { result in
            watchdog.cancel()
            finish(result)
        }
    }

    /// 本地版：广场与私信已删，后台刷新只剩一件事——重算已有本地提醒
    /// （21:00 写日记提醒等，见 BearyLocalNotifications.refreshAll）。
    /// 取消态（系统过期回调或 25 秒看门狗）已置位时只收尾、不做副作用。
    private static func runOnce(isCancelled: @escaping () -> Bool, completion: @escaping (BearyLocalNotifications.RefreshResult) -> Void) {
        guard !isCancelled() else {
            completion(.abandoned)
            return
        }
        BearyLocalNotifications.shared.refreshAll(force: true, isCancelled: isCancelled, completion: completion)
    }
}
