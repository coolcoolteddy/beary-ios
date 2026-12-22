import UIKit

// ===== 植物引导判定（2026-12-22 Li 批准 v8，老用户也弹）=====
// 新装首次打开、老用户更新后首次打开，都全屏呈现四页植物引导
// （BearyPlantOnboardingViewController：写第一句→补齐→存本机/导入→
// 时间线+Plus）；每人只弹一次，之后不弹。导入直开文件选择器自动识别，
// 与设置页导入共用 BearyDiaryImportCoordinator；联系走反馈页预填
// （导入认不出时的入口仍走 presentContactFeedback）。
// 部署目标 iOS 16.0、Swift 5.0——只用闭包回调，不用 async/await。

enum BearyImportOnboarding {

    /// 植物引导专属标记，与旧导入引导的 seen 分开：老用户旧标记
    /// 已是 true 也照样弹这一次，弹完记新标记、之后不弹。
    static let seenKey = "beary.plantOnboarding.seen.v1"
    /// 已判定待弹、引导还没真弹出来（被锁屏／已有 modal 挡下，
    /// 或进程在呈现前被杀）：持久标记，下次启动凭它继续待弹，
    /// 不因中途写了日记／播了示例就把这一次吞掉。
    private static let pendingKey = "beary.plantOnboarding.pending.v1"

    /// 本进程启动时判定待呈现。判定必须在示例播种／单桶迁移
    /// 之前做（captureLaunchEligibility 由 chrome viewDidLoad 早段调用），
    /// 否则新装的播种标记会把自己误判成老用户、错关同步默认。
    private static var eligibleThisLaunch = false

    /// 启动判定：看过植物引导直接不弹；没看过的人人待弹——新装
    /// 首次打开、老用户更新后首次打开都弹这一次。新老之分只决定
    /// 同步默认：全新安装显式关 iCloud，老用户开关保持现状不动。
    /// 短路顺序：标记与会话先判，读盘只留给无标记无会话的空桶。
    static func captureLaunchEligibility() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: seenKey) else {
            defaults.removeObject(forKey: pendingKey)
            return
        }
        let pending = defaults.bool(forKey: pendingKey)
        // 存量证据（示例已播种／曾登录／已有真日记）只用来认老用户，
        // 不再排除呈现；pending 复访时播种可能正是上次判定后发生的，
        // 不作证据，免得新装被误认老用户。
        var isExistingUser = false
        if !pending {
            if defaults.bool(forKey: BearySampleDiaries.seededKey)
                || defaults.bool(forKey: "beary.importOnboarding.seen")
                || SessionManager.shared.hasPriorSession
                || SessionManager.shared.hasCachedSession {
                isExistingUser = true
            } else if let existing = BearyEntrySyncStore.loadReadableEntries(
                accountId: BearySampleDiaries.guestAccountId) {
                let sampleIds = Entry.sampleEntryIds
                isExistingUser = existing.contains(
                    where: { !sampleIds.contains($0.id ?? "") })
            } else {
                // 读盘失败分不清真空桶：按存量处理，宁可不关同步，
                // 不误关老用户已开的 iCloud。
                isExistingUser = true
            }
        }
        defaults.set(true, forKey: pendingKey)
        eligibleThisLaunch = true
        // 同步默认关（v8 第三页口径）：只对全新安装显式关 iCloud
        // （代码默认开是给存量用户的，老用户已开的绝不关回去）；
        // pending 复访不重置，用户已在引导里亲手开过的不被关回去。
        // 局域网本就默认关。
        if !pending, !isExistingUser {
            BearyCloudKitSync.isEnabled = false
        }
    }

    /// veil 揭开后调用：全屏呈现植物引导，呈现本身不记已看过——
    /// 跳过/完成/导入当场记（见 markSeen）；被锁屏／已有 modal
    /// 挡下时不记，下次 viewDidAppear 还能再试。返回是否已呈现
    /// （调用方据此决定本轮还查不查公告，避免叠弹）。
    @discardableResult
    static func presentIfNeeded(from presenter: UIViewController) -> Bool {
        guard eligibleThisLaunch,
              !UserDefaults.standard.bool(forKey: seenKey),
              !BearyAppLockManager.shared.isColdLocked,
              presenter.presentedViewController == nil else { return false }
        let onboarding = BearyPlantOnboardingViewController(host: presenter)
        presenter.present(onboarding, animated: BearyMotion.animated(true))
        eligibleThisLaunch = false
        return true
    }

    /// 主动关引导（跳过／完成／导入）记已看过并清待弹标记。
    /// 全屏呈现无下滑误关，中途杀进程凭 pendingKey 下次启动再来。
    static func markSeen() {
        UserDefaults.standard.set(true, forKey: seenKey)
        UserDefaults.standard.removeObject(forKey: pendingKey)
    }

    /// 开发者模式重弹：清已看过标记后立即呈现（不看新老判定）。
    @discardableResult
    static func devReplay(from presenter: UIViewController) -> Bool {
        UserDefaults.standard.removeObject(forKey: seenKey)
        // 待弹标记留着：被挡下／呈现后未完成被杀，下次启动续弹，
        // 也不被重新判定误关同步。
        UserDefaults.standard.set(true, forKey: pendingKey)
        eligibleThisLaunch = true
        return presentIfNeeded(from: presenter)
    }

    /// 联系 Beary 团队适配：走现有反馈页，类型切「建议」、正文预填
    /// 「想导入的 App 是：」，用户填个名字就能发。植物引导与识别
    /// 失败处（手动对字段页／认不出提示）共用同一入口。
    static func presentContactFeedback(from presenter: UIViewController) {
        guard presenter.presentedViewController == nil else { return }
        let vc = BearyFeedbackViewController(
            prefillText: NSLocalizedString("onboarding.import.contact_prefill", comment: ""),
            isSuggestion: true)
        // 与设置路同形：全屏＋左缘右滑返回，有内容时拒绝滑走（UI133 N42）。
        bearyAttachFullscreenEdgeDismiss(to: vc) { edgeDismiss in
            edgeDismiss.shouldAllowInteractiveDismiss = { [weak vc] in
                guard let vc = vc else { return true }
                guard vc.guardZipInFlightForExit() else { return false }
                return !vc.hasFeedbackContent
            }
        }
        presenter.present(vc, animated: BearyMotion.animated(true))
    }
}
