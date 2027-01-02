import UIKit

// O-2 拆分：时间线日历拉取与渲染（自 BearyTimelineViewController.swift 纯搬移，零行为变化）

extension BearyTimelineViewController {

    // MARK: - 日历拉取与渲染


    func fetchCalendarMonthsForCurrentView() {
        // 截图测试种子：日历只画本地周格，不发网络——种子态离线必失败，失败
        // 行「日历加载失败」会挂在日历卡里；周格由 renderCalendar 本地算。
        // 只在 -BearyScreenshotSeed 启动参数下生效，产品行为不动。
        if BearyScreenshotSeed.isSeedEnabled { return }
        let keys = monthKeysForCurrentView()
        // r17-C1：进页先恢复落盘圆点、再刷新当前月——内存未命中且未尝试过
        // 恢复的月份先走落盘（恢复体里按需强制刷新，见 restoreCalendarSnapshots）。
        restoreCalendarSnapshots(keys: keys)
        for key in keys {
            fetchCalendarMonth(key: key)
        }
        renderCalendar()
    }

    func monthKeysForCurrentView() -> [String] {
        switch calendarMode {
        case .week:
            guard let anchor = calendarAnchor else { return [] }
            guard let weekStart = BearyBeijingDay.weekStartOf(year: anchor.year, month: anchor.month, day: anchor.day) else { return [] }
            var keys: [String] = []
            for offset in 0..<7 {
                guard let day = BearyBeijingDay.shifted(year: weekStart.year, month: weekStart.month, day: weekStart.day, byDays: offset) else { continue }
                let key = BearyBeijingDay.monthKey(year: day.year, month: day.month)
                if !keys.contains(key) { keys.append(key) }
            }
            return keys
        case .month:
            guard let displayed = calendarDisplayedMonth else { return [] }
            return [BearyBeijingDay.monthKey(year: displayed.year, month: displayed.month)]
        }
    }

    /// 从列表同轮已核实的本地日记重计变化的两天，避免跨月再读两遍整档。
    func updateEditedCalendarDays(_ keys: Set<String>, rows: [String: [Entry]]) {
        guard !keys.isEmpty else { return }
        var changed = Set<String>()
        for key in keys {
            guard let date = BearyBeijingDay.parseDayKey(key) else { continue }
            let month = BearyBeijingDay.monthKey(year: date.year, month: date.month)
            guard var response = calendarCache[month] else { continue }
            let day = String(date.day)
            let entries = rows[key] ?? []
            let pub = entries.filter { $0.visibility == "public" || $0.isPublic == true }.count
            var days = response.days ?? [:]
            let prior = (days[day]?.pub ?? 0) + (days[day]?.priv ?? 0)
            days[day] = entries.isEmpty ? nil : BearyCalendarDayCount(pub: pub, priv: entries.count - pub)
            response.days = days
            response.monthTotal = max(0, (response.monthTotal ?? 0) - prior + entries.count)
            calendarCache[month] = response
            changed.insert(month)
        }
        pendingEditedDays.subtract(keys)
        if !changed.isEmpty {
            updateStatsLine()
            if monthKeysForCurrentView().contains(where: changed.contains) {
                renderCalendar()
                refreshHeaderHeight()
            }
        }
    }

    /// 已有月份由改日投影纠正。首次读月途中遇到改日，重读一次补齐其余天。
    private func acceptsCalendarRead(key: String, version: UInt64?) -> Bool {
        guard version != calendarEditVersion[key] else { return true }
        if calendarCache[key] == nil { fetchLocalCalendarMonth(key: key) }
        return false
    }

    /// r17-C1 月历落盘恢复：对未命中内存且未尝试过的月份读落盘（见
    /// BearyCalendarSnapshotStore）。恢复只填内存空缺——网络已先到时不覆盖；
    /// 恢复当月（savedDayKey == 今天）原样用服务端响应；跨日恢复只用日计数
    /// 与月总数。
    /// 恢复后立即强制刷新该月（SWR：先画上次的圆点，再用网络确认），刷新
    /// 在途时 fetchCalendarMonth 的 calendarFetching 守卫会挡下重复请求。
    /// 账号/会话代次校验在 store 的回包处做（见 load 的 completion 守卫），
    /// 这里再验一次 uid 与代次——恢复期间切号则丢弃，不把旧号圆点画到新号页上。
    func restoreCalendarSnapshots(keys: [String]) {
        guard let uid = SessionManager.shared.currentUser?.id else { return }
        let generation = SessionManager.shared.currentSessionGeneration
        for key in keys {
            guard calendarCache[key] == nil, !calendarSnapshotRestoreTried.contains(key) else { continue }
            calendarSnapshotRestoreTried.insert(key)
            let version = calendarEditVersion[key]
            BearyCalendarSnapshotStore.load(accountId: uid, monthKey: key, sessionGeneration: generation) { [weak self] snapshot in
                guard let self = self else { return }
                guard let snapshot = snapshot else { return }
                guard SessionManager.shared.currentUser?.id == uid,
                      SessionManager.shared.currentSessionGeneration == generation else { return }
                guard self.calendarCache[key] == nil, version == self.calendarEditVersion[key] else { return }
                self.calendarCache[key] = snapshot.response
                self.renderCalendar()
                self.updateStatsLine()
                // 恢复即强制刷新确认（失败则留旧圆点 + 卡内失败行写上次的数据）。
                self.fetchCalendarMonth(key: key, force: true)
            }
        }
    }

