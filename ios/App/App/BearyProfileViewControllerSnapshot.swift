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
        guard isOwnProfile, let bucket = profileCacheBucket(),
              let accountId = SessionManager.shared.currentUser?.id else { return }
        let read = BearyProfilePhotoSource()
        BearyProfileStatsCache.load(bucket: bucket, accountId: accountId, sessionGeneration: SessionManager.shared.currentSessionGeneration) { [weak self] snap in
            guard let self = self, let snap = snap else { return }
            guard !self.modulesCorpusComplete else { return }
            guard read.isCurrent, read.owner.accountId == accountId else { return }
            self.heatmapView.reviewRead = read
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
        // 随机卡需要语料池，快照不渲染；重试行此时不显（刷新在途）。
        // 卡片默认可见，不显式藏会在快照首屏带出空卡。
        randomCard.isHidden = true
        modulesRetryRow.isHidden = true
        let anyVisible = [heatmapView, statsCard, thisDayCard, yearCard].contains { !$0.isHidden }
        let modulesWasHidden = modulesContainer.isHidden
        modulesContainer.isHidden = !anyVisible
        modulesHeightConstraint.isActive = !anyVisible
        if headerWidthValue > 0 {
            layoutHeaderForced(widthValue: headerWidthValue)
        }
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
            statsCard.isHidden = true
            return
        }
        // 跨日旧快照：当前连续/本月/节奏是快照那天的口径，
        // 不冒充今天，先置零等新语料重算（08 R12）。
        let snapshotIsToday = (snap.deviceDate ?? snap.beijingDate)
            == Self.deviceDateString(from: Date())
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
            if headerWidthValue > 0 {
                layoutHeaderForced(widthValue: headerWidthValue)
            }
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

    /// 语料到齐才覆盖：只在末页不足 50 的到齐分支调用；失败 / 部分语料
    /// 分支（含末页游标缺失的截断语料）不调，不拿半截聚合覆盖已确认的快照。
    func saveStatsSnapshotIfNeeded(entries: [Entry]) {
        guard isOwnProfile, let bucket = profileCacheBucket(),
              let accountId = SessionManager.shared.currentUser?.id else { return }
        let visible = BearyProfilePersonalLogic.visibleEntries(entries, isOwn: isOwnProfile, isMutualFriend: isMutualFriend)
        let countable = BearyProfilePersonalLogic.countableEntries(entries, isOwn: isOwnProfile, isMutualFriend: isMutualFriend)
        let stats = BearyProfilePersonalLogic.writingStats(entries: countable, now: Date(), calendar: BearyProfilePersonalLogic.reviewCalendar(entries: countable))
        // 那年今日快照条目：今天按查看设备时区，各篇按各篇时区（v28 §二）。
        // 存全量分组（11-N2），冷开展开与语料到齐同口径；最近一年
        // 子集仍存 thisDayEntries 供旧版本回退。
        let historyByYear = BearyProfilePersonalLogic.thisDayHistoryByYear(entries: visible, today: Date(), calendar: BearyBeijingDay.deviceCalendar)
        let history = historyByYear.first
        var yearCounts: [String: Int] = [:]
        // 年度计数同样截未来（11-N1），与入口／年份切换同口径。
        for entry in BearyReviewCutoff.entries(countable) {
            guard let createdAt = entry.createdAt else { continue }
            let date = Date(millisecondsSince1970: createdAt)
            // 年份计数按各篇自身时区（与 renderYear 的 yearEntries 同口径）。
            let year = entry.diaryCalendar.component(.year, from: date)
            yearCounts["\(year)", default: 0] += 1
        }
        let snap = BearyProfileStatsCache.Snapshot(
            savedAt: Date().timeIntervalSince1970,
            accountId: accountId,
            sessionGeneration: SessionManager.shared.currentSessionGeneration,
            beijingDate: Self.beijingDateString(from: Date()),
            deviceDate: Self.deviceDateString(from: Date()),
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
            dayCounts: BearyHeatmapView.allDayCounts(from: countable),
            earliestMs: countable.compactMap({ $0.createdAt }).min(),
            reviewTimeZoneId: BearyProfilePersonalLogic.reviewCalendar(entries: countable).timeZone.identifier
        )
        BearyProfileStatsCache.save(bucket: bucket, snapshot: snap)
    }

    /// 跨日复核（北京时间 + 查看设备时区）：系统跨日通知、回前台、回到本页时都调。
    /// 统计数字本身不按日失效，只「那年今天」换日——旧卡先藏、重拉新语料，
    /// 新语料到齐后 renderModules 按新日期重算；统计数字在重拉期间继续显旧值。
    /// 那年今天锚点走查看设备时区，故设备日期换日同样触发（北京日期未换也触发）。
    @objc func handleBeijingDayRollover() {
        checkBeijingDayRollover()
    }

    func checkBeijingDayRollover() {
        if let last = reviewWeek?.days.last, BearyReviewMidnight.changed(from: last.date, to: Date(), calendar: last.calendar) {
            refreshReviewWeek()
        }
        refreshYearEntranceForCurrentDate()
        let todayBeijing = Self.beijingDateString(from: Date())
        let todayDevice = Self.deviceDateString(from: Date())
        let beijingChanged = lastBeijingDateRendered.map { $0 != todayBeijing } ?? false
        let deviceChanged = lastDeviceDateRendered.map { $0 != todayDevice } ?? false
        lastBeijingDateRendered = todayBeijing
        lastDeviceDateRendered = todayDevice
        guard beijingChanged || deviceChanged else { return }
        if deviceChanged { reviewPastYear = nil }
        thisDayCard.isHidden = true
        thisDayMainEntry = nil
        cachedStatsSnapshot = nil
        scheduleModulesRefresh()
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
