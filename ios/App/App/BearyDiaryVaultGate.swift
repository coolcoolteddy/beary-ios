import Foundation
import UIKit

// ===== 暗格验证门（2026-12-09 暗格）=====
// 暗格所有入口走同一道门：App 锁同款 LAContext（BearyAppLockSettings.evaluate），
// 生物识别或设备密码均可，取消／失败返回 false、无跳过。
// 入口：抽屉暗格行（经 presentArchived）、回收站里已删除暗格日记的「查看日记」、
// 暗格篇详情直达（深链 beary://d/<id>／通用链接／引用点按，经
// BearyChromeEntry 的 gotoEntryImmediately 与 routeFetchedEntry，2026-12-20 隐私 c）。
// 切后台回来重新判断：暗格列表页与暗格日记详情页在 willResignActive 时自行关闭，
// 回来须重新走这道门（见 BearyArchivedViewController / BearyDetailViewController）。
// 通知／小组件没有暗格入口（选篇已滤暗格）；将来加入口时同样走这里，不另起判断。
//
// 宽限（2026-12-20 隐私 c）：验证通过后在 App 锁免验时长内（15 分钟默认／
// 立即验证档为 0 即不免验）再次进暗格免验，手动进与深链同口径共用此门；
// 进后台即清宽限（与列表／详情切后台自关同口径），回前台必重新验证。

enum BearyDiaryVaultGate {

    /// 最近一次验证通过的时刻（单调时钟，改系统时间绕不过宽限）。
    private static var lastVerifiedAt: ContinuousClock.Instant?
    private static var resetObserverInstalled = false
    private static var verifiedOwner: BearyDiaryLock.MutationIdentity?
    private static var evaluatingOwner: BearyDiaryLock.MutationIdentity?

    // Detail already verified the vault before opening, including diaries
    // that are also locked. Do not grant an ordinary card reveal for them.
    struct DetailAccess {
        fileprivate let owner: BearyDiaryLock.MutationIdentity
        fileprivate let id: String
        fileprivate let archivedAt, lockRevision: Int?
        fileprivate let locked: Bool

        func permits(_ entry: Entry) -> Bool {
            entry.isArchived && entry.id == id && entry.archivedAt == archivedAt
                && entry.isFaceLocked == locked && entry.faceLockedAt == lockRevision && owner.active
        }
    }

    static func detailAccess(for entry: Entry) -> DetailAccess? {
        guard Thread.isMainThread, entry.isArchived, let id = entry.id, !id.isEmpty,
              let verifiedOwner, verifiedOwner.active else { return nil }
        return DetailAccess(owner: verifiedOwner, id: id, archivedAt: entry.archivedAt,
                            lockRevision: entry.faceLockedAt, locked: entry.isFaceLocked)
    }

    // Initializer restricted to this file. The original identity survives
    // list reloads. Each individual loading lifetime retires separately.
    final class Grant {
        let owner: BearyDiaryLock.MutationIdentity
        private(set) var live = true
        private weak var page: BearyDiaryLock.MutationPage?
        fileprivate init(_ owner: BearyDiaryLock.MutationIdentity) { self.owner = owner }
        func invalidate() {
            page?.invalidate()
            live = false
        }
        func openPage() -> BearyDiaryLock.MutationPage? {
            guard Thread.isMainThread, live else { return nil }
            page?.invalidate()
            let next = BearyDiaryLock.MutationPage(grant: self)
            page = next
            return next
        }
    }

    static func requestArchiveList(completion: @escaping (Grant?) -> Void) {
        guard let original = BearyDiaryLock.MutationIdentity() else { completion(nil); return }
        if isWithinGrace && verifiedOwner?.active != true { lastVerifiedAt = nil }
        if evaluating && evaluatingOwner?.active != true { completion(nil); return }
        requestAccess { granted in
            completion(granted && original.active && verifiedOwner?.active == true ? Grant(original) : nil)
        }
    }

    /// 防连点双弹验证：验证在途时后到的 completion 排队等同一结论。
    private static var pendingCompletions: [(Bool) -> Void] = []
    private static var evaluating = false

    /// 是否在已解锁宽限内（免验时长为 0 时恒 false）。
    static var isWithinGrace: Bool {
        // 宽限跟 App 锁免验档走：App 锁关着时不免验（维持原每次验
        // 口径），开着才按免验时长免验，手动与深链同口径。
        guard BearyAppLockSettings.isEnabled else { return false }
        let graceSeconds = BearyAppLockSettings.grace.rawValue
        guard graceSeconds > 0, let lastVerifiedAt = lastVerifiedAt else { return false }
        return lastVerifiedAt.duration(to: ContinuousClock().now) < .seconds(graceSeconds)
    }

    /// 请求开暗格：宽限内直接放行；否则验证，通过调 completion(true)，
    /// 取消／失败调 completion(false)。
    static func requestAccess(completion: @escaping (Bool) -> Void) {
        if isWithinGrace {
            completion(true)
            return
        }
        if evaluating {
            pendingCompletions.append(completion)
            return
        }
        evaluatingOwner = BearyDiaryLock.MutationIdentity()
        evaluating = true
        BearyAppLockSettings.evaluateOutcome(
            reason: NSLocalizedString("vault.unlock.reason", comment: "")) { outcome in
            let granted = outcome == .granted
            // 真失败轻提示一句、主动取消静默（批3 6B）；排队等结论
            // 的连点只提示一次（本回调即唯一结论点）。
            if outcome == .failed {
                BearyAppLockSettings.showVerificationFailedToast()
            }
            let identity = evaluatingOwner
            evaluatingOwner = nil
            evaluating = false
            if granted {
                verifiedOwner = identity
                lastVerifiedAt = ContinuousClock().now
                ensureResetObserver()
            }
            let queued = pendingCompletions
            pendingCompletions = []
            completion(granted)
            queued.forEach { $0(granted) }
        }
    }

    /// 篇是否在暗格：传入 flag 与本机日文件任一为真即真（fail-closed，
    /// 与 BearyDiaryLock.isLocked 同口径——副本过期时不漏验）。
    /// 只读标记、不渲染内容：深链落点在验证前不预载计数／缩略图。
    static func isArchived(entry: Entry) -> Bool {
        if entry.isArchived { return true }
        guard let id = entry.id, !id.isEmpty else { return false }
        if let createdAt = entry.createdAt,
           let dayKey = BearyBeijingDay.dayKey(ofMs: createdAt, tzName: entry.tzName),
           let dayEntries = BearyEntrySyncStore.loadDay(
               accountId: BearyDiaryLock.currentAccountId, dayKey: dayKey),
           let stored = dayEntries.first(where: { $0.id == id }) {
            return stored.isArchived
        }
        // 无 createdAt／日文件未命中（轻量 entry）：按 id 全桶查，
        // 与 BearyDiaryLock.isEntryLocked 同款兜底，不轻易放行。
        guard let entries = BearyEntrySyncStore.loadEntries(
            accountId: BearyDiaryLock.currentAccountId, byIds: Set([id]))
        else { return false }
        return entries.first(where: { $0.id == id })?.isArchived == true
    }

    /// 进后台清宽限（只装一次）：回来重新验证，与暗格页自关同口径。
    private static func ensureResetObserver() {
        guard !resetObserverInstalled else { return }
        resetObserverInstalled = true
        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil, queue: .main) { _ in
            lastVerifiedAt = nil
            verifiedOwner = nil
        }
    }
}
