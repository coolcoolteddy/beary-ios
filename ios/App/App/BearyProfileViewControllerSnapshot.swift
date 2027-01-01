import UIKit

// O-2 拆分：统计卡磁盘快照／跨日复核／通知处理（自 BearyProfileViewController.swift 纯搬移，零行为变化）

extension BearyProfileViewController {


    /// 个人页磁盘快照桶（与广场 BearyFeedCache 同口径）：本人页沿用
    /// "\(uid)"（旧文件继续可用）；他人页按目标分桶 "\(uid)_t\(targetId)"，
    /// 观看者与目标双隔离；快照只补空槽，网络已回包的 tab 不用旧快照回写。
    /// handle 目标在资料解析前目标未知，先回本人桶，应用时凭目标核对丢弃。
    func profileCacheBucket() -> String? {
        guard let uid = SessionManager.shared.currentUser?.id else { return nil }
        return "\(uid)"
    }


    // MARK: - r17-C7：统计卡磁盘快照（冷开先显上次数字）

    /// 冷开先显快照：只在语料尚未到齐时贴；语料已到齐则新数据为准。
    func loadStatsSnapshot() {
        // A disk placeholder can only fill a vacant page. Even an incomplete
        // live result owns its rows, retry state and in-flight stats request.
        guard !modulesCorpusComplete, modulesCorpus.isEmpty,
              isOwnProfile, let bucket = profileCacheBucket(),
              let accountId = SessionManager.shared.currentUser?.id else { return }
        let read = BearyProfilePhotoSource()
        BearyProfileStatsCache.load(bucket: bucket, accountId: accountId, sessionGeneration: SessionManager.shared.currentSessionGeneration) { [weak self] snap in
            guard let self = self, let snap = snap, self.modulesCorpus.isEmpty else { return }
            guard !self.modulesCorpusComplete else { return }
            guard read.isCurrent, read.owner.accountId == accountId else { return }
            self.heatmapView.bindReviewRead(read)
            self.applyStatsSnapshot(snap)
        }
    }

    func applyStatsSnapshot(_ snap: BearyProfileStatsCache.Snapshot) {
        guard isOwnProfile else { return }
        statsRequest += 1
        cachedStatsSnapshot = snap
        showingCachedStats = true
        lastBeijingDateRendered = snap.beijingDate
        lastDeviceDateRendered = snap.deviceDate ?? Self.deviceDateString(from: Date())
        renderStatsFromSnapshot(snap)
        if !modulesCorpus.isEmpty && (modulesCorpusComplete || modulesCorpusPartial || modulesLoadFailed) {
            let countable = BearyProfilePersonalLogic.countableEntries(modulesCorpus, isOwn: isOwnProfile, isMutualFriend: isMutualFriend)
            renderYear(visible: countable, animated: false)
        } else {
            renderYearFromSnapshot()
        }
        renderHeatmapFromSnapshot(snap)
        // 那年今天只在快照日期仍是今天（查看设备时区）时才贴；跨日后不贴旧日，等新语料。
        // 旧快照无 deviceDate 时按 beijingDate 回退（过渡期，行为与之前一致）。
        let thisDayValid: Bool
        if let deviceDate = snap.deviceDate {
            thisDayValid = deviceDate == Self.deviceDateString(from: Date())
        } else {
            thisDayValid = snap.beijingDate == Self.beijingDateString(from: Date())
        }
        if thisDayValid {
            renderThisDayFromSnapshot(snap)
        } else {
            thisDayCard.isHidden = true
            thisDayMainEntry = nil
        }
        // A failed or partial empty read can arrive before the placeholder.
        // Keep its retry row and label the snapshot as previous content.
        randomCard.isHidden = true
        let keepRetry = modulesLoadFailed || modulesCorpusPartial
        if keepRetry {
            updateModulesRetryRow()
        } else {
            modulesRetryRow.isHidden = true
        }
        let anyVisible = keepRetry || [heatmapView, statsCard, thisDayCard, yearCard].contains { !$0.isHidden }
        let modulesWasHidden = modulesContainer.isHidden
        modulesContainer.isHidden = !anyVisible
        modulesHeightConstraint.isActive = !anyVisible
        refreshFooter()
        fadeInViewIfAppearing(modulesContainer, wasHidden: modulesWasHidden)
    }

    /// 快照渲染热力图：按日计数直接画；无计数（旧快照／无 dated 篇）时藏卡，
    /// 与 renderHeatmap(visible:) 空语料口径一致；新语料到齐后重画。
    func renderHeatmapFromSnapshot(_ snap: BearyProfileStatsCache.Snapshot) {
        guard !snap.dayCounts.isEmpty else {
            heatmapView.isHidden = true
            heatmapView.retirePaperHeatmap()
            return
        }
        heatmapView.isHidden = false
        let timeZone = snap.reviewTimeZoneId.flatMap { TimeZone(identifier: $0) } ?? TimeZone.current
        heatmapView.configure(dayCounts: snap.dayCounts, earliestMs: snap.earliestMs, timeZone: timeZone)
    }

