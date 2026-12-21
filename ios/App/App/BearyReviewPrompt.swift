import UIKit
import StoreKit

// ===== 系统评分弹窗（第四批第 11 条，2026-12-20 定）=====
// 本地累计「成功新建保存」篇数：计数点只挂 BearyPublishCenter.succeed
// （新建发布唯一成功终态，本地-only 与同步路都汇到这里），导入、
// 回收站恢复、编辑旧文（performUpdate）都不经 succeed，天然不计数。
// 满 10 篇且跨至少 2 个自然日后，回到时间线、无弹层无键盘时
// requestReview 一次；置位后永不再请求，系统不显示也算用掉。
// 不做自制好评筛选页；计数只存本机 UserDefaults，不上报、不进同步。
// 渠道门（第三轮第 13 项）：仅显式 appstore 渠道且非 TestFlight
// 收据才置位／请求；beta／渠道缺失／TF 只计数不请求、不置位，
// 资格保留到商店版（见 canRequestReview）。

enum BearyReviewPrompt {

    private static let countKey = "beary.reviewPrompt.newEntryCount"
    private static let firstDayKey = "beary.reviewPrompt.firstCountedDay"
    private static let secondDayKey = "beary.reviewPrompt.secondDayReached"
    private static let requestedKey = "beary.reviewPrompt.requested"

    /// 触发门槛：成功新建保存满 10 篇。
    static let requiredCount = 10

    /// 一次成功新建保存后记一笔。已请求过则不再计数（状态已终局，
    /// 不留无谓增长）。日期按用户本地自然日（Calendar.current），
    /// 只存首个计数日与「是否跨到第二天」布尔，不存篇目信息。
    /// 本进程内是否已成功新建保存过：评分请求只在本进程写过新篇、
    /// 回到时间线时触发，冷启动落时间线不弹——避开启动公告异步
    /// 拉取晚到与系统评分同现的竞态，也不在用户刚打开 App 时打断。
    /// 达标后进程被杀的，下次新建保存回时间线时再请求（置位前
    /// 资格一直保留）。
    private static var savedThisProcess = false

    static func recordNewEntrySaved(defaults: UserDefaults = .standard, now: Date = Date()) {
        savedThisProcess = true
        guard !defaults.bool(forKey: requestedKey) else { return }
        defaults.set(defaults.integer(forKey: countKey) + 1, forKey: countKey)
        let today = dayKey(of: now)
        if let firstDay = defaults.string(forKey: firstDayKey) {
            if today > firstDay { // 只认严格晚于首日：时钟回拨/时区变化不误达标（yyyy-MM-dd 字典序即日期序）
                defaults.set(true, forKey: secondDayKey)
            }
        } else {
            defaults.set(today, forKey: firstDayKey)
        }
    }

    /// 是否已达请求条件（满 10 篇、跨至少 2 天、从未请求过）。
    static func isEligible(defaults: UserDefaults = .standard) -> Bool {
        !defaults.bool(forKey: requestedKey)
            && defaults.integer(forKey: countKey) >= requiredCount
            && defaults.bool(forKey: secondDayKey)
    }

    /// 渠道门：是否允许真正请求评分。复用 #4021 的渠道判定
    /// （BearyDistributionChannel），只认显式 appstore——beta、
    /// 缺失、拼错一律 fail-closed 不请求。另 appstore 渠道含经
    /// ASC 上传的 TestFlight 包（见 BearyPlusGate 渠道注），单靠
    /// 渠道仍会在 TF 期烧掉一生一次，故再认收据：TF 是
    /// sandboxReceipt、商店是 receipt；判的是收据 URL 的末段名、
    /// 不是文件是否存在，名不符或 URL 为空同样不请求。
    /// 不请求时不置位、计数照常累积，装商店版后下次新建保存
    /// 回时间线即请求。
    static func canRequestReview(
        channel: String? = BearyDistributionChannel.current,
        receiptName: String? = Bundle.main.appStoreReceiptURL?.lastPathComponent
    ) -> Bool {
        BearyDistributionChannel.isAppStore(channel: channel)
            && receiptName == "receipt"
    }

    /// 本地自然日键（yyyy-MM-dd，Calendar.current 时区）。
    static func dayKey(of date: Date) -> String {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// 在途调度守卫：回时间线的多个钩子（pageDidEnter／viewWillAppear）
    /// 可能连着触发，只排一个延迟检查。
    private static var requestScheduled = false

    /// 回到时间线时调用：延迟 1.2 秒等落页动画／成功 pill 落定，
    /// 再复核全部条件才请求——仍在时间线（stillOnTimeline 由调用方
    /// 按容器状态判定）、无弹层、无键盘、App 在前台、有 windowScene。
    /// 任一不满足不置位、不消费，下次回时间线再试；真正调用
    /// requestReview 前先置位，系统不显示也算用掉，永不再请求。
    static func requestIfEligible(from presenter: UIViewController,
                                  stillOnTimeline: @escaping () -> Bool) {
        guard savedThisProcess, isEligible(), canRequestReview(), !requestScheduled else { return }
        requestScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak presenter] in
            requestScheduled = false
            guard let presenter = presenter, isEligible(), canRequestReview(),
                  UIApplication.shared.applicationState == .active,
                  stillOnTimeline(),
                  presenter.presentedViewController == nil,
                  let window = presenter.view.window,
                  let scene = window.windowScene,
                  !hasKeyboard(in: window) else { return }
            UserDefaults.standard.set(true, forKey: requestedKey)
            AppStore.requestReview(in: scene)
        }
    }

    /// 窗口内是否有文本输入第一响应者（键盘在场时不弹评分）。
    private static func hasKeyboard(in view: UIView) -> Bool {
        if view.isFirstResponder,
           view is UITextField || view is UITextView || view is UISearchBar {
            return true
        }
        for subview in view.subviews where hasKeyboard(in: subview) {
            return true
        }
        return false
    }
}
