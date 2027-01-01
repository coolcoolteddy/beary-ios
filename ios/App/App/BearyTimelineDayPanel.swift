import UIKit

// O-2 拆分：时间线当日面板（自 BearyTimelineViewController.swift 纯搬移，零行为变化）

extension BearyTimelineViewController {

    // MARK: - 当日面板（TL-7/TL-8）

    /// A result from the just-completed background read, not an arbitrary
    /// memory cache. nil entries is a completed read with no readable day.
    private struct FreshDayDiskRead {
        let accountId: Int
        let fingerprint: String
        let entries: [Entry]?

        func matchesCurrentFile(key: String) -> Bool {
            BearyEntrySyncStore.dayFileFingerprint(accountId: accountId, dayKey: key) == fingerprint
        }
    }


    /// 切日入场队列装填（预览定版③）：按当日面板分区在当前分区表里
    /// 的真实序号装填——置顶区在时面板不在第 0 组，旧写法写死 section 0
    /// 会把入场播到置顶行上、面板行反而瞬时出现。面板行以分区 entries
    /// 为准（置顶／暗格篇已在 buildSections 摘出面板，不占队列）。
    func armDaySwitchStagger() {
        guard UIAccessibility.isReduceMotionEnabled == false else { return }
        let sections = currentSections()
        guard let panelIndex = dayPanelSectionIndex(in: sections) else { return }
        daySwitchStagger = Dictionary(uniqueKeysWithValues: sections[panelIndex].entries.indices.map {
            (tableIndexPath(forEntryRow: $0, section: panelIndex), $0)
        })
        daySwitchGeneration = staggerGeneration
        daySwitchTitleFade = true
    }

    /// 审计四轮增量 06：缓存命中面板（内存命中与落盘回填后共用）——
    /// 整表重载仍保留：换日整表重载是 66 包闪退修法，缓存使重载直接渲染
    /// 出数据，不再有“空面板等网络”的白屏，时间线行因数据未变不闪
    /// （reloadData 本身不播入场动效；新面板行走 N3 错峰）。
    /// 后台静默刷新：不清面板、不闪，数据变了才对齐（见回包分支）。
    private func showCachedDayPanel(entries: [Entry], key: String, reduceMotion: Bool,
                                    freshDisk: FreshDayDiskRead? = nil) {
        dayEntries = entries
        dayEntriesKey = key
        dayState = .loaded
        if reduceMotion == false {
            armDaySwitchStagger()
        }
        let renderedVersion = dayPanelMutationVersion
        let renderedSeq = dayLoadSeq
        let renderedEpoch = BearyAPI.shared.authEpoch
        tableView.reloadData()
        updateChrome()
        refreshHeaderHeight()
        guard selectedDayKey == key, dayLoadSeq == renderedSeq,
              BearyAPI.shared.authEpoch == renderedEpoch else { return }
        let usableDisk = dayPanelMutationVersion == renderedVersion ? freshDisk : nil
        fetchDayEntries(key: key, clear: false, freshDisk: usableDisk,
                        alreadyPaintedFreshDisk: usableDisk != nil)
    }

    /// 审计四轮增量 06：缓存未命中面板（与缓存命中分支对称抽出）——
    /// 切日闪退修：换日分支不再走 reloadSections——点按驱动的更新
    /// 上下文里分段数守卫也挡不住 UIKit Invalid Batch Updates，改整表重载。
    /// N3：换日回包到达时给新行错峰（见 fetchDayEntries 回包分支）。
    private func showNetworkDayPanel(key: String, reduceMotion: Bool,
                                     freshDisk: FreshDayDiskRead? = nil) {
        let renderedVersion = dayPanelMutationVersion
        let renderedSeq = dayLoadSeq
        let renderedEpoch = BearyAPI.shared.authEpoch
        tableView.reloadData()
        updateChrome()
        refreshHeaderHeight()
        guard selectedDayKey == key, dayLoadSeq == renderedSeq,
              BearyAPI.shared.authEpoch == renderedEpoch else { return }
        if reduceMotion == false {
            daySwitchTitleFade = true
        }
        daySwitchArrivalKey = key
        let usableDisk = dayPanelMutationVersion == renderedVersion ? freshDisk : nil
        fetchDayEntries(key: key, clear: true, freshDisk: usableDisk,
                        alreadyPaintedFreshDisk: false)
    }

    func didSelectCalendarDay(_ day: BearyCalendarDay) {
        if selectedTagFilter != nil, !day.isEnabled { return }
        selectDay(key: day.key)
    }

    /// 热力图点某天 → 时间线跳到该日（公开入口，容器在切页之后调；视图已加载）。
    func openDay(key: String) {
        guard let anchor = BearyBeijingDay.parseDayKey(key) else { return }
        // Match explicit date-picker navigation: move the calendar even when
        // the current tag contains no entry on this day. Never broaden a book,
        // tag, or privacy scope to make an external date appear selectable.
        pendingStepFollow = false
        calendarAnchor = anchor
        calendarDisplayedMonth = (anchor.year, anchor.month)
        if selectedTagFilter != nil { tagDayKey = nil }
        selectDay(key: key)
        fetchCalendarMonthsForCurrentView()
        if selectedTagFilter != nil, tagDayKey != key {
            tableView.setContentOffset(CGPoint(x: 0, y: -tableView.adjustedContentInset.top), animated: false)
        }
        restoreChromeAfterTimelineAction()
    }