    /// 快照渲染统计数字（不含词汇指纹：词行须等新语料重算，快照不带词表，先藏，不留旧年词）。
    func renderStatsFromSnapshot(_ snap: BearyProfileStatsCache.Snapshot) {
        guard snap.total > 0 else {
            statsReviewClock = nil
            cancelReviewStatsMidnight()
            statsCard.isHidden = true
            return
        }
        // 跨日旧快照：当前连续/本月/节奏是快照那天的口径，
        // 不冒充今天；保留原布局的空白数值，等待新语料重算。
        let now = Date()
        // Only a snapshot with a known review clock may claim today's month,
        // streak or rhythm. Old cache formats still show non-temporal totals.
        let snapshotIsToday = snap.reviewClock?.isCurrent(at: now) == true
        let calendar = snap.reviewClock?.calendar ?? BearyBeijingDay.deviceCalendar
        statsReviewClock = BearyProfileStatsCache.ReviewClock(date: now, calendar: calendar)
        let stats = BearyProfilePersonalLogic.WritingStats(
            total: snap.total,
            totalChars: snap.totalChars,
            bestSlotStartHour: snap.bestSlotStartHour,
            longestStreakDays: snap.longestStreakDays,
            currentStreakDays: snapshotIsToday ? snap.currentStreakDays : 0,
            thisMonthCount: snapshotIsToday ? snap.thisMonthCount : 0,
            rhythmDaysPerWeek: snapshotIsToday ? snap.rhythmDaysPerWeek : 0,
            topMoodKey: snap.topMoodKey,
            topWeatherKey: snap.topWeatherKey
        )
        applyStatsLabels(stats)
        scheduleReviewStatsMidnight(now: now)
        if !snapshotIsToday {
            for label in [statsMonthValueLabel, statsStreakValueLabel, statsRhythmValueLabel] {
                label.text = " "
            }
        }
    }

    /// A numeric snapshot cannot open a report without its actual diary corpus.
    /// Keep the other cold-start stats, but wait for the existing loading/retry
    /// path before revealing an actionable annual entrance.
    func renderYearFromSnapshot() {
        cancelYearReviewBoundary()
        applyYearEntrance(nil, owner: nil, animated: false)
    }

    /// Existing foreground / significant-time / return hooks must also refresh the
    /// annual entrance, even when the device day itself hasn't changed.
    func refreshYearEntranceForCurrentDate(now: Date = Date()) {
        let previous = renderedYearEntrance
        let wasHidden = yearCard.isHidden
        if modulesCorpusComplete || modulesCorpusPartial || modulesLoadFailed {
            let countable = BearyProfilePersonalLogic.countableEntries(modulesCorpus, isOwn: isOwnProfile, isMutualFriend: isMutualFriend)
            renderYear(visible: countable, now: now, animated: false)
        } else {
            renderYearFromSnapshot()
        }
        guard previous != renderedYearEntrance || wasHidden != yearCard.isHidden else { return }
        if modulesCorpusComplete && !modulesLoadFailed && !modulesCorpusPartial {
            syncModulesContainerVisibilityAfterAsyncStats()
        } else {
            refreshFooter()
        }
    }

    /// 快照渲染那年今日：条目来自快照（带 ID 与正文），“今天”按查看设备时区；
    /// 展开行点按经 thisDayEntryTapped 回落快照条目（语料未到齐时 modulesCorpus 里还没有它）。
    func renderThisDayFromSnapshot(_ snap: BearyProfileStatsCache.Snapshot) {
        // 全量快照与语料到齐同口径渲染（11-N2）；旧快照只有最近
        // 一年子集，不完整——只显主显篇、不露展开钮，绝不拿子集
        // 篇数冒充「展开各年 N 篇」，语料到齐后自然补齐。
        if let historyEntries = snap.thisDayHistoryEntries {
            guard historyEntries.isEmpty == false else {
                thisDayCard.isHidden = true
                thisDayMainEntry = nil
                return
            }
            renderThisDayWithEntries(visible: historyEntries, today: Date(), calendar: BearyBeijingDay.deviceCalendar)
            return
        }
        guard snap.thisDayEntries.isEmpty == false else {
            thisDayCard.isHidden = true
            thisDayMainEntry = nil
            return
        }
        renderThisDayWithEntries(visible: snap.thisDayEntries, today: Date(), calendar: BearyBeijingDay.deviceCalendar, allowsExpand: false)
    }

    // Local completion (including an exact repeat) and the final server page
    // both pass the accepted, ordered merge. Never re-read or re-ticket it.
    private var completeStatsSource: BearyProfilePhotoSource? {
        guard isOwnProfile, !isGuestProfile, modulesCorpusComplete,
              !modulesCorpusPartial, !modulesLoadFailed, photoSourceIsCurrent,
              let source = photoSource, profileCacheBucket() == String(source.owner.accountId) else { return nil }
        if let owner = reviewBookmarkCorpusOwner {
            guard owner == source.owner, modulesServerCorpus.isEmpty else { return nil }
        } else {
            // An empty final page also needs the original server owner proof.
            guard yearReviewServerOwner == source.owner, serverPhotoSource?.isCurrent == true else { return nil }
        }
        return source
    }

