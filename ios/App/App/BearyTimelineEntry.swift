import UIKit

// O-2 拆分：时间线对外入口（自 BearyTimelineViewController.swift 纯搬移，零行为变化）

extension BearyTimelineViewController {

    // MARK: - 对外入口（容器在 tab 切入/重进时调用）


    /// 顶栏透度批（容器调用，见 SceneDelegate.applyHeaderTopInsets）：主滚动视图即 tableView，
    /// 表框贴页顶 + .never，故属性内边距即视觉顶距：显示 = 安全区顶 + 60，收起 = 安全区顶
    /// （本页在容器里恒收起，显示值只在首页当前、时间线已建未亮时经容器统一发一次，切页时即改回收起）。
    /// 底内边距同步补安全区底（.never 后旧视觉底 = 90 + 安全区底）。本页无公开回顶方法、
    /// 再点当前 tab 口径（容器重拍分支）：已在顶部才刷新，否则只回顶（见 scrollToTop/isAtTop）。
    func applyHeaderTopInset(visible: Bool) {
        headerTopInsetVisible = visible
        // 自定义下拉刷新进行中不改写（消息页同款守卫）：刷新中内边距是基线 +84，
        // 容器重发顶距会打断指示器。
        guard !isCustomPullRefreshing else { return }
        let top = view.safeAreaInsets.top + (visible ? 60 : 0) + BearyDeveloperMode.shared.devBannerInset
        refreshFailedBannerTopConstraint?.constant = (visible ? 60 : 0) + BearyDeveloperMode.shared.devBannerInset
        let bottom = BearyChrome.chromeBottomInset(includesFab: true, width: view.bounds.width, safeAreaBottom: view.safeAreaInsets.bottom)
        if tableView.contentInset.top != top || tableView.contentInset.bottom != bottom {
            // 冷启动/首进回顶：内边距变大时偏移不动，标题行会顶进状态栏区
            //（首建时 inset 0→安全区顶、偏移仍停 0）；仅当正停在旧顶（容差
            // 1pt，与 isAtTop 同口径）才跟到新顶，深处滚动位置不动。
            let wasAtTop = tableView.contentOffset.y <= -tableView.contentInset.top + 1 // beary-lint: allow
            tableView.contentInset.top = top
            tableView.contentInset.bottom = bottom
            tableView.scrollIndicatorInsets.top = top
            tableView.scrollIndicatorInsets.bottom = bottom
            if wasAtTop {
                tableView.contentOffset = CGPoint(x: 0, y: -top)
            }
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

    func loadTimelineCachedOrRefresh() {
        // 账号隔离：身份未确认时绝不渲染 lastKnownUserId 桶（冷启动登 demo 号
        // 却看到自己号数据的根因）；显骨架加载态，等 /me 回包后容器重调。
        guard let bucket = BearyLocalBucket.confirmedBucket() else {
            identityPendingFirstLoad = true
            updateChrome()
            // 截图测试诊断（种子模式才写，生产不动）：桶算不出时记一笔。
            if ProcessInfo.processInfo.arguments.contains("-BearyScreenshotSeed") {
                view.accessibilityIdentifier = "timeline bucket=nil entries=\(timelineEntries.count) state=\(timelineState)"
            }
            return
        }
        identityPendingFirstLoad = false
        // 默认示例日记：首次打开的游客在读缓存前播种一次（幂等；
        // 已登录／已播种／−1 桶非空时直接返回），随后空快照分支落本地日记。
        BearySampleDiaries.ensureSeededIfNeeded()
        // 秒开-启动瘦身：自己的首载若与预取撞车，待发预取取消（自己的首拉
        // 已覆盖，不再重复发一份）；已发出的预取由首拉接手复用（见
        // fetchTimelineFirstPageFull 的 adoptFirstPageIfInFlight）。
        // 账号翻转/冷启动即 fresh entry：不另发请求（本函数随后即重拉）。
        BearyTimelinePrefetch.cancelPendingPrefetch()
        // 审计 13：读盘 + 解码在缓存 IO 队列，界面先不阻塞；回包到主线程
        // 后再应用。桶已换（账号切换）时旧回包直接丢弃，不覆盖新桶内容。
        BearyTimelineCache.load(bucket: bucket) { [weak self] snap in
            guard let self = self else { return }
            self.applyTimelineCacheSnapshot(snap, bucket: bucket)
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
        guard let snap = snap, !snap.entries.isEmpty else {
            // 游客本地日记：从未登录过的游客空快照时直接落本地 −1 桶的日记（不走 reloadTimeline，
            // 否则首拉 401 会把空表判失败）；无本地日记时走旧全量路径。
            if SessionManager.shared.currentUser == nil,
               !SessionManager.shared.hasPriorSession,
               !BearySampleDiaries.localGuestEntries().isEmpty {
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
        if ProcessInfo.processInfo.arguments.contains("-BearyScreenshotSeed") {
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

    /// 游客本地日记：把本地 −1 桶日记按缓存快照同款口径落表（当日面板顶上
    /// 今天的日记、其余按日分组见 buildSections），随后同样走静默首拉对齐——
    /// 游客首拉必 401，失败分支有游客守卫（见 fetchTimelineFirstPageFull），
    /// 本地行不被清掉、不亮失败条。
    func applyGuestLocalTimeline() {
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
        let samples = BearySampleDiaries.localGuestEntries()
        guard !samples.isEmpty else { return }
        timelineEntries = samples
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
    /// P0-1 例外：当日面板分区（dayKey == 选中日）在 currentSections 里
    /// 恒存在（即使 dayEntries 为空也占一个分区），变空时绝不能 deleteSections——
    /// 那会与数据源分区数脱节、且 completion 的 reloadSections(面板分区）越界崩溃；
    /// 面板变空只 deleteRows，随后 pendingFixSelCheck + 强制月份重拉走既有
    /// 选区跳转/取消逻辑。P1-8：本方法仅由删帖成功分支调用（容器 API 成功后），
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
        trashCountValue += 1
        let oldSections = currentSections()
        var occurrences: [(section: Int, row: Int)] = []
        for (section, sec) in oldSections.enumerated() {
            for (row, e) in sec.entries.enumerated() where e.id == entryId {
                occurrences.append((section, row))
            }
        }
        guard !occurrences.isEmpty else {
            // 模型里没有（已被别处清掉），退回原有整页重拉保底；同时把
            // 快照同步写回（模型里已无本篇），免得重拉失败时快照复活它。
            // 筛子档不写盘：快照只代表全部档，筛后快照会污染下次冷启动。
            if let uid = SessionManager.shared.currentUser?.id {
                BearyTimelineCache.save(bucket: BearyLocalBucket.bucket(userId: uid), entries: timelineEntries, hasMore: timelineHasMore, trashCount: trashCountValue, counts: countsValue)
            }
            refreshAfterDetailChange()
            return TimelineDeleteRemoval(timelineIndex: timelineIndex, dayIndex: dayIndex, dayCacheKey: dayCacheKey, dayCacheIndex: dayCacheIndex, countsDecremented: countsDecremented, removedFromModel: false)
        }
        timelineEntries.removeAll { $0.id == entryId }
        dayEntries.removeAll { $0.id == entryId }
        // N2：删除同步清日缓存，否则切回该日会先闪出已删的旧行
        // （后台刷新虽会纠正，但“先闪后纠”本身就是要修的闪烁）。
        for key in dayEntriesCache.keys {
            dayEntriesCache[key]?.removeAll { $0.id == entryId }
        }
        // 落盘同清：否则切回该日会先闪出已删的旧行（静默刷新虽会纠正，但先闪后纠同样要修）。
        // 删帖落盘写走同步队列（不卡主线程，同时记写盘代际）。
        if let uid = SessionManager.shared.currentUser?.id {
            BearyEntrySync.shared.runDiaryDiskWrite(accountId: uid) {
                // r17-C2：落盘写返回结果，失败记日志（内存态已更新，静默刷新会纠正）。
                let ok = BearyEntrySyncStore.removeEntry(accountId: uid, entryId: entryId)
                if !ok { BearyLog.debug(tag: "BearyEntrySync", "removeEntry failed account=%d entry=%@", uid, entryId) }
            }
            // 回收站桶同增：删帖即进回收站，下次进回收站页先读本地就能看到该条
            //（桶不存在时不建半截桶，进页走网络首拉；下次静默刷新用服务端值纠正残差）。
            // 26-25：进桶写走同步队列（不卡主线程删行）；进页读桶走同一队列
            //（loadFirstPage 经 runDiskWrite），先入队先执行，删完立刻进页仍能看到该条。
            // r17-C2：进桶写返回结果，失败记日志（无桶可写时返回 true，不记日志）。
            let retentionDays = BearyPlusGate.trashRetentionDays(user: SessionManager.shared.currentUser)
            BearyEntrySync.shared.runTrashDiskWrite(accountId: uid) {
                if !BearyTrashSyncStore.prependDeleted(accountId: uid, entry: entry, retentionDays: retentionDays) {
                    BearyLog.debug(tag: "BearyEntrySync", "prependDeleted failed account=%d entry=%@", uid, entry.id ?? "-")
                }
            }
        }
        let newSections = currentSections()
        var rowDeletes: [IndexPath] = []
        var sectionDeletes = IndexSet()
        var panelAffected = false
        for occ in occurrences {
            let oldKey = oldSections[occ.section].dayKey
            // 置顶区在最前面时当日面板不在 0 组：按旧快照的 dayKey 认面板；
            // 置顶区删篇走 sectionDeletes（整区消失），不走行删。
            let isDayPanel = occ.section < oldSections.count && selectedDayKey != nil && oldSections[occ.section].dayKey == selectedDayKey
            if isDayPanel { panelAffected = true }
            if isDayPanel {
                // P0-1：只删行（见方法头注释）——旧 1 行 → 新 0 行，与
                // 数据源的空面板分区一致；completion 的 reloadSections(面板分区）
                // 因此仍在界内，可重建含计数的面板头。
                rowDeletes.append(tableIndexPath(forEntryRow: occ.row, section: occ.section))
            } else if occ.section < newSections.count && newSections[occ.section].dayKey == oldKey && !newSections[occ.section].entries.isEmpty {
                rowDeletes.append(tableIndexPath(forEntryRow: occ.row, section: occ.section))
            } else {
                sectionDeletes.insert(occ.section)
            }
        }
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
            BearyTimelineCache.save(bucket: BearyLocalBucket.bucket(userId: uid), entries: timelineEntries, hasMore: timelineHasMore, trashCount: trashCountValue, counts: countsValue)
        }
        // 连续删帖防撞：表当前已渲染行数须与 oldSections 一致才发批更新；
        // 若上一批动画/另一路更新还没落定（行数对不上），批更新必按旧
        // 下标删错行导致 Invalid update 闪退——此时模型已正确，整表重载
        // 即与模型对齐，不带病批更新。
        let renderedMatchesOld: Bool = {
            guard tableView.numberOfSections == oldSections.count else { return false }
            for section in 0..<oldSections.count {
                guard tableView.numberOfRows(inSection: section) == expectedRowCount(for: section, entriesCount: oldSections[section].entries.count) else { return false }
            }
            return true
        }()
        if renderedMatchesOld {
            tableView.performBatchUpdates({
                if !rowDeletes.isEmpty { self.tableView.deleteRows(at: rowDeletes, with: .fade) }
                if !sectionDeletes.isEmpty { self.tableView.deleteSections(sectionDeletes, with: .fade) }
            }, completion: { [weak self] _ in
                guard let self = self else { return }
                // 面板头含计数（“N篇”），需重建头视图；日期组头无计数，不用动。
                // 批更新完成前用户若已切日/切页，面板序号可能已变——
                // 越界 reloadSections 同样会闪退，先守卫再重载。
                if panelAffected, self.selectedDayKey != nil, self.tableView.numberOfSections > 0 {
                    // 行数守卫：批更新完成前若当日回包已改写模型（切日／静默刷新），
                    // 表的已渲染行数与当前模型对不上，直接 reloadSections(面板分区）
                    // 会 Invalid number of rows——回落整表重载。
                    let panelIndex = self.dayPanelSectionIndex(in: self.currentSections()) ?? 0
                    if !self.reloadDayPanelSectionIfRenderedMatches(oldRowCount: self.expectedRowCount(for: panelIndex, entriesCount: self.dayEntries.count), with: .none) {
                        self.tableView.reloadData()
                    }
                }
            })
        } else {
            tableView.reloadData()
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
                counts.total = (counts.total ?? 0) + 1
                if entry.isPublic == true {
                    counts.pub = (counts.pub ?? 0) + 1
                } else {
                    counts.priv = (counts.priv ?? 0) + 1
                }
                countsValue = counts
                updateCountsLabel()
                refreshHeaderHeight()
            }
        }
        // 回收站计数与 remove 的 +1 对称复位（模型在与不在都 + 过 1）。
        trashCountValue = max(0, trashCountValue - 1)
        if let uid = SessionManager.shared.currentUser?.id {
            BearyTimelineCache.save(bucket: BearyLocalBucket.bucket(userId: uid), entries: timelineEntries, hasMore: timelineHasMore, trashCount: trashCountValue, counts: countsValue)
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
            BearyTimelineCache.save(bucket: BearyLocalBucket.bucket(userId: uid), entries: timelineEntries, hasMore: timelineHasMore, trashCount: trashCountValue, counts: countsValue)
        }
        return true
    }

    /// 游客本地发布成功后本地重读：-1 桶全量落表＋选中日
    /// 面板过滤，不发服务端请求。选中日不变（写过去某天时
    /// 面板即那天）；日历圆点／计数不走服务端聚合，本地篇
    /// 进时间线分组即可见，圆点口径另片处理。
    func refreshGuestLocalAfterPublish() {
        guard SessionManager.shared.currentUser == nil else { return }
        let entries = BearySampleDiaries.localGuestEntries()
        timelineEntries = entries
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
            updateInlineComposerDay()
        }
        tableView.reloadData()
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
        BearyAPI.shared.fetchEntry(id: entryId) { [weak self] result in
            // 回调线程不固定，先回主线程再碰模型与表（upsertPublished 同款）。
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard case .success(let entry) = result else { return }
                self.prependPublishedEntry(entry)
            }
        }
    }

    /// 刚发布单篇插顶（refreshAfterPublish 的单篇回包落地）：
    /// 身份未确认时不渲染（账号隔离口径与 loadTimelineCachedOrRefresh 一致）；
    /// 已在表里时不动，防与静默 since 回包重复；按 createdAt 倒序找位插入；
    /// 当天条目同步进当日面板（buildSections 里当天条目只在面板里出现，不进
    /// 时间线组，不同步面板就看不见）；计数 +1、快照写回；表更新复用首屏
    /// diff（对不上即回落 reloadData，绝不带病插行）。
    func prependPublishedEntry(_ entry: Entry) {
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
            counts.total = (counts.total ?? 0) + 1
            if entry.isPublic == true {
                counts.pub = (counts.pub ?? 0) + 1
            } else {
                counts.priv = (counts.priv ?? 0) + 1
            }
            countsValue = counts
            updateCountsLabel()
            refreshHeaderHeight()
        }
        if let uid = SessionManager.shared.currentUser?.id {
            BearyTimelineCache.save(bucket: BearyLocalBucket.bucket(userId: uid), entries: timelineEntries, hasMore: timelineHasMore, trashCount: trashCountValue, counts: countsValue)
        }
        hasShownTimelineRows = true
        if !applyFirstPageDiff(oldSections: oldSections) {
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

    /// C4 详情往返只传变化：编辑/可见性变化按 id 原地更新，不重走首屏 +
    /// 月份 + 当日三路重拉（旧 refreshAfterDetailChange）。timelineEntries /
    /// dayEntries / 日缓存三处模型同改；可见行足数重渲，滚动位置不动。
    /// 可见性翻转不改日归属（createdAt 不动），公私计数按新旧 isPublic 调
    /// 整；日历月计数是月度聚合、篇数未变，不动。落盘由容器统一 upsert，
    /// 本方法另把首屏快照同步写回（与 removeDeletedEntry 同口径），免得
    /// 冷启动快照先复活旧字段。模型里没有本篇时只改命中处（日缓存）、不重拉。
    func applyEditedEntry(_ entry: Entry) {
        guard let entryId = entry.id else { return }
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
                counts.pub = (counts.pub ?? 0) + 1
                counts.priv = max(0, (counts.priv ?? 0) - 1)
            } else {
                counts.pub = max(0, (counts.pub ?? 0) - 1)
                counts.priv = (counts.priv ?? 0) + 1
            }
            countsValue = counts
            updateCountsLabel()
            refreshHeaderHeight()
        }
        // 首屏快照同步写回（删帖同款）：冷启动先渲染快照，旧字段不得复活。
        // 筛子档不写盘：快照只代表全部档，筛后快照会污染下次冷启动。
        if let uid = SessionManager.shared.currentUser?.id {
            BearyTimelineCache.save(bucket: BearyLocalBucket.bucket(userId: uid), entries: timelineEntries, hasMore: timelineHasMore, trashCount: trashCountValue, counts: countsValue)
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
            var emoteParts: [String] = []
            for emote in entry.emotes ?? [] {
                emoteParts.append("\(emote.emote ?? ""):\(emote.count ?? 0):\(emote.mine ?? false)")
            }
            snapshot[entryId] = "\(emoteParts.joined(separator: ","))"
        }
        return snapshot
    }

    func fireInteractionChanges(before: [String: String]) {
        var fired: Set<String> = []
        let allEntries = timelineEntries + dayEntries
        for entry in allEntries {
            guard let entryId = entry.id, !fired.contains(entryId) else { continue }
            var emoteParts: [String] = []
            for emote in entry.emotes ?? [] {
                emoteParts.append("\(emote.emote ?? ""):\(emote.count ?? 0):\(emote.mine ?? false)")
            }
            let signature = "\(emoteParts.joined(separator: ","))"
            if before[entryId] != signature {
                fired.insert(entryId)
                onInteractionChanged?(entryId, entry.emotes)
            }
        }
    }

    /// 自定义下拉指示器跟随（消息页 updateCustomPullIndicator 同款）：
    /// 手指行程（pan 手势自顶部锚点起算）× 0.48 阻尼、上限 116；转满一圈在指示高 67.2（= 触发行程 140pt × 0.48），满格点即触发点；图标 alpha 在 30–67.2 间淡入至满。
    /// 指示器是表内子视图：屏内底边 = 安全区顶 + 指示高（基线内边距已计入 contentRaw），
    /// 顶边随表回弹裁剪；刷新中不跟随。
    func updateCustomPullIndicator() {
        if isCustomPullRefreshing {
            return
        }
        // 双图标互斥（一向）：首屏/程序加载态（timelineState == .loading）由
        // 背景加载 spinner 独占指示，下拉跟随在此态一律不画——此前跟随无此
        // 守卫（触发侧 scrollViewDidEndDragging 有 .loading 守卫，跟随侧没有），
        // 空表加载中下拉会同时出现背景 spinner（20pt，顶 +40）与下拉图标
        // （32pt），即“有时候两个刷新图标”。这是状态级禁用（跟随直接返回，
        // 不计算指示高、不画图标），不是把图标移出可视区假装藏掉。
        if timelineState == .loading {
            pullEngageTranslation = nil
            pullView.frame = CGRect(x: 0, y: -116, width: tableView.bounds.width, height: 116)
            refreshIconView.setPullProgress(0)
            refreshIconView.alpha = 0
            return
        }
        if !tableView.isDragging {
            pullEngageTranslation = nil
            pullView.frame = CGRect(x: 0, y: -116, width: tableView.bounds.width, height: 116)
            refreshIconView.setPullProgress(0)
            return
        }
        let contentRaw = max(0, -(tableView.contentOffset.y + tableView.contentInset.top))
        let panTranslation = tableView.panGestureRecognizer.translation(in: tableView).y
        // 锚点一次拖动只锁一次：中途不再凭 offset/inset 阈值清掉——
        // 顶栏显隐改 contentInset.top（60pt）或重载顶 offset，
        // 都会把阈值顶到手指下面，旧口径一清锚点 fingerRaw 即归零、
        // 指示高塌掉，图标还没触发就缩回去。锚点只在拖动结束清
        // （scrollViewDidEndDragging 与上方 !isDragging 分支）。
        if tableView.contentOffset.y <= -tableView.contentInset.top && pullEngageTranslation == nil {
            pullEngageTranslation = panTranslation
        }
        let fingerRaw = max(0, panTranslation - (pullEngageTranslation ?? panTranslation))
        let indicatorHeight = min(fingerRaw * 0.48, 116)
        pullView.frame = CGRect(x: 0, y: indicatorHeight - 116 - contentRaw, width: tableView.bounds.width, height: 116)
        if indicatorHeight <= 0 {
            refreshIconView.setPullProgress(0)
        } else {
            let progress = min(1, indicatorHeight / 67.2)
            refreshIconView.setPullProgress(progress)
            // 时间线与消息页的关键差别：消息页表框顶 = 安全区顶，表框裁剪会把
            // 指示高 <30 时的图标（中心在安全区顶之上）裁掉；本页表框贴页顶，
            // 表框裁剪裁不掉它，早期图标会 faint 地出现在灵动岛带内。故用 alpha
            // 门模拟同一裁剪：图标中心在指示高 30 时才越过安全区顶，30 以下
            // alpha 强制 0，30–67.2 间按 (指示-30)/37.2 淡入至满 alpha；转满一圈在
            // 指示高 67.2（= 触发行程 140pt × 0.48），满格点即触发点。
            if indicatorHeight <= 30 {
                refreshIconView.alpha = 0
            } else {
                refreshIconView.alpha = min(1, (indicatorHeight - 30) / 37.2)
            }
        }
    }

    /// 自定义下拉刷新进入（消息页 beginCustomPullRefresh 同款，基线适配时间线）：
    /// 指示固定 84 高 + 转圈，回包到即收回（第 2 项后无 0.5 秒最低展示，见 loadTimelineFirstPage 完成分支），
    /// 刷新中内边距 = 基线（安全区顶 + 可见时 60）+ 84，屏内指示底边 = 基线 +84，
    /// 图标中心 = 基线 +54，灵动岛下方；减动效时直接落位，不播 0.38s 动画。
    func beginCustomPullRefresh() {
        if isCustomPullRefreshing || timelineState == .loading {
            return
        }
        pullRefreshController.begin(
            scrollView: tableView,
            pullView: pullView,
            icon: refreshIconView,
            baseline: .init(top: view.safeAreaInsets.top + (headerTopInsetVisible ? 60 : 0),
                            bottom: 90 + view.safeAreaInsets.bottom),
            killInertia: true,
            animation: .screen
        ) {
            // 112 刷新节流（仅手势下拉）：上次首屏网络成功 5 秒内且已有行时，
            // 不再发网络请求，指示头随 0.38s 收回动画收回（第 2 项后首屏完成
            // 分支也不再等 500ms）；程序侧刷新（重拍 tab/详情回写/
            // 登录翻转）不受此限。begin 顶部的
            // timelineState == .loading 守卫仍在：静默对齐在途时下拉直接忽略。
            if TapThrottle.isThrottled(since: lastTimelineFirstPageSuccessAt, interval: 5), !timelineEntries.isEmpty {
                endCustomPullRefresh()
                return
            }
            // 原 pullToRefresh 体（触觉改由 scrollViewDidEndDragging 给一次，见下）：
            // G16：刷新时先保存选中日（reloadTimeline keepDay 分支内保留），
            // 跳过当日拉取，只拉一次最终选中日；不再先拉今天再拉回原选中日。
            // 第 2 项 A 调用点 2/2（下拉刷新）：keepSelectedDay 下守卫接在刷新
            // 完成后——当日/月份回包到达时消费本标志；2026-11-04 不跳日口径：
            // 选中日已空也不跳转，只清挂起、走正常空态。
            pendingEntryJumpCheck = true
            reloadTimeline(keepSelectedDay: true)
            // fixall-sync 5-27 集成接线：被守卫挡下的同步在下拉刷新时重跑（内部去重已覆盖已同步/在途）。
            BearyEntrySync.shared.kickForCurrentUser()
            refreshHeaderHeight()
        }
    }

    func endCustomPullRefresh() {
        pullRefreshController.end(
            scrollView: tableView,
            pullView: pullView,
            icon: refreshIconView,
            baseline: .init(top: view.safeAreaInsets.top + (headerTopInsetVisible ? 60 : 0),
                            bottom: 90 + view.safeAreaInsets.bottom),
            animation: .screen
        )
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
    /// 失败时盘上无新数据跳过。正在写一笔或滚动中先挂起，失焦/停稳
    /// 后由 consumePendingSyncRefreshIfNeeded 消费，不打扰编辑与滚动。
    @objc func handleSyncDidComplete(_ note: Notification) {
        let effectiveAccountId = SessionManager.shared.currentUser?.id ?? BearySampleDiaries.guestAccountId
        guard note.userInfo?["accountId"] as? Int == effectiveAccountId,
              note.userInfo?["diaryFailed"] as? Bool != true else { return }
        if inlineComposerFocused || tableView.isDragging || tableView.isDecelerating {
            pendingSyncRefresh = true
            return
        }
        refreshTimelineFromLocalAfterSync(accountId: effectiveAccountId)
    }

    /// 消费挂起的同步刷新（写一笔失焦、滚动停稳时调）：仍在编辑或
    /// 滚动中则继续挂起；账号已变则丢弃（切号自有重拉路）。
    func consumePendingSyncRefreshIfNeeded() {
        guard pendingSyncRefresh,
              !inlineComposerFocused,
              !tableView.isDragging,
              !tableView.isDecelerating else { return }
        pendingSyncRefresh = false
        let effectiveAccountId = SessionManager.shared.currentUser?.id ?? BearySampleDiaries.guestAccountId
        refreshTimelineFromLocalAfterSync(accountId: effectiveAccountId)
    }

    /// 同步落盘后静默重读本地桶对齐时间线：不发网络、不转菊花，读盘
    /// 失败静默保留现表。保留选中日与滚动位置；已翻页的行数不缩水
    /// （本地全量取已显示条数与首屏条数的较大者），当日面板与日缓存
    /// 同批对齐，删改篇不靠下拉才消失。
    func refreshTimelineFromLocalAfterSync(accountId: Int) {
        // 读盘走后台（loadReadableEntries 同步读盘口径），回主线程再落表；
        // 读盘期间账号已变则丢弃，开始编辑/滚动则转挂起等停稳消费。
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            // 可读日并集优先（坏日跳过）；同步删空时无可读日回 nil，
            // 再认完整空档的空数组，两者都取不到才静默保留现表。
            guard let local = BearyEntrySyncStore.loadReadableEntries(accountId: accountId)
                    ?? BearyEntrySyncStore.loadAllEntries(accountId: accountId) else { return }
            let sorted = local.sorted { ($0.createdAt ?? 0) > ($1.createdAt ?? 0) }
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                let effectiveAccountId = SessionManager.shared.currentUser?.id ?? BearySampleDiaries.guestAccountId
                guard effectiveAccountId == accountId else { return }
                if strongSelf.inlineComposerFocused || strongSelf.tableView.isDragging || strongSelf.tableView.isDecelerating {
                    strongSelf.pendingSyncRefresh = true
                    return
                }
                strongSelf.applySyncedLocalTimeline(sorted)
            }
        }
    }

    /// 同步后本地全量落表（主线程）：保留选中日与滚动位置。
    func applySyncedLocalTimeline(_ sorted: [Entry]) {
        let shownCount = max(timelineEntries.count, firstPageLimit)
        let offset = tableView.contentOffset
        timelineEntries = Array(sorted.prefix(shownCount))
        timelineHasMore = sorted.count > timelineEntries.count
        timelineState = .loaded
        timelinePageFailed = false
        dayEntriesCache.removeAll()
        if let key = selectedDayKey {
            dayEntries = sorted.filter { entry in
                guard let created = entry.createdAt else { return false }
                return BearyBeijingDay.dayKey(ofMs: created, tzName: entry.tzName) == key
            }
            dayEntriesKey = key
            dayEntriesCache[key] = dayEntries
            dayState = .loaded
        }
        tableView.reloadData()
        tableView.layoutIfNeeded()
        let maxOffsetY = max(-tableView.adjustedContentInset.top,
                             tableView.contentSize.height - tableView.bounds.height + tableView.adjustedContentInset.bottom)
        tableView.contentOffset = CGPoint(x: offset.x, y: min(offset.y, maxOffsetY))
        updateCountsLabel()
        refreshHeaderHeight()
        updateChrome()
    }
}