    /// TL-8：点已选中日不取消筛选，只重渲 + 重拉当日；
    /// E4-5：同日在途拉取未完成时不重复发请求。
    func selectDay(key: String) {
        if let tag = selectedTagFilter {
            guard validTagFilterSnapshot(tag: tag)?.complete == true,
                  let index = currentSections().firstIndex(where: { $0.dayKey == key }),
                  let anchor = BearyBeijingDay.parseDayKey(key),
                  index < tableView.numberOfSections, tableView.numberOfRows(inSection: index) > 0,
                  tagDayCounts?[key] != nil else {
                renderCalendar()
                return
            }
            pendingStepFollow = false
            tagDayKey = key
            calendarAnchor = anchor
            calendarDisplayedMonth = (anchor.year, anchor.month)
            renderCalendar()
            refreshHeaderHeight()
            tableView.scrollToRow(at: IndexPath(row: 0, section: index), at: .top,
                                  animated: !UIAccessibility.isReduceMotionEnabled)
            return
        }
        // 80 包 A2-3③：切日先清错峰队列并 +1 代际，旧队列条目不得在新日数据行上重播。
        staggerGeneration += 1
        clearStaggerEntries()
        // R15 P2-7：点日期即准备数据——动画开始前同步发起后台磁盘预读
        // （内存命中 / 已在途 / 非全部档时内部直接返回），退场动画与取数
        // 并行，不再等 0.18s 退场完成才在提交里碰磁盘；减动效 / 无可见旧行 /
        // 无旧面板时直接提交的路径同样先预读，无等待。
        prepareDayEntriesInBackground(key: key)
        // 6A 定位守卫：定位触发的切日保留 pending；用户手动切日即作废 pending。
        if locateDaySelection {
            locateDaySelection = false
        } else {
            pendingLocateEntryId = nil
            pendingLocateDayKey = nil
        }
        // 点选同步 calendarAnchor（网页周视图点选口径；此前点选不更新
        // 锚点是 bug：翻周基点会落在旧锚点而非点选日）。解析失败时不动锚点。
        // 重复点选同日也同步（修锚点漂移后重拍即回正）。
        if let anchor = BearyBeijingDay.parseDayKey(key) {
            calendarAnchor = anchor
        }
        if key == selectedDayKey {
            renderCalendar()
            // 本批 4b：打开当天面板不再整表 reloadData（已有时间线行会跟着重播/闪）——
            // 分区结构不变时只以 .fade 重载当日面板分区，守卫失败才回落整表。
            if !reloadDayPanelSectionIfStable() {
                tableView.reloadData()
            }
            fetchDayEntries(key: key, clear: false)
            return
        }
        let hadPanel = selectedDayKey != nil
        // 换日定向滑入：以新旧选中日比较定方向——新日更早往下翻、更晚往上翻；
        // 无旧面板（首次）或减动效时不滑，沿用旧错峰入场。方向存在本轮 selectDay
        // 的状态里，提交（缓存／落盘／网络）与回包到达分支共用；下一轮 selectDay
        // 开头经 clearStaggerEntries 清掉。
        daySwitchSlideDirection = {
            guard UIAccessibility.isReduceMotionEnabled == false,
                  hadPanel, let oldKey = selectedDayKey, key != oldKey else { return nil }
            return key < oldKey ? .earlier : .later
        }()
        selectedDayKey = key
        renderCalendar()
        // N3：换日时日历标题淡入（仅非减动效；只动标题 alpha，不动高度）。
        if UIAccessibility.isReduceMotionEnabled == false && tableView.window != nil {
            calendarCard.fadeTitleForDaySwitch()
        }
        // N2+N3 换日提交：缓存命中即时显示 + 后台静默刷新；未命中走旧路
        // （先整表重载空面板、再等网络回包）。提交只执行一次：退场动画
        // 完成时若代际已变（用户又切了新日 / 清了选区），本次提交作废，
        // 由更新的 selectDay / 清选区流程接管，避免旧日数据盖掉新日。
        let switchGeneration = staggerGeneration
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        let commitDaySwitch = { [weak self] in
            guard let self = self, self.staggerGeneration == switchGeneration, self.selectedDayKey == key else { return }
            // 缓存分两层：内存命中即时显示；点按时 prepareDayEntriesInBackground
            //（R15 P2-7）已在后台预读落盘，退场动画期间回填内存，提交时多半
            // 已命中；仍未命中时落盘读改异步（审计四轮增量 06 的 dayDiskReadQueue），
            // 回主线程复核通过才回填内存并按命中同款处理 + 静默刷新。
            // JSON 读取与解码不在主线程；只复核现有文件指纹。
            if let cached = self.dayEntriesCache[key] {
                self.showCachedDayPanel(entries: cached, key: key, reduceMotion: reduceMotion)
            } else {
                // 审计四轮增量 06：内存未命中时落盘读改异步——Data(contentsOf:)
                // ＋JSON 解码不再占切日首帧。面板先不动（旧日行已退场淡出），
                // 读完回主线程复核代次/选中日/账号，通过才回填内存并按命中/
                // 未命中分流；期间用户又切日/清选区/切号（同样 +1 代际），
                // 过期结果直接丢弃，由新的 selectDay 流程接管。
                let requestAccountId = SessionManager.shared.currentUser?.id
                let requestEpoch = BearyAPI.shared.authEpoch
                let sourceOwner = BearyBookmarkStore.currentOwner()
                let requestDaySeq = self.dayLoadSeq
                let requestMutation = self.dayPanelMutationVersion
                let requestCacheVersion = self.dayCacheVersions[key] ?? 0
                let localGuest = requestAccountId == nil && !SessionManager.shared.hasPriorSession
                let readAccountId = requestAccountId ?? (localGuest ? BearySampleDiaries.guestAccountId : nil)
                self.dayDiskReadQueue.async { [weak self] in
                    let freshDisk = readAccountId.map { uid in
                        let fingerprint = BearyEntrySyncStore.dayFileFingerprint(accountId: uid, dayKey: key)
                        return FreshDayDiskRead(accountId: uid, fingerprint: fingerprint,
                                                entries: BearyEntrySyncStore.loadDay(accountId: uid, dayKey: key))
                    }
                    DispatchQueue.main.async { [weak self] in
                        guard let self = self,
                              self.staggerGeneration == switchGeneration,
                              self.selectedDayKey == key,
                              self.dayLoadSeq == requestDaySeq,
                              SessionManager.shared.currentUser?.id == requestAccountId,
                              BearyAPI.shared.authEpoch == requestEpoch else { return }
                        let stillLocalGuest = requestAccountId == nil && !SessionManager.shared.hasPriorSession
                        // Recheck the physical day before publishing any worker
                        // bytes. A delete, lock or sync write can precede its UI
                        // notification; in that interval model versions alone
                        // cannot justify showing the captured snapshot.
                        if let disk = freshDisk, !disk.matchesCurrentFile(key: key) {
                            self.showNetworkDayPanel(key: key, reduceMotion: reduceMotion)
                            return
                        }
                        guard self.dayPanelMutationVersion == requestMutation,
                              (self.dayCacheVersions[key] ?? 0) == requestCacheVersion,
                              localGuest == stillLocalGuest else {
                            // A concurrent cache/model write won. The captured
                            // bytes are no longer usable as the refresh source.
                            // Preserve the normal live-refresh path.
                            if let cached = self.dayEntriesCache[key] {
                                self.showCachedDayPanel(entries: cached, key: key, reduceMotion: reduceMotion)
                            } else {
                                self.showNetworkDayPanel(key: key, reduceMotion: reduceMotion)
                            }
                            return
                        }
                        if let disk = freshDisk?.entries {
                            self.registerFooterCorpus(entries: disk, owner: sourceOwner)
                            self.dayEntriesCache[key] = disk
                            self.showCachedDayPanel(entries: disk, key: key, reduceMotion: reduceMotion,
                                                    freshDisk: freshDisk)
                        } else {
                            self.showNetworkDayPanel(key: key, reduceMotion: reduceMotion,
                                                     freshDisk: freshDisk)
                        }
                    }
                }
            }
        }
        // N3：旧日卡片退场（仅非减动效、表已入窗、旧面板存在且有可见行时）：
        // 只动面板分区可见行（alpha 淡出 + 沿滑入方向滑出，transform/opacity，
        // 严禁逐帧改 height）；退场与滑入同向：更早的日子往下翻，旧行向上滑出；
        // 更晚的日子往上翻，旧行向下滑出。退场完成才提交新日，
        // 减动效 / 无可见旧行时直接提交、无动画。
        if reduceMotion == false, tableView.window != nil, hadPanel {
            let exitingCells = tableView.visibleCells.filter { cell in
                guard let path = tableView.indexPath(for: cell) else { return false }
                return isDayPanelSection(path.section, in: currentSections())
            }
            if exitingCells.isEmpty == false {
                // 预览定版③：旧行沿入场反方向移 12pt 淡出（micro），
                // 新行自 ±12pt 淡入（normal），进退同距、方向可逆。
                let exitY: CGFloat = daySwitchSlideDirection == .later ? BearySpace.md : -BearySpace.md
                UIView.animate(withDuration: BearyMotion.micro, animations: {
                    for cell in exitingCells {
                        cell.alpha = 0
                        cell.transform = CGAffineTransform(translationX: 0, y: exitY)
                    }
                }, completion: { _ in commitDaySwitch() })
                return
            }
        }
        commitDaySwitch()
    }

