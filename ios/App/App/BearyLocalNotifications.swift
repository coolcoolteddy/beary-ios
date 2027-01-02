import Foundation
import UserNotifications
import UIKit

/// 本地通知（2026-11-08 新增）：纯本机 UNUserNotificationCenter，不走后端、不需 $99 账号。
/// 三种：每晚写日记提醒 / 那年今日 / 回收站到期，按本地数据定时重算。
/// 刷新幂等：按本地数据 + 开关重算，失效的待发送一律清掉再重排。
/// 文案为初稿，Li 定夺后可改（见 PR 说明）。
/// 已知局限：判定只读本机日文件；发布后单篇落盘是异步拉取（upsertPublished），
/// 落盘完成即重算提醒；删除当天的唯一一篇后，
/// 本机日文件要等同步才清，提醒可能少弹一次。回前台刷新是兜底。
/// 每晚提醒按日期提前排满 7 晚（每天一条独立标识），不再只排最近一晚；
/// 发布成功时按账号与发布日立即撤掉当晚那条（不等本地补拉），补拉落盘
/// 成功时再撤一次、落盘完成即重算校正全量排程，闭合补拉竞态。
final class BearyLocalNotifications: NSObject {
    static let shared = BearyLocalNotifications()

    enum Kind: String, CaseIterable {
        case dailyReminder
        case pastDay
        case trashExpiry

        var defaultsKey: String { "beary.localNotifications.\(rawValue)" }

        /// Product defaults are independent of the system authorization
        /// status. A new kind must choose an explicit default here.
        var defaultEnabled: Bool {
            switch self {
            case .dailyReminder, .trashExpiry: return true
            case .pastDay: return false
            }
        }

        /// 设置页与开发者模式测试用的显示名。
        var title: String {
            switch self {
            case .dailyReminder: return NSLocalizedString("local_notifications.daily_reminder.title", comment: "")
            case .pastDay: return NSLocalizedString("widget.history.title", comment: "")
            // 种类标题一律走 catalog（i18n-guard 拦新增行裸中文）。
            case .trashExpiry: return NSLocalizedString("local_notifications.trash_expiry.title", comment: "")
            }
        }

        /// 专属通知音效（Sounds/*.wav，音乐盒风；与 App 内 UI 音效同系但各不相同）。
        /// 通知音效不跟 App 内「音效」开关：响不响由系统静音键与本种类的通知开关定。
        var soundFileName: String {
            switch self {
            case .dailyReminder: return "notif_daily.wav"
            case .pastDay: return "notif_pastday.wav"
            // 暂无专属音效文件，复用写日记提醒的风琴音；有专属 wav 后再换。
            case .trashExpiry: return "notif_daily.wav"
            }
        }
    }

    private static let permissionRequestedKey = "beary.localNotifications.permissionRequested"
    private static let firstEntryPromptShownKey = "beary.localNotifications.firstEntryPromptShown"
    /// 首篇通知卡下滑误关次数：误关最多再来一次（D6，与导入卡同口径）。
    private static let firstEntryPromptDismissCountKey = "beary.localNotifications.firstEntryPromptDismissCount"
    /// 每晚提醒按本地日分条排程：标识 = 前缀 + 本地日（YYYY-MM-DD），
    /// 每天一条独立标识；旧的单条固定标识 beary.local.daily-reminder
    /// 在下一轮差分提交里被当作失效项清掉，无需单独迁移。
    private static let dailyIdentifierPrefix = "beary.local.daily-reminder-"
    private static func dailyIdentifier(forDayKey dayKey: String) -> String { dailyIdentifierPrefix + dayKey }
    private static let pastDayIdentifier = "beary.local.past-day"
    /// 回收站到期提醒按触发日分条：标识 = 前缀 + 到期前一天的本地日（YYYY-MM-DD）。
    private static let trashExpiryIdentifierPrefix = "beary.local.trash-expiry-"
    /// 回收站保留期天数不在本文件写死：重算时按
    /// BearyPlusGate.trashRetentionDays(user:) 取（Plus 90／免费 30／
    /// 已登录未知态 fail-safe 90），与本地过期清理同一口径。

    private static let dailyHour = 21
    /// 每晚提醒提前排几晚：7 晚（覆盖一周）。久未打开的 App 后台刷新会被
    /// 系统节流，只排一晚时断链即丢提醒。
    private static let dailyReminderDays = 7
    /// 三类合计待发送上限：系统每 App 上限 64 条，超限静默丢远期；
    /// 裁到 60 留余量给测试／一次性通知，远期条目靠下轮重算补排。
    private static let maxPendingRequests = 60
    private static let morningHour = 9

    /// 长按通知的「写一笔」动作（2026-12-19 Li 定全按建议）：每晚
    /// 21:00 提醒与早上 9:00 那年今日带此动作，直达编辑器；回收站
    /// 到期不带（点按进内容本身）。类别须在启动时注册，
    /// 见 SceneDelegate；动作标题随语言，注册时取当前文案。
    static let writeActionIdentifier = "beary.local.action.write"
    private static let writeCategoryIdentifier = "beary.local.category.write"
    /// 无动作类别：回收站到期／一次性通知用，只为带隐藏预览
    /// 占位文案——该占位是 UNNotificationCategory 的属性、经类别
    /// 初始化传入，UNMutableNotificationContent 上没有此属性。
    private static let plainCategoryIdentifier = "beary.local.category.plain"

    static func registerCategories() {
        let write = UNNotificationAction(
            identifier: writeActionIdentifier,
            title: NSLocalizedString("local_notifications.action.write", comment: ""),
            options: [.foreground])
        let placeholder = NSLocalizedString("local_notifications.hidden_preview", comment: "")
        let category = UNNotificationCategory(
            identifier: writeCategoryIdentifier, actions: [write],
            intentIdentifiers: [], hiddenPreviewsBodyPlaceholder: placeholder,
            options: [])
        let plain = UNNotificationCategory(
            identifier: plainCategoryIdentifier, actions: [],
            intentIdentifiers: [], hiddenPreviewsBodyPlaceholder: placeholder,
            options: [])
        UNUserNotificationCenter.current().setNotificationCategories([category, plain])
    }

    private static func categoryIdentifier(for kind: Kind) -> String {
        switch kind {
        case .dailyReminder, .pastDay: return writeCategoryIdentifier
        case .trashExpiry: return plainCategoryIdentifier
        }
    }

    private var lastRefreshAt: Date?

    /// 串行提交队列：通知的最终写盘（删 / 增）只在这里排队执行，提交之间不交错。
    private let commitQueue = DispatchQueue(label: "com.beary.localNotifications.commit")

    /// 重算代次（stateLock 保护）：每次 refreshAll（未被 5 分钟节流拦下）+1；
    /// 切号也走 refreshAll(force:)，同样 +1。提交前校验代次与账号，
    /// 旧重算的提交直接丢弃（审计第 11 轮第 5 项）。
    private let stateLock = NSLock()
    private var generation: UInt64 = 0
    /// 最近一次 refreshAll 在主线程读到的账号（stateLock 保护；无账号时为 nil）。
    private var latestAccountId: Int?

