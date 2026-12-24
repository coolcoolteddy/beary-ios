import Foundation
import UIKit
import WatchConnectivity

/// 手表桥（只在 App target 编）：WatchConnectivity 双向通路。
/// 下发：过滤后快照 applicationContext（暗格／上锁／示例／占位整篇剔除，
/// App 锁挂上发遮蔽快照）；上行：手表听写 transferUserInfo 落草稿箱，
/// 落盘后在下一份快照带回执 id，手表才显示已保存；撤销删草稿带墓碑 id。
/// 手表不直连 CloudKit、不持有账号，过滤权威只在手机。
final class BearyWatchBridge: NSObject, WCSessionDelegate {
    static let shared = BearyWatchBridge()
    private let queue = DispatchQueue(label: "com.beary.watch-bridge", qos: .utility)
    private var lastAckDraftId: String?
    private var lastDeletedDraftId: String?
    private var observing = false
    private var pendingRefresh: DispatchWorkItem?
    private let pendingLock = NSLock()

    func start() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
        if !observing {
            observing = true
            // 同步状态、本地活盘变迁（发布／删除／上锁／进暗格，同步关
            // 也发）、回前台（跨日／切号后日期与篇数对齐）都刷新；
            // App 锁变化由 BearyAppLock 直调 refresh(immediate:) 遮蔽。
            for name in [Notification.Name.bearySyncStateDidChange,
                         .bearyLocalEntriesDidChange,
                         UIApplication.didBecomeActiveNotification] {
                NotificationCenter.default.addObserver(
                    forName: name, object: nil, queue: nil) { [weak self] _ in
                    self?.refresh()
                }
            }
        }
        refresh()
    }

    /// 合并刷新：全量同步／批量操作逐日 bumpRevision 时只在尾巴刷
    /// 一次，不逐次重建快照刷爆 WatchConnectivity。immediate 用于
    /// App 锁挂上／解锁／进后台，遮蔽不等去抖。
    func refresh(immediate: Bool = false) {
        guard WCSession.isSupported() else { return }
        pendingLock.lock()
        pendingRefresh?.cancel()
        if immediate {
            pendingRefresh = nil
            pendingLock.unlock()
            performRefresh()
            return
        }
        let work = DispatchWorkItem { [weak self] in self?.performRefresh() }
        pendingRefresh = work
        pendingLock.unlock()
        queue.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    private func performRefresh() {
        queue.async { [weak self] in
            guard let self else { return }
            let snapshot = self.buildSnapshot().applyingPrivacy(Self.currentPrivacy())
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? WCSession.default.updateApplicationContext([BearyWatchShared.snapshotKey: data])
        }
    }

    private func buildSnapshot() -> BearyWatchSnapshot {
        let nowMs = Int(Date().timeIntervalSince1970 * 1000)
        // 当前宽限截止随快照下发，手表无需等手机下次唤醒即可到点遮蔽。
        let privacy = Self.currentPrivacy()
        if privacy == .redacted {
            return BearyWatchSnapshot(
                version: BearyWatchShared.snapshotVersion, updatedAtMs: nowMs,
                redacted: true, appLockPrivacy: privacy, wroteToday: false, weekCount: 0, items: [],
                historySummary: nil, historyDayLabel: nil,
                lastAckDraftId: lastAckDraftId, lastDeletedDraftId: lastDeletedDraftId)
        }
        let accountId = SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
        let entries = BearyEntrySyncStore.loadAllEntries(accountId: accountId) ?? []
        let visible = entries.filter { $0.isContentExposable }
        let sorted = visible.sorted { ($0.publishAt ?? $0.createdAt ?? 0) > ($1.publishAt ?? $1.createdAt ?? 0) }
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let weekStart = calendar.date(byAdding: .day, value: -((calendar.component(.weekday, from: today) + 5) % 7), to: today) ?? today
        func date(of entry: Entry) -> Date {
            Date(timeIntervalSince1970: Double(entry.publishAt ?? entry.createdAt ?? 0) / 1000)
        }
        let dayFormatter = DateFormatter()
        dayFormatter.dateFormat = "M月d日"
        let timeFormatter = DateFormatter()
        timeFormatter.dateFormat = "HH:mm"
        let items = sorted.prefix(BearyWatchShared.maxItems).map { entry in
            BearyWatchItem(
                id: entry.id ?? UUID().uuidString,
                dayLabel: dayFormatter.string(from: date(of: entry)),
                timeLabel: timeFormatter.string(from: date(of: entry)),
                summary: Self.summary(of: entry))
        }
        let history = sorted.first { entry in
            let d = date(of: entry)
            return calendar.component(.month, from: d) == calendar.component(.month, from: today)
                && calendar.component(.day, from: d) == calendar.component(.day, from: today)
                && calendar.component(.year, from: d) < calendar.component(.year, from: today)
        }
        return BearyWatchSnapshot(
            version: BearyWatchShared.snapshotVersion, updatedAtMs: nowMs,
            redacted: false, appLockPrivacy: privacy,
            wroteToday: sorted.contains { calendar.isDate(date(of: $0), inSameDayAs: today) },
            weekCount: entries.filter { $0.isCountable && date(of: $0) >= weekStart }.count,
            items: Array(items),
            historySummary: history.map { Self.summary(of: $0) },
            historyDayLabel: history.map { dayFormatter.string(from: date(of: $0)) },
            lastAckDraftId: lastAckDraftId, lastDeletedDraftId: lastDeletedDraftId)
    }

    private static func currentPrivacy() -> BearyWatchSnapshotPrivacy {
        // App 锁状态属于主线程；读取在同一个主线程回合内完成，
        // 不从桥接队列直接读 lockOverlay / 后台时刻。
        let read = {
            let manager = BearyAppLockManager.shared
            return BearyWatchSnapshotPrivacy.current(
                locked: manager.isLocked,
                redactAfterMs: manager.widgetRedactAfterMs,
                nowMs: Int(Date().timeIntervalSince1970 * 1000))
        }
        return Thread.isMainThread ? read() : DispatchQueue.main.sync(execute: read)
    }

    private static func summary(of entry: Entry) -> String {
        let raw = (entry.title?.isEmpty == false ? entry.title : entry.content) ?? ""
        let flat = raw
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespaces)
        return String(flat.prefix(BearyWatchShared.maxSummaryCharacters))
    }

    // MARK: - WCSessionDelegate

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        refresh()
    }

    func sessionDidBecomeInactive(_ session: WCSession) {}

    func sessionDidDeactivate(_ session: WCSession) {
        WCSession.default.activate()
    }

    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        queue.async { [weak self] in
            guard let self else { return }
            if let draft = userInfo[BearyWatchShared.draftKey] as? [String: String],
               let id = draft["id"], let content = draft["content"],
               !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let accountId = SessionManager.shared.currentUser?.id
                let exists = BearyDraftStore.loadAll(forAccount: accountId).contains { $0.draftId == id }
                if exists || BearyDraftStore.save(
                    BearyDraft(
                        draftId: id, content: content, images: [], clientReq: id,
                        updatedAt: Date().timeIntervalSince1970, weather: nil,
                        recipientId: nil, recipientName: nil, recipientAvatar: nil,
                        quoteId: nil, quoteAuthorName: nil, quoteAuthorAvatar: nil,
                        quoteCreatedAt: nil, quoteContent: nil, quoteImages: [],
                        quoteIsPublic: nil, quoteDeleted: false),
                    forAccount: accountId) {
                    self.lastAckDraftId = id
                }
            }
            if let id = userInfo[BearyWatchShared.deleteDraftKey] as? String {
                let accountId = SessionManager.shared.currentUser?.id
                if BearyDraftStore.delete(draftId: id, forAccount: accountId) {
                    self.lastDeletedDraftId = id
                    if self.lastAckDraftId == id { self.lastAckDraftId = nil }
                }
            }
            self.refresh()
        }
    }
}
