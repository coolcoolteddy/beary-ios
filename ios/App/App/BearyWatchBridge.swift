import Foundation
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

    func start() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
        if !observing {
            observing = true
            NotificationCenter.default.addObserver(
                forName: .bearySyncStateDidChange, object: nil, queue: nil) { [weak self] _ in
                self?.refresh()
            }
        }
        refresh()
    }

    func refresh() {
        guard WCSession.isSupported() else { return }
        queue.async { [weak self] in
            guard let self else { return }
            let snapshot = self.buildSnapshot()
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? WCSession.default.updateApplicationContext([BearyWatchShared.snapshotKey: data])
        }
    }

    private func buildSnapshot() -> BearyWatchSnapshot {
        let nowMs = Int(Date().timeIntervalSince1970 * 1000)
        if BearyAppLockManager.shared.isLocked {
            return BearyWatchSnapshot(
                version: BearyWatchShared.snapshotVersion, updatedAtMs: nowMs,
                redacted: true, wroteToday: false, weekCount: 0, items: [],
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
            redacted: false,
            wroteToday: sorted.contains { calendar.isDate(date(of: $0), inSameDayAs: today) },
            weekCount: entries.filter { $0.isCountable && date(of: $0) >= weekStart }.count,
            items: Array(items),
            historySummary: history.map { Self.summary(of: $0) },
            historyDayLabel: history.map { dayFormatter.string(from: date(of: $0)) },
            lastAckDraftId: lastAckDraftId, lastDeletedDraftId: lastDeletedDraftId)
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