    private func nextGeneration() -> UInt64 {
        stateLock.lock()
        generation += 1
        let gen = generation
        stateLock.unlock()
        return gen
    }

    private func isCurrentGeneration(_ gen: UInt64) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return gen == generation
    }

    private func isCurrentCommit(_ gen: UInt64, accountId: Int) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return gen == generation && accountId == latestAccountId
    }

    private func setLatestAccountId(_ accountId: Int?, generation gen: UInt64) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard gen == generation else { return false }
        latestAccountId = accountId
        return true
    }

    private override init() {
        super.init()
        // 切号时按新号重算（SceneDelegate onUserChanged 在 id 真变时广播）。
        NotificationCenter.default.addObserver(forName: .bearyUserDidChange, object: nil, queue: .main) { [weak self] _ in
            self?.refreshAll(force: true)
        }
        // Plus 态翻转时强制重排（本地化批1止血）：回收站保留期随档位
        // 变（30↔90），到期提醒须按新天数重算，不等下次回前台刷新。
        NotificationCenter.default.addObserver(forName: .bearyPlusStatusChanged, object: nil, queue: .main) { [weak self] _ in
            self?.refreshAll(force: true)
        }
        // 发布后单篇补拉落盘：按广播里的账号与本地日撤掉当晚提醒
        //（发布成功时已撤过；2 秒重算若在落盘前跑过可能暂补回，这里再撤一次闭合）。
        NotificationCenter.default.addObserver(forName: .bearyPublishedEntryDidLand, object: nil, queue: .main) { [weak self] note in
            guard let dayKey = note.userInfo?["dayKey"] as? String,
                  let accountId = note.userInfo?["accountId"] as? Int else { return }
            self?.cancelDailyReminder(forDayKey: dayKey, accountId: accountId)
        }
    }

    // MARK: - 开关

    /// Settings snapshots may read on a background queue while the user
    /// changes a preference on main. Consume the old pause marker and update
    /// its replacement under one lock, so migration cannot undo that choice.
    private let preferenceLock = NSLock()

    /// 开关默认值：无已存值时，回收站到期提醒与 21:00 写日记提醒默认开
    /// （回收站 Li 2026-12-08 定；21:00 提醒 Li 2026-12-09 定默认开），
    /// 其余一项一律关（2026-11-21 首篇弹窗改法：弹窗只问写作提醒，
    /// 其余一项不再默认开启，留给用户在设置里按需打开）。已存值一律不动，不重置、
    /// 不覆盖；老用户之前手动改过的开关保持原样。
    func isEnabled(_ kind: Kind) -> Bool {
        preferenceLock.lock()
        defer { preferenceLock.unlock() }
        if kind == .dailyReminder { migratePausedDailyReminderIfNeeded() }
        if UserDefaults.standard.object(forKey: kind.defaultsKey) == nil {
            return kind.defaultEnabled
        }
        return UserDefaults.standard.bool(forKey: kind.defaultsKey)
    }

    func setEnabled(_ enabled: Bool, for kind: Kind) {
        preferenceLock.lock()
        if kind == .dailyReminder {
            // A new explicit choice supersedes the old pause flag, including
            // reset-to-defaults before the first preference read.
            UserDefaults.standard.removeObject(forKey: Self.dailyReminderPausedKey)
        }
        UserDefaults.standard.set(enabled, forKey: kind.defaultsKey)
        preferenceLock.unlock()
        BearySettingsSync.shared.noteLocalChange(key: kind.defaultsKey)
        refreshAll(force: true)
    }

    /// 旧「暂停提醒」与写日记提醒关闭同效（2026-12-13 Li 定整合为一个开关）：
    /// 存量 paused=true 迁移为写日记提醒关并清标记，提醒保持不响；
    /// 用户在通知页重新打开写日记提醒即恢复。只在读开关时惰性迁移一次。
    private static let dailyReminderPausedKey = "beary.localNotifications.dailyReminderPaused"

    // Called only with preferenceLock held by isEnabled.
    private func migratePausedDailyReminderIfNeeded() {
        guard UserDefaults.standard.bool(forKey: Self.dailyReminderPausedKey) else { return }
        UserDefaults.standard.set(false, forKey: Self.dailyReminderPausedKey)
        UserDefaults.standard.set(false, forKey: Kind.dailyReminder.defaultsKey)
        BearySettingsSync.shared.noteLocalChange(key: Kind.dailyReminder.defaultsKey)
    }

    // System authorization is not evidence of per-kind consent. The old
    // first-entry marker also recorded dismissed sheets; it cannot distinguish
    // legacy users from a newly authorized user. Never synthesize stored
    // choices from it. Previously stored true/false values remain untouched.

    // MARK: - 权限

    /// 门槛 4：首启不再问；只在用户写完第一篇日记后、由 promptAfterFirstEntryIfNeeded
    /// 经自建说明卡调一次（系统弹窗）。问过就不再问；被拒时走 onDenied（App 内引导去设置）；
    /// 弹窗出错（如被系统打断）不记已问、不走 onDenied，下次满足条件可再问。
    /// options 默认 [.alert, .sound]：从不设角标，不申请 .badge。
    /// completion 在系统框出结果后（授权／拒绝／出错）与已问过直接返回时都回调，
    /// 主线程；已问过时按当前系统态回（已授权 true、其余 false）。
    /// 注意参数顺序：onDenied 必须留在最后一位，现有尾随闭包调用
    /// （设置页 force: true、首篇提示）才能继续绑定到 onDenied 而非 completion。
    func requestAuthorizationIfNeeded(force: Bool = false, options: UNAuthorizationOptions = [.alert, .sound], completion: ((Bool) -> Void)? = nil, onDenied: (() -> Void)? = nil) {
        guard force || !UserDefaults.standard.bool(forKey: Self.permissionRequestedKey) else {
            fetchAuthorizationStatus { status in
                DispatchQueue.main.async { completion?(status == .authorized) }
            }
            return
        }
        UNUserNotificationCenter.current().requestAuthorization(options: options) { [weak self] granted, error in
            if granted {
                UserDefaults.standard.set(true, forKey: Self.permissionRequestedKey)
                self?.refreshAll(force: true)
                DispatchQueue.main.async { completion?(true) }
            } else if error != nil {
                // 弹窗出错：不记已问、不按拒绝处理，下次满足条件可再问。
                DispatchQueue.main.async { completion?(false) }
            } else {
                UserDefaults.standard.set(true, forKey: Self.permissionRequestedKey)
                DispatchQueue.main.async {
                    onDenied?()
                    completion?(false)
                }
            }
        }
    }

    /// 门槛 4：写完第一篇日记后问一次。先弹自建说明卡，只留一个「继续」钮
    /// （HIG：授权前置说明卡只能一个按钮）；点后请求系统通知权限，
    /// 不改用户已存的种类开关。未设置者仍按当前默认（写作、回收站开，
    /// 那年今日关）。系统态已决定（已授权／已拒绝）或卡已弹过，
    /// 均不再弹。卡被已有弹窗挡住时
    /// 不记已展示，稍后重试。
    func promptAfterFirstEntryIfNeeded(from presenter: UIViewController) {
        promptAfterFirstEntryIfNeeded(from: presenter, retryCount: 0)
    }

    private func promptAfterFirstEntryIfNeeded(from presenter: UIViewController, retryCount: Int) {
        guard !UserDefaults.standard.bool(forKey: Self.firstEntryPromptShownKey) else { return }
        fetchAuthorizationStatus { [weak self, weak presenter] status in
            guard let self = self, let presenter = presenter else { return }
            guard status == .notDetermined else { return }
            DispatchQueue.main.async {
                // 有弹窗在前时系统会静默丢弃本次弹出：不记“已展示”，2 秒后重试
                // （最多 2 次）；确认卡真正弹出后再记状态。
                guard presenter.presentedViewController == nil else {
                    guard retryCount < 2 else { return }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self, weak presenter] in
                        guard let self = self, let presenter = presenter else { return }
                        self.promptAfterFirstEntryIfNeeded(from: presenter, retryCount: retryCount + 1)
                    }
                    return
                }
                BearyConfirmSheet.show(from: presenter, title: NSLocalizedString("local_notifications.first_entry_prompt.title", comment: ""), message: NSLocalizedString("local_notifications.first_entry_prompt.message", comment: ""), actions: [
                    BearyConfirmSheet.Action(title: NSLocalizedString("local_notifications.first_entry_prompt.confirm", comment: ""), style: .default) { [weak self, weak presenter] in
                        guard let self = self, let presenter = presenter else { return }
                        UserDefaults.standard.set(true, forKey: Self.firstEntryPromptShownKey)
                        // This authorizes delivery, not a preference override.
                        // Stored choices and the current defaults remain authoritative.
                        self.requestAuthorizationIfNeeded {
                            BearyToast.show(in: presenter.view, message: NSLocalizedString("local_notifications.permission_denied_toast", comment: ""), actionTitle: NSLocalizedString("local_notifications.go_to_settings", comment: "")) { [weak self] in
                                self?.openSystemSettings()
                            }
                        }
                    }
                ], illustration: .reminder, onDismissWithoutAction: {
                    // 下滑误关最多再来一次（D6）：第一次不记已展示，
                    // 下次写完日记再问；第二次记已展示永不再问。
                    let defaults = UserDefaults.standard
                    let count = defaults.integer(forKey: Self.firstEntryPromptDismissCountKey) + 1
                    if count >= 2 {
                        defaults.set(true, forKey: Self.firstEntryPromptShownKey)
                    } else {
                        defaults.set(count, forKey: Self.firstEntryPromptDismissCountKey)
                    }
                })
            }
        }
    }

    func fetchAuthorizationStatus(completion: @escaping (UNAuthorizationStatus) -> Void) {
        UNUserNotificationCenter.current().getNotificationSettings { completion($0.authorizationStatus) }
    }

    /// “已授权”口径：.authorized 与 .provisional 都算已授权。
    /// refreshAll 与开发者模式通知测试共用此判定；未授权后的动作各留自己的。
    static func isAuthorized(_ settings: UNNotificationSettings) -> Bool {
        settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
    }

    func openSystemSettings() {
        BearySystemSettings.open()
    }

    /// 开发者模式测试：立即弹一条指定种类的提醒（1 秒后触发，不走重算、不改排程）。
    /// 调用方须先确认已授权（未授权时系统静默丢弃，不报错）。
    func testFire(kind: Kind, completion: @escaping (Bool) -> Void) {
        let center = UNUserNotificationCenter.current()
        let content = UNMutableNotificationContent()
        switch kind {
        case .dailyReminder:
            content.body = NSLocalizedString("local_notifications.daily_reminder.body", comment: "")
        case .pastDay:
            content.body = NSLocalizedString("local_notifications.past_day.test_body", comment: "")
        case .trashExpiry:
            content.body = NSLocalizedString("local_notifications.trash_expiry.test_body", comment: "")
        }
        content.sound = UNNotificationSound(named: UNNotificationSoundName(kind.soundFileName))
        content.threadIdentifier = "beary.local.\(kind.rawValue)"
        // 测试通知同带类别与归属，长按「写一笔」在开发者模式可验。
        content.categoryIdentifier = Self.categoryIdentifier(for: kind)
        content.userInfo = ["kind": kind.rawValue,
                            "accountId": SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId]
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)
        let request = UNNotificationRequest(
            identifier: "beary.local.test-\(kind.rawValue)-\(UUID().uuidString)",
            content: content,
            trigger: trigger
        )
        center.add(request) { error in
            if let error = error {
                BearyLog.debug(tag: "BearyLocalNotifications", "test fire failed kind=%@ error=%@", kind.rawValue, error.localizedDescription)
            }
            completion(error == nil)
        }
    }

    // MARK: - 刷新

    /// 幂等重算。非强制时 5 分钟内只刷一次（回前台高频触发时不反复读盘）；
    /// 发布 / 撤回 / 切号 / 开关翻转走强制。
    enum RefreshResult: Equatable {
        case succeeded
        case failed
        case abandoned
    }

    private struct RefreshAttempt {
        let generation: UInt64
        let auth: Int
        let session: Int
        let clear: Int
        let isCancelled: () -> Bool
        let completion: ((RefreshResult) -> Void)?
    }

    private func isCurrent(_ attempt: RefreshAttempt) -> Bool {
        !attempt.isCancelled()
            && isCurrentGeneration(attempt.generation)
            && SessionManager.shared.currentAuthEpoch == attempt.auth
            && SessionManager.shared.currentSessionGeneration == attempt.session
            && BearyCloudKitCheckpointStore.currentClearEpoch == attempt.clear
    }

    /// Publish the result on the same executor as account changes. A
    /// snapshot that was correct off-main must still belong to this attempt
    /// when the background completion is delivered.
    private func complete(_ attempt: RefreshAttempt, result: RefreshResult) {
        guard attempt.completion != nil else { return }
        DispatchQueue.main.async {
            attempt.completion?(self.isCurrent(attempt) ? result : .abandoned)
        }
    }

    func refreshAll(force: Bool = false, isCancelled: @escaping () -> Bool = { false },
                    completion: ((RefreshResult) -> Void)? = nil) {
        // All admission/owner snapshots are taken together on main, including
        // callers arriving on the background task or OS notification queue.
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                guard let self else { completion?(.abandoned); return }
                self.refreshAll(force: force, isCancelled: isCancelled, completion: completion)
            }
            return
        }
        guard !isCancelled() else { completion?(.abandoned); return }
        purgeLegacyPastSelfNotifications()
        if !force, let last = lastRefreshAt, Date().timeIntervalSince(last) < 300 {
            completion?(.abandoned)
            return
        }
        lastRefreshAt = Date()
        let attempt = RefreshAttempt(generation: nextGeneration(),
            auth: SessionManager.shared.currentAuthEpoch,
            session: SessionManager.shared.currentSessionGeneration,
            clear: BearyCloudKitCheckpointStore.currentClearEpoch,
            isCancelled: isCancelled, completion: completion)
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { [weak self] settings in
            DispatchQueue.main.async {
                guard let self, self.isCurrent(attempt) else {
                    completion?(.abandoned)
                    return
                }
                guard Self.isAuthorized(settings) else {
                    guard self.setLatestAccountId(nil, generation: attempt.generation) else {
                        completion?(.abandoned); return
                    }
                    self.removeAllLocalPending(center: center, attempt: attempt)
                    return
                }
                // A cached, unresolved account must not be replaced with
                // guest reminders. The later authoritative identity refresh
                // will make its own attempt; this one has no receipt.
                if SessionManager.shared.currentUser == nil,
                   !SessionManager.shared.identityResolved,
                   SessionManager.shared.hasCachedSession {
                    completion?(.abandoned)
                    return
                }
                let accountId = SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
                guard self.setLatestAccountId(accountId, generation: attempt.generation) else {
                    completion?(.abandoned); return
                }
                let enabled = Dictionary(uniqueKeysWithValues: Kind.allCases.map { ($0, self.isEnabled($0)) })
                let user = SessionManager.shared.currentUser
                let trashRetentionDays = BearyPlusGate.trashRetentionDays(user: user)
                let hasExpiredPlus = BearyPlusGate.hasExpiredPlus(user: user)
                let isLocalBucket = user == nil
                DispatchQueue.global(qos: .utility).async {
                    self.rebuild(center: center, accountId: accountId, enabled: enabled,
                                 trashRetentionDays: trashRetentionDays, hasExpiredPlus: hasExpiredPlus,
                                 isLocalBucket: isLocalBucket, attempt: attempt)
                }
            }
        }
    }

    /// 已删功能的存量通知清理（永久保留、每进程一次）：旧版排的
    /// 待发送与已送达按标识前缀／kind 撤掉，不读正文。更新后从未
    /// 打开 App 的设备，已排通知到点仍会由系统弹出，首次打开即清。
    private var didPurgeLegacyPastSelf = false
    private func purgeLegacyPastSelfNotifications() {
        stateLock.lock()
        let shouldRun = !didPurgeLegacyPastSelf
        didPurgeLegacyPastSelf = true
        stateLock.unlock()
        guard shouldRun else { return }
        UserDefaults.standard.removeObject(
            forKey: "beary.localNotifications.pastSelfDelivery")
        let center = UNUserNotificationCenter.current()
        func isLegacy(_ request: UNNotificationRequest) -> Bool {
            request.identifier.hasPrefix("beary.local.pastself-")
                || request.identifier.hasPrefix(
                    "beary.local.test-pastSelfDelivery-")
                || (request.content.userInfo["kind"] as? String)
                    == "pastSelfDelivery"
        }
        center.getPendingNotificationRequests { requests in
            let ids = requests.filter(isLegacy).map(\.identifier)
            if !ids.isEmpty {
                center.removePendingNotificationRequests(withIdentifiers: ids)
            }
        }
        center.getDeliveredNotifications { notifications in
            let ids = notifications.map(\.request).filter(isLegacy)
                .map(\.identifier)
            if !ids.isEmpty {
                center.removeDeliveredNotifications(withIdentifiers: ids)
            }
        }
    }

    private func removeAllLocalPending(center: UNUserNotificationCenter, attempt: RefreshAttempt) {
        center.getPendingNotificationRequests { [weak self] requests in
            guard let self else { attempt.completion?(.abandoned); return }
            let ids = requests.map(\.identifier).filter { $0.hasPrefix("beary.local.") }
            self.commitQueue.async {
                guard self.isCurrent(attempt) else { attempt.completion?(.abandoned); return }
                if !ids.isEmpty { center.removePendingNotificationRequests(withIdentifiers: ids) }
                guard attempt.completion != nil else { return }
                center.getPendingNotificationRequests { remaining in
                    guard self.isCurrent(attempt) else { attempt.completion?(.abandoned); return }
                    let cleared = !remaining.contains { $0.identifier.hasPrefix("beary.local.") }
                    self.complete(attempt, result: cleared ? .succeeded : .failed)
                }
            }
        }
    }

    /// 注销清本地通知（本地化批4支14）：只撤 userInfo 归属注销
    /// 账号的待发送与已送达（那年今日含日记信息，账号
    /// 没了不得再弹）；无归属的旧待发送一并撤（重算会按新身份
    /// 重排），测试通知不碰。先推进代次作废在途重算提交，删除走
    /// 串行提交队列；注销后 refreshAll 按游客重排同标识提醒时
    /// userInfo 已是游客桶，不会被本清理误删（归属过滤）。
    func purgeForDeletedAccount(accountId: Int) {
        let gen = nextGeneration()
        guard setLatestAccountId(nil, generation: gen) else { return }
        let center = UNUserNotificationCenter.current()
        center.getPendingNotificationRequests { [weak self] requests in
            guard let self = self else { return }
            let ids = requests.filter { request in
                guard request.identifier.hasPrefix("beary.local."),
                      !request.identifier.hasPrefix("beary.local.test-") else { return false }
                let owner = request.content.userInfo["accountId"] as? Int
                return owner == nil || owner == accountId
            }.map(\.identifier)
            guard !ids.isEmpty else { return }
            self.commitQueue.async {
                guard self.isCurrentGeneration(gen) else { return }
                center.removePendingNotificationRequests(withIdentifiers: ids)
            }
        }
        center.getDeliveredNotifications { [weak self] notifications in
            guard let self = self else { return }
            let ids = notifications.filter { notification in
                let request = notification.request
                guard request.identifier.hasPrefix("beary.local."),
                      !request.identifier.hasPrefix("beary.local.test-") else { return false }
                let owner = request.content.userInfo["accountId"] as? Int
                return owner == nil || owner == accountId
            }.map { $0.request.identifier }
            guard !ids.isEmpty else { return }
            self.commitQueue.async {
                guard self.isCurrentGeneration(gen) else { return }
                center.removeDeliveredNotifications(withIdentifiers: ids)
            }
        }
    }

    /// 清除本机数据后清本地通知（第三轮审计第 15 项）：待发送与
    /// 已送达的 beary.local. 通知 userInfo 含日记归属（entryId/
    /// 日期），日记已全清不得残留或再弹；测试通知不碰。
    /// 先推进代次作废在途旧重算提交，撤完待发送再 refreshAll
    /// 按空库重算（每晚提醒等与日记无关的期望集照常排回）。
    /// 已送达删除不走代次守卫：重算只加待发送、不会把它写回。
    func purgeAllAfterClearLocalData() {
        _ = nextGeneration()
        let center = UNUserNotificationCenter.current()
        // 串行：先撤待发送，再查已送达（撤除窗口内刚送达的也
        // 能捕获），最后重算；并行取两路快照会漏掉恰在窗口内
        // 由待发送转已送达的那条（三方复核）。
        center.getPendingNotificationRequests { [weak self] requests in
            let ids = requests.map(\.identifier).filter {
                $0.hasPrefix("beary.local.") && !$0.hasPrefix("beary.local.test-")
            }
            if !ids.isEmpty {
                center.removePendingNotificationRequests(withIdentifiers: ids)
            }
            center.getDeliveredNotifications { notifications in
                let deliveredIds = notifications.map(\.request.identifier).filter {
                    $0.hasPrefix("beary.local.") && !$0.hasPrefix("beary.local.test-")
                }
                if !deliveredIds.isEmpty {
                    center.removeDeliveredNotifications(withIdentifiers: deliveredIds)
                }
                self?.refreshAll(force: true)
            }
        }
    }

    /// 发布成功即撤：收到服务端返回的日记编号时，按账号与发布日（本地日）
    /// 撤掉当晚 21:00 的提醒，不等本地补拉落盘。发布成功即服务端已落库，
    /// 当天算写完，提醒不该再弹；本地同步完成后的重算再校正全量排程。
    /// 账号守卫：切号后旧账号的调用直接丢弃。离线只存草稿时不调（草稿不算写完）。
    func cancelDailyReminder(forDayKey dayKey: String, accountId: Int) {
        // 游客桶 -1 同样认（游客发布后撤当晚提醒走同一守卫）。
        guard (SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId) == accountId else { return }
        UNUserNotificationCenter.current().removePendingNotificationRequests(
            withIdentifiers: [Self.dailyIdentifier(forDayKey: dayKey)])
    }

    private struct DesiredRequest {
        var identifier: String
        var fireDate: Date
        var body: String
        var kind: Kind
        /// 点按落点（第 25 轮 60）：kind＋账号＋目标 id／日期。
        var userInfo: [String: Any]
    }

    /// 第 25 轮 60：通知点按落点。
    enum NotificationTarget {
        case dailyReminder
        /// 「写一笔」动作：直达编辑器，不走提醒点按的已写落时间线。
        case write
        case entry(String)
        case pastDay(String?)
        case trash
    }


    private func rebuild(center: UNUserNotificationCenter, accountId: Int, enabled: [Kind: Bool], trashRetentionDays: Int, hasExpiredPlus: Bool,
                         isLocalBucket: Bool, attempt: RefreshAttempt) {
        guard isCurrent(attempt) else { attempt.completion?(.abandoned); return }
        // Disabled kinds are cancelled even if archive projection fails.
        let disabledKinds = Kind.allCases.filter { enabled[$0] != true }
        let disabledCleanup = DispatchGroup()
        if !disabledKinds.isEmpty {
            disabledCleanup.enter()
            cancelKinds(disabledKinds, center: center, attempt: attempt) { disabledCleanup.leave() }
        }
        let now = Date()
        let nowMs = Int(now.timeIntervalSince1970 * 1000)
        // 三类触发墙钟全按设备本地时间排（21:00/9:00 设备时间定版；
        // 触发分量时区钉北京会让跨时区旅行后未打开 App 期间按
        // 北京墙钟响，R3-04 F1）。
        let localCalendar = Calendar.current
        // 存档读盘失败则本轮不重算（保留已排提醒，下次重算补上）；
        // 主线 loadAllEntries 自 #1069 起返回可选（读盘失败为 nil）。
        // 注意：已关种类的取消在上面已做完，不受这次 return 影响（第 4 项）。
        // 游客桶例外：纯本地游客没跑过同步轮、桶里没有完整性标记，
        // loadAllEntries 恒 nil；直接扫日文件读（损坏的日文件跳过），
        // 否则游客开关拨了也永远排不上。登录桶仍按完整存档口径。
        let entries: [Entry]
        if let loaded = BearyEntrySyncStore.loadAllEntries(accountId: accountId) {
            entries = loaded
        } else if accountId == SessionManager.localAccountId {
            entries = Self.loadLocalBucketEntries(accountId: accountId)
        } else {
            disabledCleanup.notify(queue: commitQueue) {
                self.complete(attempt, result: .failed)
            }
            return
        }
        guard isCurrent(attempt) else { attempt.completion?(.abandoned); return }
        var desired: [DesiredRequest] = []

        // 1. 每晚写日记提醒：接下来 7 晚 21:00（本地时间），每天一条独立标识；
        // 当天已写的那晚不排，已过的 21:00 不排。提前排满一周，不再只排
        // 最近一晚——久未打开的 App 后台刷新会被系统节流，最需要提醒的人
        // 最容易断链。写完当天、发布成功、回前台都会触发重算或撤除：
        // 重算的期望集里不再含已写那晚，差分提交自动把它从待发送里清掉；
        // 回前台时窗口前移，补足后续日期。
        // “今天已写”与标识里的日 key 都按本地日历（那年今日同款取法），
        // 与提醒同一时钟，否则跨时区会错判。
        // 21:00 提醒正文：固定文案（Li 2026-12-09 定：原话引用只留 App 内回来卡片，不上锁屏）。
        if enabled[.dailyReminder] == true {
            // 已写本地日的集合：每晚提醒只排还没写的日子。
            let writtenDayKeys = Set(entries.compactMap {
                BearyDailyReminderProjection.writtenDayKey($0, calendar: localCalendar)
            })
            var collected = 0
            var dayOffset = 0
            while collected < Self.dailyReminderDays && dayOffset < Self.dailyReminderDays + 7 {
                guard let dayDate = localCalendar.date(byAdding: .day, value: dayOffset, to: now) else { break }
                dayOffset += 1
                guard let dayKey = BearyDailyReminderProjection.dayKey(dayDate, calendar: localCalendar) else { continue }
                guard let evening = Self.dateOf(dayKey: dayKey, hour: Self.dailyHour, calendar: localCalendar),
                      evening > now,
                      !writtenDayKeys.contains(dayKey) else { continue }
                desired.append(DesiredRequest(identifier: Self.dailyIdentifier(forDayKey: dayKey), fireDate: evening, body: NSLocalizedString("local_notifications.daily_reminder.body", comment: ""), kind: .dailyReminder, userInfo: ["kind": Kind.dailyReminder.rawValue, "accountId": accountId]))
                collected += 1
            }
        }

        // 2. 那年今日：往后 30 天内每个 9:00（本地时间），那天往年有日记才排一条；
        // 只看下一个早上会漏掉更晚的纪念日（没有后续重算时尤其如此）。
        // 每日一条独立 id（旧单 id 待发送由差分清掉）。
        // 隐私 a（2026-12-20）：建索引前排除暗格／上锁／示例／占位，
        // 只有暗格／上锁篇在往年今天时不排——通知出现本身即泄露其存在。
        // 标题／正文全中性固定文案，不带摘录、标题、图；本地通知投递前
        // 无法重验状态，排程后改暗格／上锁靠状态变更处 refreshAll 重排撤除
        // （DiaryLock.setLocked、暗格 sheet 落盘、移出暗格），App 久未打开
        // 且状态在别处变更时残余风险为一条中性通知，不含任何日记信息。
        if enabled[.pastDay] == true {
            // 通知只问是否有往年记录，不需要为每个早晨重新分组、排序。
            // 按写下时的日历取月日；只保留本轮各月日最早年份，跨年时按目标年判断。
            var earliestYearByMonthDay: [Int: Int] = [:]
            for entry in entries where entry.isContentExposable {
                guard let ms = entry.createdAt,
                      let parts = BearyBeijingDay.components(ofMs: ms, tzName: entry.tzName) else { continue }
                let key = parts.month * 100 + parts.day
                earliestYearByMonthDay[key] = min(earliestYearByMonthDay[key] ?? parts.year, parts.year)
            }
            let nextMorning = Self.nextOccurrence(hour: Self.morningHour, after: now, calendar: localCalendar)
            for offset in 0..<30 {
                guard let morning = localCalendar.date(byAdding: .day, value: offset, to: nextMorning) else { continue }
                let morningParts = localCalendar.dateComponents([.year, .month, .day], from: morning)
                guard let year = morningParts.year, let month = morningParts.month, let day = morningParts.day else { continue }
                let hasHistory = (earliestYearByMonthDay[month * 100 + day] ?? year) < year
                // 与 thisDayHistoryByYear 一致：平年 2 月 28 日也翻到往年的闰日。
                let leapDayFallback = month == 2 && day == 28
                    && (earliestYearByMonthDay[229] ?? year) < year
                    && localCalendar.range(of: .day, in: .month, for: morning)?.count == 28
                guard hasHistory || leapDayFallback else { continue }
                let dayKey = BearyBeijingDay.dayKey(year: year, month: month, day: day)
                desired.append(DesiredRequest(identifier: Self.pastDayIdentifier + "-" + dayKey, fireDate: morning, body: NSLocalizedString("local_notifications.past_day.body", comment: ""), kind: .pastDay, userInfo: ["kind": Kind.pastDay.rawValue, "accountId": accountId, "dayKey": dayKey]))
            }
        }

        // 3. 回收站到期提醒：每篇按 deletedAt + 门控保留天数算到期
        // （trashRetentionDays 由 refreshAll 按 BearyPlusGate 拍下传入：
        // Plus 90／免费 30／未知态 90；提醒日为到期前一天 9:00，
        // Plus 翻转广播触发强制重排按新天数校正）。
        // 同一天到期的并成一条（标识按触发日）；恢复／彻底删除后下次重算即撤掉
        // （恢复／彻底删除成功落盘后各调一次 refreshAll，见 BearyTrashViewController）。
        // A confirmed absent/empty bucket is empty; unreadable or incomplete
        // storage cannot justify withdrawing existing reminders.
        let trashItems = enabled[.trashExpiry] == true
            ? BearyTrashSyncStore.completeExportItems(accountId: accountId) : []
        let preserveTrash = enabled[.trashExpiry] == true && trashItems == nil
        if let trashItems, enabled[.trashExpiry] == true {
            var countsByFireDay: [String: Int] = [:]
            for item in trashItems {
                // 示例/暗格/上锁篇不进到期提醒计数（13 一般6、专家
                // F16-1）：通知出现与篇数本身即泄露其存在，示例篇是
                // 假数据。走 TrashItem.isContentExposable 一处口径，
                // 不再手写过滤（此前漏了上锁档）。
                guard item.isContentExposable,
                      let deletedAt = item.deletedAt else { continue }
                // D24：未来删除时间按现在计，提醒不推到远未来；
                // 先粘性钳制，起点至多滑容差一天不无限滑。
                let clampedDeletedAt = BearyClockClamp.clampMs(
                    Int64(deletedAt), kind: "trash", id: item.id,
                    field: "deletedAt")
                let startMs = BearyClockClamp.retentionStartMs(
                    deletedAtMs: clampedDeletedAt,
                    nowMs: Int64(now.timeIntervalSince1970 * 1000))
                let days = BearyPlusGate.trashPresentationRetentionDays(
                    item: item, retentionDays: trashRetentionDays, isLocalBucket: isLocalBucket,
                    hasExpiredPlus: hasExpiredPlus)
                // Match the existing fixed-duration purge boundary, even across DST.
                let expiryDate = Date(millisecondsSince1970: Int(startMs + Int64(days * 24 * 3600 * 1000)))
                guard let fireDay = localCalendar.date(byAdding: .day, value: -1, to: expiryDate) else { continue }
                let fireParts = localCalendar.dateComponents([.year, .month, .day], from: fireDay)
                guard let year = fireParts.year, let month = fireParts.month, let day = fireParts.day else { continue }
                let fireDayKey = BearyBeijingDay.dayKey(year: year, month: month, day: day)
                guard let fireDate = Self.dateOf(dayKey: fireDayKey, hour: Self.morningHour, calendar: localCalendar),
                      fireDate > now else { continue }
                countsByFireDay[fireDayKey, default: 0] += 1
            }
            for (fireDayKey, count) in countsByFireDay {
                guard let fireDate = Self.dateOf(dayKey: fireDayKey, hour: Self.morningHour, calendar: localCalendar),
                      fireDate > now else { continue }
                desired.append(DesiredRequest(identifier: Self.trashExpiryIdentifierPrefix + fireDayKey, fireDate: fireDate, body: NSString.localizedStringWithFormat(NSLocalizedString("local_notifications.trash_expiry.body", comment: "") as NSString, count) as String, kind: .trashExpiry, userInfo: ["kind": Kind.trashExpiry.rawValue, "accountId": accountId]))
            }
        }

        // 早上两类同分钟不叠发：同触发时刻按回收站到期／那年今日
        // 错开 0／1 分钟，两条都保留、不静默丢弃任何一类。
        let morningOrder: [Kind: Int] = [.trashExpiry: 0, .pastDay: 1]
        var seenFireDates: Set<Date> = []
        var sameKindCount: [String: Int] = [:]
        for index in desired.indices {
            let item = desired[index]
            guard let offset = morningOrder[item.kind], seenFireDates.contains(item.fireDate) || desired.contains(where: { $0.fireDate == item.fireDate && $0.identifier != item.identifier }) else { continue }
            // 同种类同晨多条在种类偏移上再按序号
            // 递增分钟，不再同分钟叠响（R3-04 F3）；序号封顶防跨小时漂移。
            let slotKey = "\(item.kind.rawValue)-\(item.fireDate.timeIntervalSince1970)"
            let ordinal = sameKindCount[slotKey, default: 0]
            sameKindCount[slotKey] = ordinal + 1
            let totalOffset = offset + min(ordinal, 10)
            if totalOffset > 0 {
                desired[index].fireDate = item.fireDate.addingTimeInterval(TimeInterval(totalOffset * 60))
            }
            seenFireDates.insert(item.fireDate)
        }
        // 三类合计裁剪：超限按触发时刻取最近，守系统 60 条上限。
        if desired.count > Self.maxPendingRequests {
            desired = Array(desired.sorted { $0.fireDate < $1.fireDate }
                .prefix(Self.maxPendingRequests))
        }

        // 第 5 项：差分提交走串行队列，提交前再验代次与账号；旧重算直接丢弃。
        // fireDate 按设备本地墙钟推算，commitDesired 拆分也用本地日历：
        // 触发分量带本地时区，跨时区后仍按当地 21:00/9:00 响（R3-04 F1）。
        let desiredSnapshot = desired
        disabledCleanup.notify(queue: commitQueue) { [weak self] in
            guard let self else { attempt.completion?(.abandoned); return }
            self.commitDesired(desiredSnapshot, center: center, accountId: accountId,
                               attempt: attempt, calendar: localCalendar, preserveTrash: preserveTrash)
        }
    }

    /// 游客桶日文件直读（无完整性标记时的兜底）：枚举活盘与备份盘
    /// 的日文件、逐日 loadDay（自带备份回落），读不到的日子跳过。
    /// 只供通知重算判「哪天写过／往年今天有没有」，不作完整存档用。
    private static func loadLocalBucketEntries(accountId: Int) -> [Entry] {
        var dayKeys = Set<String>()
        for dir in [BearyEntrySyncStore.accountDir(accountId: accountId),
                    BearyEntrySyncStore.backupDir(accountId: accountId)] {
            guard let dir = dir else { continue }
            let names = FileManager.default.fileNames(in: dir)
            for name in names where name.hasSuffix(".json") {
                let dayKey = name.droppingJSONSuffix
                guard BearyBeijingDay.isDayKey(dayKey) else { continue }
                dayKeys.insert(dayKey)
            }
        }
        return dayKeys.flatMap { BearyEntrySyncStore.loadDay(accountId: accountId, dayKey: $0) ?? [] }
    }

    /// 取消指定种类的全部待发送（第 4 项：不依赖归档，先行取消）。
    /// 每晚提醒与那年今日按日分条（前缀）。
    /// 测试通知（beary.local.test-…）不属于任一种类，不会被取消。
    private func cancelKinds(_ kinds: [Kind], center: UNUserNotificationCenter,
                             attempt: RefreshAttempt, completion: @escaping () -> Void) {
        center.getPendingNotificationRequests { [weak self] requests in
            guard let self else { completion(); return }
            let ids = requests.map(\.identifier).filter { id in
                kinds.contains { kind in Self.identifier(id, belongsTo: kind) }
            }
            self.commitQueue.async {
                defer { completion() }
                guard self.isCurrent(attempt), !ids.isEmpty else { return }
                center.removePendingNotificationRequests(withIdentifiers: ids)
            }
        }
    }

    private static func identifier(_ id: String, belongsTo kind: Kind) -> Bool {
        switch kind {
        case .dailyReminder: return id.hasPrefix(dailyIdentifierPrefix)
        case .pastDay: return id == pastDayIdentifier || id.hasPrefix(pastDayIdentifier + "-")
        case .trashExpiry: return id.hasPrefix(trashExpiryIdentifierPrefix)
        }
    }

    /// 差分提交（第 5 项）：在串行队列上执行，提交前再验代次与账号；
    /// 清掉失效的（已关开关 / 已删篇 / 已过期），只提交新增
    /// 或变化的；触发时刻与正文都相同的已排提醒不再重复提交。
    /// 音效只在这里设一次（content.sound）：音效支按 kind 在此取专属音效文件。
    private func commitDesired(_ requested: [DesiredRequest], center: UNUserNotificationCenter, accountId: Int, attempt: RefreshAttempt, calendar: Calendar, preserveTrash: Bool) {
        func current() -> Bool {
            isCurrent(attempt) && isCurrentCommit(attempt.generation, accountId: accountId)
        }
        guard current() else { attempt.completion?(.abandoned); return }
        center.getPendingNotificationRequests { [weak self] requests in
            guard let self else { attempt.completion?(.abandoned); return }
            var pending: [String: UNNotificationRequest] = [:]
            // 开发者测试通知不进差分（与 purge 两函数同口径，R3-04 F6）。
            for request in requests where request.identifier.hasPrefix("beary.local.")
                && !request.identifier.hasPrefix("beary.local.test-") {
                pending[request.identifier] = request
            }
            let pendingIds = Set(pending.keys)
            // On an incomplete trash read, keep only this owner's existing trash
            // requests untouched. Reserve their slots in the global pending limit.
            let retained = Set(pending.values.filter {
                preserveTrash && Self.identifier($0.identifier, belongsTo: .trashExpiry)
                    && ($0.content.userInfo["accountId"] as? Int) == accountId
                    && ($0.content.userInfo["kind"] as? String) == Kind.trashExpiry.rawValue
            }.map(\.identifier))
            let desired = retained.isEmpty ? requested : Array(requested.sorted { $0.fireDate < $1.fireDate }
                .prefix(max(0, Self.maxPendingRequests - retained.count)))
            let desiredIds = Set(desired.map(\.identifier)).union(retained)
            self.commitQueue.async {
                guard BearyReminderPendingDiff.removeStale(
                    pending: pendingIds, desired: desiredIds, current: current,
                    remove: { center.removePendingNotificationRequests(withIdentifiers: $0) }
                ) else { attempt.completion?(.abandoned); return }
                let adds = DispatchGroup()
                let resultLock = NSLock()
                var firstError: String?
                for item in desired {
                    guard current() else { break }
                    if let existing = pending[item.identifier],
                       Self.isSameReminder(existing, as: item, calendar: calendar) {
                        continue
                    }
                    let content = UNMutableNotificationContent()
                    content.body = item.body
                    content.threadIdentifier = "beary.local.\(item.kind.rawValue)"
                    content.sound = UNNotificationSound(named: UNNotificationSoundName(item.kind.soundFileName))
                    content.userInfo = item.userInfo
                    content.categoryIdentifier = Self.categoryIdentifier(for: item.kind)
                    var comps = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: item.fireDate)
                    comps.calendar = calendar
                    comps.timeZone = calendar.timeZone
                    let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
                    let request = UNNotificationRequest(identifier: item.identifier, content: content, trigger: trigger)
                    guard current() else { break }
                    adds.enter()
                    center.add(request) { error in
                        if let error {
                            resultLock.withLock {
                                if firstError == nil { firstError = "\(item.identifier): \(error.localizedDescription)" }
                            }
                            BearyLog.debug(tag: "BearyLocalNotifications", "schedule failed id=%@ error=%@", item.identifier, error.localizedDescription)
                        }
                        adds.leave()
                    }
                }
                // An OS add already submitted cannot be recalled by cancelling
                // this task. Never report it successful before the callback
                // and a fresh pending-set receipt, nor issue more after expiry.
                adds.notify(queue: self.commitQueue) {
                    guard current() else { attempt.completion?(.abandoned); return }
                    let error = resultLock.withLock { firstError }
                    guard attempt.completion != nil else { return }
                    // A partial refresh is not a successfully reconciled archive.
                    guard !preserveTrash else { self.complete(attempt, result: .failed); return }
                    center.getPendingNotificationRequests { actual in
                        guard current() else { attempt.completion?(.abandoned); return }
                        let managed = actual.filter { $0.identifier.hasPrefix("beary.local.")
                            && !$0.identifier.hasPrefix("beary.local.test-") }
                        let matches = managed.count == desired.count
                            && Set(managed.map(\.identifier)) == desiredIds
                            && desired.allSatisfy { item in
                                managed.contains { $0.identifier == item.identifier
                                    && Self.isSameReminder($0, as: item, calendar: calendar) }
                            }
                        self.complete(attempt, result: error == nil && matches ? .succeeded : .failed)
                    }
                }
            }
        }
    }

    // MARK: - 点按路由（第 25 轮 60：点通知进内容；前台横幅由 SceneDelegate 的
    // willPresent 负责，点按由 SceneDelegate 的 didReceive 转发到这里）

    /// 点按落点：写日记提醒进编辑器；那年今日进个人页（那年今日模块所在页）。
    static func currentReminderRouteOwner() -> BearyReminderRouteQueue<BearyRoute>.Owner {
        dispatchPrecondition(condition: .onQueue(.main))
        return .init(accountId: SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId,
                     sessionGeneration: SessionManager.shared.currentSessionGeneration,
                     authEpoch: SessionManager.shared.currentAuthEpoch)
    }

    private static func openTarget(_ target: NotificationTarget,
                                   expectedReminderOwner: BearyReminderRouteQueue<BearyRoute>.Owner? = nil) {
        guard expectedReminderOwner == nil || expectedReminderOwner == currentReminderRouteOwner(),
              let chrome = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .flatMap({ $0.windows })
            .compactMap({ $0.rootViewController as? BearyChromeViewController })
            .first else { return }
        chrome.openLocalNotificationTarget(target, expectedReminderOwner: expectedReminderOwner)
    }

    /// 已排提醒与期望是否一致：触发时刻、正文与标题都相同即视为同一条，
    /// 不再重复提交。时刻按触发器的日历分量比对，秒级差异也参与比较。
    /// 各种类期望标题为空；旧待发送与新期望标题不同即视为不同条、重排。
    private static func isSameReminder(_ request: UNNotificationRequest, as item: DesiredRequest, calendar: Calendar) -> Bool {
        let expectedTitle = ""
        // 账号也参与比对：游客排的提醒登录后标识／时刻／正文都不变，
        // 不重排的话 userInfo 里还是游客桶 -1，点按会被账号守卫挡掉。
        guard request.content.body == item.body,
              request.content.title == expectedTitle,
              request.content.categoryIdentifier == categoryIdentifier(for: item.kind),
              request.content.threadIdentifier == "beary.local.\(item.kind.rawValue)",
              (request.content.userInfo["accountId"] as? Int) == (item.userInfo["accountId"] as? Int),
              (request.content.userInfo["kind"] as? String) == (item.userInfo["kind"] as? String),
              (request.content.userInfo["dayKey"] as? String) == (item.userInfo["dayKey"] as? String),
              let trigger = request.trigger as? UNCalendarNotificationTrigger, !trigger.repeats else { return false }
        let wanted = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: item.fireDate)
        let existing = trigger.dateComponents
        return existing.timeZone == calendar.timeZone
            && existing.year == wanted.year
            && existing.month == wanted.month
            && existing.day == wanted.day
            && existing.hour == wanted.hour
            && existing.minute == wanted.minute
            && existing.second == wanted.second
    }

    // MARK: - 日期

    /// 当天 hour:00 已过则取明天同一时刻（按传入的日历）。
    private static func nextOccurrence(hour: Int, after date: Date, calendar: Calendar) -> Date {
        var comps = calendar.dateComponents([.year, .month, .day], from: date)
        comps.hour = hour
        comps.minute = 0
        comps.second = 0
        guard let candidate = calendar.date(from: comps) else { return date }
        if candidate > date { return candidate }
        return calendar.date(byAdding: .day, value: 1, to: candidate) ?? candidate
    }

    private static func dateOf(dayKey: String, hour: Int, calendar: Calendar) -> Date? {
        guard let (year, month, day) = BearyBeijingDay.parseDayKey(dayKey) else { return nil }
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = 0
        comps.second = 0
        return calendar.date(from: comps)
    }
}

