import Foundation
import WidgetKit

/// 小组件快照写盘（只在 App target 编；小组件只读快照，不写）。
///
/// 刷新点（都是已有的状态变迁，不另起轮询）：
/// - 回前台（SceneDelegate.sceneDidBecomeActive）；
/// - /me 回包（SceneDelegate.onUserChanged 内调，含登录／切号／Plus 变化）；
/// - 同步完成（本文件 startObserving 注册 bearySyncStateDidChange，.synced 才重算）；
/// - 发布／编辑保存／删除成功（容器回调内调，写完回主屏幕即是新摘要）。
/// 全程后台队列读盘（loadAllEntries 是同步读盘，调用方须在后台队列调）；写盘后
/// 内容变了才调 WidgetCenter.reloadAllTimelines，避免无谓刷新。
/// 内容口径与 App 内一致：今天按查看设备时区，条目月日按各篇自身时区
/// （那年今日同款，见 BearyProfilePersonalLogic.thisDayHistoryByYear）。
enum BearyWidgetSnapshotWriter {
    private static let queue = DispatchQueue(label: "com.beary.widget-snapshot", qos: .utility)
    private static var observing = false
    private static var syncObserver: NSObjectProtocol?
    private static var lastWritten: BearyWidgetSnapshot?

    static func startObserving() {
        guard !observing else { return }
        observing = true
        syncObserver = NotificationCenter.default.addObserver(
            forName: .bearySyncStateDidChange, object: nil, queue: nil) { _ in
            // 同步完成（新数据落盘）才重算；同步中／失败不碰快照（旧快照仍可看）。
            if BearyEntrySync.shared.currentSyncState == .synced {
                refresh()
            }
        }
    }

