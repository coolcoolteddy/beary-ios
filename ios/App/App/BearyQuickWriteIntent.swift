import AppIntents
import Foundation

/// 快速记录 AppIntent：快捷指令／Siri「写日记」与控制中心
/// 「写一笔」共用同一个意图，落点都是现有编辑器
/// （beary://editor → presentComposer），不另开编辑面。
///
/// 本文件同时编进 App 与 BearyWidget 两个 target（同 BearyColors
/// 先例）：控制中心按钮的意图类型须在小组件扩展里可达，
/// openAppWhenRun 又要求主 App 里有同一类型，缺一面系统都认不出。
///
/// 意图本身不直接开编辑器：只在 App Group 里留一枚带时刻的请求标记
/// 并打开 App，App 回前台时消费标记、走既有 handleDeepLink 落点——
/// App 锁未解时落点排队等解锁（openRouteWhenReady），不绕锁；
/// 标记过期（两分钟）即弃，不会在下次正常打开时突然跳编辑器。
struct BearyWriteDiaryIntent: AppIntent {
    static var title: LocalizedStringResource = "memory.compose"
    static var description = IntentDescription("quick_write.intent.description")
    static var openAppWhenRun: Bool = true

    func perform() async throws -> some IntentResult {
        BearyQuickWriteRequest.mark()
        return .result()
    }
}

/// 快速记录请求标记（App Group 共享，意图写、App 消费）。
enum BearyQuickWriteRequest {
    /// 意图在 App 进程内运行时（快捷指令／Siri）靠此广播即时消费；
    /// 在扩展进程运行时（控制中心）广播到不了 App，靠回前台消费兜底。
    static let didMarkNotification = Notification.Name("beary.quickWrite.didMark")

    private static let defaultsKey = "beary_quick_write_requested_at_ms"
    private static let appGroupIdentifier = "group.com.teddyhn.beary"
    /// 标记有效期：点按到 App 回前台正常在数秒内；两分钟外视为
    /// 已被放弃的请求，消费时直接清掉不落点。
    private static let freshnessWindowMs = 120_000

    /// R2 G-22：跨进程唤醒走 Darwin 通知（同进程 NotificationCenter
    /// 到不了主 App，此前靠回前台 + 1.5s 延迟兜底）。标记仍以
    /// App Group 落盘为准，Darwin 只作唤醒信号、不带数据。
    private static let darwinName = "com.teddyhn.beary.quickWrite.didMark" as CFString

    static func mark() {
        let nowMs = Int(Date().timeIntervalSince1970 * 1000)
        UserDefaults(suiteName: appGroupIdentifier)?.set(nowMs, forKey: defaultsKey)
        NotificationCenter.default.post(name: didMarkNotification, object: nil)
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(darwinName),
            nil, nil, true)
    }

    /// 主 App 注册 Darwin 唤醒（SceneDelegate 启动时调一次）；
    /// 回调切回主队列消费标记，与同进程广播同一落点。
    static func startObservingDarwin(onMark: @escaping () -> Void) {
        let box = DarwinObserverBox(onMark)
        darwinObserverBox = box
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(box).toOpaque(),
            { _, observer, _, _, _ in
                guard let observer else { return }
                let box = Unmanaged<DarwinObserverBox>.fromOpaque(observer).takeUnretainedValue()
                DispatchQueue.main.async { box.onMark() }
            },
            darwinName, nil, .deliverImmediately)
    }

    private static var darwinObserverBox: DarwinObserverBox?

    private final class DarwinObserverBox {
        let onMark: () -> Void
        init(_ onMark: @escaping () -> Void) { self.onMark = onMark }
    }

    /// 消费一枚未过期标记（读到即清，过期也清）；无标记或已过期返回 false。
    static func consumeIfFresh() -> Bool {
        guard let defaults = UserDefaults(suiteName: appGroupIdentifier) else { return false }
        let markedMs = defaults.integer(forKey: defaultsKey)
        guard markedMs > 0 else { return false }
        defaults.removeObject(forKey: defaultsKey)
        let ageMs = Int(Date().timeIntervalSince1970 * 1000) - markedMs
        return ageMs >= 0 && ageMs <= freshnessWindowMs
    }
}
