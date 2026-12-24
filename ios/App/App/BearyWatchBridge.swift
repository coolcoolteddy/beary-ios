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
                         BearyAppLanguage.didChangeNotification,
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
        let now = Date()
        let nowMs = Int(now.timeIntervalSince1970 * 1000)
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
        // createdAt is the diary's only authoritative date. Legacy delivery
        // timestamps are not a fallback, and missing dates cannot become 1970.
        let sorted = visible.compactMap { entry -> (entry: Entry, ms: Int)? in
            guard let ms = entry.createdAt else { return nil }
            return (entry, ms)
        }.sorted { $0.ms > $1.ms }
        let viewerCalendar = BearyBeijingDay.deviceCalendar
        let todayKey = BearyBeijingDay.dayKey(for: now, calendar: viewerCalendar)
        let weekKeys = BearyBeijingDay.weekDayKeys(containing: now, calendar: viewerCalendar,
            firstWeekday: BearyBeijingDay.localeFirstWeekday)

        // Same native templates as the iPhone, but fresh formatters owned by
        // this background snapshot (not its main-thread formatter cache).
        let locale = BearyLocalizedDate.locale
        let monthDay = BearyBeijingDay.localizedFormatter(locale: locale, template: "MMMMd", zhFormat: "M月d日")
        let yearMonthDay = BearyBeijingDay.localizedFormatter(locale: locale, template: "yyyyMMMMd", zhFormat: "yyyy年M月d日")
        let time = BearyBeijingDay.localizedFormatter(locale: locale, template: "jmm", zhFormat: "HH:mm")
        func labels(for entry: Entry, ms: Int) -> (String, String) {
            let date = Date(millisecondsSince1970: ms)
            let calendar = entry.diaryCalendar
            let formatter = calendar.component(.year, from: date) == calendar.component(.year, from: now)
                ? monthDay : yearMonthDay
            formatter.timeZone = entry.diaryTimeZone
            time.timeZone = entry.diaryTimeZone
            return (formatter.string(from: date), time.string(from: date))
        }
        let items = sorted.prefix(BearyWatchShared.maxItems).map { item in
            let label = labels(for: item.entry, ms: item.ms)
            return BearyWatchItem(id: item.entry.id ?? UUID().uuidString,
                dayLabel: label.0, timeLabel: label.1, summary: Self.summary(of: item.entry))
        }
        // Share the phone's anniversary rules (including leap-day fallback),
        // and keep Watch's existing stricter visible-only input.
        let history = BearyProfilePersonalLogic.thisDayInHistory(entries: visible, today: now,
            calendar: viewerCalendar)?.entries.first
        let historyLabel = history.flatMap { entry in
            entry.createdAt.map { labels(for: entry, ms: $0).0 }
        }
        return BearyWatchSnapshot(
            version: BearyWatchShared.snapshotVersion, updatedAtMs: nowMs,
            redacted: false, appLockPrivacy: privacy,
            wroteToday: sorted.contains { item in
                guard let day = BearyBeijingDay.dayKey(ofMs: item.ms, tzName: item.entry.tzName) else { return false }
                return day == todayKey
            },
            weekCount: entries.filter { entry in
                guard entry.isCountable, let ms = entry.createdAt,
                      let key = BearyBeijingDay.dayKey(ofMs: ms, tzName: entry.tzName) else { return false }
                return weekKeys.contains(key)
            }.count,
            items: Array(items),
            historySummary: history.map { Self.summary(of: $0) },
            historyDayLabel: historyLabel,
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