    func saveStatsSnapshotIfNeeded(entries: [Entry]) {
        guard let source = completeStatsSource else { return }
        let generation = modulesGeneration, revision = reviewPhotoRevision
        let now = Date()
        let write = BearyProfileStatsCache.Write(source: source, now: now,
            beijingDate: Self.beijingDateString(from: now), deviceDate: Self.deviceDateString(from: now))
        statsSnapshotWrite = write
        write.start(entries: entries) { [weak self, weak source] in
            guard let self, let source else { return false }
            return self.modulesGeneration == generation && self.reviewPhotoRevision == revision
                && self.completeStatsSource === source
        }
    }

    /// 跨日复核（北京时间 + 查看设备时区）：系统跨日通知、回前台、回到本页时都调。
    /// 那年今日按查看设备时区；写作统计按最近可计篇的日历。
    /// 三个日界独立检测，不用设备日期代替写作统计日期。
    @objc func handleBeijingDayRollover() {
        checkBeijingDayRollover()
    }

    // Time-zone notifications may arrive off-main; hop before entering UIKit.
    @objc nonisolated func handleReviewTimeZoneChange(_ note: Notification) {
        DispatchQueue.main.async { [weak self] in self?.checkBeijingDayRollover() }
    }

    func checkBeijingDayRollover() {
        let now = Date()
        if let last = reviewWeek?.days.last, BearyReviewMidnight.changed(from: last.date, to: now, calendar: last.calendar) {
            refreshReviewWeek()
        }
        refreshYearEntranceForCurrentDate()
        let todayBeijing = Self.beijingDateString(from: now)
        let todayDevice = Self.deviceDateString(from: now)
        let beijingChanged = lastBeijingDateRendered.map { $0 != todayBeijing } ?? false
        let deviceChanged = lastDeviceDateRendered.map { $0 != todayDevice } ?? false
        lastBeijingDateRendered = todayBeijing
        lastDeviceDateRendered = todayDevice
        let reviewChanged = statsReviewClock.map { !$0.isCurrent(at: now) } ?? false
        if reviewChanged, let clock = statsReviewClock {
            statsReviewClock = BearyProfileStatsCache.ReviewClock(date: now, calendar: clock.calendar)
            statsRequest += 1
            statsSnapshotWrite?.cancel()
            // Keep the stable totals and existing layout, but don't imply
            // yesterday's month/streak/rhythm is today's value while re-reading.
            for label in [statsMonthValueLabel, statsStreakValueLabel, statsRhythmValueLabel] {
                label.text = " "
            }
        }
        scheduleReviewStatsMidnight(now: now)
        guard beijingChanged || deviceChanged || reviewChanged else { return }
        if deviceChanged { reviewPastYear = nil }
        if beijingChanged || deviceChanged {
            thisDayCard.isHidden = true
            thisDayMainEntry = nil
        }
        cachedStatsSnapshot = nil
        scheduleModulesRefresh()
    }

    // The near-seven-days rail can be absent with only one diary, older
    // diaries or locked rows. The stats clock must not depend on its timer.
    func scheduleReviewStatsMidnight(now: Date = Date()) {
        cancelReviewStatsMidnight()
        guard yearReviewPageActive, !statsCard.isHidden, let clock = statsReviewClock,
              let next = clock.nextMidnight(after: now) else { return }
        let timer = Timer(fire: next, interval: 0, repeats: false) { [weak self] fired in
            DispatchQueue.main.async { [weak self, weak fired] in
                guard let self, let fired, self.reviewStatsMidnightTimer === fired,
                      self.yearReviewPageActive, !self.statsCard.isHidden,
                      UIApplication.shared.applicationState == .active else { return }
                self.checkBeijingDayRollover()
            }
        }
        reviewStatsMidnightTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func cancelReviewStatsMidnight() {
        reviewStatsMidnightTimer?.invalidate()
        reviewStatsMidnightTimer = nil
    }

    /// 图片排版切档：重载各行，configure 按新档排版图片区（行高走静态估算重算）。
    @objc func handleImageLayoutChanged() {
        refreshFooter()
    }

    /// 账号切换：清旧页面模型、在途快照失效。容器在账号变化时重建本页
    /// （rebuildProfileVC），本处只做本页内的代次失效与语料清空兜底；
    /// 模块语料按新账号重拉。
    @objc func handleProfileUserChanged() {
        guard isViewLoaded else { return }
        clearStatsForSourceChange()
        // 切号即推模块语料代次，在途旧请求回包凭代次丢弃（见各回包守卫）；
        // 旧模块分页不再写回。
        modulesGeneration += 1
        modulesCorpus = []
        modulesServerCorpus = []
        modulesLocalCorpus = []
        modulesCorpusComplete = false
        modulesCorpusPartial = false
        modulesLoadFailed = false
        currentWalkEntry = nil
        lastWalkId = nil
        thisDayExpanded = false
        renderModules()
        refreshFooter()
        scheduleModulesRefresh()
    }
}