    /// 6A gotoEntry 落点（自己篇）：按 createdAt 日切到当日面板并滚动高亮。
    /// 已在当日面板里时直接滚，不重拉；无 createdAt 时只在已加载分区里找。
    /// tzName：有则按篇时区定日（日记时区口径），缺省回落 Asia/Shanghai（旧调用方）。
    func locateEntry(entryId: String, createdAt: Int?, tzName: String? = nil) {
        guard let ms = createdAt, let dayKey = BearyBeijingDay.dayKey(ofMs: ms, tzName: tzName) else {
            pendingLocateEntryId = nil
            pendingLocateDayKey = nil
            tryLocateInLoadedSections(entryId: entryId)
            return
        }
        if dayEntriesKey == dayKey, dayEntries.contains(where: { $0.id == entryId }) {
            pendingLocateEntryId = nil
            pendingLocateDayKey = nil
            scrollToEntryRow(section: 0, row: dayEntries.firstIndex(where: { $0.id == entryId }) ?? 0, entryId: entryId)
            return
        }
        // 引用点按快路径：已加载时间线分区里已有该篇时直接滚，不再切日重拉；
        // 切日才走 selectDay → fetchDayEntries（1 次往返）。日历选区保持原选区不变，
        // 落点行与高亮与旧路径一致；同时清掉旧定位挂起，避免前一次切日请求的回包
        // 把用户拽回旧目标（快速连点两篇引用时）。
        if tryLocateInLoadedSections(entryId: entryId) {
            pendingLocateEntryId = nil
            pendingLocateDayKey = nil
            return
        }
        pendingLocateEntryId = entryId
        pendingLocateDayKey = dayKey
        locateDaySelection = true
        selectDay(key: dayKey)
    }

    /// 6A：当日回包尾部消费定位挂起（只消费一次；找不到时静默停在当日）。
    func consumePendingLocate() {
        guard let target = pendingLocateEntryId else { return }
        pendingLocateEntryId = nil
        pendingLocateDayKey = nil
        if let row = dayEntries.firstIndex(where: { $0.id == target }) {
            scrollToEntryRow(section: 0, row: row, entryId: target)
            return
        }
        tryLocateInLoadedSections(entryId: target)
    }

    /// 6A：在已加载全部分区里找目标行（时间线分区兜底），找到即滚动高亮并返回 true。
    func tryLocateInLoadedSections(entryId: String) -> Bool {
        let sections = currentSections()
        for (sectionIndex, section) in sections.enumerated() {
            if let row = section.entries.firstIndex(where: { $0.id == entryId }) {
                scrollToEntryRow(section: sectionIndex, row: row, entryId: entryId)
                return true
            }
        }
        return false
    }

    func detailRow(for entryId: String) -> IndexPath? {
        let sections = currentSections()
        let occurrence = detailOccurrence.flatMap { $0.id == entryId ? $0.dayKey : nil }
        let visible = Set(tableView.indexPathsForVisibleRows ?? [])
        var fallback: IndexPath?
        for (section, group) in sections.enumerated() {
            guard let row = group.entries.firstIndex(where: { $0.id == entryId }) else { continue }
            let path = tableIndexPath(forEntryRow: row, section: section)
            if group.dayKey == occurrence { return path }
            if visible.contains(path), fallback == nil { fallback = path }
        }
        return occurrence == nil ? fallback : nil
    }

    func detailReturnAnchor(for entryId: String) -> CGFloat? {
        tableView.layoutIfNeeded()
        guard let path = detailRow(for: entryId) else { return nil }
        detailOccurrence = (entryId, currentSections()[path.section].dayKey)
        return tableView.rectForRow(at: path).minY - tableView.contentOffset.y
    }

    func restoreDetailReturnAnchor(entryId: String, viewportOffset: CGFloat) {
        defer { if detailOccurrence?.id == entryId { detailOccurrence = nil } }
        guard !tableView.isTracking, !tableView.isDragging, !tableView.isDecelerating else { return }
        tableView.layoutIfNeeded()
        guard let path = detailRow(for: entryId) else { return }
        BearyScrollAnchor.restoreDetailReturn(in: tableView, rowTop: tableView.rectForRow(at: path).minY,
                                              viewportOffset: viewportOffset)
    }

