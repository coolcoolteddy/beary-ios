import CoreSpotlight
import Foundation
import UniformTypeIdentifiers

/// 系统搜索（Spotlight）索引（2026-12-20 专家分诊 D11，Li 定）：
/// opt-in、默认关；只进标题与日期，正文/图片/标签/地点一律不进；
/// 暗格（archived）、上锁（faceLocked）、仅本机（deviceOnly /
/// localOrigin）永不进（谓词 `Entry.isSpotlightIndexable`，单测覆盖）；
/// 关掉开关即删全部索引。
///
/// 同步删除口径：不逐个挂删除/上锁/进暗格的调用点——每次重建都按
/// 当前本地归档快照整域替换（先删域、再写合格篇），篇被删、进暗格、
/// 上锁、改仅本机后，下一次重建即不在索引里。触发三处：开关打开、
/// 回前台、本地活盘变迁广播（`.bearyLocalEntriesDidChange`，由
/// `BearyEntrySyncStore.bumpRevision` 收口发出，删除/上锁/进暗格/编辑/
/// 同步合并都经它；广播后防抖合并，同步批量写盘不逐次全量重建）。修订号未变不重建。
/// 归档读不出（无可读日）时整域删除并清修订号记录：宁可暂时搜不到，
/// 不留幽灵标题，下次触发重试重建。
enum BearySpotlightIndex {
    private static let domainIdentifier = "com.teddyhn.beary.diary"
    private static let indexedRevisionKey = "beary_spotlight_indexed_revision"
    private static let queue = DispatchQueue(label: "beary.spotlightIndex", qos: .utility)
    private static let stateLock = NSLock()
    private static var installed = false
    private static var pendingRefresh: DispatchWorkItem?

    /// 注册归档变化观察（幂等，SceneDelegate 回前台时调）。
    static func install() {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !installed else { return }
        installed = true
        NotificationCenter.default.addObserver(
            forName: .bearyLocalEntriesDidChange,
            object: nil, queue: nil
        ) { _ in
            scheduleRefresh()
        }
    }

    /// 开关切换（隐私页）：开即全量重建，关即删全部索引。
    static func setEnabled(_ enabled: Bool) {
        BearySpotlightIndexing.setEnabled(enabled)
        cancelPendingRefresh()
        if enabled {
            refresh(force: true)
        } else {
            queue.async { deleteAllLocked() }
        }
    }

    /// 回前台/归档变化时调：关着且无存量索引时零动作；
    /// 开着且修订号未变时不读盘、不重建。
    static func refreshIfNeeded() {
        guard BearySpotlightIndexing.isEnabled else {
            // 开关关着但留有上次索引记录（偏好被清等）：补删一次。
            if UserDefaults.standard.string(forKey: indexedRevisionKey) != nil {
                queue.async { deleteAllLocked() }
            }
            return
        }
        refresh(force: false)
    }

    /// Spotlight 点按落点：userActivity 带 searchable item id，
    /// 转既有 beary://d/<id> 深链链路（App 锁/待办深链口径不变）。
    static func deepLinkURL(from activity: NSUserActivity) -> URL? {
        guard activity.activityType == CSSearchableItemActionType,
              let id = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
              !id.isEmpty, !id.contains("/") else { return nil }
        var components = URLComponents()
        components.scheme = "beary"
        components.host = "d"
        components.path = "/" + id
        return components.url
    }

    // MARK: - 内部

    private static func scheduleRefresh() {
        guard BearySpotlightIndexing.isEnabled else { return }
        stateLock.lock()
        pendingRefresh?.cancel()
        let work = DispatchWorkItem { refreshIfNeeded() }
        pendingRefresh = work
        stateLock.unlock()
        // 防抖：同步/批量操作连续 bump 只重建一次；0.8 秒内
        // 退到桌面搜刚上锁的篇，标题可能还在，下一次触发即删。
        queue.asyncAfter(deadline: .now() + 0.8, execute: work)
    }

    private static func cancelPendingRefresh() {
        stateLock.lock()
        pendingRefresh?.cancel()
        pendingRefresh = nil
        stateLock.unlock()
    }