    func fetchCalendarMonth(key: String, force: Bool = false) {
        // 缓存命中（快照恢复填的或上次网络的）也本地现算合并
        // （本地化二三轮 B）：快照后离线新写/删改不靠网络纠正，
        // 断网时圆点/月总数不留在快照旧值；不发网络、不动失败态。
        if !force && calendarCache[key] != nil {
            fetchLocalCalendarMonth(key: key)
            return
        }
        if calendarFetching.contains(key) { return }
        // 游客日历读本地计数（审计 B3）：从未登录过的游客不发网络请求
        // （401 只会进 calendarFailed 挂「日历加载失败」），改从本地 −1 桶
        // 现算当月日计数（与 fetchDayEntries 游客分支同口径）；会话过期也读本地。
        if SessionManager.shared.currentUser == nil || SessionManager.shared.cloudSessionExpired {
            calendarFetching.insert(key)
            fetchGuestCalendarMonth(key: key)
            return
        }
        // 本地先行（批2 A，二三轮 B 扩到快照/缓存命中）：先本地
        // 现算合并圆点（缓存缺失填空、已有快照按完整性纠正/并
        // 独有日，见 fetchLocalCalendarMonth），服务器后台刷新
        // 合并；本地回调不占 calendarFetching，不挡服务器请求，
        // 失败时已有本地圆点不标失败。
        fetchLocalCalendarMonth(key: key)
        calendarFetching.insert(key)
        // 本地存档完整时不打服务器（本地化第四批）：上方本地现算
        // 已按完整性整月纠正；不完整才后台合并补旧月历。
        let gateUid = SessionManager.shared.currentUser?.id
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            // 这次全档读取只判断旧服务器补月历的必要性，路由不放行时无需读。
            // 本地统计仍由 fetchLocalCalendarMonth 读取并发布；不把未读当完整。
            let needsServerRefresh: Bool
            if let gateUid, BearySyncRouter.allowsBearyServerSync(accountId: gateUid) {
                needsServerRefresh = BearyEntrySyncStore.loadAllEntries(
                    accountId: SessionManager.localAccountId) == nil
            } else {
                needsServerRefresh = false
            }
            DispatchQueue.main.async {
                guard let self = self,
                      SessionManager.shared.currentUser?.id == gateUid else {
                    // 切号期间旧请求作废后为新账号重发该月，不留空白。
                    self?.calendarFetching.remove(key)
                    self?.fetchCalendarMonth(key: key, force: true)
                    return
                }
                // 路线门（16 主要1）：本地不完整也不直连 Beary
                // 服务器补月历——现行 iCloud/LAN/仅本机路恒拦，
                // 本地现算即终态，旧服务器月历不再回填。
                guard needsServerRefresh,
                      let gateUid,
                      BearySyncRouter.allowsBearyServerSync(accountId: gateUid)
                else {
                    self.calendarFetching.remove(key)
                    return
                }
                self.fetchCalendarMonthFromServer(key: key)
            }
        }
    }

    private func fetchCalendarMonthFromServer(key: String) {
        let version = calendarEditVersion[key]
        let requestUid = SessionManager.shared.currentUser?.id
        BearyAPI.shared.fetchCalendar(month: key) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                strongSelf.calendarFetching.remove(key)
                // r17-C1：回包时账号已变（切号/登出）即丢弃——旧号月历不得写进
                // 新号内存缓存，更不得落进新号的盘（落盘按 uid 分桶，见成功分支）。
                guard SessionManager.shared.currentUser?.id == requestUid else { return }
                guard strongSelf.acceptsCalendarRead(key: key, version: version) else { return }
                switch result {
                case .success(let data):
                    // 服务器合并：以服务器计数替换，但保留本地独有日
                    // （本地有、服务器无该日）的圆点——本地新篇未上
                    // 服务器时不被后台刷新抹掉；不做 max 合并，
                    // 服务器已确认的日计数照常收缩。
                    if let local = strongSelf.calendarCache[key] {
                        var mergedDays = data.days ?? [:]
                        for (day, count) in local.days ?? [:] where mergedDays[day] == nil {
                            mergedDays[day] = count
                        }
                        strongSelf.calendarCache[key] = BearyCalendarMonthResponse(
                            month: data.month, days: mergedDays,
                            monthTotal: max(data.monthTotal ?? 0, mergedDays.values.reduce(0) { $0 + ($1.pub ?? 0) + ($1.priv ?? 0) }))
                    } else {
                        strongSelf.calendarCache[key] = data
                    }
                    strongSelf.calendarFailed.remove(key)
                    // r17-C1：成功即落盘（原样存服务端响应）；
                    // 刷新到达后该月不再是「上次的数据」。
                    if let uid = requestUid {
                        BearyCalendarSnapshotStore.save(accountId: uid, monthKey: key, response: data)
                    }
                case .failure:
                    // 本地圆点已在屏时服务器失败不标失败态。
                    if strongSelf.calendarCache[key] == nil {
                        strongSelf.calendarFailed.insert(key)
                    }
                    // 翻页失败清挂起：残留 pendingStepFollow 不得在之后某次
                    // 月份到达时把用户新点选的日子意外移走（网页失败恢复原选区
                    // 同口径；App 选区在跟随落定前本就未动，故只清挂起、不动选区）。
                    strongSelf.pendingStepFollow = false
                }
                strongSelf.calendarMonthArrived(key: key)
            }
        }
    }

    /// 游客本地月历（审计 B3）：后台读 −1 桶全量（完整性标记缺失时回落
    /// 可读集，与暗格页同口径，不依赖标记自愈），滤暗格（时间线分区同
    /// 口径，暗格篇不进圆点/本月篇数），按篇时区分组到日；公开计 pub、
    /// 其余计 priv。回主线程前复验仍是游客态，期间登录/切号即丢弃。
    /// 不落盘快照——游客每次现算，写新日记后 invalidateStatsLine 清缓存
    /// 即重算。
    /// 登录态本地先算：与游客同口径读单桶现算；缓存空缺填空、
    /// 已有快照/缓存按完整性合并纠正（完整整月重算、不完整只
    /// 并独有日）。不动 calendarFetching/失败态（归服务器回包）；
    /// 账号已变丢弃。
    func fetchLocalCalendarMonth(key: String) {
        let version = calendarEditVersion[key]
        // 同月本地现算在途只跑一份（缓存命中反复触发不叠读盘）。
        guard !calendarLocalMerging.contains(key) else { return }
        calendarLocalMerging.insert(key)
        let requestUid = SessionManager.shared.currentUser?.id
        // 现算基线（Muse 复查）：启动时已有缓存（快照/命中）记下
        // 签名，回主线程时缓存已被网络回包改过则跳过本次合并，
        // 不拿可能未同步到服务器新篇的本地完整档覆盖新网络计数；
        // 下次缓存命中现算再纠正。基线为空时不拦——快照恢复在
        // 现算期间填入正是要合并的对象，拦了断网圆点留旧值。
        let baselineSignature: String? = calendarCache[key].map { existing in
            let daysPart = (existing.days ?? [:])
                .map { "\($0.key):\($0.value.pub ?? 0):\($0.value.priv ?? 0)" }
                .sorted().joined(separator: ",")
            return "\(daysPart)|\(existing.monthTotal ?? 0)"
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            // 完整存档（完成标记认）才算本地完整；只有可读日是
            // 部分集，合并口径不同（见回主线程处）。
            let completeEntries = BearyEntrySyncStore.loadAllEntries(accountId: SessionManager.localAccountId)
            let all = completeEntries
                ?? BearyEntrySyncStore.loadReadableEntries(accountId: SessionManager.localAccountId, requireCompletionMarker: false)
                ?? []
            let isComplete = completeEntries != nil
            // 按 entry id 去重后重算（同 id 多份取 updatedAt 新者），
            // 禁拿本地日计数往快照日计数上加——快照无 id 可比，
            // 加计数必把已计入的篇重复计一遍。
            var byId: [String: Entry] = [:]
            var noId: [Entry] = []
            for entry in all {
                if let entryId = entry.id, !entryId.isEmpty {
                    if let existing = byId[entryId],
                       (existing.updatedAt ?? 0) >= (entry.updatedAt ?? 0) { continue }
                    byId[entryId] = entry
                } else {
                    noId.append(entry)
                }
            }
            var days: [String: BearyCalendarDayCount] = [:]
            var monthTotal = 0
            // 按篇自身时区分日（tzName，写篇时本地时区），与当日
            // 面板同口径，不按北京日界硬切。
            for entry in Array(byId.values) + noId where !entry.isArchived {
                guard let created = entry.createdAt,
                      let dayKey = BearyBeijingDay.dayKey(ofMs: created, tzName: entry.tzName),
                      dayKey.hasPrefix(key + "-"),
                      let day = Int(dayKey.suffix(2)) else { continue }
                var count = days["\(day)"] ?? BearyCalendarDayCount(pub: 0, priv: 0)
                if entry.visibility == "public" || entry.isPublic == true {
                    count.pub = (count.pub ?? 0) + 1
                } else {
                    count.priv = (count.priv ?? 0) + 1
                }
                days["\(day)"] = count
                monthTotal += 1
            }
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                strongSelf.calendarLocalMerging.remove(key)
                guard SessionManager.shared.currentUser?.id == requestUid else { return }
                guard strongSelf.acceptsCalendarRead(key: key, version: version) else { return }
                if let baselineSignature = baselineSignature {
                    let currentSignature: String? = strongSelf.calendarCache[key].map { existing in
                        let daysPart = (existing.days ?? [:])
                            .map { "\($0.key):\($0.value.pub ?? 0):\($0.value.priv ?? 0)" }
                            .sorted().joined(separator: ",")
                        return "\(daysPart)|\(existing.monthTotal ?? 0)"
                    }
                    guard currentSignature == baselineSignature else { return }
                }
                let merged: BearyCalendarMonthResponse
                if let existing = strongSelf.calendarCache[key] {
                    if isComplete {
                        // 本地完整即为准：圆点/月总数整月重算纠正
                        // （快照后新写、删除、进暗格都反映），
                        merged = BearyCalendarMonthResponse(
                            month: key, days: days, monthTotal: monthTotal)
                    } else {
                        // 本地不完整只并独有日（本地有、快照无该日）：
                        // 已有日计数不加不减，缺日文件不得把快照
                        // 圆点抹掉；月总数按合并后日计数重算，
                        // 不小于快照总数（同服务器合并口径）。
                        var mergedDays = existing.days ?? [:]
                        for (day, count) in days where mergedDays[day] == nil {
                            mergedDays[day] = count
                        }
                        merged = BearyCalendarMonthResponse(
                            month: existing.month ?? key, days: mergedDays,
                            monthTotal: max(existing.monthTotal ?? 0,
                                            mergedDays.values.reduce(0) { $0 + ($1.pub ?? 0) + ($1.priv ?? 0) }))
                    }
                    // 无变化不重渲（缓存命中反复现算不闪、不消费
                    // 翻页跟随等挂起态）。
                    let oldDays = existing.days ?? [:]
                    let newDays = merged.days ?? [:]
                    let unchanged = oldDays.count == newDays.count
                        && (existing.monthTotal ?? 0) == (merged.monthTotal ?? 0)
                        && oldDays.allSatisfy { day, count in
                            newDays[day]?.pub == count.pub && newDays[day]?.priv == count.priv
                        }
                    guard !unchanged else { return }
                } else {
                    merged = BearyCalendarMonthResponse(month: key, days: days, monthTotal: monthTotal)
                }
                strongSelf.calendarCache[key] = merged
                strongSelf.calendarFailed.remove(key)
                strongSelf.calendarMonthArrived(key: key)
            }
        }
    }

    func fetchGuestCalendarMonth(key: String) {
        let version = calendarEditVersion[key]
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let accountId = SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
            let all = BearyEntrySyncStore.loadAllEntries(accountId: accountId)
                ?? BearyEntrySyncStore.loadReadableEntries(accountId: accountId)
                ?? []
            var days: [String: BearyCalendarDayCount] = [:]
            var monthTotal = 0
            for entry in all where !entry.isArchived {
                guard let created = entry.createdAt,
                      let dayKey = BearyBeijingDay.dayKey(ofMs: created, tzName: entry.tzName),
                      dayKey.hasPrefix(key + "-"),
                      let day = Int(dayKey.suffix(2)) else { continue }
                var count = days["\(day)"] ?? BearyCalendarDayCount(pub: 0, priv: 0)
                if entry.visibility == "public" || entry.isPublic == true {
                    count.pub = (count.pub ?? 0) + 1
                } else {
                    count.priv = (count.priv ?? 0) + 1
                }
                days["\(day)"] = count
                monthTotal += 1
            }
            let response = BearyCalendarMonthResponse(month: key, days: days, monthTotal: monthTotal)
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                strongSelf.calendarFetching.remove(key)
                guard SessionManager.shared.currentUser?.id == accountId
                        || (SessionManager.shared.currentUser == nil && accountId == SessionManager.localAccountId) else { return }
                guard strongSelf.acceptsCalendarRead(key: key, version: version) else { return }
                strongSelf.calendarCache[key] = response
                strongSelf.calendarFailed.remove(key)
                strongSelf.calendarMonthArrived(key: key)
            }
        }
    }

    /// 月份到达收尾（网络回包与游客本地现算共用）：统计行、可见月重渲、
    /// 翻页跟随与选区守卫消费，口径与原网络回包尾部一字不动。
    func calendarMonthArrived(key: String) {
        updateStatsLine()
        // 审计-时间线：月份回包只重建该月网格——到达月不在当前视图内时不重渲日历、不重算表头高度（统计行自身有签名守卫，不受影响）。
        if monthKeysForCurrentView().contains(key) {
            renderCalendar()
            refreshHeaderHeight()
        }
        // 第 3/4 项：月份到达后先解翻页跟随（若仍挂起则跳过守卫，
        // 避免守卫动选区），跟随落定后再跑 calFixSel 守卫。
        if pendingStepFollow {
            if tryStepFollowSelection() && pendingFixSelCheck {
                _ = checkFixSelForSelectedDay()
            }
        } else if pendingFixSelCheck {
            _ = checkFixSelForSelectedDay()
        } else if pendingEntryJumpCheck {
            // 第 2 项 A：初次进入 / 下拉刷新守卫在月份回包处消费。
            // 翻页跟随挂起时走上一分支，本分支不抢翻页选区。
            _ = checkEntryJumpForSelectedDay()
        }
    }

    func calendarDayCounts(year: Int, month: Int, day: Int) -> (published: Int, unpublished: Int, loaded: Bool) {
        let key = BearyBeijingDay.monthKey(year: year, month: month)
        guard let data = calendarCache[key] else { return (0, 0, false) }
        let info = data.days?["\(day)"]
        let published = info?.pub ?? 0
        let unpublished = info?.priv ?? 0
        return (published, unpublished, true)
    }

    func makeCalendarDay(year: Int, month: Int, day: Int, isOffMonth: Bool) -> BearyCalendarDay {
        let counts = calendarDayCounts(year: year, month: month, day: day)
        let todayNumber = BearyBeijingDay.todayNumber()
        let dayNumber = BearyBeijingDay.dayNumber(year: year, month: month, day: day)
        let isFuture: Bool
        if let todayNumber = todayNumber, let dayNumber = dayNumber {
            isFuture = dayNumber > todayNumber
        } else {
            isFuture = false
        }
        var isToday = false
        if let today = BearyBeijingDay.todayComponents(timeZone: .current) {
            isToday = (today.year == year && today.month == month && today.day == day)
        }
        let key = BearyBeijingDay.dayKey(year: year, month: month, day: day)
        let monthKey = BearyBeijingDay.monthKey(year: year, month: month)
        let monthFailed = calendarFailed.contains(monthKey) && calendarCache[monthKey] == nil
        return BearyCalendarDay(
            year: year, month: month, day: day,
            isOffMonth: isOffMonth, isFuture: isFuture, isToday: isToday,
            isSelected: (selectedDayKey == key),
            published: counts.published, unpublished: counts.unpublished,
            dataLoaded: counts.loaded, dataFailed: monthFailed
        )
    }

    @objc func weekStartChanged() {
        calendarCard.refreshWeekdayOrder()
        pendingStepFollow = false
        renderCalendar()
        refreshHeaderHeight()
        // Only a week straddling a month boundary can expose uncached days.
        guard calendarMode == .week else { return }
        let missing = monthKeysForCurrentView().filter { calendarCache[$0] == nil && !calendarFetching.contains($0) }
        guard !missing.isEmpty else { return }
        restoreCalendarSnapshots(keys: missing)
        for key in missing { fetchCalendarMonth(key: key) }
    }

    func renderCalendar() {
        guard let days = buildCalendarDays(mode: calendarMode, anchor: calendarAnchor, displayed: calendarDisplayedMonth) else { return }
        if let tag = selectedTagFilter, days.first?.dataLoaded != true {
            calendarCard.setFilter(tag: tag, count: nil, keys: nil)
        }
        switch calendarMode {
        case .week:
            // v14 改版：周/月同一块日历，标题只写年月（周模式用锚点所在年月，
            // 不再写“x月x日 – x月x日”周范围标题）；年月数字是两个分开的把手。
            guard let anchor = calendarAnchor else { return }
            calendarCard.setYearMonth(year: anchor.year, month: anchor.month)
            calendarCard.render(days: days, mode: .week)
        case .month:
            // v14 改版：标题只写年月（周/月同一块日历）。
            guard let displayed = calendarDisplayedMonth else { return }
            calendarCard.setYearMonth(year: displayed.year, month: displayed.month)
            calendarCard.render(days: days, mode: .month, weekKeys: currentWeekKeys())
        }
        updateStatsLine()
        updateCalendarTodayButton()
    }

    /// 日历格子纯构建：按给定锚点/月份与模式算出格子数组（不改状态、不拉数）。
    /// renderCalendar 与跟手横滑预览共用；缓存未到的月份按加载态画。
    func buildCalendarDays(mode: BearyCalendarCardView.ViewMode, anchor: (year: Int, month: Int, day: Int)?, displayed: (year: Int, month: Int)?) -> [BearyCalendarDay]? {
        guard let days = baseCalendarDays(mode: mode, anchor: anchor, displayed: displayed) else { return nil }
        guard let tag = selectedTagFilter else { return days }
        let counts = validTagFilterSnapshot(tag: tag)?.complete == true ? tagDayCounts : nil
        return days.map { $0.filtered(counts: counts, selected: tagDayKey) }
    }

    private func baseCalendarDays(mode: BearyCalendarCardView.ViewMode, anchor: (year: Int, month: Int, day: Int)?, displayed: (year: Int, month: Int)?) -> [BearyCalendarDay]? {
        switch mode {
        case .week:
            guard let anchor = anchor else { return nil }
            guard let weekStart = BearyBeijingDay.weekStartOf(year: anchor.year, month: anchor.month, day: anchor.day) else { return nil }
            var days: [BearyCalendarDay] = []
            for offset in 0..<7 {
                guard let day = BearyBeijingDay.shifted(year: weekStart.year, month: weekStart.month, day: weekStart.day, byDays: offset) else { continue }
                days.append(makeCalendarDay(year: day.year, month: day.month, day: day.day, isOffMonth: false))
            }
            guard days.first != nil else { return nil }
            return days
        case .month:
            guard let displayed = displayed else { return nil }
            guard let dim = BearyBeijingDay.daysInMonth(year: displayed.year, month: displayed.month) else { return nil }
            guard let firstDate = BearyBeijingDay.date(year: displayed.year, month: displayed.month, day: 1) else { return nil }
            let firstWeekday = BearyBeijingDay.calendar.component(.weekday, from: firstDate)
            // 月视图前导空格按 locale 首日算（周一基 (firstWeekday + 5) % 7 已废）。
            let leading = (firstWeekday - BearyBeijingDay.localeFirstWeekday + 7) % 7
            var days: [BearyCalendarDay] = []
            if leading > 0 {
                guard let prevMonth = BearyBeijingDay.shiftedMonth(year: displayed.year, month: displayed.month, byMonths: -1) else { return nil }
                guard let prevDim = BearyBeijingDay.daysInMonth(year: prevMonth.year, month: prevMonth.month) else { return nil }
                for day in (prevDim - leading + 1)...prevDim {
                    days.append(makeCalendarDay(year: prevMonth.year, month: prevMonth.month, day: day, isOffMonth: true))
                }
            }
            for day in 1...dim {
                days.append(makeCalendarDay(year: displayed.year, month: displayed.month, day: day, isOffMonth: false))
            }
            // 月视图恒占 6 行（42 格）：此前按当月周数补齐，4/5/6 行的月份
            // 卡片高度各差一整行；回到今天切到行数不同的月份时图框高度
            // 跟着跳。补齐后月视图高度恒定，回到今天只切选中日、不动图框
            // 高度；多出的尾格均为跨月占位（灰色、不可点）。
            let trailing = 42 - days.count
            if trailing > 0 {
                guard let nextMonth = BearyBeijingDay.shiftedMonth(year: displayed.year, month: displayed.month, byMonths: 1) else { return nil }
                for day in 1...trailing {
                    days.append(makeCalendarDay(year: nextMonth.year, month: nextMonth.month, day: day, isOffMonth: true))
                }
            }
            return days
        }
    }

    /// 跟手横滑预览：算出往 delta 方向切一步后的日历格子（不改状态、
    /// 不拉数）；nil = 此方向不可翻。卡片在横滑锁定时调。
    func calendarDaysPreviewingStep(delta: Int) -> [BearyCalendarDay]? {
        guard let target = steppedCalendarTarget(delta: delta) else { return nil }
        return buildCalendarDays(mode: calendarMode, anchor: target.anchor, displayed: target.displayed)
    }

    func isCurrentWeek(weekStart: (year: Int, month: Int, day: Int)) -> Bool {
        guard let today = BearyBeijingDay.todayComponents() else { return false }
        guard let currentWeekStart = BearyBeijingDay.weekStartOf(year: today.year, month: today.month, day: today.day) else { return false }
        return currentWeekStart.year == weekStart.year && currentWeekStart.month == weekStart.month && currentWeekStart.day == weekStart.day
    }

    func isCurrentMonth(displayed: (year: Int, month: Int)) -> Bool {
        guard let today = BearyBeijingDay.todayComponents(timeZone: .current) else { return false }
        return today.year == displayed.year && today.month == displayed.month
    }

    func toggleCalendarView() {
        // G9：切换视图后对缺失月份补拉一次（fetchCalendarMonthsForCurrentView
        // 只发未缓存/未在途的月份）；在途时统计行不出加载态。
        // 不再长期停留在“全灰假装无日记”。此前严格零请求的注释已作废。
        var targetMode = calendarMode
        var targetDisplayed = calendarDisplayedMonth
        var targetAnchor = calendarAnchor
        switch calendarMode {
        case .week:
            targetMode = .month
            if let selected = calendarSelectionKey {
                let parts = selected.split(separator: "-")
                if parts.count == 3, let year = Int(parts[0]), let month = Int(parts[1]) {
                    targetDisplayed = (year, month)
                }
            } else if let anchor = calendarAnchor {
                targetDisplayed = (anchor.year, anchor.month)
            }
        case .month:
            targetMode = .week
            if let selected = calendarSelectionKey {
                if let anchor = BearyBeijingDay.parseDayKey(selected) {
                    targetAnchor = anchor
                }
            } else if selectedTagFilter != nil, let displayed = calendarDisplayedMonth {
                // 外部跳日可以只有浏览锚点，没有可选的标签记录。
                if calendarAnchor?.year != displayed.year || calendarAnchor?.month != displayed.month {
                    targetAnchor = (displayed.year, displayed.month, 1)
                }
            } else if let displayed = calendarDisplayedMonth, let today = BearyBeijingDay.todayComponents(timeZone: .current), today.year == displayed.year && today.month == displayed.month {
                targetAnchor = today
            }
        }
        performCalendarTransition { [weak self] in
            guard let strongSelf = self else { return }
            strongSelf.calendarMode = targetMode
            strongSelf.calendarDisplayedMonth = targetDisplayed
            strongSelf.calendarAnchor = targetAnchor
            strongSelf.renderCalendar()
            // G9：目标视图的缺失月份在此补拉（renderCalendar 先出加载态）。
            strongSelf.fetchCalendarMonthsForCurrentView()
        }
    }

    /// 第 3 项翻周/翻月选区跟随（网页 calFlipPending 口径）：
    /// 在新周/月内先找锚点日，再全部往前、再全部往后（与 calFixSel 的
    /// 先往前再往后一致，不按距离交替）找最近有篇日，找到即重定选区并
    /// 重拉当日面板；新视图月份缓存未到齐时返回 false、挂起待月份到达后重试；
    /// 新视图内全无有篇日时返回 true（落定、保留原选区，不清选区）。
    /// 锚点：周模式 = 新锚点日；月模式 = 原选中日的“日号”落到新月（超月长则截断）。
    func tryStepFollowSelection() -> Bool {
        if selectedTagFilter != nil { pendingStepFollow = false; return true }
        guard selectedDayKey != nil else {
            pendingStepFollow = false
            return true
        }
        var candidateDays: [(year: Int, month: Int, day: Int)] = []
        switch calendarMode {
        case .week:
            guard let anchor = calendarAnchor else { pendingStepFollow = false; return true }
            guard let weekStart = BearyBeijingDay.weekStartOf(year: anchor.year, month: anchor.month, day: anchor.day) else { pendingStepFollow = false; return true }
            var weekDays: [(year: Int, month: Int, day: Int)] = []
            for offset in 0..<7 {
                guard let day = BearyBeijingDay.shifted(year: weekStart.year, month: weekStart.month, day: weekStart.day, byDays: offset) else { continue }
                weekDays.append(day)
            }
            // 缓存未到齐（周跨两月时两月都要有）则挂起。
            for day in weekDays {
                if calendarCache[BearyBeijingDay.monthKey(year: day.year, month: day.month)] == nil { return false }
            }
            guard let anchorIndex = weekDays.firstIndex(where: { $0.year == anchor.year && $0.month == anchor.month && $0.day == anchor.day }) else { pendingStepFollow = false; return true }
            candidateDays.append(weekDays[anchorIndex])
            // 网页口径：先全部往前（锚点前一日 → 周首日），再全部往后
            // （锚点后一日 → 周末日），不按距离交替。
            var backwardIndex = anchorIndex - 1
            while backwardIndex >= 0 {
                candidateDays.append(weekDays[backwardIndex])
                backwardIndex -= 1
            }
            var forwardIndex = anchorIndex + 1
            while forwardIndex < weekDays.count {
                candidateDays.append(weekDays[forwardIndex])
                forwardIndex += 1
            }
        case .month:
            guard let displayed = calendarDisplayedMonth else { pendingStepFollow = false; return true }
            guard calendarCache[BearyBeijingDay.monthKey(year: displayed.year, month: displayed.month)] != nil else { return false }
            guard let dim = BearyBeijingDay.daysInMonth(year: displayed.year, month: displayed.month) else { pendingStepFollow = false; return true }
            var anchorDay = calendarAnchor?.day ?? 1
            if let selected = calendarSelectionKey {
                let parts = selected.split(separator: "-")
                if parts.count == 3, let day = Int(parts[2]) { anchorDay = day }
            }
            anchorDay = min(max(anchorDay, 1), dim)
            candidateDays.append((displayed.year, displayed.month, anchorDay))
            // 网页口径：先全部往前（锚点日前一日 → 1 日），再全部往后
            // （锚点日后一日 → 月末日），不按距离交替。
            var backwardDay = anchorDay - 1
            while backwardDay >= 1 {
                candidateDays.append((displayed.year, displayed.month, backwardDay))
                backwardDay -= 1
            }
            var forwardDay = anchorDay + 1
            while forwardDay <= dim {
                candidateDays.append((displayed.year, displayed.month, forwardDay))
                forwardDay += 1
            }
        }
        for day in candidateDays {
            let counts = calendarDayCounts(year: day.year, month: day.month, day: day.day)
            if counts.published + counts.unpublished > 0 {
                pendingStepFollow = false
                selectDay(key: BearyBeijingDay.dayKey(year: day.year, month: day.month, day: day.day))
                return true
            }
        }
        pendingStepFollow = false
        return true
    }

    /// 第 4 项 calFixSel 通用守卫：选中日当月计数为 null（days 缺该日）
    /// 或 0 时不再触发跳转/取消（2026-11-04 不跳日口径：只清挂起、返回 false，
    /// 调用方走正常重载，面板显示该天空态）；计数 > 0 时不触发并清挂起。
    /// 月份缓存缺失时挂起并补拉，到达后由 fetchCalendarMonth 回包重试。
    /// 返回值现恒为 false（历史跳转/取消语义已随不跳日口径删除）。
    @discardableResult
    func checkFixSelForSelectedDay() -> Bool {
        guard selectedTagFilter == nil else { return false }
        guard let key = selectedDayKey else {
            pendingFixSelCheck = false
            return false
        }
        guard let (year, month, day) = BearyBeijingDay.parseDayKey(key) else {
            pendingFixSelCheck = false
            return false
        }
        let monthKey = BearyBeijingDay.monthKey(year: year, month: month)
        guard calendarCache[monthKey] != nil else {
            // 月份已失败则不再补拉（避免失败回包 → 守卫 → 再补拉的死循环）：
            // 挂起清掉、保留选区，统计行重试入口会重新拉取该月。
            if calendarFailed.contains(monthKey) {
                pendingFixSelCheck = false
                return false
            }
            pendingFixSelCheck = true
            fetchCalendarMonth(key: monthKey)
            return false
        }
        let counts = calendarDayCounts(year: year, month: month, day: day)
        if counts.published + counts.unpublished > 0 {
            pendingFixSelCheck = false
            return false
        }
        // 2026-11-04 不跳日口径：空日不跳转、不清选区，只清挂起、返回 false。
        pendingFixSelCheck = false
        return false
    }

    /// 第 2 项 A 初次进入 / 下拉刷新守卫（checkFixSel 的同月口径、
    /// 但走独立挂起标志 pendingEntryJumpCheck，不碰 pendingFixSelCheck）：
    /// 2026-11-04 不跳日口径：选中日当月计数 0 时不再跳转/取消，只清挂起、
    /// 返回 false（调用方走正常重载，面板显示该天空态）；计数 > 0 不动。
    /// 缓存缺失时挂起并补拉该月，到达后由 fetchCalendarMonth 回包的本守卫
    /// 分支重试；月份已失败时清挂起、保留选区（与 checkFixSel 同口径，
    /// 防失败回包 → 守卫 → 再补拉死循环）。返回值现恒为 false。
    /// 翻页路径永不调用本函数（翻页全空保留原选区）。
    @discardableResult
    func checkEntryJumpForSelectedDay() -> Bool {
        guard selectedTagFilter == nil else { return false }
        guard let key = selectedDayKey else {
            pendingEntryJumpCheck = false
            return false
        }
        guard let (year, month, day) = BearyBeijingDay.parseDayKey(key) else {
            pendingEntryJumpCheck = false
            return false
        }
        let monthKey = BearyBeijingDay.monthKey(year: year, month: month)
        guard calendarCache[monthKey] != nil else {
            if calendarFailed.contains(monthKey) {
                pendingEntryJumpCheck = false
                return false
            }
            pendingEntryJumpCheck = true
            fetchCalendarMonth(key: monthKey)
            return false
        }
        let counts = calendarDayCounts(year: year, month: month, day: day)
        if counts.published + counts.unpublished > 0 {
            pendingEntryJumpCheck = false
            return false
        }
        // 2026-11-04 不跳日口径：空日不跳转、不清选区，只清挂起、返回 false。
        pendingEntryJumpCheck = false
        return false
    }

    /// 翻页目标：按模式与步长算出目标锚点/月份（含不翻进未来的守卫），
    /// 不改状态；stepCalendar 与跟手横滑预览共用。nil = 此方向不可翻。
    func steppedCalendarTarget(delta: Int) -> (anchor: (year: Int, month: Int, day: Int)?, displayed: (year: Int, month: Int)?)? {
        var targetAnchor = calendarAnchor
        var targetDisplayed = calendarDisplayedMonth
        switch calendarMode {
        case .week:
            // 翻周基准 = 当前显示周的锚点 calendarAnchor（renderCalendar
            // 按它画周），锚点缺失时才回落点选日。不能以点选日为基准：
            // 翻进无篇的空周时选区跟随保留原选中日（tryStepFollowSelection
            // 全无有篇日不清选区），再左滑会拿旧选中日重复算出同一周，
            // 永远翻不过去（2026-12-21 151 真机：选中 11月4日、周条停在
            // 11月8–14日，左滑一直这几天）。
            var base = calendarAnchor
            if base == nil, let selected = selectedDayKey {
                base = BearyBeijingDay.parseDayKey(selected)
            }
            guard let base = base else { return nil }
            // 下一周不许翻进未来：已是本周时 next 按钮本身已禁用，此处再拦一道。
            if delta > 0 {
                guard let weekStart = BearyBeijingDay.weekStartOf(year: base.year, month: base.month, day: base.day) else { return nil }
                if isCurrentWeek(weekStart: weekStart) { return nil }
            }
            guard let moved = BearyBeijingDay.shifted(year: base.year, month: base.month, day: base.day, byDays: delta * 7) else { return nil }
            targetAnchor = moved
        case .month:
            guard let displayed = calendarDisplayedMonth else { return nil }
            if delta > 0 && isCurrentMonth(displayed: displayed) { return nil }
            guard let moved = BearyBeijingDay.shiftedMonth(year: displayed.year, month: displayed.month, byMonths: delta) else { return nil }
            targetDisplayed = moved
        }
        return (targetAnchor, targetDisplayed)
    }

    func stepCalendar(delta: Int) {
        guard let target = steppedCalendarTarget(delta: delta) else { return }
        // 64 包反馈修（第 7 项）：翻页不再走 performCalendarTransition——旧路径先整卡
        // 淡出 + 横移、再淡回并重挂 tableHeaderView，表头整块（时间线顶部到日历图底部）
        // 肉眼可见闪一下；翻页只外科更新日历网格内容：锚点/月份直改、网格重渲（复用
        // 的日期钮不重播动效）、表头高度同步直设（refreshHeaderHeight 本就无动画），
        // 头部、统计、日历容器节点不重建、不重播动效。视图切换（周/月）仍走过渡动画。
        calendarAnchor = target.anchor
        calendarDisplayedMonth = target.displayed
        // 第 3 项：锚点改完即挂起跟随；缓存已齐时当场跟随，
        // 未齐时月份到达后在 fetchCalendarMonth 回包里跟随。
        if selectedTagFilter != nil { tagDayKey = nil }
        if selectedTagFilter == nil, selectedDayKey != nil {
            pendingStepFollow = true
        }
        fetchCalendarMonthsForCurrentView()
        if pendingStepFollow {
            _ = tryStepFollowSelection()
        }
        refreshHeaderHeight()
    }

    /// 点年月标题出选择日期弹窗（2026-12-13 Li 定，替长按拖动改年月）：
    /// 滚轮选年月日，初始值对齐标题年月（选中日在标题月内用选中日，
    /// 不在则用锚点号数截到月末），上限今天（未来日格子禁用同口径，
    /// 不选未来空日）。完成即切到该日：先同步锚点与显示月再 selectDay
    /// （同 goToToday 路径，月模式标题才跟得上），月份数据随切日补拉。
    /// 下滑/点外关闭不改任何状态（无取消钮，弹窗定版）。
    func presentCalendarDatePicker() {
        guard let today = BearyBeijingDay.todayComponents(),
              let todayDate = BearyBeijingDay.date(year: today.year, month: today.month, day: today.day) else { return }
        let titleYearMonth: (year: Int, month: Int)?
        switch calendarMode {
        case .week:
            titleYearMonth = calendarAnchor.map { (year: $0.year, month: $0.month) }
        case .month:
            titleYearMonth = calendarDisplayedMonth
        }
        var initial = today
        if let title = titleYearMonth {
            var day = calendarAnchor?.day ?? today.day
            if let selected = calendarSelectionKey {
                if let (year, month, selectedDay) = BearyBeijingDay.parseDayKey(selected),
                   year == title.year, month == title.month {
                    day = selectedDay
                }
            }
            let dim = BearyBeijingDay.daysInMonth(year: title.year, month: title.month) ?? 28
            initial = (year: title.year, month: title.month, day: min(day, dim))
            // 标题在未来月（横滑翻过头）时初始值夹回今天，不超上限。
            if let initialNumber = BearyBeijingDay.dayNumber(year: initial.year, month: initial.month, day: initial.day),
               let todayNumber = BearyBeijingDay.dayNumber(year: today.year, month: today.month, day: today.day),
               initialNumber > todayNumber {
                initial = today
            }
        }
        guard let initialDate = BearyBeijingDay.date(year: initial.year, month: initial.month, day: initial.day) else { return }
        let picker = BearyCalendarDatePickerSheetViewController(initialDate: initialDate, maximumDate: todayDate)
        picker.onPick = { [weak self] picked in
            guard let self else { return }
            // 滚轮日期按北京日界读年月日，与日历格子同一口径，不差一天。
            let comps = BearyBeijingDay.calendar.dateComponents([.year, .month, .day], from: picked)
            guard let year = comps.year, let month = comps.month, let day = comps.day else { return }
            self.pendingStepFollow = false
            self.calendarAnchor = (year: year, month: month, day: day)
            self.calendarDisplayedMonth = (year: year, month: month)
            if self.selectedTagFilter != nil { self.tagDayKey = nil }
            self.selectDay(key: BearyBeijingDay.dayKey(year: year, month: month, day: day))
            self.fetchCalendarMonthsForCurrentView()
            self.restoreChromeAfterTimelineAction()
        }
        BearySystemSheet.present(picker, from: self)
    }

    /// C10 “今”钮显隐：显示月份/周不含今天，或选中日不是今天时浮现；
    /// 回到今天后 renderCalendar 重算即隐藏。只读 anchor/displayed/
    /// selected，不改任何已有状态；renderCalendar 是唯一漏斗（翻页、
    /// 切换视图、月份回包、点选日全经此），故挂在末尾即全覆盖。
    func updateCalendarTodayButton() {
        guard let today = BearyBeijingDay.todayComponents(timeZone: .current) else {
            calendarCard.setTodayButtonVisible(false)
            return
        }
        let todayKey = BearyBeijingDay.dayKey(year: today.year, month: today.month, day: today.day)
        let containsToday: Bool
        switch calendarMode {
        case .week:
            if let anchor = calendarAnchor,
               let weekStart = BearyBeijingDay.weekStartOf(year: anchor.year, month: anchor.month, day: anchor.day) {
                containsToday = isCurrentWeek(weekStart: weekStart)
            } else {
                containsToday = false
            }
        case .month:
            if let displayed = calendarDisplayedMonth {
                containsToday = isCurrentMonth(displayed: displayed)
            } else {
                containsToday = false
            }
        }
        var focusKey = calendarSelectionKey
        if selectedTagFilter != nil, focusKey == nil, let anchor = calendarAnchor {
            focusKey = BearyBeijingDay.dayKey(year: anchor.year, month: anchor.month, day: anchor.day)
        }
        calendarCard.setTodayButtonVisible(!containsToday || focusKey != todayKey)
    }

    /// C10 回到今天：先把锚点与显示月归到今天（月视图下 selectDay
    /// 的同日分支不碰 displayed 月，光调它回不到当月；周视图下
    /// selectDay 本就同步锚点，此处同值无害），再复用 selectDay 切日
    /// + 补拉当月圆点，不另写切日路径。切日动效即现有口径：网格复用
    /// 钮不重播错峰、新格子走既有 0.26s / 0.03 步进错峰，不另加转场动画（翻页
    /// 64 包反馈修已定“只外科更新网格、不整卡转场”）。
    /// 手动点“今”作废翻页跟随挂起（与手动点选日作废定位挂起同口径），
    /// 防在途月份回包把选区跟回旧视图；reload 守卫挂起不动，与点选
    /// 当日格子同语义（见未决风险）。
    func goToToday() {
        guard let today = BearyBeijingDay.todayComponents(timeZone: .current) else { return }
        calendarCard.prepareReturnToToday()
        pendingStepFollow = false
        calendarAnchor = (year: today.year, month: today.month, day: today.day)
        calendarDisplayedMonth = (year: today.year, month: today.month)
        if selectedTagFilter != nil { tagDayKey = nil }
        selectDay(key: BearyBeijingDay.dayKey(year: today.year, month: today.month, day: today.day))
        fetchCalendarMonthsForCurrentView()
        restoreChromeAfterTimelineAction()
    }
}

