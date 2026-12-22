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
/// 全程后台队列读盘（loadAllEntries 是同步读盘，调用方须在后台队列调）；写盘后
/// 内容变了才调 WidgetCenter.reloadAllTimelines，避免无谓刷新。
/// 内容口径与 App 内一致：今天按查看设备时区，条目年月日按各篇自身时区
/// （那年今日同款，见 BearyProfilePersonalLogic.thisDayHistoryByYear）。
/// 统计与热力只计可见篇：暗格（isArchived）与上锁（isFaceLocked）源头排除，
/// 全不计、不进回访池、不出缩略图。
enum BearyWidgetSnapshotWriter {
    private static let queue = DispatchQueue(label: "com.beary.widget-snapshot", qos: .utility)
    private static var observing = false
    private static var syncObserver: NSObjectProtocol?
    private static var plusObserver: NSObjectProtocol?
    private static var localEntriesObserver: NSObjectProtocol?
    private static var pendingRefresh: DispatchWorkItem?
    private static let pendingLock = NSLock()
    private static var lastWritten: BearyWidgetSnapshot?
    /// 缩略图异步拉取已尝试集（entryId＋图片 key）：失败不重试，防 refresh 自激循环；
    /// 切号时清空。只在 queue 上读写。
    private static var thumbnailAttempts: Set<String> = []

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
        plusObserver = NotificationCenter.default.addObserver(
            forName: .bearyPlusStatusChanged, object: nil, queue: nil) { _ in
            // Plus 开通／到期即重写：开通补付费字段，到期剥离并清缩略图。
            refresh()
        }
        localEntriesObserver = NotificationCenter.default.addObserver(
            forName: .bearyLocalEntriesDidChange, object: nil, queue: nil) { _ in
            // 本地发布／删除／上锁／进暗格：同步关或状态未变也重算，
            // 不只靠容器回调逐个记得调 refresh（漏一处小组件就留旧图）。
            refresh()
        }
    }

    /// 注销清小组件快照（本地化批4支14）：快照归属注销账号才擦
    /// （含缩略图）并刷新时间线；已是游客／其他账号快照不动。
    /// 与 refresh 同队列串行：注销后 refresh 写游客态在前则本清
    /// 看到游客快照跳过，在后则先擦旧再写新，两种序都不残留。
    static func purgeForDeletedAccount(accountId: Int) {
        queue.async {
            let snapshot = lastWritten ?? BearyWidgetShared.readSnapshot()
            // 快照读不出（损坏/解码失败）时磁盘残留也擦：读不出的快照
            // 本就不可用，留着只会在删号后残留标题摘要与缩略图。
            if let snapshot = snapshot, snapshot.accountId != accountId { return }
            BearyWidgetShared.wipeSnapshotAndThumbnails()
            lastWritten = nil
            thumbnailAttempts = []
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    /// 隐私 b 同步遮蔽补丁（主线程调用，锁屏挂上／进后台／关锁时）：
    /// 不等后台队列重算——进后台后进程随时被挂起，异步重算可能写不
    /// 落盘，桌面就会残留解锁前内容。直接改现有快照文件：写遮蔽
    /// 时刻，锁屏已挂上时同时剥离内容并清缩略图，再 reload 时间线
    /// 换掉系统缓存的旧渲染。无快照时无事可做（首次写盘自带口径）。
    /// 解锁恢复内容走 refresh 全量重算，不在此处拼凑。
    static func applyAppLockStateImmediately() {
        guard var snapshot = BearyWidgetShared.readSnapshot() else { return }
        let redactAfterMs = BearyAppLockManager.shared.widgetRedactAfterMs
        // 已剥离的锁定快照（遮蔽时刻为过去）转未遮蔽时不直写回：
        // 内容已被剥掉，写回只会让小组件短暂显残缺快照；等 refresh
        // 全量重算恢复（解锁／关锁路径都已调 refresh）。
        if snapshot.appLockRedactAfterMs == 0, redactAfterMs == nil,
           !BearyAppLockManager.shared.isLocked {
            refresh()
            return
        }
        if BearyAppLockManager.shared.isLocked {
            snapshot = snapshot.redactedForAppLock()
            BearyWidgetShared.pruneThumbnails(keeping: [])
        }
        snapshot.appLockRedactAfterMs = redactAfterMs
        guard BearyWidgetShared.writeSnapshot(snapshot) else { return }
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// 合并刷新：全量写盘逐日广播时只在尾巴重算一次（0.4s 去抖），
    /// 不逐次 loadAllEntries＋reloadAllTimelines。
    static func refresh() {
        pendingLock.lock()
        pendingRefresh?.cancel()
        let work = DispatchWorkItem { performRefresh() }
        pendingRefresh = work
        pendingLock.unlock()
        queue.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    /// R2 G-20：退后台前把去抖窗口里待刷的一笔立即跑掉——删除/进
    /// 暗格后马上回桌面或杀 App，去抖计时器被挂起会让小组件残留
    /// 已删条目的标题/摘录/缩略图到下轮刷新。无待刷时零成本返回。
    static func flushPendingRefresh() {
        pendingLock.lock()
        let pending = pendingRefresh
        pendingRefresh = nil
        pendingLock.unlock()
        guard pending != nil else { return }
        pending?.cancel()
        performRefresh()
    }

    private static func performRefresh() {
        queue.async {
            let user = SessionManager.shared.currentUser
            let accountId = user?.id ?? SessionManager.localAccountId
            // 磁盘为准：App 锁同步遮蔽补丁（applyAppLockStateImmediately）
            // 在主线程直写文件，lastWritten 可能落后于磁盘；以磁盘为
            // previous 才不会把已剥离的快照误判「无变化」跳过重写。
            var previous = BearyWidgetShared.readSnapshot() ?? lastWritten
            if let existing = previous, existing.accountId != accountId {
                // 登出／切号：先擦旧账号快照与缩略图，再写新账号（或游客）态，
                // 中间不留旧内容可被小组件读到。
                BearyWidgetShared.wipeSnapshotAndThumbnails()
                lastWritten = nil
                thumbnailAttempts = []
                previous = nil
                WidgetCenter.shared.reloadAllTimelines()
            }
            guard let built = buildSnapshot(user: user, accountId: accountId, previous: previous) else { return }
            var snapshot = built.snapshot
            var thumbnailFileNames = built.thumbnailFileNames
            // 隐私 b 竞态防线：构建期间 App 可能刚进后台／挂锁屏，
            // 同步遮蔽补丁已落盘，本次构建读的是旧锁定态。写盘前
            // 按当前锁定态复核，锁已挂上则剥离再写，不把补丁盖回去。
            let currentRedactAfterMs = BearyAppLockManager.shared.widgetRedactAfterMs
            if BearyAppLockManager.shared.isLocked {
                // 锁着写盘一律剥离＋清缩略图保留集，不依赖遮蔽时刻
                // 是否变化；尝试集一并清，解锁重算可重新拉缩略图。
                snapshot = snapshot.redactedForAppLock()
                thumbnailFileNames = []
                thumbnailAttempts = []
            }
            snapshot.appLockRedactAfterMs = currentRedactAfterMs
            if let previous = previous {
                var normalized = snapshot
                normalized.updatedAtMs = previous.updatedAtMs
                if normalized == previous && !built.thumbnailChanged {
                    return
                }
            }
            guard BearyWidgetShared.writeSnapshot(snapshot) else { return }
            lastWritten = snapshot
            // 快照落盘后再清旧图：保留集只剩本快照引用的缩略图。
            BearyWidgetShared.pruneThumbnails(keeping: thumbnailFileNames)
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    // MARK: - 构建

    private struct Built {
        var snapshot: BearyWidgetSnapshot
        var thumbnailFileNames: Set<String>
        var thumbnailChanged: Bool
    }

    private static func buildSnapshot(user: MeUser?, accountId: Int, previous: BearyWidgetSnapshot?) -> Built? {
        let now = Date()
        let calendar = BearyBeijingDay.deviceCalendar
        let parts = calendar.dateComponents([.year, .month, .day], from: now)
        guard let year = parts.year, let month = parts.month, let day = parts.day,
              let todayNumber = BearyBeijingDay.dayNumber(year: year, month: month, day: day) else { return nil }
        let dayKey = BearyBeijingDay.dayKey(year: year, month: month, day: day)
        let isPlus = BearyPlusGate.canUsePlusFeature(user: user)
        let showExcerpts = BearyWidgetExcerpts.isEnabled
        // 隐私 b：App 锁遮蔽时刻随快照落盘；锁屏正挂着（遮蔽时刻
        // 已到）时内容在源头剥离——不写回访／那年今日／篇数／热力，
        // 缩略图保留集为空由 refresh 清理，桌面缓存无残留可渲染。
        // 后台免验期内遮蔽时刻在未来：内容照写，时间线到点切占位。
        let redactAfterMs = BearyAppLockManager.shared.widgetRedactAfterMs
        let appLockedNow = BearyAppLockManager.shared.isLocked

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

        var thumbnailFileNames: Set<String> = []
        var thumbnailChanged = false

        // 记忆回访与那年今日只在 Plus 写；非 Plus 整段剥离（骨架态不露真实卡片）。
        var memory: BearyWidgetMemoryEntry?
        var history: BearyWidgetHistoryEntry?
        if isPlus && !appLockedNow {
            if let entry = memoryEntry(visible: visible, todayNumber: todayNumber,
                                       dayKey: dayKey, accountId: accountId, previous: previous) {
                let thumb = showExcerpts ? thumbnail(for: entry, changed: &thumbnailChanged) : nil
                if let thumb = thumb { thumbnailFileNames.insert(thumb) }
                memory = memoryRow(for: entry, showExcerpts: showExcerpts, thumbnailFileName: thumb)
            }
            if let recent = BearyProfilePersonalLogic.thisDayInHistory(entries: visible, today: now, calendar: calendar),
               let first = recent.entries.first {
                let thumb = showExcerpts ? thumbnail(for: first, changed: &thumbnailChanged) : nil
                if let thumb = thumb { thumbnailFileNames.insert(thumb) }
                history = historyRow(for: first, year: recent.year, showExcerpts: showExcerpts, thumbnailFileName: thumb)
            }
        }

        var snapshot = BearyWidgetSnapshot(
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
            appLockRedactAfterMs: redactAfterMs)
        if appLockedNow {
            snapshot = snapshot.redactedForAppLock()
            snapshot.appLockRedactAfterMs = redactAfterMs
        }
        return Built(snapshot: snapshot, thumbnailFileNames: thumbnailFileNames, thumbnailChanged: thumbnailChanged)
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

    /// 该篇首图缩略图：缓存命中即预缩放 ≤216px 重编码 JPEG（去 EXIF）写 App Group；
    /// 未命中异步拉一次（每篇每图只试一次），到图后 refresh 补写。
    /// 无图／拉不到返回 nil，小组件按无图排版，不编造占位图。
    private static func thumbnail(for entry: Entry, changed: inout Bool) -> String? {
        guard let entryId = entry.id, !entryId.isEmpty,
              let imageKey = (entry.images ?? []).first, !imageKey.isEmpty,
              let url = BearyImageURLs.imageURL(key: imageKey, thumb: true) else { return nil }
        let fileName = BearyWidgetShared.thumbnailPrefix + sanitized(entryId) + ".jpg"
        guard let fileURL = BearyWidgetShared.thumbnailURL(fileName: fileName) else { return nil }
        if let image = BearyImageLoader.shared.cachedImageIncludingDisk(url: url, downsampleToWidth: 216),
           let data = jpegDataFitting(image, maxPixel: 216) {
            let existing = try? Data(contentsOf: fileURL)
            if existing != data {
                do {
                    try data.writeAtomically(to: fileURL)
                    BearyWidgetShared.excludeFromBackup(fileURL)
                    changed = true
                } catch {
                    return nil
                }
            } else {
                // 复用存量缩略图也要补排除，启动 sweep 扫不到 App Group。
                BearyWidgetShared.excludeFromBackup(fileURL)
            }
            return fileName
        }
        // 已有旧图文件且本轮拉不到新图时沿用旧图（同篇同文件，内容仍是这篇的图）。
        if FileManager.default.fileExists(atPath: fileURL.path) {
            BearyWidgetShared.excludeFromBackup(fileURL)
            return fileName
        }
        let attemptKey = entryId + "|" + imageKey
        if !thumbnailAttempts.contains(attemptKey) {
            thumbnailAttempts.insert(attemptKey)
            BearyImageLoader.shared.load(url: url, downsampleToWidth: 216) { image in
                if image != nil { refresh() }
            }
        }
        return nil
    }

    private static func sanitized(_ value: String) -> String {
        String(value.unicodeScalars.map { scalar -> Character in
            if CharacterSet.alphanumerics.contains(scalar) || scalar.value == 45 || scalar.value == 95 {
                return Character(scalar)
            }
            return "-"
        })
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