    static func refresh() {
        queue.async {
            guard let snapshot = buildSnapshot() else { return }
            let previous = lastWritten ?? BearyWidgetShared.readSnapshot()
            if snapshot == previous { return }
            guard BearyWidgetShared.writeSnapshot(snapshot) else { return }
            lastWritten = snapshot
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    private static func buildSnapshot() -> BearyWidgetSnapshot? {
        let now = Date()
        let calendar = BearyBeijingDay.deviceCalendar
        let parts = calendar.dateComponents([.year, .month, .day], from: now)
        guard let year = parts.year, let month = parts.month, let day = parts.day else { return nil }
        let dayKey = BearyBeijingDay.dayKey(year: year, month: month, day: day)
        let updatedAtMs = Int(now.timeIntervalSince1970 * 1000)

        // 游客本地免登：游客读本地 -1 桶出 today/history，与登录同口径，
        // 不再写未登录空快照催登录。游客桶无完整性标记、loadAllEntries
        // 恒 nil，扫日文件直读（通知 rebuild 同款读法）。
        let user = SessionManager.shared.currentUser
        let accountId = user?.id ?? SessionManager.localAccountId
        let isGuest = user == nil

        // 今天那篇：全量语料按各篇自身时区算日，与设备今天同年月日即算今天
        // （与那年今日同口径）；未全量同步过时回落到今天的日文件直读。
        let corpus = isGuest ? loadLocalBucketEntries(accountId: accountId)
            : BearyEntrySyncStore.loadAllEntries(accountId: accountId)
        let todayEntries: [Entry]
        if let corpus = corpus {
            // 上锁／暗格篇不进小组件（2026-12-11 日记上锁、2026-12-09
            // 暗格）：今天那篇锁了或进了暗格就不出摘要（主屏／锁屏可见）。
            todayEntries = corpus
                .filter { isEntryOnDay($0, year: year, month: month, day: day) && !$0.isFaceLocked && !$0.isArchived }
                .sorted { ($0.createdAt ?? 0) > ($1.createdAt ?? 0) }
        } else {
            // 未全量同步的回落路同口径过滤——此前直读日文件不过滤，
            // 上锁／暗格的今天篇摘要会直接上小组件。
            todayEntries = (BearyEntrySyncStore.loadDay(accountId: accountId, dayKey: dayKey) ?? [])
                .filter { !$0.isFaceLocked && !$0.isArchived }
                .sorted { ($0.createdAt ?? 0) > ($1.createdAt ?? 0) }
        }
        let today = todayEntries.first.flatMap { entryRow(for: $0) }

        // 那年今日：同月同日往年最近一年首篇（profile 那年今日同款逻辑）。
        // 上锁／暗格篇不进小组件：先双过滤再算那年今日
        // （thisDayInHistory 内部不做隐私过滤，调用方须先滤）。
        var history: BearyWidgetHistoryEntry?
        if let corpus = corpus,
           let recent = BearyProfilePersonalLogic.thisDayInHistory(entries: corpus.filter { !$0.isFaceLocked && !$0.isArchived }, today: now, calendar: calendar),
           let first = recent.entries.first {
            let row = entryRow(for: first)
            history = BearyWidgetHistoryEntry(year: recent.year, entryId: first.id ?? "", excerpt: row?.excerpt ?? "", hasImages: row?.hasImages ?? false)
        }

        return BearyWidgetSnapshot(
            version: BearyWidgetShared.snapshotVersion,
            updatedAtMs: updatedAtMs,
            dayKey: dayKey,
            isLoggedIn: true,
            isPlus: BearyPlusGate.canUsePlusFeature(user: user),
            today: today,
            history: history)
    }

    /// 该篇在设备今天内：年月日按各篇自身时区算，与设备今天的年月日比对。
    private static func isEntryOnDay(_ entry: Entry, year: Int, month: Int, day: Int) -> Bool {
        guard let createdAt = entry.createdAt else { return false }
        let date = Date(timeIntervalSince1970: TimeInterval(createdAt) / 1000)
        let parts = entry.diaryCalendar.dateComponents([.year, .month, .day], from: date)
        return parts.year == year && parts.month == month && parts.day == day
    }

    /// 日记行：正文开头纯文本；只有图片时 excerpt 为空串（小组件按 hasImages
    /// 显示“只有图片”）；正文与标题都空且无图时返回 nil（不算一篇）。
    private static func entryRow(for entry: Entry) -> BearyWidgetEntry? {
        guard let id = entry.id, !id.isEmpty else { return nil }
        let hasImages = !(entry.images ?? []).isEmpty
        let text = plainExcerpt(entry.content ?? entry.title ?? "")
        if text.isEmpty && !hasImages { return nil }
        return BearyWidgetEntry(id: id, excerpt: text, hasImages: hasImages)
    }

    /// 剥 [mood:]/[gif:] 记号、空白折叠、截断（小组件只显开头，不存全文）。
    private static func plainExcerpt(_ raw: String) -> String {
        let stripped = raw.replacingOccurrences(
            of: "\\[mood:[a-z_]+\\]|\\[gif:[a-z0-9]+\\]",
            with: "", options: .regularExpression)
        let collapsed = stripped
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return String(collapsed.prefix(400))
    }

    /// 游客桶日文件直读（无完整性标记时的兜底，与通知重算同款）：
    /// 枚举活盘与备份盘的日文件、逐日 loadDay，读不到的日子跳过。
    private static func loadLocalBucketEntries(accountId: Int) -> [Entry] {
        var dayKeys = Set<String>()
        for dir in [BearyEntrySyncStore.accountDir(accountId: accountId),
                    BearyEntrySyncStore.backupDir(accountId: accountId)] {
            guard let dir = dir else { continue }
            let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
            for name in names where name.hasSuffix(".json") {
                let dayKey = String(name.dropLast(".json".count))
                let parts = dayKey.split(separator: "-")
                guard parts.count == 3,
                      parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
                      parts.allSatisfy({ $0.allSatisfy(\.isNumber) }) else { continue }
                dayKeys.insert(dayKey)
            }
        }
        return dayKeys.flatMap { BearyEntrySyncStore.loadDay(accountId: accountId, dayKey: $0) ?? [] }
    }
}