// MARK: - 选择日期弹窗（点年月标题出，滚轮选年月日）

/// 选择日期底 sheet：标题＋滚轮日期＋完成钮，走 BearySystemSheet
/// 悬浮弹窗（无取消钮，弹窗定版：下滑/点外关闭不改状态）。滚轮固定
/// 北京日界（calendar/timeZone 与 BearyBeijingDay 同口径），选完回传
/// Date，年月日换算归调用方。
final class BearyCalendarDatePickerSheetViewController: UIViewController, BearySystemSheetSizing {
    var onPick: ((Date) -> Void)?
    var includesTime = false

    private let initialDate: Date
    private let maximumDate: Date
    private let timeZone: TimeZone
    private let titleLabel = UILabel()
    private let datePicker = UIDatePicker()
    private let doneButton = BearyButton.sheetPrimary()
    private let scrollView = UIScrollView()
    private let scrollContentView = UIView()

    init(initialDate: Date, maximumDate: Date, timeZone: TimeZone = BearyBeijingDay.calendar.timeZone) {
        self.initialDate = initialDate
        self.maximumDate = maximumDate
        self.timeZone = timeZone
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        BearySheetChrome.applyTopCorners(to: view)

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.contentInsetAdjustmentBehavior = .never
        view.addSubview(scrollView)
        scrollContentView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(scrollContentView)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.text = includesTime ? NSLocalizedString("composer.date_time.title", comment: "")
            : NSLocalizedString("timeline.date_picker.title", comment: "")
        BearySheetChrome.configureTitle(titleLabel)
        titleLabel.numberOfLines = 0
        scrollContentView.addSubview(titleLabel)

        datePicker.translatesAutoresizingMaskIntoConstraints = false
        datePicker.datePickerMode = includesTime ? .dateAndTime : .date
        datePicker.preferredDatePickerStyle = includesTime ? .inline : .wheels
        var pickerCalendar = BearyBeijingDay.calendar
        pickerCalendar.timeZone = timeZone
        pickerCalendar.locale = BearyLocalizedDate.locale
        datePicker.calendar = pickerCalendar
        // 滚轮年月跟 App 语言档（标题/完成钮已跟），不走系统语言。
        datePicker.locale = BearyLocalizedDate.locale
        datePicker.timeZone = timeZone
        datePicker.maximumDate = maximumDate
        datePicker.date = initialDate
        datePicker.accessibilityLabel = titleLabel.text
        scrollContentView.addSubview(datePicker)

        doneButton.translatesAutoresizingMaskIntoConstraints = false
        doneButton.setTitle(NSLocalizedString("common.done", comment: ""), for: .normal)
        doneButton.addTarget(self, action: #selector(didTapDone), for: .touchUpInside)
        doneButton.bearyAddPressFeedback()
        let buttonRow = UIStackView(arrangedSubviews: [doneButton])
        buttonRow.translatesAutoresizingMaskIntoConstraints = false
        buttonRow.axis = .horizontal
        buttonRow.spacing = BearySpace.md
        buttonRow.distribution = .fillEqually
        let actionScroll = BearySettingsActionSizing.scrollableActions(buttonRow, in: view)
        BearySettingsActionSizing.preferVisibleHeader(scrollView)

        // Keep the native wheels intact; when the sheet is capped in landscape
        // or large text, the title/wheels scroll while Done stays reachable.
        let scrollBottom = scrollView.bottomAnchor.constraint(equalTo: actionScroll.topAnchor)
        scrollBottom.priority = UILayoutPriority(rawValue: 999)
        SheetScrollPin.pin(scrollView: scrollView, contentView: scrollContentView, in: view, bottom: scrollBottom)
        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: scrollContentView.topAnchor, constant: BearySheetChrome.titleTopInset),
            titleLabel.leadingAnchor.constraint(equalTo: scrollContentView.leadingAnchor, constant: BearySpace.lg),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: scrollContentView.trailingAnchor, constant: -BearySpace.lg),
            datePicker.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: BearySpace.sm),
            datePicker.centerXAnchor.constraint(equalTo: scrollContentView.centerXAnchor),
            datePicker.leadingAnchor.constraint(greaterThanOrEqualTo: scrollContentView.leadingAnchor, constant: BearySpace.lg),
            datePicker.trailingAnchor.constraint(lessThanOrEqualTo: scrollContentView.trailingAnchor, constant: -BearySpace.lg),
            datePicker.bottomAnchor.constraint(equalTo: scrollContentView.bottomAnchor, constant: -BearySpace.md),
            actionScroll.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: BearySpace.lg),
            actionScroll.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -BearySpace.lg),
            doneButton.heightAnchor.constraint(greaterThanOrEqualToConstant: BearySettingsActionSizing.single),
        ])
        // 底锚等式 900＋不等式 required 兜底（ConfirmSheet 同款）：
        // 原只有 <= 不等式，整 view fitting 欠定且公式再加
        // padding+safe 双计，真机完成钮下多约 55 空白。
        let buttonBottom = actionScroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -BearySystemSheet.contentBottomPadding)
        buttonBottom.priority = UILayoutPriority(rawValue: 900)
        buttonBottom.isActive = true
        actionScroll.bottomAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -BearySystemSheet.contentBottomPadding).isActive = true
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updatePreferredContentSize()
    }

    func updatePreferredContentSize(extraBottomInset: CGFloat = 0) {
        // 分段量高（标题＋滚轮＋完成钮）＋顶距/段距/底边距＋安全区
        // 只计一次；不再整 view fitting 后再加 padding+safe 双计
        // （整 view 底锚已含底边距与安全区）。底空白 8＋16＝24。
        BearySystemSheet.applyFittingContentSize(
            for: self,
            segments: [BearySystemSheet.FittingSegment(scrollContentView),
                       BearySystemSheet.FittingSegment(doneButton, widthInset: BearySpace.lg * 2)],
            bottomPadding: BearySystemSheet.contentBottomPadding,
            extraBottomInset: extraBottomInset
        )
    }

    @objc private func didTapDone() {
        let picked = datePicker.date
        dismiss(animated: BearyMotion.animated(true)) { [weak self] in
            self?.onPick?(picked)
        }
    }
}
