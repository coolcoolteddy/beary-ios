import Foundation

// O-2 拆分：个人页统计卡首屏磁盘缓存（自 BearyProfileViewController.swift 纯搬移，零行为变化）

// MARK: - 个人页统计卡首屏磁盘缓存（r17-C7，与 BearyProfileCache 同口径，不新增文件）
//
// 缓存最近一次完整语料算出的数字、年度分组与那年今日条目 ID（条目带正文，
// 冷开即可渲染）；只有确认到尾（末页不足 50）才覆盖，失败 / 部分语料
// （含末页游标缺失的截断语料）不写。按账号分桶，读取时校验账号 id 与会话代次
// （退出/401/换号后代次推进，旧快照弃用）；退出/401 时由 SessionManager 清桶。
// 「那年今天」按查看设备时区日期失效：快照存 deviceDate（.current），
// 冷开比对当日，跨日不贴旧日；跨 0 点停留本页时由跨日复核藏旧卡、重拉新语料。
// beijingDate 仍存（写作统计与跨日复核的北京口径）；旧快照无 deviceDate
// 时那年今天按 beijingDate 回退。
enum BearyProfileStatsCache {
    private static let store = BearySnapshotCacheStore(filePrefix: "beary_profile_stats_cache_", queueLabel: "beary.profileStatsCache.io")

    /// The three time-dependent numbers use the latest countable diary's
    /// calendar, not the viewer or Beijing calendar. Keep an exact day stamp.
    struct ReviewClock {
        let date: Date
        let calendar: Calendar

        func isCurrent(at now: Date) -> Bool {
            calendar.isDate(date, inSameDayAs: now)
        }

        func nextMidnight(after now: Date) -> Date? {
            calendar.dateInterval(of: .day, for: now)?.end
        }
    }

    struct Snapshot: Codable {
        var savedAt: TimeInterval
        var accountId: Int
        var sessionGeneration: Int
        /// 北京时间日期（yyyy-MM-dd，Asia/Shanghai）。
        var beijingDate: String
        /// 查看设备时区日期（yyyy-MM-dd，.current）；那年今日条目按它失效。
        /// Optional：旧快照无此字段时解码为 nil，按 beijingDate 回退。
        var deviceDate: String?
        var total: Int
        var totalChars: Int
        var bestSlotStartHour: Int?
        /// 写得最久的一段（天数）；旧快照无此字段时为 0。
        var longestStreakDays: Int = 0
        /// 最近四周的节奏（平均每周写几天）；旧快照无此字段时为 0。
        var rhythmDaysPerWeek: Double = 0
        /// 当前连续天数与本月篇数（2026-12-14 统计卡加项）；旧快照无此字段时为 0。
        var currentStreakDays: Int = 0
        var thisMonthCount: Int = 0
        var topMoodKey: String?
        var topWeatherKey: String?
        /// 年度分组：年份 → 当年篇数。
        var yearCounts: [String: Int]
        var thisDayYear: Int?
        /// 那年今日条目（最近一年，createdAt 降序；带 ID 与正文）。
        /// 保留供旧版本回退读取；新渲染优先 thisDayHistoryEntries。
        var thisDayEntries: [Entry]
        /// 那年今日全量条目（往年同日各年全部篇，11-N2）：冷开展开
        /// 计数与年份与语料到齐后同口径，不再只存最近一年冒充全量。
        /// Optional：旧快照无此字段为 nil，渲染按不完整降级（不露展开）。
        var thisDayHistoryEntries: [Entry]? = nil
        /// 热力图：按北京日计数（键与 BearyHeatmapView.counts 同款 dayKey）
        /// 与最早一篇时间戳；旧文件无此键时为空，热力图按旧口径不画。
        var dayCounts: [String: Int] = [:]
        var earliestMs: Int? = nil
        /// 快照热力「今天」口径时区（回顾日历）；旧快照缺键为 nil。
        var reviewTimeZoneId: String? = nil

        var reviewClock: ReviewClock? {
            guard savedAt.isFinite, let id = reviewTimeZoneId,
                  let zone = TimeZone(identifier: id) else { return nil }
            return ReviewClock(date: Date(timeIntervalSince1970: savedAt),
                               calendar: BearyBeijingDay.calendar(timeZone: zone))
        }
    }

    /// 读取：账号 id 与会话代次双重校验——任一不符即弃用，不递出旧号/旧会话快照。
    static func load(bucket: String, accountId: Int, sessionGeneration: Int, completion: @escaping (Snapshot?) -> Void) {
        store.load(bucket: bucket, transform: { (snap: Snapshot?) -> Snapshot? in
            let valid = snap?.accountId == accountId && snap?.sessionGeneration == sessionGeneration
            guard valid, var loaded = snap else { return nil }
            // 那年今日条目带正文直贴卡片：读盘时叠当前上锁／暗格态并
            // 滤掉，存下之后才上锁／进暗格的篇首帧不露（统计数字不动）。
            loaded.thisDayEntries = BearyDiaryLock.overlayLocalPrivacyState(loaded.thisDayEntries, accountId: accountId)
                .filter { $0.isContentVisible }
            if let historyEntries = loaded.thisDayHistoryEntries {
                loaded.thisDayHistoryEntries = BearyDiaryLock.overlayLocalPrivacyState(historyEntries, accountId: accountId)
                    .filter { $0.isContentVisible }
            }
            return loaded
        }, completion: completion)
    }