    private static func refresh(force: Bool) {
        queue.async {
            guard BearySpotlightIndexing.isEnabled else { return }
            let accountId = SessionManager.shared.currentUser?.id
                ?? SessionManager.localAccountId
            let revision = BearyEntrySyncStore.archiveRevision(accountId: accountId)
            let revisionTag = "\(accountId):\(revision)"
            if !force,
               UserDefaults.standard.string(forKey: indexedRevisionKey) == revisionTag {
                return
            }
            // 只读可读日快照（坏日排除、标记不作硬门，与本人搜索索引
            // 同口径）；无可读日整域删除防幽灵，清记录待下次重试。
            guard let entries = BearyEntrySyncStore.loadReadableEntries(
                accountId: accountId, requireCompletionMarker: false) else {
                deleteAllLocked()
                return
            }
            let items = entries.filter(\.isSpotlightIndexable).compactMap(makeItem)
            // 整域替换：先删域再写，删除/上锁/进暗格/仅本机的篇
            // 不在新集合里即同步消失，不靠逐篇 delete 调用。
            // 删除/写入失败都不记修订号：旧标题可能还在域里，
            // 下一次触发（回前台/归档变化）必须重试，不能误判已同步。
            guard deleteDomainAndWait() else { return }
            if !items.isEmpty {
                guard indexAndWait(items) else { return }
            }
            // 重建期间开关被关：setEnabled 的删除排在本队列之后，
            // 这里不记修订号，免得关后又被 refreshIfNeeded 误判存量。
            guard BearySpotlightIndexing.isEnabled else { return }
            UserDefaults.standard.set(revisionTag, forKey: indexedRevisionKey)
        }
    }

    /// 只写标题与日期：标题缺失时以日期为标题；contentDescription
    /// 只放日期串。正文、标签、地点、图片永不进 attribute set。
    private static func makeItem(_ entry: Entry) -> CSSearchableItem? {
        guard let id = entry.id, !id.isEmpty else { return nil }
        let date = entry.createdAt.map {
            Date(timeIntervalSince1970: TimeInterval($0) / 1000)
        }
        let dateText = date.map { dateString($0, timeZone: entry.diaryTimeZone) }
        let title = entry.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let attributes = CSSearchableItemAttributeSet(contentType: .text)
        attributes.title = (title?.isEmpty == false) ? title : dateText
        attributes.contentDescription = dateText
        attributes.contentCreationDate = date
        attributes.keywords = dateText.map { [$0] }
        let item = CSSearchableItem(
            uniqueIdentifier: id,
            domainIdentifier: domainIdentifier,
            attributeSet: attributes)
        item.expirationDate = .distantFuture
        return item
    }

    private static func dateString(_ date: Date, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = .current
        formatter.dateStyle = .long
        formatter.timeStyle = .none
        formatter.timeZone = timeZone
        return formatter.string(from: date)
    }

    /// 删全部索引并清修订号记录。调用方须在本队列上，
    /// 与重建串行，关开关的删除不会被在途重建盖回去。
    private static func deleteAllLocked() {
        // 删除失败保留修订号记录：refreshIfNeeded 在开关关着时
        // 凭它回前台补删，不把「关即删」失效成永久残留。
        if deleteDomainAndWait() {
            UserDefaults.standard.removeObject(forKey: indexedRevisionKey)
        }
    }

    private static func deleteDomainAndWait() -> Bool {
        let semaphore = DispatchSemaphore(value: 0)
        var succeeded = false
        CSSearchableIndex.default().deleteSearchableItems(
            withDomainIdentifiers: [domainIdentifier]
        ) { error in
            succeeded = error == nil
            semaphore.signal()
        }
        return semaphore.wait(timeout: .now() + 30) == .success && succeeded
    }

    private static func indexAndWait(_ items: [CSSearchableItem]) -> Bool {
        let semaphore = DispatchSemaphore(value: 0)
        var succeeded = false
        CSSearchableIndex.default().indexSearchableItems(items) { error in
            succeeded = error == nil
            semaphore.signal()
        }
        return semaphore.wait(timeout: .now() + 30) == .success && succeeded
    }
}