extension BearyLocalNotifications: UNUserNotificationCenterDelegate {
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        defer { completionHandler() }
        let info = response.notification.request.content.userInfo
        guard let kindRaw = info["kind"] as? String,
              let kind = Kind(rawValue: kindRaw),
              let accountId = info["accountId"] as? Int else { return }
        // 账号校验：排程时的账号与当前账号不一致时不路由
        // （切号后点旧通知不得进新账号内容；游客桶 -1 与未登录态同认）。
        // The delegate can run off-main. The API epoch getter is synchronized;
        // sample the editor/session generation only once admitted on main.
        let tapEpoch = SessionManager.shared.currentAuthEpoch
        guard (SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId) == accountId else {
            BearyLog.debug(tag: "BearyLocalNotifications", message: "notification tap ignored: account mismatch")
            return
        }
        let target: NotificationTarget = {
            switch kind {
            case .dailyReminder:
                return .dailyReminder
            case .pastDay:
                return .pastDay(info["dayKey"] as? String)
            case .trashExpiry:
                return .trash
            }
        }()
        // 「写一笔」动作直达编辑器（今天已写也进编辑器，与提醒
        // 点按的已写落时间线分开）；划掉通知不路由，其余只认默认点按。
        if response.actionIdentifier == Self.writeActionIdentifier {
            DispatchQueue.main.async {
                let owner = Self.currentReminderRouteOwner()
                guard owner.accountId == accountId, owner.authEpoch == tapEpoch else { return }
                Self.openTarget(.write, expectedReminderOwner: owner)
            }
            return
        }
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        DispatchQueue.main.async {
            // A delivered daily reminder carries the owner sampled at the tap,
            // not a newly signed-in identity that happens to be current later.
            if case .dailyReminder = target {
                let owner = Self.currentReminderRouteOwner()
                guard owner.accountId == accountId, owner.authEpoch == tapEpoch else { return }
                Self.openTarget(target, expectedReminderOwner: owner)
            } else {
                Self.openTarget(target)
            }
        }
    }
}
