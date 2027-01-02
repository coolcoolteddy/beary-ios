import UIKit

// O-2 拆分：时间线对外入口（自 BearyTimelineViewController.swift 纯搬移，零行为变化）

extension BearyTimelineViewController {

    // MARK: - 对外入口（容器在 tab 切入/重进时调用）


    // The presenter owns visibility. Store only applied geometry, never a queued
    // show/hide decision or a captured offset that can outlive the gesture.
    struct SyncSeamGeometry {
        var height: CGFloat = 0
        var applying = false
        var releasing = false
        var pending = false
        var retry: DispatchWorkItem?
        var link: CADisplayLink?
        var start: CFTimeInterval = 0
        var elapsed: CFTimeInterval = 0
        var from: CGFloat = 0
        var to: CGFloat = 0

        mutating func suspend() {
            if link != nil { pending = true }
            stop()
        }

        mutating func stop() {
            link?.invalidate()
            link = nil
            retry?.cancel()
            retry = nil
        }
    }

    func syncSeamVisibilityChanged() {
        guard isViewLoaded else { return }
        applyHeaderTopInset(visible: headerTopInsetVisible)
    }

    // A tap that stops deceleration or a long press may have no end-drag callback.
    // One weak, cancelable probe also covers table updates outlasting release.
    private func deferSeamGeometry() {
        seamGeometry.pending = true
        seamGeometry.link?.invalidate()
        seamGeometry.link = nil
        guard syncRefreshCanRun, seamGeometry.retry == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.seamGeometry.retry = nil
            guard self.syncRefreshCanRun, self.seamGeometry.pending else { return }
            self.syncSeamVisibilityChanged()
        }
        seamGeometry.retry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + BearySyncSeamTiming.fade, execute: work)
    }

    @objc private func advanceSeamGeometry(_ link: CADisplayLink) {
        guard link === seamGeometry.link else { return }
        guard syncRefreshCanRun else { seamGeometry.suspend(); return }
        // Only a display tick advances time. A stack or footer relayout in
        // the same frame must not recursively advance the animation.
        seamGeometry.elapsed = max(0, link.targetTimestamp - seamGeometry.start)
        applyHeaderTopInset(visible: headerTopInsetVisible)
    }

    // Interpolate only when content must move at the top. Unlike animating
    // bounds, each tick leaves the presentation and pan origin in agreement.
    private func seamHeight(toward target: CGFloat, movesContent: Bool) -> CGFloat {
        guard target != seamGeometry.height, movesContent, syncRefreshCanRun,
              (seamGeometry.link != nil || UIView.areAnimationsEnabled), !UIAccessibility.isReduceMotionEnabled else {
            if seamGeometry.link != nil { seamGeometry.stop() }
            return target
        }
        if seamGeometry.link == nil || target != seamGeometry.to {
            seamGeometry.from = seamGeometry.height
            seamGeometry.to = target
            seamGeometry.start = CACurrentMediaTime()
            seamGeometry.elapsed = 0
            if seamGeometry.link == nil {
                let link = CADisplayLink(target: self, selector: #selector(advanceSeamGeometry(_:)))
                seamGeometry.link = link
                link.add(to: .main, forMode: .common)
            }
        }
        let t = CGFloat(seamGeometry.elapsed / BearySyncSeamTiming.fade)
        if t >= 1 {
            seamGeometry.stop()
            return target
        }
        return seamGeometry.from + (target - seamGeometry.from) * t * t * (3 - 2 * t)
    }

    // Layout, rotation, visibility and gesture settle all use one absolute inset.
    func applyHeaderTopInset(visible: Bool) {
        headerTopInsetVisible = visible
        let chrome = SceneDelegate.chrome
        if seamGeometry.applying {
            seamGeometry.pending = true
            return
        }
        let devHeight = chrome?.devBannerReservedHeight ?? BearyDeveloperMode.shared.devBannerInset
        let header = (visible ? BearyChromeMetrics.topHeaderHeight(for: traitCollection.userInterfaceIdiom) : 0) + devHeight
        let base = view.safeAreaInsets.top + header
        let bottom = BearyChrome.chromeBottomInset(includesFab: false, width: view.bounds.width,
                                                  safeAreaBottom: view.safeAreaInsets.bottom)
        let target = chrome?.syncSeamWantsVisible == true
            ? (chrome?.syncSeamCurrentHeight ?? BearyChromeMetrics.syncSeamMinHeight) : 0
        let old = tableView.contentInset
        let busy = seamGeometry.releasing || tableView.isTracking || tableView.isDragging
            || tableView.isDecelerating || tableView.hasUncommittedUpdates || chrome?.syncSeamPullActive == true
        if busy {
            chrome?.updateSyncSeamScroll(delta: tableView.contentOffset.y + old.top)
            if target != seamGeometry.height || old.top != base + target || old.bottom != bottom
                || seamGeometry.link != nil {
                deferSeamGeometry()
            }
            return
        }
        seamGeometry.retry?.cancel()
        seamGeometry.retry = nil
        seamGeometry.pending = false
        let offset = tableView.contentOffset
        let pinned = isAtTop
        let height = seamHeight(toward: target, movesContent: pinned || offset.y < -(base + target))
        let top = base + height
        seamGeometry.applying = true
        defer {
            seamGeometry.applying = false
            if seamGeometry.pending { view.setNeedsLayout() }
        }
        UIView.performWithoutAnimation {
            seamGeometry.height = height
            if refreshFailedBannerTopConstraint?.constant != header + height {
                refreshFailedBannerTopConstraint?.constant = header + height
            }
            if old.top != top || old.bottom != bottom {
                var inset = old
                inset.top = top
                inset.bottom = bottom
                tableView.contentInset = inset
                tableView.scrollIndicatorInsets.top = top
                tableView.scrollIndicatorInsets.bottom = bottom
                resizeTimelineEmptyFooter()
                // Keep the visible row fixed unless the new top excludes its offset.
                let y = pinned ? -top : max(offset.y, -top)
                if tableView.contentOffset.y != y {
                    tableView.contentOffset = CGPoint(x: offset.x, y: y)
                }
                chromeScrollTracker.rebase(offsetY: tableView.contentOffset.y)
                updateStickyHeader()
            }
            chrome?.updateSyncSeamSlot()
            chrome?.updateSyncSeamScroll(delta: tableView.contentOffset.y + top)
            refreshStickyHeaderTop()
        }
    }

    /// keepSelectedDay=true 时保留当前选中日：跳过“重置为今天 + 拉今天当日”，
    /// 只拉一次最终选中日（G16 下拉刷新口径；默认 false 保持原有进页行为）。
    /// 再点当前 tab：回顶（与首页 scrollToTop 同口径，减动效直达）。
    func scrollToTop() {
        tableView.setContentOffset(CGPoint(x: 0, y: -tableView.contentInset.top), animated: !UIAccessibility.isReduceMotionEnabled)
    }

    /// 再点当前 tab 口径：offset 是否已在顶部容差（1pt）内；在顶部才刷新，否则只回顶。
    var isAtTop: Bool {
        tableView.contentOffset.y <= -tableView.contentInset.top + 1 // beary-lint: allow
    }

    /// 同 tab 连点刷新在途锁：首屏加载或自定义下拉头在途时，重拍刷新一律不重复触发
    /// （loadTimelineFirstPage 自身的在途跳过守卫是第二道）。
    var isRefreshingForRetap: Bool {
        timelineState == .loading || isCustomPullRefreshing
    }

    /// 账号隔离 9 号：keepDay 时同时保留旧内容——不清时间线模型、不动
    /// timelineState、不清当日面板，首屏回包经行 diff 更新；失败时旧内容
    /// 原样保留（失败/加载态只在空表时渲染特殊态，见 3617 一带，故不闪白）。
    /// 110：冷启动缓存优先（SWR 口径：先画缓存、后台静默刷新）。
    /// 时间线此前无首屏磁盘缓存：每次冷启动都清表 + 全量重拉首屏 +
    /// 中央 spinner 等网络，即“冷启动后时间线慢”的主因（首屏 payload
    /// 仅约 60KB、解码可忽略，耗时在 TTFB 与无缓存上，见实测分解）。
    /// 有缓存：即时渲染缓存首屏（不转菊花、不清表），再走既有静默
    /// 路径对齐——首屏 loadTimelineFirstPage（有旧行时走 diff，不重建
    /// 节点；有行时 updateChrome 不挂背景 spinner）；秒开-启动瘦身后，
    /// 日历月份（内存缓存守门）与当日面板（clear:false 静默刷新）不再与
    /// 首拉并行，改由首拉 completion 放行（见 flushDeferredTimelineSecondary），
    /// 到达时仍走各自原有更新路径（日历只画卡片、当日只重载面板分区），
    /// 不重建时间线行、不重播已有元素。
    /// 无缓存：走旧 reloadTimeline 全量路径（空框架先立住，数据等网络，
    /// 不加骨架屏），次级同样延后到首拉 completion。
    /// 账号切换同样走本函数（秒开-本地持久化）：桶按切换后的 currentUser
    /// 现算，新号有快照即先画新号自己的快照 + 静默刷新，无快照才走
    /// reloadTimeline；旧号桶绝不被读到。时间线是本人全部日记（含私密），
    /// 缓存不做 Feed 的公开过滤，只按用户桶隔离（与日缓存落盘同款账号桶）。
    /// 注意：切号前容器已清当日内存缓存（clearDayCacheForAccountChange），
    /// 故当日面板的 clear:false 静默刷新仍走网络，不会吃旧号的日缓存。
    /// 秒开-启动瘦身：延后的次级请求放行点（首拉 completion 或 5 秒兜底共用）。
    /// 日历回包只画卡片、当日回包只重载面板分区（或数据未变时不动表），
    /// 均复用原有更新路径，不新增整表重建；当日放行时选区已切走即丢弃，
    /// 不把旧日的面板写到新选区上。
    func flushDeferredTimelineSecondary() {
        deferredSecondaryFallback?.cancel()
        deferredSecondaryFallback = nil
        // 截图测试种子：日历／当日面板不发网络——离线必失败，当日面板会翻失败态；
        // 面板内容已由缓存快照派生（见 applyTimelineCacheSnapshot），种子态直接留着。
        // 只在 -BearyScreenshotSeed 启动参数下生效，产品行为不动。
        if BearyScreenshotSeed.isSeedEnabled {
            deferredCalendarFetch = false
            deferredDayKey = nil
            deferredDayClear = false
            return
        }
        if deferredCalendarFetch {
            deferredCalendarFetch = false
            fetchCalendarMonthsForCurrentView()
        }
        if let key = deferredDayKey {
            deferredDayKey = nil
            if selectedDayKey == key {
                let clear = deferredDayClear
                deferredDayClear = false
                fetchDayEntries(key: key, clear: clear)
            } else {
                deferredDayClear = false
            }
        }
    }

    /// 秒开-启动瘦身：首拉迟迟不终结（弱网挂起）时次级不被拖死——5 秒后
    /// 直接放行；首拉 completion 先到则取消本兜底。每次设延后标志时重排，
    /// 旧兜底作废，不叠加。
    func scheduleDeferredSecondaryFallback() {
        deferredSecondaryFallback?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.flushDeferredTimelineSecondary() }
        deferredSecondaryFallback = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 5.0, execute: item)
    }

    // 注意：本函数保持 internal（非 private）——SceneDelegate 切号时直接调
    // 用它（秒开-本地持久化），#456 原支的 private 会断该调用，特此保留。
    /// 截图测试种子：导航进时间线页时补发快照（见 showPage 的 .timeline 分支）。
    /// 首载可能在种子文件落盘前读了空快照、走了网络失败路径，之后不再重读；
    /// 导航时文件已落盘（种子在导航前等了文件），日记为空时补发一次。
    /// 只在启动参数下生效。
    func screenshotSeedRetrySnapshotIfNeeded() {
        guard BearyScreenshotSeed.isSeedEnabled, timelineEntries.isEmpty else { return }
        loadTimelineCachedOrRefresh()
    }

    func timelineReadContext(_ bucket: String) -> BearyEntrySyncStore.TimelineRead.Context {
        let owner = BearyBookmarkStore.currentOwner()
        return .init(owner: owner, load: timelineCacheLoad, firstPage: timelineFirstPageSeq,
                     cache: BearyTimelineCache.generation(for: bucket),
                     purge: BearyEntrySync.shared.purgeGeneration(forAccountId: owner.accountId),
                     cloudClear: BearyCloudKitCheckpointStore.currentClearEpoch,
                     rowOwner: BearyPeoplePublicationFence.shared.rowOwnerGeneration)
    }

    func loadTimelineCachedOrRefresh() {
        timelineCacheLoad &+= 1
        guard let bucket = BearyLocalBucket.confirmedBucket(),
              let request = BearyEntrySyncStore.TimelineRead(timelineReadContext(bucket)) else {
            identityPendingFirstLoad = true
            updateChrome()
            // 截图测试诊断（种子模式才写，生产不动）：桶算不出时记一笔。
            if BearyScreenshotSeed.isSeedEnabled {
                view.accessibilityIdentifier = "timeline bucket=nil entries=\(timelineEntries.count) state=\(timelineState)"
            }
            return
        }
        identityPendingFirstLoad = false
        // 默认示例日记：首次打开的游客在读缓存前播种一次（幂等；
        // 已登录／已播种／−1 桶非空时直接返回），随后空快照分支落本地日记。
        // 秒开-启动瘦身：自己的首载若与预取撞车，待发预取取消（自己的首拉
        // 已覆盖，不再重复发一份）；已发出的预取由首拉接手复用（见
        // fetchTimelineFirstPageFull 的 adoptFirstPageIfInFlight）。
        // 账号翻转/冷启动即 fresh entry：不另发请求（本函数随后即重拉）。
        BearyTimelinePrefetch.cancelPendingPrefetch()
        // Both callbacks must still belong to the original request, even
        // when an empty snapshot would otherwise start a fresh reload.
        BearySampleDiaries.ensureSeededIfNeeded { [weak self] in
            guard let self, request.admits(self.timelineReadContext(bucket)) else { return }
            BearyTimelineCache.load(bucket: bucket) { [weak self] snap in
                guard let self, request.admits(self.timelineReadContext(bucket)) else { return }
                self.applyTimelineCacheSnapshot(snap, bucket: bucket)
            }
        }
    }

    /// 审计 13：缓存快照应用体（loadTimelineCachedOrRefresh 的异步回包
    /// 在此落地；抽成方法只为避开逃逸闭包里的隐式 self，语义与原同步
    /// 版一致：桶已换时旧回包丢弃，空快照走 reloadTimeline 全量路径。
    func applyTimelineCacheSnapshot(_ snap: (entries: [Entry], hasMore: Bool, trashCount: Int, total: Int?, priv: Int?, pub: Int?, savedAt: TimeInterval)?, bucket: String) {
        // 账号隔离：回包时再凭确认后身份算桶——身份未确认时算不出（nil），
        // 旧回包直接丢弃，不覆盖新桶内容。
        let currentBucket = BearyLocalBucket.confirmedBucket()
        guard currentBucket == bucket else { return }
        if oldestPaperFirst {
            reloadTimeline(keepSelectedDay: selectedDayKey != nil)
            return
        }
        guard let snap = snap, !snap.entries.isEmpty else {
            // Normal first-page loading now resolves the local route before
            // any server request, and reads the archive on dayDiskReadQueue.
            // No provisional full archive read is needed when the cache is empty.
            // The screenshot seed explicitly skips that terminal read; retain
            // its original local fallback with a single read.
            if BearyScreenshotSeed.isSeedEnabled,
               SessionManager.shared.currentUser == nil,
               !SessionManager.shared.hasPriorSession {
                self.applyGuestLocalTimeline()
            } else {
                self.reloadTimeline()
            }
            return
        }
        if calendarAnchor == nil {
            calendarAnchor = BearyBeijingDay.todayComponents(timeZone: .current)
        }
        if calendarDisplayedMonth == nil, let anchor = calendarAnchor {
            calendarDisplayedMonth = (anchor.year, anchor.month)
        }
        if let today = BearyBeijingDay.todayComponents(timeZone: .current) {
            selectedDayKey = BearyBeijingDay.dayKey(year: today.year, month: today.month, day: today.day)
        } else {
            selectedDayKey = nil
        }
        timelineEntries = snap.entries
        timelineHasMore = snap.hasMore
        trashCountValue = snap.trashCount
        trashCountKnown = true
        if let total = snap.total, let priv = snap.priv, let pub = snap.pub {
            countsValue = TlCounts(total: total, priv: priv, pub: pub, nextPub: nil)
        }
        timelineState = .loaded
        timelinePageFailed = false
        // 审计 r16 第 17 项：缓存快照落表即新一轮列表，清分页退避。
        timelinePageFailureCount = 0
        timelinePageRetryNotBefore = nil
        timelineUnauthorized = false
        loginNotified = false
        // 当日面板先用缓存首屏里今天的篇顶上（静默刷新随后对齐），
        // 避免面板空等网络；缓存里今天无篇时面板空态由静默刷新补，
        // 初次进入守卫挂起（viewDidLoad 已置位）照常消费，不再跳转。
        if let dayKey = selectedDayKey {
            dayEntries = snap.entries.filter { entry in
                guard let created = entry.createdAt, let key = BearyBeijingDay.dayKey(ofMs: created, tzName: entry.tzName) else { return false }
                return key == dayKey
            }
            dayEntriesKey = dayKey
            dayState = .loaded
        } else {
            dayEntries = []
            dayEntriesKey = nil
            dayState = .idle
        }
        clearStaggerEntries()
        tableView.reloadData()
        // 截图测试诊断（种子模式才写，生产不动）：快照落表时的篇数／状态。
        if BearyScreenshotSeed.isSeedEnabled {
            view.accessibilityIdentifier = "timeline bucket=\(bucket) entries=\(timelineEntries.count) state=\(timelineState) dayEntries=\(dayEntries.count)"
        }
        // 缓存快照已落表：本页已有行，之后首屏回包的新行错峰口径不变。
        hasShownTimelineRows = true
        updateCountsLabel()
        refreshHeaderHeight()
        updateChrome()
        // 静默对齐（与下拉刷新/首屏 diff 同款，不清表、不转菊花）。
        // 秒开-启动瘦身：日历与当日静默刷新延后到首拉 completion（失败也放行，
        // 见 finishTimelineFirstPage），不再与首拉并行挤首屏窗口。
        deferredCalendarFetch = true
        deferredDayKey = selectedDayKey
        deferredDayClear = false
        scheduleDeferredSecondaryFallback()
        loadTimelineFirstPage(completion: { [weak self] in self?.flushDeferredTimelineSecondary() })
    }

    /// Screenshot seed fallback only: normal empty-cache entry uses the
    /// existing terminal local first-page reader instead of a provisional paint.
    func applyGuestLocalTimeline() {
        if oldestPaperFirst {
            loadTimelineFirstPage(force: true)
            return
        }
        let sourceOwner = BearyBookmarkStore.currentOwner()
        let samples = BearySampleDiaries.localGuestEntries()
        guard !samples.isEmpty else {
            self.reloadTimeline()
            return
        }
        if calendarAnchor == nil {
            calendarAnchor = BearyBeijingDay.todayComponents(timeZone: .current)
        }
        if calendarDisplayedMonth == nil, let anchor = calendarAnchor {
            calendarDisplayedMonth = (anchor.year, anchor.month)
        }
        if let today = BearyBeijingDay.todayComponents(timeZone: .current) {
            selectedDayKey = BearyBeijingDay.dayKey(year: today.year, month: today.month, day: today.day)
        } else {
            selectedDayKey = nil
        }
        timelineEntries = samples
        registerFooterCorpus(entries: samples, owner: sourceOwner, replacing: true)
        timelineHasMore = false
        timelineState = .loaded
        timelinePageFailed = false
        timelinePageFailureCount = 0
        timelinePageRetryNotBefore = nil
        timelineUnauthorized = false
        loginNotified = false
        if let dayKey = selectedDayKey {
            dayEntries = samples.filter { entry in
                guard let created = entry.createdAt, let key = BearyBeijingDay.dayKey(ofMs: created, tzName: entry.tzName) else { return false }
                return key == dayKey
            }
            dayEntriesKey = dayKey
            dayState = .loaded
        } else {
            dayEntries = []
            dayEntriesKey = nil
            dayState = .idle
        }
        clearStaggerEntries()
        tableView.reloadData()
        hasShownTimelineRows = true
        updateCountsLabel()
        refreshHeaderHeight()
        updateChrome()
        deferredCalendarFetch = true
        deferredDayKey = selectedDayKey
        deferredDayClear = false
        scheduleDeferredSecondaryFallback()
        loadTimelineFirstPage(completion: { [weak self] in self?.flushDeferredTimelineSecondary() })
    }

    /// 游客本地日记恢复：首拉失败时，若表已被 reloadTimeline 清空、
    /// 但本地 −1 桶仍有日记，从盘上恢复进时间线与当日面板（不重播种，
    /// seeded 标记不动；本地无日记时直接返回）。
    /// 只对从未登录过的游客生效，登录过的账号不恢复。
    func restoreGuestLocalTimelineIfNeeded() {
        guard SessionManager.shared.currentUser == nil,
              !SessionManager.shared.hasPriorSession,
              timelineEntries.isEmpty else { return }
        let sourceOwner = BearyBookmarkStore.currentOwner()
        let samples = BearySampleDiaries.localGuestEntries()
        guard !samples.isEmpty else { return }
        timelineEntries = samples
        registerFooterCorpus(entries: samples, owner: sourceOwner, replacing: true)
        timelineHasMore = false
        if let dayKey = selectedDayKey {
            dayEntries = samples.filter { entry in
                guard let created = entry.createdAt, let key = BearyBeijingDay.dayKey(ofMs: created, tzName: entry.tzName) else { return false }
                return key == dayKey
            }
            dayEntriesKey = dayKey
            dayState = .loaded
        }
        tableView.reloadData()
    }

    func reloadTimeline(keepSelectedDay: Bool = false) {
        let keepDay = keepSelectedDay && selectedDayKey != nil
        if keepDay {
            // 只重置瞬时标记，不动模型与状态。
            timelinePageFailed = false
            timelineUnauthorized = false
        } else {
            timelineEntries = []
            timelineHasMore = false
            timelineState = .idle
            timelineUnauthorized = false
            timelinePageFailed = false
            loginNotified = false
            // 清表即无内容：失败条不留（后续首拉结果自会再定）。
            setRefreshFailedBannerVisible(false)
        }
        if calendarAnchor == nil {
            calendarAnchor = BearyBeijingDay.todayComponents(timeZone: .current)
        }
        if calendarDisplayedMonth == nil, let anchor = calendarAnchor {
            calendarDisplayedMonth = (anchor.year, anchor.month)
        }
        // TL-7 默认选中今天：进页即有当日面板（网页 loadCalendar 默认 calSel=今天）。
        // G16：保留选中日时不重置、不清当日面板。
        if keepDay {
            // 选中日与当日面板原样保留，只刷新时间线与日历。
        } else {
            if let today = BearyBeijingDay.todayComponents(timeZone: .current) {
                selectedDayKey = BearyBeijingDay.dayKey(year: today.year, month: today.month, day: today.day)
            } else {
                selectedDayKey = nil
            }
            dayEntries = []
            dayEntriesKey = nil
            dayState = .idle
            dayKeyForLoad = nil
        }
        clearStaggerEntries()
        tableView.reloadData()
        updateChrome()
        // 112：非 keepDay 硬重载 force=true（登录翻转/取消编辑等绝不能
        // 被旧身份在途首拉吞掉）；keepDay 刷新走在途跳过口径。
        // 秒开-启动瘦身：日历与当日不再与首拉并行，改由首拉 completion 放行
        // （失败也放行，见 finishTimelineFirstPage；5 秒兜底见
        // scheduleDeferredSecondaryFallback）。keepDay 时当日仍走
        // deferredDayKeyForFirstPage 派生/回落机制，本组只延后日历。
        BearyTimelinePrefetch.cancelPendingPrefetch()
        deferredCalendarFetch = true
        scheduleDeferredSecondaryFallback()
        if keepDay {
            // 112：当日面板暂存选中日、不立即另发当日请求——首屏回包
            // 派生或回落（见 deferredDayKeyForFirstPage）；面板与首屏同批
            // 到达，不再比首屏早到（换一次冗余请求为同批更新）。
            deferredDayKeyForFirstPage = selectedDayKey
            loadTimelineFirstPage(completion: { [weak self] in self?.flushDeferredTimelineSecondary() }, force: false)
        } else {
            deferredDayKey = selectedDayKey
            deferredDayClear = true
            loadTimelineFirstPage(completion: { [weak self] in self?.flushDeferredTimelineSecondary() }, force: true)
        }
    }

    /// TL-9 供容器调用的刷新入口（详情改动、回收站恢复/删除后由容器调）：
    /// 首屏时间线 + 日历月份（强制重拉，日历圆点/统计重算）+ 当日面板重拉，
    /// 不重置选中日、不清当日面板；互动字段变化时按详情口径发 onInteractionChanged。
    /// 选中日由有篇变空时不再跳转（2026-11-04 不跳日口径），只显示该天空态。
    /// 88 包 M14：删帖行级退场——模型里删掉该篇后按旧分区定位做 deleteRows，
    /// 分区空了则 deleteSections，不再整页首拉重载。日历点与统计行仍走强制
    /// 月份重拉刷新（与 refreshAfterDetailChange 同口径），选中日空了由
    /// pendingFixSelCheck 走原有跳转/取消逻辑；总数行本地递减。
    /// 分区增删一律走 applySectionDiff 按新旧分区快照算，不手算：
    /// 当日面板并非恒存在——选中今天删空后面板整区消失（hideEmptyTodayPanel）、
    /// 标签筛选态无面板、非今天删空后同日日期组可能新出现，手算按
    /// dayKey 认面板只删行会让分区数不守恒（153 真机
    /// Invalid_Number_Of_Sections 闪退）。diff 前提不成立回落整表重载。
    /// 随后 pendingFixSelCheck + 强制月份重拉走既有选区跳转/取消逻辑。
    /// P1-8：本方法仅由删帖成功分支调用（容器 API 成功后），
    /// 故此处即删帖成功点，回收站计数 +1。
    /// 乐观删除回滚位点（本批 ①）：remove 时记下的原位；失败时
    /// restoreDeletedEntry 按位插回。timelineIndex／dayIndex／日缓存位点
    /// 为 nil 表示当时不在该处；countsDecremented 记总数／公私计数是否
    /// -1 过；removedFromModel 为 false 时模型没动（只加了回收站计数），
    /// 回滚只复位计数与快照。
    struct TimelineDeleteRemoval {
        let timelineIndex: Int?
        let dayIndex: Int?
        let dayCacheKey: String?
        let dayCacheIndex: Int?
        let countsDecremented: Bool
        let removedFromModel: Bool
    }

    /// 乐观删除（本批 ①）：返回摘行前的原位供失败回滚；调用方忽略返回值时行为不变。
    @discardableResult
    func removeDeletedEntry(_ entry: Entry) -> TimelineDeleteRemoval {
        guard let entryId = entry.id else { return TimelineDeleteRemoval(timelineIndex: nil, dayIndex: nil, dayCacheKey: nil, dayCacheIndex: nil, countsDecremented: false, removedFromModel: false) }
        // 乐观回滚位点：摘行前先记原位（行在时间线／当日面板／日缓存各一处）。
        let timelineIndex = timelineEntries.firstIndex(where: { $0.id == entryId })
        let dayIndex = dayEntries.firstIndex(where: { $0.id == entryId })
        var dayCacheKey: String?
        var dayCacheIndex: Int?
        for (key, list) in dayEntriesCache {
            if let idx = list.firstIndex(where: { $0.id == entryId }) {
                dayCacheKey = key
                dayCacheIndex = idx
                break
            }
        }
        let countsDecremented = countsValue != nil
        // 连续删帖防撞：删帖即作废在途首屏回包——在途回包的 oldSections
        // 仍含本篇，其 diff 若在删帖批更新后到达，会对已删行再发
        // deleteRows（Invalid update 闪退）。seq 守卫会把这类旧回包
        // 丢弃（仅停菊花/收刷新头，不动模型与表）。
        timelineFirstPageSeq += 1
        // 删帖同时作废在途当日回包——删除前发出的 fetchDayEntries
        // 旧回包仍含本篇，到达后会整批替换当日面板并写回日缓存；
        // dayLoadSeq 守卫把它丢弃（回落分支的 refreshAfterDetailChange
        // 已间接推进序号，此处只覆盖常规路径）。
        dayLoadSeq += 1
        // P1-8：先于模型/分区处理加计数——即使模型里已无该篇而走下方
        // refreshAfterDetailChange 回落，删帖成功进回收站的事实不变；
        // 回落的首拉成功后 trashCountValue 会被服务端值覆盖校准，不会累加。
        trashCountValue = max(0, trashCountValue).saturatingAdd(1)
        let oldSections = currentSections()
        var occurrences: [(section: Int, row: Int)] = []
        for (section, sec) in oldSections.enumerated() {
            for (row, e) in sec.entries.enumerated() where e.id == entryId {
                occurrences.append((section, row))
            }
        }
        guard !occurrences.isEmpty else {
            // 模型里没有（已被别处清掉）：只写快照保冷启动不复活，
            // 不整页重拉——墓碑落盘归删除调用方（不依赖模型命中），
            // 重拉读到的还是落盘前的日文件，会把行带回来。
            if let uid = SessionManager.shared.currentUser?.id {
                if !oldestPaperFirst {
                    BearyTimelineCache.save(bucket: BearyLocalBucket.bucket(userId: uid), entries: timelineEntries, hasMore: timelineHasMore, trashCount: trashCountValue, counts: countsValue)
                }
            }
            return TimelineDeleteRemoval(timelineIndex: timelineIndex, dayIndex: dayIndex, dayCacheKey: dayCacheKey, dayCacheIndex: dayCacheIndex, countsDecremented: countsDecremented, removedFromModel: false)
        }
        timelineEntries.removeAll { $0.id == entryId }
        dayEntries.removeAll { $0.id == entryId }
        // N2：删除同步清日缓存，否则切回该日会先闪出已删的旧行
        // （后台刷新虽会纠正，但“先闪后纠”本身就是要修的闪烁）。
        for key in dayEntriesCache.keys {
            dayEntriesCache[key]?.removeAll { $0.id == entryId }
        }
        // 落盘（日文件摘篇＋回收站入桶）归删除调用方的墓碑写，
        // 不再随模型命中与否分叉——模型未命中时旧实现不落盘，
        // 篇会在下次拉取复活（批1止血支3）。
        let panelAffected = selectedDayKey != nil
            && occurrences.contains { oldSections[$0.section].dayKey == selectedDayKey }
        if var counts = countsValue {
            counts.total = max(0, (counts.total ?? 0) - 1)
            if entry.isPublic == true {
                counts.pub = max(0, (counts.pub ?? 0) - 1)
            } else {
                counts.priv = max(0, (counts.priv ?? 0) - 1)
            }
            countsValue = counts
            updateCountsLabel()
            // 计数文案写入后表头高度必须重算（首屏 fitted 时计数为空，高度算短了，
            // 统计行会被 stack 压缩、上下裁剪；2423/3112 两路写入后都补）。
            refreshHeaderHeight()
        }
        // 删帖复活修：此前删帖只清了日落盘与内存模型，没写时间线首屏
        // 快照——冷启动先渲染快照，已删篇会先回来、要等一次静默刷新成功
        // 才纠掉，弱网/刷新失败时就一直复活。此处删帖即把快照同步写回。
        // 筛子档不写盘：快照只代表全部档，筛后快照会污染下次冷启动。
        if let uid = SessionManager.shared.currentUser?.id {
            if !oldestPaperFirst {
                BearyTimelineCache.save(bucket: BearyLocalBucket.bucket(userId: uid), entries: timelineEntries, hasMore: timelineHasMore, trashCount: trashCountValue, counts: countsValue)
            }
        }
        // 分区级 diff 统一算行/分区增删（见方法头注释）；前提不成立
        // （表不在屏、渲染与旧快照对不上、同键双分区计数变等）回落
        // 整表重载，模型已正确、重载即对齐，不带病批更新。
        let finishDeleteRender = { [weak self] in
            guard let self = self else { return }
            // 面板头含计数（“N篇”），需重建头视图；日期组头无计数，不用动。
            // 按当前分区重新定位面板并核渲染行数，对不上宁可整表重载。
            if panelAffected, self.selectedDayKey != nil, self.tableView.numberOfSections > 0 {
                if let panelIndex = self.dayPanelSectionIndex(in: self.currentSections()),
                   !self.reloadDayPanelSectionIfRenderedMatches(oldRowCount: self.expectedRowCount(for: panelIndex, entriesCount: self.dayEntries.count), with: .none) {
                    self.tableView.reloadData()
                }
            }
            self.updateChrome()
        }
        if !applySectionDiff(oldSections: oldSections, completion: finishDeleteRender) {
            tableView.reloadData()
            finishDeleteRender()
        }
        pendingFixSelCheck = true
        for key in monthKeysForCurrentView() {
            fetchCalendarMonth(key: key, force: true)
        }
        return TimelineDeleteRemoval(timelineIndex: timelineIndex, dayIndex: dayIndex, dayCacheKey: dayCacheKey, dayCacheIndex: dayCacheIndex, countsDecremented: countsDecremented, removedFromModel: true)
    }

    /// 乐观删除失败回滚（本批 ①）：把该篇按原位插回时间线／当日面板／
    /// 日缓存（已在时不动，防重复恢复）；落盘逆操作与 remove 的写走同一
    /// 同步队列，先删后补、顺序有保证；总数／公私计数与回收站计数按
    /// remove 的算术对称复位；快照重写回；表整表重载（失败路径正确性优先）。
    /// 注意：seq 守卫已作废的在途回包不恢复（下次刷新重拉）；月份重拉是
    /// 服务端计数、与回滚后的模型一致，不用撤回。
    func restoreDeletedEntry(_ entry: Entry, removal: TimelineDeleteRemoval) {
        guard let entryId = entry.id else { return }
        if removal.removedFromModel {
            if let idx = removal.timelineIndex, !timelineEntries.contains(where: { $0.id == entryId }) {
                timelineEntries.insert(entry, at: min(idx, timelineEntries.count))
            }
            if let idx = removal.dayIndex, !dayEntries.contains(where: { $0.id == entryId }) {
                dayEntries.insert(entry, at: min(idx, dayEntries.count))
            }
            if let key = removal.dayCacheKey, let idx = removal.dayCacheIndex,
               !(dayEntriesCache[key]?.contains(where: { $0.id == entryId }) ?? false),
               var cachedDay = dayEntriesCache[key] {
                cachedDay.insert(entry, at: min(idx, cachedDay.count))
                dayEntriesCache[key] = cachedDay
            }
            // 落盘逆操作：upsert 补回日文件、removeItem 撤出回收站桶。
            if let uid = SessionManager.shared.currentUser?.id {
                BearyEntrySync.shared.runDiaryDiskWrite(accountId: uid) {
                    _ = BearyEntrySyncStore.upsertEntry(accountId: uid, entry: entry)
                }
                BearyEntrySync.shared.runTrashDiskWrite(accountId: uid) {
                    _ = BearyTrashSyncStore.removeItem(accountId: uid, entryId: entryId)
                }
            }
            if removal.countsDecremented, var counts = countsValue {
                counts.total = max(0, counts.total ?? 0).saturatingAdd(1)
                if entry.isPublic == true {
                    counts.pub = max(0, counts.pub ?? 0).saturatingAdd(1)
                } else {
                    counts.priv = max(0, counts.priv ?? 0).saturatingAdd(1)
                }
                countsValue = counts
                updateCountsLabel()
                refreshHeaderHeight()
            }
        }
        // 回收站计数与 remove 的 +1 对称复位（模型在与不在都 + 过 1）。
        trashCountValue = max(0, trashCountValue - 1)
        if let uid = SessionManager.shared.currentUser?.id {
            if !oldestPaperFirst {
                BearyTimelineCache.save(bucket: BearyLocalBucket.bucket(userId: uid), entries: timelineEntries, hasMore: timelineHasMore, trashCount: trashCountValue, counts: countsValue)
            }
        }
        guard isViewLoaded else { return }
        tableView.reloadData()
    }

    /// B5：彻底删除成功后只更新回收站计数（与删帖进回收站的 +1 对称）：
    /// 被删篇早已不在时间线/个人页，彻底删除除计数外不改变任何模型，
    /// 故不再整页重拉时间线与个人页。计数已知时本地 -1、同步写回时间线快照
    /// （仅全部档写盘，快照只代表全部档）；
    /// 计数未知时返回 false，调用方回落原有整页重拉校验，不谎报。
    /// - Returns: 计数是否已本地更新。
    @discardableResult
    func applyTrashPurged() -> Bool {
        guard trashCountKnown else { return false }
        trashCountValue = max(0, trashCountValue - 1)
        if let uid = SessionManager.shared.currentUser?.id {
            if !oldestPaperFirst {
                BearyTimelineCache.save(bucket: BearyLocalBucket.bucket(userId: uid), entries: timelineEntries, hasMore: timelineHasMore, trashCount: trashCountValue, counts: countsValue)
            }
        }
        return true
    }

    /// 游客本地发布成功后本地重读：-1 桶全量落表＋选中日
    /// 面板过滤，不发服务端请求。选中日不变（写过去某天时
    /// 面板即那天）；日历圆点／计数不走服务端聚合，本地篇
    /// 进时间线分组即可见，圆点口径另片处理。
    func refreshGuestLocalAfterPublish() {
        if oldestPaperFirst {
            loadTimelineFirstPage(force: true)
            return
        }
        guard SessionManager.shared.currentUser == nil else { return }
        timelineCacheLoad &+= 1
        // 动效 A2：变前拍旧分区，新篇（含首篇新分区）走局部插入，
        // 不再整表 reloadData 硬出现；diff 前提不成立回落整表。
        let oldSections = currentSections()
        let sourceOwner = BearyBookmarkStore.currentOwner()
        let entries = BearySampleDiaries.localGuestEntries()
        timelineEntries = entries
        registerFooterCorpus(entries: entries, owner: sourceOwner, replacing: true)
        timelineHasMore = false
        timelineState = .loaded
        timelinePageFailed = false
        timelineUnauthorized = false
        if let dayKey = selectedDayKey {
            dayEntries = entries.filter { entry in
                guard let created = entry.createdAt, let key = BearyBeijingDay.dayKey(ofMs: created, tzName: entry.tzName) else { return false }
                return key == dayKey
            }
            dayEntriesKey = dayKey
            dayState = .loaded
            cacheDayEntries(key: dayKey, entries: dayEntries)
        }
        if !applySectionDiff(oldSections: oldSections) {
            tableView.reloadData()
        }
        hasShownTimelineRows = true
        updateCountsLabel()
        refreshHeaderHeight()
        updateChrome()
    }

    /// 发布成功刷新入口（供容器 onPublished 调用，替代直接调 reloadTimeline）：
    /// 根因——reloadTimeline 先把 timelineEntries 清空再走网络首拉，updateChrome
    /// 在“loading＋空表”时必挂骨架屏；发布成功后本地必有缓存，骨架屏是硬重载
    /// 造出来的，不是没数据。本入口：① 先画本地缓存（无缓存的冷启动才回落
    /// reloadTimeline，骨架屏只允许在那里出现）；② 单篇拉取刚发布的那篇、到后
    /// 插到表顶并写回快照，新篇不靠首拉也进首屏；③ 静默首拉（since）随后对齐，
    /// 凭 knownIds／现模型去重，不会重复出现。
    func refreshAfterPublish(entryId: String) {
        if oldestPaperFirst {
            loadTimelineFirstPage(force: true)
            return
        }
        // 游客本地发布（片1）：篇只在 -1 桶，服务端单篇拉取
        // 必 401、缓存桶也算不出——直接本地重读落表。曾登录
        // 退出后再以游客发的篇同样靠这里可见（冷启动恢复的
        // hasPriorSession 门不在此路）。
        if SessionManager.shared.currentUser == nil {
            refreshGuestLocalAfterPublish()
            return
        }
        loadTimelineCachedOrRefresh()
        guard !entryId.isEmpty else { return }
        // 本地化第四批：发布已本地落盘，单篇插顶读本地桶，
        // 不再向 Beary 服务器单篇拉取（本地路/四路同口径）。
        let accountId = SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let bucketHit = BearyEntrySyncStore.loadReadableEntries(
                accountId: accountId, byIds: [entryId])?.first
            let localHit = BearyEntrySyncStore.loadReadableEntries(
                accountId: SessionManager.localAccountId, byIds: [entryId])?.first
            // 两桶同 id 取 updatedAt 较大者，不按桶优先级短路拿旧版。
            let entry = [bucketHit, localHit].compactMap { $0 }
                .max { ($0.updatedAt ?? 0) < ($1.updatedAt ?? 0) }
            DispatchQueue.main.async {
                guard let self = self, let entry,
                      SessionManager.shared.currentUser?.id == accountId
                        || SessionManager.shared.currentUser == nil else { return }
                self.prependPublishedEntry(entry)
            }
        }
    }

    /// 刚发布单篇插顶（refreshAfterPublish 的单篇回包落地）：
    /// 身份未确认时不渲染（账号隔离口径与 loadTimelineCachedOrRefresh 一致）；
    /// 已在表里时不动，防与静默 since 回包重复；按 createdAt 倒序找位插入；
    /// 当天条目同步进当日面板（buildSections 里当天条目只在面板里出现，不进
    /// 时间线组，不同步面板就看不见）；计数 +1、快照写回；表更新走分区
    /// diff（对不上即回落 reloadData，绝不带病插行）。
    func prependPublishedEntry(_ entry: Entry) {
        if oldestPaperFirst {
            loadTimelineFirstPage(force: true)
            return
        }
        guard let entryId = entry.id, !entryId.isEmpty else { return }
        guard BearyLocalBucket.confirmedBucket() != nil else { return }
        guard !timelineEntries.contains(where: { $0.id == entryId }) else { return }
        let oldSections = currentSections()
        let created = entry.createdAt ?? 0
        let timelineIndex = timelineEntries.firstIndex(where: { ($0.createdAt ?? 0) <= created }) ?? timelineEntries.count
        timelineEntries.insert(entry, at: timelineIndex)
        if let selectedKey = selectedDayKey,
           let entryDayKey = entry.createdAt.flatMap({ BearyBeijingDay.dayKey(ofMs: $0, tzName: entry.tzName) }),
           entryDayKey == selectedKey,
           !dayEntries.contains(where: { $0.id == entryId }) {
            let dayIndex = dayEntries.firstIndex(where: { ($0.createdAt ?? 0) <= created }) ?? dayEntries.count
            dayEntries.insert(entry, at: dayIndex)
            if let cachedDay = dayEntriesCache[selectedKey] {
                cacheDayEntries(key: selectedKey, entries: [entry] + cachedDay.filter { $0.id != entryId })
            }
        }
        if var counts = countsValue {
            counts.total = max(0, counts.total ?? 0).saturatingAdd(1)
            if entry.isPublic == true {
                counts.pub = max(0, counts.pub ?? 0).saturatingAdd(1)
            } else {
                counts.priv = max(0, counts.priv ?? 0).saturatingAdd(1)
            }
            countsValue = counts
            updateCountsLabel()
            refreshHeaderHeight()
        }
        if let uid = SessionManager.shared.currentUser?.id {
            if !oldestPaperFirst {
                BearyTimelineCache.save(bucket: BearyLocalBucket.bucket(userId: uid), entries: timelineEntries, hasMore: timelineHasMore, trashCount: trashCountValue, counts: countsValue)
            }
        }
        hasShownTimelineRows = true
        // 动效 A2：分区 diff 是首屏行 diff 的超集——新日期分区／首篇
        // 也走 insertSections＋行 fade，不再因分区数变了回落整表硬切。
        if !applySectionDiff(oldSections: oldSections) {
            tableView.reloadData()
        }
        updateChrome()
    }

    func refreshAfterDetailChange() {
        // 第 4 项删除后守卫：详情/回收站改动后，月份强制重拉到达时
        // 按日历计数复核选中日；2026-11-04 不跳日口径：空也不跳转/取消，
        // 只清挂起、走正常空态，不只靠当日面板变空。
        pendingFixSelCheck = true
        // 缓存优先第 14 项：内存空表时不直走全量首拉挂骨架屏，先走
        // loadTimelineCachedOrRefresh（有快照先落表再静默对齐，无快照
        // 走 reloadTimeline 全量路径；日历/当日由该入口延后放行）。
        // 空表无行可比互动变化，跳过 interactionSnapshot。
        if timelineEntries.isEmpty {
            loadTimelineCachedOrRefresh()
            return
        }
        let before = interactionSnapshot()
        loadTimelineFirstPage { [weak self] in
            guard let strongSelf = self else { return }
            strongSelf.fireInteractionChanges(before: before)
        }
        for key in monthKeysForCurrentView() {
            fetchCalendarMonth(key: key, force: true)
        }
        if let key = selectedDayKey {
            fetchDayEntries(key: key, clear: false)
        }
    }

    /// 只有改了日期或时间才需要重新决定分区、分页边界和选中日。
    /// 普通编辑仍只改命中行，不重拉列表。
    func applyEditedEntry(_ entry: Entry, original: Entry) {
        guard let entryId = entry.id else { return }
        if original.id == entryId, original.createdAt != entry.createdAt || original.tzName != entry.tzName {
            let days = Set([original, entry].compactMap { row in
                row.createdAt.flatMap { BearyBeijingDay.dayKey(ofMs: $0, tzName: row.tzName) }
            })
            // 退掉保存前的旧日预读；不能把已挪走的日记写回原日文件。
            for key in days {
                dayCacheVersions[key, default: 0] += 1
                dayEntriesCache.removeValue(forKey: key)
            }
            if let key = dayKeyForLoad, days.contains(key) {
                dayLoadSeq += 1
                dayKeyForLoad = nil
            }
            if days.count > 1 {
                pendingEditedDays.formUnion(days)
                for key in days { calendarEditVersion[String(key.dropLast(3)), default: 0] &+= 1 }
            }
            // commitEditSave 已落盘，复用本地读取的归属、版本和视口守卫。
            timelineCacheLoad &+= 1
            timelineSyncRefresh.noteSyncCompletion()
            refreshTimelineFromLocalAfterSync(accountId: BearyBookmarkStore.currentOwner().accountId)
            return
        }
        func patched(_ old: Entry) -> Entry {
            var copy = old
            copy.title = entry.title
            copy.content = entry.content
            copy.images = entry.images
            copy.weather = entry.weather
            copy.locationName = entry.locationName
            copy.locationDistrict = entry.locationDistrict
            copy.locationLatitude = entry.locationLatitude
            copy.locationLongitude = entry.locationLongitude
            copy.quoteId = entry.quoteId
            copy.quote = entry.quote
            if let v = entry.publishedAt { copy.publishedAt = v }
            if let v = entry.editDeadline { copy.editDeadline = v }
            if let v = entry.isPublic { copy.isPublic = v }
            if let v = entry.visibility { copy.visibility = v }
            return copy
        }
        // 旧公开态取第一个命中模型的值（首屏 → 当日面板 → 日缓存）；
        // 三处都没有本篇时后面 guard 直接返回，不动计数。
        let oldEntry = timelineEntries.first(where: { $0.id == entryId })
            ?? dayEntries.first(where: { $0.id == entryId })
            ?? dayEntriesCache.values.flatMap({ $0 }).first(where: { $0.id == entryId })
        let oldPublic = oldEntry?.isPublic == true
        var updated = false
        for index in timelineEntries.indices where timelineEntries[index].id == entryId {
            timelineEntries[index] = patched(timelineEntries[index])
            updated = true
        }
        for index in dayEntries.indices where dayEntries[index].id == entryId {
            dayEntries[index] = patched(dayEntries[index])
            updated = true
        }
        for key in dayEntriesCache.keys {
            var list = dayEntriesCache[key] ?? []
            var listUpdated = false
            for index in list.indices where list[index].id == entryId {
                list[index] = patched(list[index])
                listUpdated = true
            }
            if listUpdated {
                dayEntriesCache[key] = list
                updated = true
            }
        }
        guard updated else { return }
        // 公开 ↔ 非公开翻转时公私计数 ±1（与 removeDeletedEntry 同口径，
        // isPublic==true 计公开、其余计私密；总量与月计数不变）。
        let newPublic = entry.isPublic == true
        if oldPublic != newPublic, var counts = countsValue {
            if newPublic {
                counts.pub = max(0, counts.pub ?? 0).saturatingAdd(1)
                counts.priv = max(0, (counts.priv ?? 0) - 1)
            } else {
                counts.pub = max(0, (counts.pub ?? 0) - 1)
                counts.priv = max(0, counts.priv ?? 0).saturatingAdd(1)
            }
            countsValue = counts
            updateCountsLabel()
            refreshHeaderHeight()
        }
        // 首屏快照同步写回（删帖同款）：冷启动先渲染快照，旧字段不得复活。
        // 筛子档不写盘：快照只代表全部档，筛后快照会污染下次冷启动。
        if let uid = SessionManager.shared.currentUser?.id {
            if !oldestPaperFirst {
                BearyTimelineCache.save(bucket: BearyLocalBucket.bucket(userId: uid), entries: timelineEntries, hasMore: timelineHasMore, trashCount: trashCountValue, counts: countsValue)
            }
        }
        // 行高重算（2026-12-10 详情往返截断修）：模型已改，但只重配可见
        // cell 不会让表重算 automaticDimension 缓存的行高——正文变长
        // 后行仍按旧高排版，正文会被截断（详情页是新页、重新排版，
        // 故显示正常）。reloadRows 重配 cell 并重算该行行高，可见与
        // 离屏行都清缓存；.none 不动画、不动滚动位置。
        let sections = currentSections()
        var reloads: [IndexPath] = []
        for sectionIndex in sections.indices {
            for rowIndex in sections[sectionIndex].entries.indices where sections[sectionIndex].entries[rowIndex].id == entryId {
                reloads.append(tableIndexPath(forEntryRow: rowIndex, section: sectionIndex))
            }
        }
        if !reloads.isEmpty {
            tableView.reloadRows(at: reloads, with: .none)
        }
    }

    /// 113 详情互动同步：详情 onInteractionChanged 此前只推 feed，本方法补时间线一路——
    /// timelineEntries / dayEntries / 日缓存三处模型同改，可见行足数重渲；
    /// 详情侧失败回滚口径不动（本方法只写详情传来的确认值，不参与代次/回滚）。
    /// 回应行可即时同步。
    func applyInteraction(entryId: String, emotes: [EmoteCount]?) {
        func patched(_ entry: Entry) -> Entry {
            var copy = entry
            if let value = emotes { copy.emotes = BearyEmoteOrder.merged(previous: copy.emotes, server: value) }
            return copy
        }
        var updated = false
        for index in timelineEntries.indices where timelineEntries[index].id == entryId {
            timelineEntries[index] = patched(timelineEntries[index])
            updated = true
        }
        for index in dayEntries.indices where dayEntries[index].id == entryId {
            dayEntries[index] = patched(dayEntries[index])
            updated = true
        }
        for key in dayEntriesCache.keys {
            var list = dayEntriesCache[key] ?? []
            var listUpdated = false
            for index in list.indices where list[index].id == entryId {
                list[index] = patched(list[index])
                listUpdated = true
            }
            if listUpdated {
                dayEntriesCache[key] = list
                updated = true
            }
        }
        guard updated else { return }
        // 行高重算（同 applyEditedEntry）：点赞/回应数变化会让足行
        // 出现或消失，行高跟着变；只重配可见 cell 不清缓存行高，
        // 足行会被截。reloadRows 重算该行行高，.none 不动滚动位置。
        let sections = currentSections()
        var reloads: [IndexPath] = []
        for sectionIndex in sections.indices {
            for rowIndex in sections[sectionIndex].entries.indices where sections[sectionIndex].entries[rowIndex].id == entryId {
                reloads.append(tableIndexPath(forEntryRow: rowIndex, section: sectionIndex))
            }
        }
        if !reloads.isEmpty {
            tableView.reloadRows(at: reloads, with: .none)
        }
    }

    /// B-G7 local sync patch: timeline and day panel are two independent decodes
    /// of the same entry (currentSections can show one id twice). After either
    /// source reloads, copy interaction/publication state into the other source so
    /// a copy whose own reload failed does not stay split from the fresh state.
    /// Only interaction + publication fields are patched (emotes/
    /// isPublic/publishAt/publishedAt); body and images still require a
    /// full reload. Calendar month counts are monthly aggregates that paginated
    /// lists cannot recompute, so they keep syncing via refreshAfterDetailChange's
    /// forced month refetch; this patch deliberately does not touch calendarCache.
    func patchedEntries(_ target: [Entry], withFresh fresh: [Entry]) -> [Entry] {
        var freshById: [String: Entry] = [:]
        for entry in fresh {
            if let entryId = entry.id { freshById[entryId] = entry }
        }
        return target.map { old in
            guard let entryId = old.id, let freshEntry = freshById[entryId] else { return old }
            var merged = old
            // 表情排序批同款：重拉回包不直接覆盖已显示顺序（新贴追加末尾），
            // 否则顺序敏感的互动签名会误触发跨页同步、把刚贴的顶到前面；
            // 回包缺 emotes 字段时保留旧值，不清空。
            if let freshEmotes = freshEntry.emotes {
                merged.emotes = BearyEmoteOrder.merged(previous: old.emotes, server: freshEmotes)
            }
            merged.isPublic = freshEntry.isPublic
            // 审计-时间线：双副本补丁一并同步 visibility（仅好友切私密后图标不再残留仅好友态）。
            merged.visibility = freshEntry.visibility
            merged.publishAt = freshEntry.publishAt
            if let publishedAt = freshEntry.publishedAt { merged.publishedAt = publishedAt }
            // 批 E 补漏：双副本补丁此前不合并定位字段——日面板/时间线任一副本
            // 先拿到无定位旧值（落盘缓存、旧回包），另一副本重拉拿到定位后也
            // 同步不过去，位置行恒按旧值渲染。两路回包均来自同一列表接口、
            // 同为服务端权威行，故无条件跟随新值（含清定位时新值为 nil）。
            merged.locationName = freshEntry.locationName
            merged.locationDistrict = freshEntry.locationDistrict
            // 审计第 8 轮补正（时间线同款）：双副本补丁同步标签——日面板回包拿到新标签后时间线副本也要跟上，否则 timelinePatchChanged 判不出变化、时间线行恒显旧标签；回包缺 tags 字段时保留旧值，不清空（与 emotes 同口径；服务端富化恒给字段）。
            if let freshTags = freshEntry.tags { merged.tags = freshTags }
            // 双副本补丁同步置顶两字段：首屏新副本已置顶／已取消时，当日
            // 面板旧副本不跟上会让置顶区与原位各显一份旧态（2026-12-13
            // 置顶多出一篇同批修）。pinned 缺失按未置顶计（isPinned 口径），
            // 无条件跟随新值。
            merged.pinned = freshEntry.pinned
            merged.pinnedAt = freshEntry.pinnedAt
            return merged
        }
    }

    func interactionSnapshot() -> [String: String] {
        var snapshot: [String: String] = [:]
        let allEntries = timelineEntries + dayEntries
        for entry in allEntries {
            guard let entryId = entry.id else { continue }
            snapshot[entryId] = BearyEmoteOrder.signature(entry.emotes)
        }
        return snapshot
    }

    func fireInteractionChanges(before: [String: String]) {
        var fired: Set<String> = []
        let allEntries = timelineEntries + dayEntries
        for entry in allEntries {
            guard let entryId = entry.id, !fired.contains(entryId) else { continue }
            let signature = BearyEmoteOrder.signature(entry.emotes)
            if before[entryId] != signature {
                fired.insert(entryId)
                onInteractionChanged?(entryId, entry.emotes)
            }
        }
    }

    /// 下拉进度驱动同步缝线（Li 2026-12-16）：不画刷新图标/转圈，
    /// 拉动比例（手指行程/140pt 阈值）直接驱动顶栏缝线橙墨从两边
    /// 往中间画；比例不封顶，超过 1 的部分是过拉（缝线原地形变＋音效，
    /// 宿主侧换算）。未过阈值松手由 scrollViewDidEndDragging 回弹
    /// 恢复状态机。同步中/首屏加载中不画进度（不重复触发）。
    func updateCustomPullIndicator() {
        if isCustomPullRefreshing || timelineState == .loading {
            pullEngageTranslation = nil
            return
        }
        if !tableView.isDragging {
            pullEngageTranslation = nil
            return
        }
        let panTranslation = tableView.panGestureRecognizer.translation(in: tableView).y
        if tableView.contentOffset.y <= -tableView.contentInset.top && pullEngageTranslation == nil {
            pullEngageTranslation = panTranslation
        }
        guard pullEngageTranslation != nil else { return }
        let fingerRaw = max(0, panTranslation - (pullEngageTranslation ?? panTranslation))
        let progress = fingerRaw / 140
        SceneDelegate.chrome?.updatePullSyncSeam(progress: progress)
    }

    /// 下拉过阈值松手触发一次手动同步；状态广播如实接管缝线，
    /// 不能把本地列表刷新当成同步回执。同步中再下拉不重复触发。
    func beginCustomPullRefresh() {
        if isCustomPullRefreshing || timelineState == .loading
            || BearyEntrySync.shared.displaySyncState == .syncing {
            SceneDelegate.chrome?.updatePullSyncSeam(progress: nil)
            return
        }
        pullSyncRefreshing = true
        // 首屏刷新节流只针对本地列表，不得吞掉明确的手动同步意图。
        let throttled = TapThrottle.isThrottled(since: lastTimelineFirstPageSuccessAt, interval: 5) && !timelineEntries.isEmpty
        let willSync = BearyEntrySync.shared.displayAccountId != nil
        SceneDelegate.chrome?.beginPullSyncSeam(willSync: willSync)
        // 继续使用原手动入口的选路与在途去重；身份未确认只刷新本地。
        if willSync { BearyEntrySync.shared.syncNow() }
        if throttled {
            endCustomPullRefresh()
            return
        }
        pendingEntryJumpCheck = true
        reloadTimeline(keepSelectedDay: true)
        refreshHeaderHeight()
    }

    func endCustomPullRefresh() {
        guard pullSyncRefreshing else { return }
        pullSyncRefreshing = false
        SceneDelegate.chrome?.finishPullSyncSeam()
    }

    /// 发布后补拉待办变迁（第三批体验检查第 1 项）：只处理选中日——先清
    /// 分区快照再重载面板分区，刷新表头“同步中”后缀；待办已落盘
    /// （resolved）时再静默重拉该日，把新篇接进面板（未变时回包不碰表）。
    @objc func handlePendingRefetchChanged(_ note: Notification) {
        guard let dayKey = note.userInfo?["dayKey"] as? String, dayKey == selectedDayKey else { return }
        cachedSections = nil
        updateChrome()
        if !reloadDayPanelSectionIfStable() { tableView.reloadData() }
        if note.userInfo?["resolved"] as? Bool == true {
            fetchDayEntries(key: dayKey, clear: false)
        }
    }

    /// 同步完成自动刷新：只认当前账号（游客为哨兵 -1）的广播，日记腿
    /// 失败时盘上无新数据跳过。正在滚动中先挂起，停稳
    /// 后由 consumePendingSyncRefreshIfNeeded 消费，不打扰滚动。
    /// 清除本机数据后：内存日缓存/月历/筛选全失效，整表重拉到
    /// 空态，不留旧日记挂屏（2026-12-23 真机：清后要退 App
    /// 重进才消失）。reloadTimeline 自带模型重置与首拉。
    @objc func handleLocalDataDidClear() {
        timelineSyncRefresh.retire()
        clearDayCacheForAccountChange()
        hideWelcomeBackCard()
        reloadTimeline()
        refreshWelcomeBackCard()
        refreshGuestBackupCard()
    }

    @objc func handleSyncDidComplete(_ note: Notification) {
        let effectiveAccountId = SessionManager.shared.currentUser?.id ?? BearySampleDiaries.guestAccountId
        guard note.userInfo?["accountId"] as? Int == effectiveAccountId,
              note.userInfo?["diaryFailed"] as? Bool != true else { return }
        timelineSyncRefresh.noteSyncCompletion()
        refreshTimelineFromLocalAfterSync(accountId: effectiveAccountId)
    }

    private var syncRefreshCanRun: Bool {
        syncRefreshPageVisible && !syncRefreshAppearanceSuspended && isViewLoaded && !view.isHidden
            && view.window?.windowScene?.activationState == .foregroundActive
    }

    private var syncRefreshBlocksLayout: Bool {
        !syncRefreshCanRun || tableView.isTracking || tableView.isDragging || tableView.isDecelerating
            || tableView.hasUncommittedUpdates
    }

    /// Chrome owns logical page visibility independently of controller
    /// appearance. A permanently visible split column is still a live
    /// timeline; a transient edge-swipe preview is not.
    func setSyncRefreshPageVisible(_ visible: Bool) {
        guard syncRefreshPageVisible != visible else { return }
        syncRefreshPageVisible = visible
        if visible {
            consumePendingSyncRefreshIfNeeded()
        } else {
            seamGeometry.suspend()
            timelineSyncRefresh.cancelIdleRetry()
        }
    }

    /// Coalesce a burst of sync notifications and finish scrolling before
    /// applying the newest exact owner/archive snapshot.
    func consumePendingSyncRefreshIfNeeded() {
        if seamGeometry.pending, syncRefreshCanRun { syncSeamVisibilityChanged() }
        guard timelineSyncRefresh.pending, timelineSyncRefresh.active == nil else { return }
        guard !syncRefreshBlocksLayout else {
            schedulePendingSyncRefreshIdleCheck()
            return
        }
        let accountId = SessionManager.shared.currentUser?.id ?? BearySampleDiaries.guestAccountId
        refreshTimelineFromLocalAfterSync(accountId: accountId)
    }

    /// A long press may end without a drag callback; a batch can also
    /// outlast a single check. Only while this page is active, continue one
    /// low-frequency settle probe (0.5s, 1s, then 2s), never another archive
    /// read or layout while UIKit is busy. Real lifecycle/scroll hooks
    /// consume immediately; a canceled token cannot revive an old probe.
    private func schedulePendingSyncRefreshIdleCheck() {
        guard syncRefreshCanRun, let retry = timelineSyncRefresh.scheduleIdleRetry() else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + retry.delay) { [weak self] in
            guard let self, self.timelineSyncRefresh.fireIdleRetry(retry.token) else { return }
            guard self.syncRefreshCanRun else {
                self.timelineSyncRefresh.cancelIdleRetry()
                return
            }
            self.consumePendingSyncRefreshIfNeeded()
        }
    }

    func refreshTimelineFromLocalAfterSync(accountId: Int) {
        guard let token = timelineSyncRefresh.request(blocked: syncRefreshBlocksLayout) else {
            schedulePendingSyncRefreshIdleCheck()
            return
        }
        let sourceOwner = BearyBookmarkStore.currentOwner()
        guard sourceOwner.accountId == accountId, let bucket = BearyLocalBucket.confirmedBucket(),
              let authority = BearyEntrySyncStore.TimelineRead(timelineReadContext(bucket)) else {
            _ = timelineSyncRefresh.finish(token)
            return
        }
        let ascending = oldestPaperFirst
        let window = max(timelineEntries.count, firstPageLimit)
        let version = timelineEntriesVersion
        let proof = BearyEntrySyncStore.RowSnapshot.capture()
        let selected = selectedDayKey
        let editedDays = pendingEditedDays
        let extra: Set<String> = ascending ? paperSupplementKeys().union(editedDays) : []
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let revisionBeforeRead = BearyEntrySyncStore.archiveRevision(accountId: accountId)
            let paper = ascending ? proof.flatMap {
                BearyEntrySyncStore.oldestPaperPage(accountId: accountId, proof: $0,
                    after: nil, seenIds: [], limit: window, supplemental: extra)
            } : nil
            // 改日要把原日精确重计，不能把部分可读档案里缺失的一天当作零篇。
            // 正常档案只读一遍；部分档案仍可展示，圆点等完整读取后再纠正。
            let needsCounts = !ascending && !editedDays.isEmpty
            let complete = needsCounts ? BearyEntrySyncStore.loadAllEntries(accountId: accountId) : nil
            let local = ascending ? nil : (complete ?? BearyEntrySyncStore.loadReadableEntries(accountId: accountId)
                ?? (needsCounts ? nil : BearyEntrySyncStore.loadAllEntries(accountId: accountId)))
            // 两个本地读取器都已按时间、ID 降序去重。选中日与改日圆点
            // 同一轮在后台分组，不在主线程逐篇跑日历换算。
            let sorted = paper?.entries ?? local?.filter { !$0.isArchived }
            let keys = editedDays.union([selected].compactMap { $0 })
            let byDay: [String: [Entry]] = paper?.days ?? (sorted ?? []).reduce(into: [:]) { days, row in
                guard !keys.isEmpty, let ms = row.createdAt,
                      let key = BearyBeijingDay.dayKey(ofMs: ms, tzName: row.tzName),
                      keys.contains(key) else { return }
                days[key, default: []].append(row)
            }
            let revisionAfterRead = BearyEntrySyncStore.archiveRevision(accountId: accountId)
            DispatchQueue.main.async {
                guard let self, self.timelineSyncRefresh.finish(token) else { return }
                defer { self.consumePendingSyncRefreshIfNeeded() }
                guard BearyLocalBucket.confirmedBucket() == bucket,
                      authority.admits(self.timelineReadContext(bucket)) else { return }
                if self.syncRefreshBlocksLayout {
                    self.timelineSyncRefresh.deferRefresh()
                    self.schedulePendingSyncRefreshIdleCheck()
                    return
                }
                // A partial or superseded read cannot roll the visible list
                // back across a later commit. A queued sync gets a fresh read.
                guard let sorted else { return }
                guard revisionBeforeRead == revisionAfterRead,
                      revisionAfterRead == BearyEntrySyncStore.archiveRevision(accountId: accountId) else {
                    self.timelineSyncRefresh.deferUnstableReadOnce()
                    return
                }
                guard ascending == self.oldestPaperFirst else { return }
                guard selected == self.selectedDayKey else {
                    self.timelineSyncRefresh.deferRefresh()
                    return
                }
                if ascending {
                    guard proof?.current() == true, version == self.timelineEntriesVersion,
                          extra == self.paperSupplementKeys().union(editedDays) else {
                        self.timelineSyncRefresh.deferUnstableReadOnce()
                        return
                    }
                }
                if paper != nil || complete != nil {
                    self.updateEditedCalendarDays(editedDays, rows: byDay)
                }
                self.applySyncedLocalTimeline(sorted, selectedRows: selected.flatMap { byDay[$0] } ?? [],
                    paper: paper, photoRetryAccount: accountId,
                    photoRetryRevision: revisionAfterRead, footerSourceOwner: sourceOwner)
            }
        }
    }

    struct SyncViewportAnchor {
        let occurrence: BearyEntrySyncStore.TimelineSyncOccurrence
        let viewportOffset: CGFloat
    }

    private func syncOccurrenceSections(_ sections: [DaySection]) -> [BearyEntrySyncStore.TimelineSyncOccurrence.Section] {
        sections.map { .init(dayKey: $0.dayKey, ids: $0.entries.map(\.id)) }
    }

    func captureSyncViewportAnchors() -> [SyncViewportAnchor] {
        let sections = currentSections()
        let identities = syncOccurrenceSections(sections)
        return (tableView.indexPathsForVisibleRows ?? []).sorted().compactMap { path in
            guard sections.indices.contains(path.section),
                  let row = entryRow(forTableRow: path.row, section: path.section),
                  let occurrence = BearyEntrySyncStore.TimelineSyncOccurrence.capture(section: path.section,
                                                                        row: row, in: identities),
                  let cell = tableView.cellForRow(at: path) as? BearyTimelineCell,
                  cell.displayedEntryId == occurrence.entryID else { return nil }
            return SyncViewportAnchor(occurrence: occurrence,
                viewportOffset: tableView.rectForRow(at: path).minY - tableView.contentOffset.y)
        }
    }

    func restoreSyncViewport(_ anchors: [SyncViewportAnchor], fallback: CGPoint, wasAtTop: Bool) {
        let identities = syncOccurrenceSections(currentSections())
        let inset = tableView.adjustedContentInset
        let minimum = -inset.top
        let maximum = max(minimum, tableView.contentSize.height - tableView.bounds.height + inset.bottom)
        var target = wasAtTop ? minimum : min(max(fallback.y, minimum), maximum)
        for anchor in wasAtTop ? [] : anchors {
            guard let position = anchor.occurrence.resolve(in: identities) else { continue }
            let path = tableIndexPath(forEntryRow: position.row, section: position.section)
            guard path.section < tableView.numberOfSections,
                  path.row < tableView.numberOfRows(inSection: path.section) else { continue }
            target = BearyScrollAnchor.clampedOffsetY(in: tableView, rowTop: tableView.rectForRow(at: path).minY,
                viewportOffset: anchor.viewportOffset, contentInset: inset)
            break
        }
        if abs(target - tableView.contentOffset.y) > 0.5 {
            tableView.setContentOffset(CGPoint(x: fallback.x, y: target), animated: false)
        }
    }

    /// 同步后本地全量落表（主线程）：保留选中日与滚动位置。
    func applySyncedLocalTimeline(_ sorted: [Entry], selectedRows: [Entry],
                                  paper: BearyEntrySyncStore.PaperPage? = nil, photoRetryAccount: Int, photoRetryRevision: Int?,
                                  footerSourceOwner: BearyBookmarkProjection.Owner? = nil) {
        defer { refreshPaperPins() }
        let shownCount = max(timelineEntries.count, firstPageLimit)
        let shown = Array(sorted.prefix(shownCount))
        if let owner = footerSourceOwner {
            registerFooterCorpus(entries: shown + selectedRows, owner: owner, replacing: true)
        }
        // 改日可能只影响分页之外的选中日，或保留原 updatedAt。
        func matches(_ lhs: Entry, _ rhs: Entry) -> Bool {
            lhs.id == rhs.id && lhs.updatedAt == rhs.updatedAt &&
            lhs.createdAt == rhs.createdAt && lhs.tzName == rhs.tzName &&
            lhs.pinned == rhs.pinned && lhs.pinnedAt == rhs.pinnedAt &&
            lhs.isFaceLocked == rhs.isFaceLocked && lhs.isArchived == rhs.isArchived
        }
        // Every accepted sync invalidates earlier local cache handoffs,
        // even when the visible rows themselves need no new layout.
        timelineCacheLoad &+= 1
        let unchanged = timelineState == .loaded
            && shown.elementsEqual(timelineEntries, by: matches)
            && (selectedDayKey == nil || (dayState == .loaded && dayEntriesKey == selectedDayKey
                && selectedRows.elementsEqual(dayEntries, by: matches)))
            && (paper?.days.allSatisfy { key, rows in
                let current = key == selectedDayKey ? dayEntries : (dayEntriesCache[key] ?? [])
                return rows.elementsEqual(current, by: matches)
                    && rows.map { entrySignature($0) } == current.map { entrySignature($0) }
            } ?? true)
        if unchanged {
            timelineHasMore = paper.map { !$0.exhaustedArchive } ?? (sorted.count > timelineEntries.count)
            // Bytes can arrive without any Entry timestamp change. Only the
            // visible normal owner's previously failed exact slot may retry.
            let waiting = tableView.visibleCells.compactMap { $0 as? BearyTimelineCell }.filter(\.hasRecoveredPhotoWaiting)
            if !waiting.isEmpty, let revision = photoRetryRevision, revision > 0,
               revision == BearyEntrySyncStore.archiveRevision(accountId: photoRetryAccount) {
                let visibleIds = Set(waiting.compactMap(\.displayedEntryId))
                let owners = Dictionary(sorted.compactMap { entry -> (String, Entry)? in
                    guard let id = entry.id, visibleIds.contains(id) else { return nil }
                    return (id, entry)
                }, uniquingKeysWith: { first, _ in first })
                for cell in waiting {
                    guard let id = cell.displayedEntryId, let owner = owners[id] else { continue }
                    let source = footerSourceOwner.flatMap { source in
                        source.accountId == photoRetryAccount && source == BearyBookmarkStore.currentOwner()
                            && footerCorpusOwner(for: owner) == source ? source : nil
                    }
                    // The grid recovery uses the same proven owner as the
                    // existing Live Photo recovery, before starting any read.
                    if let source { cell.bindFooterSourceIfUnproved(source) }
                    cell.retryRecoveredNormalPhotos(entry: owner, accountId: photoRetryAccount, revision: revision)
                    if let source {
                        cell.retryRecoveredNormalLivePhotos(entry: owner, owner: source, revision: revision)
                    }
                }
            }
            return
        }
        // Capture the actual visible occurrence before committing new rows.
        let offset = tableView.contentOffset
        let wasAtTop = offset.y <= -tableView.adjustedContentInset.top + 0.5
        let anchors = wasAtTop ? [] : captureSyncViewportAnchors()
        timelineEntries = shown
        timelineHasMore = paper.map { !$0.exhaustedArchive } ?? (sorted.count > timelineEntries.count)
        timelineState = .loaded
        timelinePageFailed = false
        dayEntriesCache.removeAll()
        if let paper { installPaperDays(paper.days) }
        else if let key = selectedDayKey {
            dayEntries = selectedRows
            dayEntriesKey = key
            cacheProjectedDay(key: key, entries: selectedRows)
            dayState = .loaded
        }
        tableView.reloadData()
        updateCountsLabel()
        refreshHeaderHeight()
        updateChrome()
        tableView.layoutIfNeeded()
        restoreSyncViewport(anchors, fallback: offset, wasAtTop: wasAtTop)
    }

    // The descending timeline keeps its original pagination. The pin section
    // only supplements its existing day cache, never the pagination cursor.
    func refreshPaperPins(includingAscending: Bool = false) {
        let ascending = oldestPaperFirst
        guard includingAscending || !ascending else { return }
        paperPinScan?.cancel()
        paperPinEpoch &+= 1
        guard !BearyDevPreviewState.fakeEntriesEnabled,
              let proof = BearyEntrySyncStore.RowSnapshot.capture(),
              let bucket = BearyLocalBucket.confirmedBucket(),
              let authority = BearyEntrySyncStore.TimelineRead(timelineReadContext(bucket)) else { return }
        let epoch = paperPinEpoch
        let owner = BearyBookmarkStore.currentOwner()
        let previous = Set(dayEntriesCache.compactMap { key, rows in
            rows.contains(where: { $0.isPinned }) ? key : nil
        })
        let job = BlockOperation()
        paperPinScan = job
        job.addExecutionBlock { [weak self, weak job] in
            guard let job, !job.isCancelled,
                  let days = BearyEntrySyncStore.paperPinDays(accountId: owner.accountId,
                    proof: proof, previous: previous, active: { !job.isCancelled }) else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.paperPinEpoch == epoch, self.oldestPaperFirst == ascending,
                      owner == BearyBookmarkStore.currentOwner(), proof.current(),
                      authority.admits(self.timelineReadContext(bucket)) else { return }
                if self.tableView.hasUncommittedUpdates || self.tableView.isDragging ||
                    self.tableView.isDecelerating || self.batchSelect?.isActive == true {
                    self.retryPaperPins(epoch)
                    return
                }
                self.acceptPaperPinProof(proof, authority: authority, bucket: bucket, days: days)
                let previousPins = self.pinnedEntriesForTimelineSection().map { self.entrySignature($0) }
                let offset = self.tableView.contentOffset
                let top = offset.y <= -self.tableView.adjustedContentInset.top + 0.5
                let anchors = top ? [] : self.captureSyncViewportAnchors()
                for (key, rows) in days {
                    self.cacheProjectedDay(key: key, entries: rows)
                }
                let current = self.pinnedEntriesForTimelineSection()
                self.registerFooterCorpus(entries: current, owner: owner)
                guard previousPins != current.map({ self.entrySignature($0) }) else { return }
                self.cachedSections = nil
                self.tableView.reloadData()
                self.updateChrome()
                self.tableView.layoutIfNeeded()
                self.restoreSyncViewport(anchors, fallback: offset, wasAtTop: top)
            }
        }
        DispatchQueue.global(qos: .utility).async { job.start() }
    }

    private func retryPaperPins(_ epoch: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
            guard let self, epoch == self.paperPinEpoch else { return }
            if self.tableView.hasUncommittedUpdates || self.tableView.isDragging ||
                self.tableView.isDecelerating || self.batchSelect?.isActive == true {
                self.retryPaperPins(epoch)
            } else { self.refreshPaperPins(includingAscending: true) }
        }
    }
}