    /// 6A：滚动到指定行并闪一下。先等重载落定再滚；高亮等滚动动画
    /// 真正结束才播（scrollViewDidEndScrollingAnimation 消费挂起），
    /// 不在下一 runloop 就闪——远行时高亮会在滚动中播完。减动效
    /// 无滚动动画，落定后直接消费。
    func scrollToEntryRow(section: Int, row: Int, entryId: String) {
        let sections = currentSections()
        guard section < sections.count, row < sections[section].entries.count else { return }
        let path = tableIndexPath(forEntryRow: row, section: section)
        let animated = UIAccessibility.isReduceMotionEnabled == false
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            let fresh = self.currentSections()
            guard section < fresh.count, row < fresh[section].entries.count else { return }
            self.locateHighlightGeneration += 1
            let generation = self.locateHighlightGeneration
            self.pendingLocateHighlight = (path: path, entryId: entryId, generation: generation)
            self.tableView.scrollToRow(at: path, at: .middle, animated: animated)
            if animated {
                // 兜底：已在位无滚动动画、或动画被打断时 delegate 不回调。
                // 只在确认静止（呈现 offset 与模型一致、非拖动/减速）且
                // 目标行可见时消费；仍在滚则续等，有限次后作废不误闪。
                self.scheduleLocateHighlightFallback(generation: generation, attemptsLeft: 6)
            } else {
                DispatchQueue.main.async { [weak self] in
                    self?.consumePendingLocateHighlight(generation: generation)
                }
            }
        }
    }

    private func scheduleLocateHighlightFallback(generation: Int, attemptsLeft: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, self.pendingLocateHighlight?.generation == generation else { return }
            let presentationY = self.tableView.layer.presentation()?.bounds.origin.y
                ?? self.tableView.contentOffset.y
            let settled = !self.tableView.isDragging && !self.tableView.isDecelerating
                && abs(presentationY - self.tableView.contentOffset.y) < 0.5
            let targetVisible = self.pendingLocateHighlight.map {
                self.tableView.indexPathsForVisibleRows?.contains($0.path) == true
            } ?? false
            if settled, targetVisible {
                self.consumePendingLocateHighlight(generation: generation)
            } else if attemptsLeft > 0 {
                self.scheduleLocateHighlightFallback(generation: generation,
                                                     attemptsLeft: attemptsLeft - 1)
            }
            // 耗尽只停轮询、保留挂起等滚动结束回调（长距离滚动可能
            // 超过兜底窗）；用户拖动/新定位会作废，不误闪。
        }
    }

    /// 消费定位高亮挂起（只消费一次）：重取 cell 并核 entryId 一致、
    /// 行在可见区内才闪，防复用错行/已滚走误闪。
    func consumePendingLocateHighlight(generation: Int? = nil) {
        guard let pending = pendingLocateHighlight else { return }
        if let generation, pending.generation != generation { return }
        pendingLocateHighlight = nil
        guard tableView.indexPathsForVisibleRows?.contains(pending.path) == true,
              let cell = tableView.cellForRow(at: pending.path) as? BearyTimelineCell,
              cell.displayedEntryId == pending.entryId else { return }
        cell.flashHighlight()
        // E3：定位落定后，目标行天气标重播 Lottie（同 key 覆盖层只重播、不重建）。
        // 全站统一彩色动图后各行 configure 已逐行播，不再停其他可见行。
        cell.playWeatherLottie()
    }

    /// 当日面板分区安全重载（行数版）：在分区数守卫之外，再核对表当前已渲染
    /// 的当日面板分区行数与调用方传入的更新前快照一致——日历滑动时当日回包与
    /// 删帖批更新／首屏 diff／换日 reloadData 可能交错，另一路更新还没落定时
    /// 表的已渲染行数与旧快照对不上，此时 reloadSections(面板分区）会触发
    /// Invalid number of rows 闪退（build 137 实测）；行数对不上返回 false，
    /// 调用方回落整表重载。返回 true 表示已分区重载。
    /// - Parameter oldRowCount: 更新前当日面板分区已渲染的行数（条目数）。
    func reloadDayPanelSectionIfRenderedMatches(oldRowCount: Int, with animation: UITableView.RowAnimation) -> Bool {
        guard tableView.window != nil, selectedDayKey != nil else { return false }
        let sections = currentSections()
        guard !sections.isEmpty, tableView.numberOfSections == sections.count else { return false }
        guard let panelIndex = dayPanelSectionIndex(in: sections) else { return false }
        guard tableView.numberOfRows(inSection: panelIndex) == oldRowCount else { return false }
        tableView.reloadSections(IndexSet(integer: panelIndex), with: animation)
        return true
    }

    /// 当日面板分区安全重载：表已入窗、选中日存在、分区数与当前分区数一致
    /// 时才 reloadSections（面板头 + 面板行走 rowAnimation 入场，时间线行不动、
    /// 不重播）；任一条件不满足返回 false，调用方回落 reloadData。
    func reloadDayPanelSectionIfStable() -> Bool {
        guard tableView.window != nil, selectedDayKey != nil else { return false }
        let sections = currentSections()
        guard !sections.isEmpty, tableView.numberOfSections == sections.count else { return false }
        guard let panelIndex = dayPanelSectionIndex(in: sections) else { return false }
        // 行数守卫（与 reloadDayPanelSectionIfRenderedMatches 同理）：表当前
        // 已渲染的当日面板分区行数须与模型一致，否则另一路更新还没落定，
        // 分区重载会 Invalid number of rows——回落整表重载。
        guard tableView.numberOfRows(inSection: panelIndex) == expectedRowCount(for: panelIndex, entriesCount: dayEntries.count) else { return false }
        tableView.reloadSections(IndexSet(integer: panelIndex), with: BearyMotion.rowAnimation)
        return true
    }

    enum FirstPageSource {
        case localArchive
        case server
    }

    /// 本地投影只更新内存和预取版本。把显示行写回日文件会推进
    /// diaryWriteSequence，令同一次下拉正在等待的同步回包失效。
    func cacheProjectedDay(key: String, entries: [Entry]) {
        dayCacheVersions[key, default: 0] += 1
        dayEntriesCache[key] = entries
    }

    /// 112 增量当日面板：首屏已覆盖选中日时直接从首屏派生面板，
    /// 不再另发当日请求；未覆盖时回落正向 fetchDayEntries。
    /// 覆盖判定：首屏是 created DESC 前缀——页内一旦出现早于选中日的篇，
    /// 即证明选中日的全部篇都在页内（当日上限 10 篇/天；判定只看页内
    /// 是否出现早于选中日的篇，与页大小无关，未覆盖时回落正向拉取；
    /// 页空、页尾仍在选中日、或时间戳缺失时一律判未覆盖、走正向拉取）。
    /// 渲染不单独重载：调用点在首屏完成分支内，随后 diff/reloadData
    /// 统一覆盖面板分区（section 0），避免与首屏批更新交错。
    /// 跳转守卫与 fetchDayEntries 回包同口径：非空即清挂起；空且守卫
    /// 接管时不写面板（跳转路径自拉正确日），否则写派生面板。
    func deriveDayPanelFromFirstPageIfCovered(key: String, source: FirstPageSource) {
        // 选区一致守卫：首屏在途期间用户已切到别的日时，旧选中日的
        // 面板绝不能写回（新日的正向拉取自有 dayKeyForLoad 归属守卫；
        // 无此守卫时派生会覆盖新日面板、失败回落还会抢走 dayKeyForLoad
        // 导致新日回包被丢弃）。
        guard selectedDayKey == key else { return }
        let covered = firstPageCoversDay(key: key)
        guard covered else {
            fetchDayEntries(key: key, clear: false)
            return
        }
        let derivedFromTimeline = timelineEntries.filter { entry in
            guard let created = entry.createdAt else { return false }
            return BearyBeijingDay.dayKey(ofMs: created, tzName: entry.tzName) == key
        }
        // 140 止血：首屏是服务端旧列表，本地新篇不在里面——派生面板
        // 并入盘上同日本地独有篇再显示／判空／写缓存（假日记不并）。
        let derived = BearyDevPreviewState.fakeEntriesEnabled
            ? derivedFromTimeline
            : mergingDiskLocalOnly(key: key, entries: derivedFromTimeline)
        if pendingEntryJumpCheck {
            pendingEntryJumpCheck = false
            if derived.isEmpty, checkEntryJumpForSelectedDay() {
                return
            }
        }
        dayEntries = derived
        dayEntriesKey = key
        dayState = .loaded
        // 筛子档派生不写日缓存：派生行已按 vis 过滤，写盘会污染全部档日缓存。
        // 开发者模式假日记同样不写盘（假数据只放内存）。
        if !BearyDevPreviewState.fakeEntriesEnabled {
            switch source {
            case .localArchive:
                cacheProjectedDay(key: key, entries: derived)
            case .server:
                cacheDayEntries(key: key, entries: derivedFromTimeline, premerged: derived)
            }
        }
        prefetchAdjacentDays(for: key)
    }

    /// 首屏是否已覆盖选中日：页内一旦出现早于选中日的篇，即证明选中日
    /// 的全部篇都在页内（判定口径见 deriveDayPanelFromFirstPageIfCovered
    /// 注释）。审计四轮第 8 项抽出共用：切档命中缓存时先判覆盖，再决定
    /// 立即派生面板还是先清面板等首屏回包。
    func firstPageCoversDay(key: String) -> Bool {
        timelineEntries.contains { entry in
            guard let created = entry.createdAt, let dayKey = BearyBeijingDay.dayKey(ofMs: created, tzName: entry.tzName) else { return false }
            return oldestPaperFirst ? dayKey > key : dayKey < key
        }
    }

    func fetchDayEntries(key: String, clear: Bool) {
        fetchDayEntries(key: key, clear: clear, freshDisk: nil, alreadyPaintedFreshDisk: false)
    }

    private func fetchDayEntries(key: String, clear: Bool, freshDisk: FreshDayDiskRead?,
                                 alreadyPaintedFreshDisk: Bool) {
        // Only the fresh fallback continuation can supply this snapshot. All
        // other refreshes still read the real day, never an old memory cache.
        // Check the same live/.bak metadata that loadDay checks on every
        // read. A physical write may have landed before its UI notification.
        // Never substitute a stale snapshot just because the model is unchanged.
        let verifiedFreshDisk = freshDisk.flatMap { disk -> FreshDayDiskRead? in
            disk.matchesCurrentFile(key: key) ? disk : nil
        }
        func readDay(accountId: Int) -> [Entry]? {
            if let disk = verifiedFreshDisk, disk.accountId == accountId {
                // Adopted fresh results were registered at their guarded
                // original async read. Do not stamp a new owner here.
                return disk.entries
            }
            let sourceOwner = BearyBookmarkStore.currentOwner()
            let entries = BearyEntrySyncStore.loadDay(accountId: accountId, dayKey: key)
            if let entries, sourceOwner.accountId == accountId {
                registerFooterCorpus(entries: entries, owner: sourceOwner)
            }
            return entries
        }
        func hasAlreadyPainted(_ local: [Entry], accountId: Int) -> Bool {
            // The raw fresh read was just painted in this same main-thread
            // continuation. Archive filtering may change it: retain that reload.
            alreadyPaintedFreshDisk && verifiedFreshDisk?.accountId == accountId
                && verifiedFreshDisk?.entries?.count == local.count
                && dayEntriesKey == key && dayState == .loaded
        }
        // 在途守卫：同一天的拉取还在飞，不再发第二份（只靠回包归属丢弃不够）。
        if dayKeyForLoad == key && dayState == .loading { return }
        // 游客本地日记：从未登录过的游客当日面板直接读本地 −1 桶，不发网络
        // 请求——避免 401 失败分支把盘上本地日记清空（与首屏失败分支同款口径）。
        if SessionManager.shared.currentUser == nil, !SessionManager.shared.hasPriorSession {
            let uid = BearySampleDiaries.guestAccountId
            let local = readDay(accountId: uid) ?? []
            if hasAlreadyPainted(local, accountId: uid) { return }
            dayEntries = local
            dayEntriesKey = key
            dayEntriesCache[key] = local
            dayState = .loaded
            // 切日提交走本地路时同样播入场（此前整表瞬时换）；同日静默
            // 刷新（clear:false、无 arrival 标志）不播，数据对齐不动效。
            if clear, daySwitchArrivalKey == key {
                daySwitchArrivalKey = nil
                armDaySwitchStagger()
            }
            tableView.reloadData()
            updateChrome()
            refreshHeaderHeight()
            return
        }
        // MCP 收编退役（本地化批4支20）：当日面板读本地日文件，
        // 不发服务器当日列表请求（游客本地分支同款）。
        // 功能本地化续查 15：本地路与 MCP 收编退役同口径，当日面板
        // 读本地日文件，不发服务器当日列表请求。
        if let uid = SessionManager.shared.currentUser?.id,
           BearyMCPInboxSync.isServerListRetired(userId: uid)
            || BearyEntrySync.shared.roadKind(for: uid) == .local {
            let local = (readDay(accountId: uid) ?? []).filter { !$0.isArchived }
            if hasAlreadyPainted(local, accountId: uid) { return }
            dayEntries = local
            dayEntriesKey = key
            dayEntriesCache[key] = local
            dayState = .loaded
            if clear, daySwitchArrivalKey == key {
                daySwitchArrivalKey = nil
                armDaySwitchStagger()
            }
            tableView.reloadData()
            updateChrome()
            refreshHeaderHeight()
            return
        }
        // 本地先行（批2 A）：登录态先读本地日文件画当日面板，
        // 服务器后台刷新合并（成功 cacheDayEntries 并入本地独有）；
        // 本地非空不清空，断网失败保留本地行不置失败态。
        let localAccountId = SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
        let localDay = (readDay(accountId: localAccountId) ?? []).filter { !$0.isArchived }
        let paintedLocalDay = !localDay.isEmpty
        if paintedLocalDay && !hasAlreadyPainted(localDay, accountId: localAccountId) {
            dayEntries = localDay
            dayEntriesKey = key
            dayEntriesCache[key] = localDay
            if clear, daySwitchArrivalKey == key {
                daySwitchArrivalKey = nil
                armDaySwitchStagger()
            }
            tableView.reloadData()
            updateChrome()
            refreshHeaderHeight()
        }
        dayKeyForLoad = key
        dayState = .loading
        if clear && !paintedLocalDay {
            dayEntries = []
            dayEntriesKey = nil
            tableView.reloadData()
        }
        // 账号代际：请求时捕获 uid，回包写缓存/落盘前比对——中途切号到达的
        // 旧账号回包直接丢弃（新账号的 reloadTimeline 会重拉，不靠旧回包对齐）。
        let requestUid = SessionManager.shared.currentUser?.id
        // 按日请求序号：每次发出即 +1，回调先比序号——切回同日的旧回包
        // 即使日期、账号、筛子档全对上，也因序号过期而丢弃，不动面板与缓存。
        dayLoadSeq += 1
        let requestDaySeq = dayLoadSeq
        // 功能本地化续查 15：本地完整（照 #3722 loadAllEntries 非 nil）
        // 当日面板以本地日文件为准，不打服务器；读盘走后台，回来先
        // 核序号／账号／日键，过期不碰面板与状态。
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let localComplete = BearyEntrySyncStore.loadAllEntries(
                accountId: SessionManager.localAccountId) != nil
            DispatchQueue.main.async {
                guard let self = self, requestDaySeq == self.dayLoadSeq,
                      self.dayKeyForLoad == key,
                      SessionManager.shared.currentUser?.id == requestUid else { return }
                if localComplete {
                    self.dayEntries = localDay
                    self.dayEntriesKey = key
                    self.dayEntriesCache[key] = localDay
                    self.dayState = .loaded
                    if clear, self.daySwitchArrivalKey == key {
                        self.daySwitchArrivalKey = nil
                        self.armDaySwitchStagger()
                    }
                    self.tableView.reloadData()
                    self.updateChrome()
                    self.refreshHeaderHeight()
                    return
                }
        BearyAPI.shared.fetchTimelineDay(date: key) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                guard requestDaySeq == strongSelf.dayLoadSeq else { return }
                if strongSelf.dayKeyForLoad != key { return }
                if SessionManager.shared.currentUser?.id != requestUid { return }
                // N2/N3 回包快照：静默刷新比对用旧签名；换日到达标志在此消费
                // （早退分支如 fixSel 跳转也不留残标志，避免后一次回包误错峰）。
                let oldDaySignatures = strongSelf.dayEntries.map { strongSelf.entrySignature($0) }
                let isDaySwitchArrival = clear && strongSelf.daySwitchArrivalKey == key
                if isDaySwitchArrival { strongSelf.daySwitchArrivalKey = nil }
                var dayUnchanged = false
                // 本批 4b 用：B-G7 补丁是否改动了时间线侧行（改动则当日面板
                // 分区重载会丢时间线侧同步，必须回落整表重载；未改动则可分区重载）。
                var timelinePatchChanged = false
                // R15 P1-2：更新前分区身份快照（dayKey 序列）——当日面板由空变
                // 非空时，普通列表里同日分区消失（currentSections :5770 continue），
                // 分区总数减 1、其后分区序号前移，分区身份与数量同时变化；
                // reloadSections(面板分区）只在快照一致时安全，否则回落整表重载。
                let sectionsSnapshotBeforeUpdate = strongSelf.currentSections()
                let sectionsBeforeUpdate = sectionsSnapshotBeforeUpdate.map { $0.dayKey }
                // 行数快照（与分区身份快照同批取）：当日面板更新前面板分区的
                // 已渲染行数（条目数），供回包分区重载核对表当前
                // 已渲染行数（见 reloadDayPanelSectionIfRenderedMatches）。
                // 面板序号按快照取（置顶区在时面板不在 0 组，.first 是置顶区）。
                let panelIndexBeforeUpdate = strongSelf.dayPanelSectionIndex(in: sectionsSnapshotBeforeUpdate) ?? 0
                let oldPanelRowCount = strongSelf.expectedRowCount(for: panelIndexBeforeUpdate, entriesCount: panelIndexBeforeUpdate < sectionsSnapshotBeforeUpdate.count ? sectionsSnapshotBeforeUpdate[panelIndexBeforeUpdate].entries.count : 0)
                switch result {
                case .success(let list):
                    // 140 止血：服务端当日列表不含本地新篇，cacheDayEntries
                    // 并入盘上同日本地独有篇后回给面板显示，写盘同款合并，
                    // 新篇不被整日替换删掉（相邻日预取走同一入口）。
                    // N2：成功回包写入日缓存（失败不写）；静默刷新比对签名。
                    // 写透：内存与落盘同写（见 cacheDayEntries）。
                    strongSelf.dayEntries = strongSelf.cacheDayEntries(key: key, entries: BearyCursorPageLoad.dedupedById(list.entries ?? [], id: { $0.id }))
                    dayUnchanged = (clear == false && oldDaySignatures == strongSelf.dayEntries.map { strongSelf.entrySignature($0) })
                    // B-G7: patch the timeline copy from the fresh day-panel copy
                    // before reload, so both copies render the same state.
                    let timelineBefore = strongSelf.timelineEntries.map { strongSelf.entrySignature($0) }
                    strongSelf.timelineEntries = strongSelf.patchedEntries(strongSelf.timelineEntries, withFresh: strongSelf.dayEntries)
                    timelinePatchChanged = timelineBefore != strongSelf.timelineEntries.map { strongSelf.entrySignature($0) }
                    strongSelf.dayEntriesKey = key
                    strongSelf.dayState = .loaded
                    // 相邻日预取触发点：正向加载成功后才触发（失败不触发）；
                    // 预取只写日缓存，不动面板与时间线行（见 prefetchAdjacentDays）。
                    strongSelf.prefetchAdjacentDays(for: key)
                    // 第 4 项：删除后挂起的守卫在当日面板已空时也跑一次
                    // （以日历计数为准；守卫现不跳转，恒返回 false、走正常重载）。
                    if strongSelf.pendingFixSelCheck && strongSelf.dayEntries.isEmpty {
                        if strongSelf.checkFixSelForSelectedDay() {
                            strongSelf.pendingEntryJumpCheck = false
                            return
                        }
                    }
                    // 第 2 项 A：初次进入 / 下拉刷新守卫在当日回包处消费。
                    // 当日已空才跑（非空即清挂起、不跳转）；缓存未到时
                    // checkEntryJumpForSelectedDay 会重新挂起并补拉该月，
                    // 到达后由月份回包分支重试，本处先按空面板正常重载。
                    if strongSelf.pendingEntryJumpCheck {
                        strongSelf.pendingEntryJumpCheck = false
                        if strongSelf.dayEntries.isEmpty {
                            if strongSelf.checkEntryJumpForSelectedDay() {
                                return
                            }
                        }
                    }
                case .failure:
                    // 本地免登：从未登录过时当日拉取 401 只是无会话——不显“加载失败”，
                    // 按空日正常渲染。本地先画已有当日行时服务器失败
                    // 保留本地行、不置失败态（批2 A）。
                    if strongSelf.dayEntriesKey == key && !strongSelf.dayEntries.isEmpty {
                        strongSelf.dayState = .loaded
                    } else if !SessionManager.shared.isLoggedIn && !SessionManager.shared.hasPriorSession {
                        strongSelf.dayEntries = []
                        strongSelf.dayState = .loaded
                    } else {
                        strongSelf.dayState = .failed
                    }
                }
                // M2：同日刷新（clear:false）只重载当日面板分区，不整表 reloadData。
                // 本批 4b：换日（clear:true）回包也不再一律整表——分区数稳定且
                // B-G7 未改动时间线侧行时，面板分区走 rowAnimation 入场（与 M2 同口径，
                // 时间线已有行不重播）；任一条件不满足才回落整表重载；表未入窗时仍整表。
                // N2：后台静默刷新数据一字未变且时间线侧未动时，不碰表——
                // 可见行瞬态（展开/高亮/滚动位置）全保留，无闪烁。
                if dayUnchanged && !timelinePatchChanged {
                    // 不重载，只走下方 updateChrome / consumePendingLocate。
                } else if isDaySwitchArrival && UIAccessibility.isReduceMotionEnabled == false
                            && strongSelf.tableView.window != nil && strongSelf.selectedDayKey != nil
                            && !timelinePatchChanged
                            && strongSelf.tableView.numberOfSections == strongSelf.currentSections().count
                            && strongSelf.currentSections().map({ $0.dayKey }) == sectionsBeforeUpdate {
                    // N3：换日回包到达——分区走 .none（不动效），入场错峰
                    // 全权交给 willDisplay（与首屏 insertRows .none 同口径，
                    // 避免 .automatic 淡入与错峰叠播）；分区数守卫仍在，
                    // 守卫失败回落整表重载并清错峰队列（防旧队列日后重播）。
                    strongSelf.armDaySwitchStagger()
                    if !strongSelf.reloadDayPanelSectionIfRenderedMatches(oldRowCount: oldPanelRowCount, with: .none) {
                        strongSelf.daySwitchStagger.removeAll()
                        strongSelf.tableView.reloadData()
                    }
                } else if clear == false && strongSelf.tableView.window != nil && strongSelf.selectedDayKey != nil
                            && strongSelf.tableView.numberOfSections == strongSelf.currentSections().count
                            && strongSelf.currentSections().map({ $0.dayKey }) == sectionsBeforeUpdate {
                    // R15 P1-2：此前本分支是唯一无守卫的 reloadSections——当日面板
                    // 空变非空时分区总数减 1、序号前移，直接 reloadSections(面板分区）即
                    // Invalid update。现与相邻分支同口径：分区数与分区身份
                    // （dayKey 序列）双双一致才分区重载，否则回落整表。
                    if !strongSelf.reloadDayPanelSectionIfRenderedMatches(oldRowCount: oldPanelRowCount, with: BearyMotion.rowAnimation) {
                        strongSelf.daySwitchStagger.removeAll()
                        strongSelf.tableView.reloadData()
                    }
                } else if strongSelf.tableView.window != nil && strongSelf.selectedDayKey != nil
                            && !timelinePatchChanged
                            && strongSelf.tableView.numberOfSections == strongSelf.currentSections().count
                            && strongSelf.currentSections().map({ $0.dayKey }) == sectionsBeforeUpdate {
                    if !strongSelf.reloadDayPanelSectionIfRenderedMatches(oldRowCount: oldPanelRowCount, with: BearyMotion.rowAnimation) {
                        strongSelf.daySwitchStagger.removeAll()
                        strongSelf.tableView.reloadData()
                    }
                } else {
                    strongSelf.daySwitchStagger.removeAll()
                    strongSelf.tableView.reloadData()
                }
                strongSelf.updateChrome()
                // 6A：当日回包尾部消费定位挂起（成功与失败都走：失败时 dayEntries
                // 不变，若目标仍在已加载行里照常滚到，找不到则静默清掉）。
                strongSelf.consumePendingLocate()
            }
        }
            }
        }
    }

    /// 相邻日预取：选中日 ±1 天（独立通道，不抢正向单槽）。
    /// 隔离方式：不碰 dayKeyForLoad / dayState / dayEntries / dayEntriesKey，
    /// 只读写 dayPrefetchInFlight 与 dayEntriesCache；回包只写缓存，不 reload、
    /// 不 updateChrome、不弹 toast、不影响当前日显示。
    /// 让路规则：触发时正向加载在途（dayState == .loading）则整体跳过，
    /// 等下次正向成功再触发；单日回包时若正向后来居上（同日正向在途），
    /// 本次预取不写缓存，正向成功回包自会写。
    /// 去重规则：已缓存的日、已在途的日一律跳过；失败静默（不记失败态、
    /// 不写缓存），下次切日走正常正向路径。
    /// 缓存语义与 #116 日缓存一致：先显示、切日静默刷新再对齐。
    func adjacentDayKeys(for key: String) -> [String] {
        guard let (year, month, day) = BearyBeijingDay.parseDayKey(key),
              let base = BearyBeijingDay.date(year: year, month: month, day: day) else { return [] }
        var keys: [String] = []
        for delta in [-1, 1] {
            guard let shifted = BearyBeijingDay.calendar.date(byAdding: .day, value: delta, to: base) else { continue }
            let comps = BearyBeijingDay.calendar.dateComponents([.year, .month, .day], from: shifted)
            guard let yy = comps.year, let mm = comps.month, let dd = comps.day else { continue }
            keys.append(BearyBeijingDay.dayKey(year: yy, month: mm, day: dd))
        }
        return keys
    }

    func prefetchAdjacentDays(for key: String) {
        // 功能本地化续查 15：游客／本地路／本地完整不预拉服务器相邻日，
        // 切日时当日面板读本地日文件（fetchDayEntries 同口径门控）。
        guard let uid = SessionManager.shared.currentUser?.id,
              BearyEntrySync.shared.roadKind(for: uid) != .local,
              !BearyMCPInboxSync.isServerListRetired(userId: uid) else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let localComplete = BearyEntrySyncStore.loadAllEntries(
                accountId: SessionManager.localAccountId) != nil
            DispatchQueue.main.async {
                guard let self = self, !localComplete,
                      SessionManager.shared.currentUser?.id == uid else { return }
                self.prefetchAdjacentDaysFromServer(for: key)
            }
        }
    }

    private func prefetchAdjacentDaysFromServer(for key: String) {
        guard tableView.window != nil else { return }
        guard dayState != .loading else { return }
        // 账号代际：与正向加载同款，请求时捕获 uid，回包写缓存前比对。
        let requestUid = SessionManager.shared.currentUser?.id
        for next in adjacentDayKeys(for: key) {
            guard dayEntriesCache[next] == nil, !dayPrefetchInFlight.contains(next) else { continue }
            if dayKeyForLoad == next && dayState == .loading { continue }
            // 本地先行：相邻日本地日文件存在先填缓存，服务器预取
            // 照常后台刷新合并（本地日文件可能未完整同步，
            // 不能把填缓存当已同步完成）。
            if let local = BearyEntrySyncStore.loadDay(
                accountId: requestUid ?? SessionManager.localAccountId, dayKey: next) {
                dayEntriesCache[next] = local.filter { !$0.isArchived }
            }
            dayPrefetchInFlight.insert(next)
            // 缓存版本快照：发出时记下该日版本，回调写缓存前比对——期间
            // 主动加载已写过该日时版本已变，旧预取直接拒写，不覆盖新缓存。
            let requestCacheVersion = dayCacheVersions[next] ?? 0
            BearyAPI.shared.fetchTimelineDay(date: next) { [weak self] result in
                DispatchQueue.main.async {
                    guard let strongSelf = self else { return }
                    strongSelf.dayPrefetchInFlight.remove(next)
                    if SessionManager.shared.currentUser?.id != requestUid { return }
                    switch result {
                    case .success(let list):
                        if strongSelf.dayKeyForLoad == next && strongSelf.dayState == .loading { return }
                        guard (strongSelf.dayCacheVersions[next] ?? 0) == requestCacheVersion else { return }
                        strongSelf.cacheDayEntries(key: next, entries: list.entries ?? [])
                    case .failure:
                        break
                    }
                }
            }
        }
    }

    /// 选中日是否落在日历当前显示的视图之外：月视图比显示月，周视图比
    /// 锚点所在周（首日至末日，首日跟 region 走）。日历状态未就绪时按在视图内算（短式不变）。
    func isSelectedDayOutsideCalendarView(year: Int, month: Int, day: Int) -> Bool {
        switch calendarMode {
        case .month:
            guard let displayed = calendarDisplayedMonth else { return false }
            return displayed.year != year || displayed.month != month
        case .week:
            guard let anchor = calendarAnchor,
                  let weekStart = BearyBeijingDay.weekStartOf(year: anchor.year, month: anchor.month, day: anchor.day),
                  let weekStartNumber = BearyBeijingDay.dayNumber(year: weekStart.year, month: weekStart.month, day: weekStart.day),
                  let dayNumber = BearyBeijingDay.dayNumber(year: year, month: month, day: day) else { return false }
            return dayNumber < weekStartNumber || dayNumber > weekStartNumber + 6
        }
    }

    /// TL-7 当日面板表头（第 7 项两段式 + 第 15 项网页口径）：
    /// 日期一段（15pt 加粗墨色，如“10 月 25 日”，星期不在此段）；
    /// 星期·篇数一段（12pt 灰色，如“周日 · 1 篇”，篇数带空格）。
    /// R15-L1：失败时日期段保留、后缀只写“ · 加载失败”，重试钮由组头在日期
    /// 旁另出（见 viewForHeaderInSection）；旧口径整段替换日期（B-G8 注释
    /// “日期段不保留”）已废止——失败文案本身不再兼重试入口。
    /// head/suffix 分段供表头富文本使用（日期加粗 15 + 后段灰色 12）；
    /// failed 供组头决定是否出日期旁重试钮。
    /// 日期去重：日期只在此处出现，不在表头重复。日历标题是“日历翻到了哪月／哪周”，此处是“下面正在看
    /// 哪天”——翻到无记录的月／周时选区保留原日（见 tryStepFollowSelection），
    /// 两处所指可能不同月；此时 head 带年份写全（“2026 年 11 月 18 日”），
    /// 让正在看的那天自带年月，与日历标题一眼分清；在当前日历视图内时仍
    /// 写短式（“11 月 18 日”），不加噪音。
    func dayPanelDateParts(key: String) -> (head: String, weekday: String) {
        guard let (year, month, day) = BearyBeijingDay.parseDayKey(key) else { return (key, "") }
        var weekdayText = ""
        var head = key
        if let date = BearyBeijingDay.date(year: year, month: month, day: day) {
            let beijing = TimeZone(secondsFromGMT: 8 * 3600)
            weekdayText = BearyLocalizedDate.formatter(template: "EEE", zhFormat: "EEE", timeZone: beijing).string(from: date)
            head = isSelectedDayOutsideCalendarView(year: year, month: month, day: day)
                ? BearyLocalizedDate.formatter(template: "yMMMMd", zhFormat: "yyyy年M月d日", timeZone: beijing).string(from: date)
                : BearyLocalizedDate.formatter(template: "MMMMd", zhFormat: "M月d日", timeZone: beijing).string(from: date)
        }
        return (head, weekdayText)
    }

    func dayPanelTitleParts(key: String, includeWeekday: Bool = true) -> (head: String, suffix: String, failed: Bool) {
        guard BearyBeijingDay.parseDayKey(key) != nil else { return (key, "", false) }
        let (head, weekdayText) = dayPanelDateParts(key: key)
        if dayState == .failed {
            return (head, NSLocalizedString("timeline.day_panel.load_failed_suffix", comment: ""), true)
        }
        if dayState != .loaded {
            return (head, "", false)
        }
        var suffix = ""
        if !includeWeekday || weekdayText.isEmpty {
            suffix = NSString.localizedStringWithFormat(NSLocalizedString("timeline.day_panel.count_suffix", comment: "") as NSString, dayEntries.count) as String
        } else {
            let format = dayEntries.count == 1
                ? NSLocalizedString("timeline.day_panel.weekday_count_suffix_one", comment: "")
                : NSLocalizedString("timeline.day_panel.weekday_count_suffix", comment: "")
            suffix = String(format: format, weekdayText, dayEntries.count)
        }
        // 第三批体验检查第 1 项：该日有已发布但未落盘的待补拉篇——篇数是
        // 落盘前的旧数，不按“空日/已齐”显示，缀“同步中”表明还有篇在路上。
        if BearyEntrySync.shared.hasPendingRefetch(dayKey: key) {
            suffix += NSLocalizedString("timeline.day_panel.syncing_suffix", comment: "")
        }
        return (head, suffix, false)
    }

    func dayPanelTitle(key: String) -> String {
        let parts = dayPanelTitleParts(key: key)
        return parts.head + parts.suffix
    }
}