    // Only one signed-in owner can publish. Identity also orders two live
    // profile controllers. Never hold this lock across a scan, IO or UI work.
    final class Write {
        private static let queue = DispatchQueue(label: "beary.profileStatsCache.build", qos: .utility)
        private static let lock = NSLock()
        private static weak var latest: Write?

        private let source: BearyProfilePhotoSource
        private let bucket: String
        private let generation: UInt64
        private let now: Date
        private let device = BearyBeijingDay.deviceCalendar
        private let display = Calendar.current
        private let beijingDate: String
        private let deviceDate: String

        init(source: BearyProfilePhotoSource, now: Date, beijingDate: String, deviceDate: String) {
            self.source = source.ticketOnly
            bucket = String(source.owner.accountId)
            generation = store.generation(for: bucket)
            self.now = now
            self.beijingDate = beijingDate
            self.deviceDate = deviceDate
            Self.lock.withLock { Self.latest = self }
        }

        func cancel() {
            Self.lock.withLock {
                if Self.latest === self { Self.latest = nil }
            }
        }

        private var isCurrent: Bool {
            let latest = Self.lock.withLock { Self.latest === self }
            return latest && generation == store.generation(for: bucket) && source.isCurrent
        }

        func start(entries: [Entry], stillAccepted: @escaping @MainActor () -> Bool) {
            Self.queue.async { [self] in
                guard isCurrent else { return }
                let result = build(entries: entries)
                guard isCurrent else { return }
                DispatchQueue.main.async { [self] in
                    guard stillAccepted(), isCurrent, result.valid(at: Date()) else { return }
                    store.perform(bucket: bucket) { [self] in
                        source.withCurrentRead {
                            guard isCurrent, result.valid(at: Date()) else { return }
                            store.write(result.snapshot, to: store.fileURL(bucket: bucket)) {
                                isCurrent && result.valid(at: Date())
                            }
                        }
                    }
                }
            }
        }

        // The cutoff can move even within one day. Preserve the original
        // heatmap/earliest/latest semantics, including future dated entries.
        struct Result {
            let snapshot: Snapshot
            let now: Date
            let device: Calendar
            let display: Calendar
            let review: Calendar
            let nextEntry: Date?

            func valid(at date: Date, current: Calendar = .current) -> Bool {
                date >= now && (nextEntry.map { date < $0 } ?? true)
                    && current.identifier == display.identifier && current.timeZone == device.timeZone
                    && display.timeZone == device.timeZone
                    && display.isDate(now, inSameDayAs: date)
                    && device.isDate(now, inSameDayAs: date)
                    && BearyBeijingDay.calendar(tzName: nil).isDate(now, inSameDayAs: date)
                    && review.isDate(now, inSameDayAs: date)
            }
        }

        private func build(entries: [Entry]) -> Result {
            dispatchPrecondition(condition: .notOnQueue(.main))
            assert(!Thread.isMainThread)
            let visible = BearyProfilePersonalLogic.visibleEntries(entries, isOwn: true)
            let countable = BearyProfilePersonalLogic.countableEntries(entries, isOwn: true)
            let review = BearyProfilePersonalLogic.reviewCalendar(entries: countable, fallback: device)
            let stats = BearyProfilePersonalLogic.writingStats(entries: countable, now: now, calendar: review)
            let historyByYear = BearyProfilePersonalLogic.thisDayHistoryByYear(entries: visible, today: now, calendar: device)
            let history = historyByYear.first
            var yearCounts: [String: Int] = [:]
            var earliest: Int?
            var nextEntry: Date?
            for entry in countable {
                guard let ms = entry.createdAt else { continue }
                earliest = min(earliest ?? ms, ms)
                let date = Date(millisecondsSince1970: ms)
                guard BearyReviewCutoff.includes(entry, now: now) else {
                    nextEntry = min(nextEntry ?? date, date)
                    continue
                }
                let year = entry.diaryCalendar.component(.year, from: date)
                yearCounts["\(year)", default: 0] += 1
            }
            let snapshot = Snapshot(
                savedAt: now.timeIntervalSince1970,
                accountId: source.owner.accountId,
                sessionGeneration: source.owner.sessionGeneration,
                beijingDate: beijingDate,
                deviceDate: deviceDate,
                total: stats.total,
                totalChars: stats.totalChars,
                bestSlotStartHour: stats.bestSlotStartHour,
                longestStreakDays: stats.longestStreakDays,
                rhythmDaysPerWeek: stats.rhythmDaysPerWeek,
                currentStreakDays: stats.currentStreakDays,
                thisMonthCount: stats.thisMonthCount,
                topMoodKey: stats.topMoodKey,
                topWeatherKey: stats.topWeatherKey,
                yearCounts: yearCounts,
                thisDayYear: history?.year,
                thisDayEntries: history?.entries ?? [],
                thisDayHistoryEntries: historyByYear.flatMap { $0.entries },
                dayCounts: BearyHeatmapProjection.make(from: countable).dayCounts,
                earliestMs: earliest,
                reviewTimeZoneId: review.timeZone.identifier
            )
            return Result(snapshot: snapshot, now: now, device: device, display: display,
                          review: review, nextEntry: nextEntry)
        }
    }

    static func purge(bucket: String) {
        store.purge(bucket: bucket)
    }
}
