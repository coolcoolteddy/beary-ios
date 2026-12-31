import CryptoKit
import Foundation
import UIKit
import WidgetKit

/// 小组件快照写盘（只在 App target 编；小组件只读快照，不写）。
///
/// 刷新点（都是已有的状态变迁，不另起轮询）：
/// - 回前台（SceneDelegate.sceneDidBecomeActive）；
/// - /me 回包（SceneDelegate.onUserChanged 内调，含登录／切号／Plus 变化）；
/// - Plus 权益翻转广播（bearyPlusStatusChanged，RevenueCat 购买／恢复／过期）；
/// - 同步完成（本文件 startObserving 注册 bearySyncStateDidChange，.synced 才重算）；
/// - 本地活盘变迁广播 bearyLocalEntriesDidChange（bumpRevision 收口：
///   发布／编辑／删除／改暗格／上锁／批量／导入，同步关也刷，去抖合并）；
/// - 摘录开关变化（设置 → 隐私，立即重写并 reload）。
/// 日记与图片在后台构建。主线程串行处理授权变化与最终发布。
/// 内容口径与 App 内一致：今天按查看设备时区，条目年月日按各篇自身时区
/// （那年今日同款，见 BearyProfilePersonalLogic.thisDayHistoryByYear）。
/// 内容排除上锁与暗格。统计沿用 isCountable，计入上锁、排除暗格。
enum BearyWidgetSnapshotWriter {
    private static let queue = DispatchQueue(label: "com.beary.widget-snapshot", qos: .utility)
    private static var observing = false
    private static var syncObserver: NSObjectProtocol?
    private static var localEntriesObserver: NSObjectProtocol?
    private static var pendingRefresh: (id: UUID, work: DispatchWorkItem)?
    private static let pendingLock = NSLock()
    private static var identityObservers: [NSObjectProtocol] = []
    private static let publication = BearyWidgetPublication(storage: { .live }) {
        WidgetCenter.shared.reloadAllTimelines()
        queue.async { BearyWidgetShared.live.sweepOrphans() }
    }
    private static var attemptAccess: BearyWidgetPublication.Access?
    /// 缩略图异步拉取已尝试集（entryId＋图片 key）：失败不重试，防 refresh 自激循环；
    /// 切号时清空。只在 queue 上读写。
    private static var thumbnailAttempts: Set<String> = []

    static func startObserving() {
        guard !observing else { return }
        observing = true
        identityObservers.append(NotificationCenter.default.addObserver(
            forName: BearyBeijingDay.weekStartChanged, object: nil, queue: .main) { _ in refresh() })
        syncObserver = NotificationCenter.default.addObserver(
            forName: .bearySyncStateDidChange, object: nil, queue: nil) { _ in
            // 同步完成（新数据落盘）才重算；同步中／失败不碰快照（旧快照仍可看）。
            if BearyEntrySync.shared.currentSyncState == .synced {
                refresh()
            }
        }
        localEntriesObserver = NotificationCenter.default.addObserver(
            forName: .bearyLocalEntriesDidChange, object: nil, queue: nil) { _ in
            // 本地发布／删除／上锁／进暗格：同步关或状态未变也重算，
            // 不只靠容器回调逐个记得调 refresh（漏一处小组件就留旧图）。
            refresh()
        }
        // The epoch notification only prompts a local identity check.
        // Cloud expiry alone is not a local logout.
        // Local notification posted by BearyAPICore.bumpAuthEpoch on main.
        let epochChange = Notification.Name("bearyAuthEpochDidChange")
        let clearBegan = BearyLocalClearDurableState.didBeginNotification
        for name in [epochChange, .bearyUserDidChange, clearBegan, .bearyLocalDataDidClear, .bearyPlusStatusChanged] {
            let observer = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { note in
                if note.name == clearBegan || note.name == .bearyLocalDataDidClear {
                    withdrawForClear()
                    // Completion is also broadcast on failure. Only a successful
                    // clear can start a fresh projection in the new generation.
                    if note.name == clearBegan || BearyLocalClearDurableState.hasUnresolved { return }
                }
                performRefresh(privacyChangeOnly: true)
            }
            identityObservers.append(observer)
        }
        if BearyLocalClearDurableState.hasUnresolved { withdrawForClear() }
    }

    static func purgeForDeletedAccount(accountId: Int) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { purgeForDeletedAccount(accountId: accountId) }
            return
        }
        publication.purge(accountId: accountId)
    }

    /// Revoke or install the real grace deadline synchronously, even when a
    /// background build is still scanning the journal. Only rebuild if visible.
    static func applyAppLockStateImmediately() {
        performRefresh(privacyChangeOnly: true)
    }

    private static func withdrawForClear() {
        publication.clear()
        pendingLock.lock()
        pendingRefresh?.work.cancel()
        pendingRefresh = nil
        pendingLock.unlock()
        queue.async { thumbnailAttempts = []; attemptAccess = nil }
    }

    // Both begin (including a synchronous grace rewrite) and commit must
    // claim the original ticket. Never keep admission over the journal scan.
    private static func withCurrentAccess(_ proof: BearyLocalClearDurableState.LocalMutationTicket,
                                          _ body: (BearyWidgetPublication.Access?, Bool) -> Void) {
        dispatchPrecondition(condition: .onQueue(.main))
        _ = BearyLocalClearDurableState.withLocalMutation(proof) {
            guard !BearyLocalClearDurableState.hasUnresolved else { return }
            let manager = BearyAppLockManager.shared
            let deadline = manager.widgetRedactAfterMs
            let now = Date()
            let locked = manager.isLocked || BearyWidgetSnapshot.expired(deadline, at: now)
            body(currentAccess(locked: locked, deadline: deadline, now: now), locked)
        }
    }

    private static func currentAccess(locked: Bool, deadline: Int?, now: Date) -> BearyWidgetPublication.Access? {
        guard !locked else { return nil }
        let session = SessionManager.shared
        let user = session.currentUser
        let accountId: Int
        if let id = user?.id {
            guard id > 0, session.currentSessionToken() == nil || session.handoffLocalOwner() == id else { return nil }
            accountId = id
        } else {
            guard session.isConfirmedLocalGuest else { return nil }
            accountId = SessionManager.localAccountId
        }
        return BearyWidgetPublication.Access(accountId: accountId, session: session.currentSessionGeneration,
            isPlus: BearyPlusGate.canUsePlusFeature(user: user), showExcerpts: BearyWidgetExcerpts.isEnabled,
            locked: locked, redactAfterMs: deadline, now: now)
    }

    /// 合并刷新：全量写盘逐日广播时只在尾巴重算一次（0.4s 去抖），
    /// 不逐次 loadAllEntries＋reloadAllTimelines。
    static func refresh() {
        pendingLock.lock()
        pendingRefresh?.work.cancel()
        let id = UUID()
        let work = DispatchWorkItem {
            pendingLock.lock()
            let current = pendingRefresh?.id == id
            if current { pendingRefresh = nil }
            pendingLock.unlock()
            if current { performRefresh() }
        }
        pendingRefresh = (id, work)
        pendingLock.unlock()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    /// R2 G-20：退后台前把去抖窗口里待刷的一笔立即跑掉——删除/进
    /// 暗格后马上回桌面或杀 App，去抖计时器被挂起会让小组件残留
    /// 已删条目的标题/摘录/缩略图到下轮刷新。无待刷时零成本返回。
    static func flushPendingRefresh() {
        pendingLock.lock()
        let pending = pendingRefresh
        pendingRefresh = nil
        pendingLock.unlock()
        guard let pending else { return }
        pending.work.cancel()
        performRefresh()
    }

    private static func performRefresh(privacyChangeOnly: Bool = false) {
        guard let proof = BearyLocalClearDurableState.captureLocalMutation(),
              !BearyLocalClearDurableState.hasUnresolved else {
            withdrawForClear()
            return
        }
        var issued: BearyWidgetPublication.Ticket?
        withCurrentAccess(proof) { access, locked in
            issued = publication.begin(access, confirmedLocked: locked, privacyChangeOnly: privacyChangeOnly)
        }
        guard let ticket = issued else {
            queue.async { thumbnailAttempts = []; attemptAccess = nil }
            return
        }
        queue.async {
            guard BearyLocalClearDurableState.acceptsLocalMutation(proof) else { return }
            if attemptAccess != ticket.access {
                thumbnailAttempts = []
                attemptAccess = ticket.access
            }
            guard let built = buildSnapshot(ticket) else { return }
            DispatchQueue.main.async {
                withCurrentAccess(proof) { access, locked in
                    publication.commit(built.snapshot, thumbnails: built.thumbnails,
                                       ticket: ticket, current: access, confirmedLocked: locked)
                }
            }
        }
    }

    // MARK: - 构建

    private struct Built {
        var snapshot: BearyWidgetSnapshot
        var thumbnails: [String: Data]
    }

    private static func buildSnapshot(_ ticket: BearyWidgetPublication.Ticket) -> Built? {
        let accountId = ticket.access.accountId
        let previous = ticket.previous
        let now = Date()
        let calendar = BearyBeijingDay.deviceCalendar
        let parts = calendar.dateComponents([.year, .month, .day], from: now)
        guard let year = parts.year, let month = parts.month, let day = parts.day,
              let todayNumber = BearyBeijingDay.dayNumber(year: year, month: month, day: day) else { return nil }
        let dayKey = BearyBeijingDay.dayKey(year: year, month: month, day: day)
        let isPlus = ticket.access.isPlus
        let showExcerpts = ticket.access.showExcerpts

        // 游客本地免登：游客读本地 -1 桶，与登录同口径，不写未登录空快照催登录。
        // 未全量同步（loadAllEntries 为 nil）时扫日文件直读（通知 rebuild 同款读法），
        // 统计不因同步未完成而归零。
        let corpus = BearyEntrySyncStore.loadAllEntries(accountId: accountId)
            ?? loadLocalBucketEntries(accountId: accountId)
        // 内容篇：暗格／上锁／示例排除，回访、那年今日走这一份；
        // 统计篇含上锁（2026-12-19 Li 定），热力／篇数／连续走 countable。
        let visible = corpus.filter { $0.isContentExposable }
        let countable = corpus.filter { $0.isCountable }
        // 统计锚点按最新 countable 篇时区（与个人页 reviewCalendar
        // 同口径，R3-05-01）；内容面（那年今日/回访 dayKey）仍设备日。
        let statsCalendar = countable.max { ($0.createdAt ?? 0) < ($1.createdAt ?? 0) }?.diaryCalendar ?? calendar
        let statsParts = statsCalendar.dateComponents([.year, .month, .day], from: now)
        let statsYear = statsParts.year ?? year
        let statsMonth = statsParts.month ?? month
        let statsDay = statsParts.day ?? day
        let statsTodayNumber = BearyBeijingDay.dayNumber(year: statsYear, month: statsMonth, day: statsDay) ?? todayNumber

        // 按日计数（年月日按各篇自身时区，与设备今天的年月日比对）。
        var dayCounts: [Int: Int] = [:]
        var monthCount = 0
        var yearCount = 0
        var weekCount = 0
        // 本周计数按 locale 周首日（美区周日、欧区/大陆周一），不写死周一。
        let weekStartNumber: Int? = BearyBeijingDay.weekStartOf(year: statsYear, month: statsMonth, day: statsDay)
            .flatMap { BearyBeijingDay.dayNumber(year: $0.year, month: $0.month, day: $0.day) }
        for entry in countable {
            guard let createdAt = entry.createdAt else { continue }
            let date = Date(millisecondsSince1970: createdAt)
            let entryParts = entry.diaryCalendar.dateComponents([.year, .month, .day], from: date)
            guard let entryYear = entryParts.year, let entryMonth = entryParts.month,
                  let entryDay = entryParts.day,
                  let number = BearyBeijingDay.dayNumber(year: entryYear, month: entryMonth, day: entryDay)
            else { continue }
            dayCounts[number, default: 0] += 1
            if entryYear == statsYear {
                yearCount += 1
                if entryMonth == statsMonth { monthCount += 1 }
            }
            if let weekStartNumber = weekStartNumber, number >= weekStartNumber, number <= weekStartNumber + 6 {
                weekCount += 1
            }
        }

        func levelString(days: Int) -> String {
            var chars: [Character] = []
            chars.reserveCapacity(days)
            for offset in stride(from: days - 1, through: 0, by: -1) {
                let count = dayCounts[statsTodayNumber - offset] ?? 0
                chars.append(Character(String(min(count, 3))))
            }
            return String(chars)
        }

        // 当前连续：今天写了从今天往回数，今天没写但昨天写了从昨天往回数，都没写为 0
        // （与 BearyProfilePersonalLogic.currentStreak 同口径，这里走日序号集合）。
        var streak = 0
        var cursor: Int?
        if (dayCounts[statsTodayNumber] ?? 0) > 0 {
            cursor = statsTodayNumber
        } else if (dayCounts[statsTodayNumber - 1] ?? 0) > 0 {
            cursor = statsTodayNumber - 1
        }
        while let current = cursor, (dayCounts[current] ?? 0) > 0 {
            streak += 1
            cursor = current - 1
        }
        // 最长连续：日序号集合里最长的一段连续日（断链时次要展示）。
        var longestStreak = 0
        var run = 0
        var previousDay: Int?
        for day in dayCounts.keys.sorted() {
            run = (previousDay == day - 1) ? run + 1 : 1
            longestStreak = max(longestStreak, run)
            previousDay = day
        }

        var thumbnails: [String: Data] = [:]

        // 记忆回访与那年今日只在 Plus 写；非 Plus 整段剥离（骨架态不露真实卡片）。
        var memory: BearyWidgetMemoryEntry?
        var history: BearyWidgetHistoryEntry?
        if isPlus {
            if let entry = memoryEntry(visible: visible, todayNumber: todayNumber,
                                       dayKey: dayKey, accountId: accountId, previous: previous) {
                let thumb = showExcerpts ? thumbnail(for: entry, ticket: ticket, pending: &thumbnails) : nil
                memory = memoryRow(for: entry, showExcerpts: showExcerpts, thumbnailFileName: thumb)
            }
            if let recent = BearyProfilePersonalLogic.thisDayInHistory(entries: visible, today: now, calendar: calendar),
               let first = recent.entries.first {
                let thumb = showExcerpts ? thumbnail(for: first, ticket: ticket, pending: &thumbnails) : nil
                history = historyRow(for: first, year: recent.year, showExcerpts: showExcerpts, thumbnailFileName: thumb)
            }
        }

        let snapshot = BearyWidgetSnapshot(
            version: BearyWidgetShared.snapshotVersion,
            updatedAtMs: Int(now.timeIntervalSince1970 * 1000),
            dayKey: dayKey,
            accountId: accountId,
            isPlus: isPlus,
            showExcerpts: showExcerpts,
            heatmap: levelString(days: 35),
            rhythm: isPlus ? levelString(days: 28) : "",
            monthCount: isPlus ? monthCount : 0,
            currentStreak: streak,
            longestStreak: longestStreak,
            yearCount: isPlus ? yearCount : 0,
            weekCount: weekCount,
            wroteToday: (dayCounts[statsTodayNumber] ?? 0) > 0,
            memory: memory,
            history: history,
            appLockRedactAfterMs: ticket.access.redactAfterMs)
        return Built(snapshot: snapshot, thumbnails: thumbnails)
    }

    // MARK: - 记忆回访选篇（确定性）

    /// 当日冻结：同账号同 dayKey 的旧快照已选篇且该篇仍可见时沿用，
    /// 当天新写／编辑不换篇（被删／改暗格／上锁才重选）。
    /// 重选走 dayKey＋账号种子加权：权重 sqrt(min(年龄天数, 1095))，
    /// 近 30 天排除、全近时放宽（与回顾页 memoryEntry 同权重口径，
    /// 只是把随机 roll 换成种子哈希，同日同池结果恒定）。
    private static func memoryEntry(visible: [Entry], todayNumber: Int, dayKey: String,
                                    accountId: Int, previous: BearyWidgetSnapshot?) -> Entry? {
        let pool = visible.filter { entry in
            guard let id = entry.id, !id.isEmpty, entry.createdAt != nil else { return false }
            return true
        }
        guard !pool.isEmpty else { return nil }
        if let previous = previous, previous.dayKey == dayKey, previous.accountId == accountId,
           let previousId = previous.memory?.entryId,
           let frozen = pool.first(where: { $0.id == previousId }) {
            return frozen
        }
        func ageDays(_ entry: Entry) -> Int {
            guard let createdAt = entry.createdAt else { return 0 }
            let date = Date(millisecondsSince1970: createdAt)
            let parts = entry.diaryCalendar.dateComponents([.year, .month, .day], from: date)
            guard let y = parts.year, let m = parts.month, let d = parts.day,
                  let number = BearyBeijingDay.dayNumber(year: y, month: m, day: d) else { return 0 }
            return max(todayNumber - number, 0)
        }
        let old = pool.filter { ageDays($0) >= 30 }
        // 候选按 id 排序定序，池子读盘顺序变化不影响同日结果。
        let candidates = (old.isEmpty ? pool : old).sorted { ($0.id ?? "") < ($1.id ?? "") }
        let weights = candidates.map { sqrt(Double(max(min(ageDays($0), 1095), 1))) }
        let totalWeight = weights.reduce(0, +)
        guard totalWeight > 0 else { return candidates.first }
        var roll = seedFraction(dayKey: dayKey, accountId: accountId) * totalWeight
        for (entry, weight) in zip(candidates, weights) {
            roll -= weight
            if roll < 0 { return entry }
        }
        return candidates.last
    }

    /// FNV-1a 64 位种子哈希 → [0, 1) 分数（确定性，不用系统随机）。
    private static func seedFraction(dayKey: String, accountId: Int) -> Double {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in "\(dayKey)|\(accountId)".utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return Double(hash % 1_000_000) / 1_000_000
    }

    // MARK: - 行构建（摘录开关剥离）

    private static func entryDayKey(_ entry: Entry) -> String {
        guard let createdAt = entry.createdAt else { return "" }
        let date = Date(millisecondsSince1970: createdAt)
        let parts = entry.diaryCalendar.dateComponents([.year, .month, .day], from: date)
        guard let y = parts.year, let m = parts.month, let d = parts.day else { return "" }
        return BearyBeijingDay.dayKey(year: y, month: m, day: d)
    }

    private static func memoryRow(for entry: Entry, showExcerpts: Bool, thumbnailFileName: String?) -> BearyWidgetMemoryEntry {
        guard showExcerpts else {
            // 摘录关：只写日期，标题／摘录／缩略图／篇 id 一律不写。
            return BearyWidgetMemoryEntry(dayKey: entryDayKey(entry), entryId: nil, title: nil,
                                          excerpt: nil, hasImages: false, thumbnailFileName: nil)
        }
        let title = plainExcerpt(entry.title ?? "")
        return BearyWidgetMemoryEntry(
            dayKey: entryDayKey(entry),
            entryId: entry.id,
            title: title.isEmpty ? nil : title,
            excerpt: plainExcerpt(entry.content ?? ""),
            hasImages: !(entry.images ?? []).isEmpty,
            thumbnailFileName: thumbnailFileName)
    }

    private static func historyRow(for entry: Entry, year: Int, showExcerpts: Bool, thumbnailFileName: String?) -> BearyWidgetHistoryEntry {
        guard showExcerpts else {
            return BearyWidgetHistoryEntry(year: year, dayKey: entryDayKey(entry), entryId: nil,
                                           title: nil, excerpt: nil, hasImages: false, thumbnailFileName: nil)
        }
        let title = plainExcerpt(entry.title ?? "")
        return BearyWidgetHistoryEntry(
            year: year,
            dayKey: entryDayKey(entry),
            entryId: entry.id,
            title: title.isEmpty ? nil : title,
            excerpt: plainExcerpt(entry.content ?? ""),
            hasImages: !(entry.images ?? []).isEmpty,
            thumbnailFileName: thumbnailFileName)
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

    // MARK: - 缩略图（独立文件，不塞 Base64）

    /// Stage at most two JPEGs in memory. A late build cannot write to the
    /// shared container. Reuse only an image named by this owner's valid receipt.
    private static func thumbnail(for entry: Entry, ticket: BearyWidgetPublication.Ticket,
                                  pending: inout [String: Data]) -> String? {
        guard let entryId = entry.id, !entryId.isEmpty,
              let imageKey = (entry.images ?? []).first, !imageKey.isEmpty,
              let url = BearyImageURLs.imageURL(key: imageKey, thumb: true) else { return nil }
        let key = "\(ticket.access.accountId):\(entryId.utf8.count):\(entryId)\(imageKey)"
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        let fileName = BearyWidgetShared.thumbnailPrefix + digest + ".jpg"
        guard let fileURL = BearyWidgetShared.live.thumbnailURL(fileName: fileName) else { return nil }
        let previous = ticket.previous
        let reusable = previous?.memory?.thumbnailFileName == fileName || previous?.history?.thumbnailFileName == fileName
        if let image = BearyImageLoader.shared.cachedImageIncludingDisk(url: url, downsampleToWidth: 216),
           let data = jpegDataFitting(image, maxPixel: 216) {
            if !reusable || FileManager.default.contents(atPath: fileURL.path) != data { pending[fileName] = data }
            return fileName
        }
        if reusable && FileManager.default.fileExists(atPath: fileURL.path) { return fileName }
        if thumbnailAttempts.insert(fileName).inserted {
            let id = ticket.id
            BearyImageLoader.shared.load(url: url, downsampleToWidth: 216) { image in
                guard image != nil else { return }
                DispatchQueue.main.async {
                    if publication.acceptsCallback(id) { refresh() }
                }
            }
        }
        return nil
    }

    /// 等比缩到 maxPixel×maxPixel 内并重编码 JPEG：重编码即去 EXIF，
    /// 尺寸按像素算（scale 1），不带原图元数据进 App Group。
    private static func jpegDataFitting(_ image: UIImage, maxPixel: CGFloat) -> Data? {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = min(maxPixel / (size.width * image.scale), maxPixel / (size.height * image.scale), 1)
        let target = CGSize(width: max((size.width * image.scale * scale).rounded(), 1),
                            height: max((size.height * image.scale * scale).rounded(), 1))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let rendered = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        return rendered.jpegData(compressionQuality: 0.8)
    }

    /// 游客桶／未同步时日文件直读（与通知重算同款）：枚举活盘与备份盘的
    /// 日文件、逐日 loadDay，读不到的日子跳过。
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
