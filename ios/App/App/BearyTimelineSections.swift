import UIKit

// O-2 拆分：时间线列表分区与空态／脚部（自 BearyTimelineViewController.swift 纯搬移，零行为变化）

extension BearyTimelineViewController {

    // MARK: - 列表分区与空态/脚部


    /// R15 P2-8：分区快照读取点——有缓存直接返回同一份 [DaySection]，
    /// 无缓存（输入刚变、快照已被 didSet 清掉）时重建一次并缓存。
    /// 数据、选中日期或当日状态改变时快照即失效，下一次读取即新快照；
    /// 同一窗口内的所有读取点（数据源、组头、高度、滑动操作、willDisplay、
    /// diff 新旧快照等）读的是同一份结果。
    func currentSections() -> [DaySection] {
        if let cached = cachedSections { return cached }
        let built = buildSections()
        cachedSections = built
        return built
    }

    /// 置顶区数据源（与 #3099 的 allPinEntries 同款三处、新鲜优先）：
    /// 当日面板 → 时间线 → 日缓存，收齐全部 isPinned，去重后按 pinnedAt
    /// 倒序、最多 3 篇（2026-12-08 Li 定上限）。日缓存兜底让已看过的
    /// 旧置顶篇在打开时即出现，不必等分页翻到它那天。三处都没有时不建
    /// 置顶区（等分页加载到它那天再出现）。暗格篇跳过（2026-12-09 暗格）：
    /// 放进暗格的篇从时间线拿走，置顶区也不得再把它顶出来。
    func pinnedEntriesForTimelineSection() -> [Entry] {
        var seen: Set<String> = []
        var pinned: [Entry] = []
        for entry in dayEntries + timelineEntries + dayEntriesCache.values.flatMap({ $0 }) {
            guard entry.isPinned, !entry.isArchived, let id = entry.id, !id.isEmpty, !seen.contains(id) else { continue }
            // 跨 id 副本（clientReq 版与 lan-/dav- 版）只留一份。
            guard !pinned.contains(where: { BearyDiaryPin.isSameEntryAcrossIds($0, entry) }) else { continue }
            seen.insert(id)
            pinned.append(entry)
        }
        // 按置顶时间倒序，最新置顶的在最前；pinnedAt 缺失排最后。
        // 显示上限与置顶上限同口径：全开期／Plus 不限，免费档只留前 3 篇。
        pinned.sort { ($0.pinnedAt ?? 0) > ($1.pinnedAt ?? 0) }
        if BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser) { return pinned }
        return Array(pinned.prefix(BearyDiaryPin.maxPinnedCount))
    }

    func buildSections() -> [DaySection] {
        // 标签筛选态（2026-12-13 v8）：从本机全量可见日记取带该标签的篇
        // 按日分组——不只过滤已加载分页（稀有标签会漏旧篇），篇数与抽屉
        // 标签行同口径（visibleLocalEntries：暗格／上锁不进）。置顶／
        // 当日面板在筛选态不出现，只留日期分区。
        if let tag = selectedTagFilter {
            let accountId = SessionManager.shared.currentUser?.id ?? -1
            // 标签附属当前本：只在本内取篇，同名标签在不同本互不影响；
            // 全部范围（selectedBookId 为 nil）含未归本日记。
            let assignments = selectedBookId == nil
                ? [:] : BearyDiaryBookStore.loadState(accountId: accountId).assignments
            let matched = BearyDiaryBookStore.visibleLocalEntries(accountId: accountId)
                .filter { entry in
                    guard (entry.tags ?? []).contains(tag) else { return false }
                    guard let selectedBookId = selectedBookId else { return true }
                    guard let entryId = entry.id else { return false }
                    return assignments[entryId] == selectedBookId
                }
                .sorted { ($0.createdAt ?? 0) > ($1.createdAt ?? 0) }
            var filtered: [DaySection] = []
            var indexByKey: [String: Int] = [:]
            for entry in matched {
                guard let createdMs = entry.createdAt,
                      let key = cachedDayKey(for: entry, createdMs: createdMs) else { continue }
                if let existing = indexByKey[key] {
                    filtered[existing].entries.append(entry)
                } else {
                    indexByKey[key] = filtered.count
                    filtered.append(DaySection(dayKey: key, title: cachedDayTitle(for: key, ms: createdMs, tzName: entry.tzName), entries: [entry]))
                }
            }
            return filtered
        }
        var sections: [DaySection] = []
        // 置顶区（2026-12-07 Li 定）：置顶篇排在时间线最前面，日历卡下方、
        // 日期分区上方；沿现有分区结构走，不另起布局。无置顶篇时不建分区、
        // 不占位置；只有一篇也不加标题（前端第一原则，布局自己解释）。
        // 最多 3 篇，按 pinnedAt 倒序（2026-12-08 Li 定上限）。
        let pinned = pinnedEntriesForTimelineSection()
        if !pinned.isEmpty {
            sections.append(DaySection(dayKey: Self.pinnedSectionDayKey, title: "", entries: pinned))
        }
        // TL-7：当日面板是第一个分区，时间线分区紧随其后，不替换时间线。
        // 归档只藏时间线：已归档的篇不进当日面板与时间线分区；搜索／日历／
        // 热力／那年今日各走自己的数据源，不在此过滤。
        if let key = selectedDayKey {
            let panelEntries = dayEntries.filter { !$0.isArchived }
            // 2026-12-14 Li 问、与 Muse 讨论定版：选中日是今天、已加载完
            // 且今天没写时不建当日面板——只剩「日期·周X·0 篇」标题行是
            // 噪音，日历橙圈已表明停在今天，下方直接接最近分组。无状态
            // 规则（只看是不是今天）：手动点回今天同样不显示，来回切可逆。
            // 非今天的空日保留标题行作点中反馈；加载中／失败（重试钮）／
            // 有待同步篇时保留，不藏状态。跨午夜后选中日自然变非今天，
            // 空日标题行随之出现。
            let todayKey = BearyBeijingDay.todayComponents(timeZone: .current).map {
                BearyBeijingDay.dayKey(year: $0.year, month: $0.month, day: $0.day)
            }
            let hideEmptyTodayPanel = key == todayKey
                && dayState == .loaded
                && panelEntries.isEmpty
                && !BearyEntrySync.shared.hasPendingRefetch(dayKey: key)
            if !hideEmptyTodayPanel {
                sections.append(DaySection(dayKey: key, title: dayPanelTitle(key: key), entries: panelEntries))
            }
        }
        var indexByKey: [String: Int] = [:]
        for entry in timelineEntries {
            guard !entry.isArchived else { continue }
            guard let createdMs = entry.createdAt else { continue }
            // 日记时区（2026-11-21 v20 §二）：每篇按其自身时区定日组（cachedDayKey 内按 entry 时区换算）。
            guard let key = cachedDayKey(for: entry, createdMs: createdMs) else { continue }
            // 84 包：当日面板已展示该天条目时，时间线不再重复建组；dayEntries 为空时保留时间线组，避免取数失败藏条目。非今天的选中日同样适用。
            if key == selectedDayKey, !dayEntries.isEmpty { continue }
            if let existing = indexByKey[key] {
                sections[existing].entries.append(entry)
            } else {
                indexByKey[key] = sections.count
                sections.append(DaySection(dayKey: key, title: cachedDayTitle(for: key, ms: createdMs, tzName: entry.tzName), entries: [entry]))
            }
        }
        // 同一篇只出现一次（2026-12-13 Li 报置顶后多出一篇）：全分区按 id
        // 去重、首现胜出——分区序即置顶区 → 当日面板 → 日期分区，置顶篇
        // 只在置顶区出现，原位副本摘掉；模型里同 id 双副本（首屏／当日
        // 面板／日缓存多源拼装）也只留第一份。无 id 的篇不参与去重
        // （身份不明，宁可保留不误删）。摘空的日期组整个去掉（当日面板恒留位，空日只剩分组标题）。
        var seenEntryIds: Set<String> = []
        for index in sections.indices {
            sections[index].entries = sections[index].entries.filter { entry in
                guard let entryId = entry.id, !entryId.isEmpty else { return true }
                if seenEntryIds.contains(entryId) { return false }
                seenEntryIds.insert(entryId)
                return true
            }
        }
        // 跨 id 副本原位摘除：置顶份在顶部，日期区／当日面板里同篇的
        // 另一 id 副本（指纹判定见 BearyDiaryPin.isSameEntryAcrossIds）摘掉。
        if !pinned.isEmpty {
            for index in sections.indices where sections[index].dayKey != Self.pinnedSectionDayKey {
                sections[index].entries.removeAll { candidate in
                    pinned.contains { BearyDiaryPin.isSameEntryAcrossIds($0, candidate) }
                }
            }
        }
        sections.removeAll { $0.entries.isEmpty && $0.dayKey != Self.pinnedSectionDayKey && $0.dayKey != selectedDayKey }
        return sections
    }

    /// 审计 r18 第 37 项：按 entry id 取 dayKey——命中缓存即不跑日历换算；
    /// 未命中时现算并记入缓存；无 id 的条目不缓存、每次现算。
    /// 日记时区：按 entry 自身时区换算（entry 时区固定，按 id 缓存安全）。
    func cachedDayKey(for entry: Entry, createdMs: Int) -> String? {
        if let entryId = entry.id, let cached = dayKeyCacheByEntryId[entryId] { return cached }
        guard let key = BearyBeijingDay.dayKey(ofMs: createdMs, tzName: entry.tzName) else { return nil }
        if let entryId = entry.id { dayKeyCacheByEntryId[entryId] = key }
        return key
    }

    /// 审计 r18 第 37 项：按 dayKey 取组标题——同 key 的标题只算一次。
    func cachedDayTitle(for key: String, ms: Int, tzName: String? = nil) -> String {
        if let cached = dayTitleCacheByKey[key] { return cached }
        let title = dayTitleForMs(ms, tzName: tzName)
        dayTitleCacheByKey[key] = title
        return title
    }

    /// 追加 6①：日组标题统一格式——此前今天/昨天带“今天 · / 昨天 · ”前缀、
    /// 更早的日期没有前缀，同页内格式不统一；统一为一律“X月X日”
    /// （当日面板表头是另一组件，口径不动）。
    /// 2026-11-21 日期完全本地化：走共享 helper（中文 M月d日，与卡片同口径）。
    func dayTitleForMs(_ ms: Int, tzName: String? = nil) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000.0)
        return BearyLocalizedDate.monthDayString(from: date, timeZone: BearyBeijingDay.timeZone(tzName: tzName))
    }

    /// 展示审计 G1-12／G1-13／G1-14：副标题可选（nil 即隐藏，见 BearyStateView.configure）。
    func emptyView(title: String, subtitle: String?, actionTitle: String?, action: (() -> Void)?, iconName: String = "icon_tray", kind: BearyStateKind = .empty) -> UIView {
        // 空／失败／登录态统一走 BearyStateView（54 圆图标＋15 粗标题＋12.5 副文案＋常规描边动作钮）；
        // 背景视图居中承载（此前 bespoke 栈顶距 40，统一后居中；动作闭包直通 onAction，不再经 emptyActionHandler 中转）。
        let container = UIView()
        container.backgroundColor = BearyColors.bg
        let stateView = BearyStateView()
        stateView.translatesAutoresizingMaskIntoConstraints = false
        stateView.configure(kind: kind, title: title, subtitle: subtitle, iconName: iconName, actionTitle: actionTitle, onAction: action)
        container.addSubview(stateView)
        NSLayoutConstraint.activate([
            stateView.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            stateView.centerYAnchor.constraint(equalTo: container.centerYAnchor, constant: BearyStateView.opticalCenterYOffset),
            stateView.leadingAnchor.constraint(greaterThanOrEqualTo: container.leadingAnchor, constant: BearySpace.lg),
            stateView.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -BearySpace.lg),
        ])
        return container
    }

    func updateChrome() {
        // 旧背景快照：骨架→失败/空态、空态→有行时 crossfade 退场，
        // 不硬切（旧写法骨架失败直接被空态顶掉、空态消失瞬摘）。
        let oldBackground = tableView.backgroundView
        let oldBackgroundKind = lastChromeBackgroundKind
        // TL-7：当日面板的加载/失败/空态只反映在面板表头里，不再用整表背景空态
        // 覆盖时间线；背景空态只在时间线与当日面板双双无行时出现。
        let sections = currentSections()
        let hasRows = sections.contains { !$0.entries.isEmpty }
        // 本地免登：从未登录过时 401 不是登录墙——不显登录空态；会话过期
        //（保管库仍有账号）时保留登录空态。
        let isLoginEmpty = (timelineState == .failed && timelineUnauthorized && timelineEntries.isEmpty && SessionManager.shared.hasPriorSession)
        var newBackgroundKind = "none"
        if (timelineState == .loading || identityPendingFirstLoad) && timelineEntries.isEmpty && !hasRows {
            // 双图标互斥（另一向）：自定义下拉刷新进行中由 pullView 图标独占
            // 指示，此时即使另有重载把表行清掉、首屏加载分支成立，背景加载
            // spinner 也不得再挂——否则刷新中同时出现下拉图标与背景 spinner
            // （空表下拉刷新必复现：下拉进入后 loadTimelineFirstPage 置
            // .loading 即走本分支）。这是挂载级禁用（backgroundView 置 nil），
            // 不是把背景 spinner 移出可视区。
            if isCustomPullRefreshing {
                tableView.backgroundView = nil
                newBackgroundKind = "none"
            } else {
                // 加载三件套·骨架屏：首屏加载出 3 张骨架卡（减动效静态、不扫光）。
                tableView.backgroundView = timelineSkeletonView
                didShowTimelineSkeleton = true
                newBackgroundKind = "loading-skeleton"
            }
        } else if timelineState == .failed && timelineEntries.isEmpty && !hasRows {
            if isLoginEmpty {
                tableView.backgroundView = emptyView(title: BearyRepeatedCopy.loginRequired, subtitle: NSLocalizedString("timeline.empty.login_subtitle", comment: ""), actionTitle: NSLocalizedString("common.login_action", comment: ""), action: { [weak self] in
                    self?.onRequireLogin?()
                }, iconName: "icon_calendar", kind: .login)
                newBackgroundKind = "login"
            } else if !SessionManager.shared.isLoggedIn && !SessionManager.shared.hasPriorSession {
                // 本地免登：从未登录过时首屏 401 只是无会话——不显“加载失败”，
                // 走正常空态（写一篇），与 .loaded 空态同款。
                tableView.backgroundView = emptyView(title: NSLocalizedString("timeline.empty.title", comment: ""), subtitle: nil, actionTitle: NSLocalizedString("timeline.empty.action", comment: ""), action: { [weak self] in
                    self?.onCompose?()
                }, iconName: "icon_diary")
                newBackgroundKind = "empty"
            } else {
                // W10：加载失败空态副标题为「检查网络连接后重试」（G1-12：标题已说“加载失败”，副标题不再逐字重复）。
                // 错误分流：只有真网络错误才说检查网络、配 wifi 图标；服务器／
                // 解析等其余失败说服务器出错、配刷新图标，不误导用户查网络。
                let isNetworkFailure = timelineFailureIsNetwork
                tableView.backgroundView = emptyView(title: NSLocalizedString("timeline.load_failed_title", comment: ""), subtitle: NSLocalizedString(isNetworkFailure ? "timeline.load_failed_retry" : "timeline.load_failed_server_retry", comment: ""), actionTitle: NSLocalizedString("common.retry", comment: ""), action: { [weak self] in
                    self?.reloadTimeline()
                }, iconName: isNetworkFailure ? "icon_wifi_off" : "icon_refresh", kind: .error)
                newBackgroundKind = "failed"
            }
        } else if selectedTagFilter != nil && !hasRows {
            // 筛选无命中（标签篇被删／改标签后）：明说并给清除入口，
            // 不出「把日子留在这里」整表空态说谎。
            tableView.backgroundView = emptyView(
                title: String(format: NSLocalizedString("drawer.tag_filter_empty_format", comment: ""), selectedTagFilter ?? ""),
                subtitle: nil,
                actionTitle: NSLocalizedString("common.clear", comment: ""),
                action: { [weak self] in self?.setTagFilter(nil) },
                iconName: "icon_tag")
            newBackgroundKind = "tag-filter-empty"
        } else if timelineState == .loaded && !hasRows {
            // B-G9: web renderTimeline empty state uses beary-diary, not tray.
            // Q5：时间线空态加“写一篇”按钮（走 onCompose 回调，容器接线打开编辑器；
            // 回收站空态不在本文件，不动）。
            // 展示审计 G1-14：删副标题，标题「把日子留在这里」＋「写一篇」按钮已够。
            tableView.backgroundView = emptyView(title: NSLocalizedString("timeline.empty.title", comment: ""), subtitle: nil, actionTitle: NSLocalizedString("timeline.empty.action", comment: ""), action: { [weak self] in
                self?.onCompose?()
            }, iconName: "icon_diary")
            newBackgroundKind = "empty"
        } else {
            // 加载三件套·骨架淡出：首屏骨架出过屏时，背景视图 0.26s 淡出再摘；
            // 减动效或非骨架背景时直接摘（骨架淡出与内容 60ms/8px 入场同步）。
            if didShowTimelineSkeleton, let oldBackground = tableView.backgroundView, BearyMotion.animated(true) {
                didShowTimelineSkeleton = false
                UIView.animate(withDuration: BearyMotion.normal, animations: {
                    oldBackground.alpha = 0
                }, completion: { [weak self] _ in
                    guard let self = self, self.tableView.backgroundView === oldBackground else { return }
                    self.tableView.backgroundView = nil
                    oldBackground.alpha = 1
                })
            } else if let bg = tableView.backgroundView, bg === timelineSkeletonView, bg.alpha < 1 {
                // 骨架正在淡出中（0.26s 内 updateChrome 重入）：不动，等淡出完成自摘。
            } else {
                didShowTimelineSkeleton = false
                tableView.backgroundView = nil
            }
        }
        // 空态/骨架切换 crossfade＋4pt 上移：新背景淡入上移落位，
        // 旧背景快照同钟淡出（骨架失败退场、空态消失都走这里）；
        // 种类未变不重播，已有表行不重载。减动效直设终值。
        if newBackgroundKind != oldBackgroundKind,
           UIAccessibility.isReduceMotionEnabled == false,
           view.window != nil {
            // 骨架→有行已有背景自身淡出（上方 else 分支），不叠快照。
            if let oldBackground = oldBackground, filterTransitionSnapshot == nil,
               !(oldBackgroundKind == "loading-skeleton" && newBackgroundKind == "none"),
               oldBackground !== tableView.backgroundView,
               let snapshot = oldBackground.snapshotView(afterScreenUpdates: false) {
                snapshot.frame = tableView.frame
                snapshot.isUserInteractionEnabled = false
                view.addSubview(snapshot)
                UIView.animate(withDuration: BearyMotion.micro, delay: 0,
                               options: [.curveEaseIn, .beginFromCurrentState, .allowUserInteraction],
                               animations: { snapshot.alpha = 0 },
                               completion: { _ in snapshot.removeFromSuperview() })
            }
            if let backgroundView = tableView.backgroundView, newBackgroundKind != "none" {
                backgroundView.alpha = 0
                backgroundView.transform = CGAffineTransform(translationX: 0, y: BearySpace.xs)
                UIView.animate(withDuration: BearyMotion.micro, delay: 0,
                               options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction],
                               animations: {
                    backgroundView.alpha = 1
                    backgroundView.transform = .identity
                }, completion: nil)
            }
        }
        lastChromeBackgroundKind = newBackgroundKind
        // 第 14 项 B：分页向同组追加行时，旧末行不会重走 cellForRowAt，
        // 其 bottom -8 会在新行（top 0）上方留 8px 断口；此处按当前分区
        // 重刷可见行的线边距，旧末行改回中间行 0/0，组内恢复通长。
        // updateChrome 在首屏/分页/当日回包后均被调用，且只碰可见行、无重载。
        for visibleCell in tableView.visibleCells {
            guard let timelineCell = visibleCell as? BearyTimelineCell else { continue }
            guard let indexPath = tableView.indexPath(for: timelineCell) else { continue }
            guard indexPath.section < sections.count,
                  let entryRow = entryRow(forTableRow: indexPath.row, section: indexPath.section),
                  entryRow < sections[indexPath.section].entries.count else { continue }
            timelineCell.setTimelineLineEdges(
                isFirstInDay: entryRow == 0,
                isLastInDay: entryRow == sections[indexPath.section].entries.count - 1
            )
        }
        // 追加项二：数据重载后重算悬浮头（滚动事件未必触发时仍跟随）。
        updateStickyHeader()
        updateFooter()
    }

    /// G15 分页失败 toast：委托统一 BearyToast。时间线是 Chrome 主 tab，
    /// FAB 常驻（下滑藏栏已拆除；搜索藏栏只针对搜索页），落点由组件按
    /// Chrome 实际 chrome 态算；展示时长由旧 1.6s 统一为 2.0s，
    /// 调用签名与文案、触发时机不变。
    func showTimelineToast(message: String) {
        BearyToast.show(in: view, message: message)
    }

    /// 已有内容刷新失败条显隐（RefreshFailedBanner，四页共用）：只换表顶约束，不碰
    /// contentOffset、不清列表，滚动位置不动；显隐变化后吸顶日期头重算（条在屏时让位）。
    func setRefreshFailedBannerVisible(_ visible: Bool) {
        refreshFailedBanner.setVisible(visible, animated: true)
        tableViewTopToViewTopConstraint?.isActive = !visible
        tableViewTopToBannerConstraint?.isActive = visible
        updateStickyHeader()
    }

    func updateFooter() {
        // 脚部只属于时间线翻页；当日面板的加载/失败态在面板表头里。
        // 加载三件套·底部脚部：加载中 3 个跳动圆点、末页“没有更多了”、
        // 分页失败重试；手动“加载更多”按钮已由离底部一屏自动预加载取代。
        let state: BearyLoadMoreFooterView.State = {
            // 筛选态全量本机篇已一次列完，无分页脚部。
            if selectedTagFilter != nil { return .hidden }
            if timelineLoadingMore { return .loading }
            if timelinePageFailed && timelineHasMore { return .failed }
            if !timelineHasMore && !timelineEntries.isEmpty { return .end }
            return .hidden
        }()
        timelineLoadMoreFooterView.setState(state)
        // 审计 r16 第 17 项：脚部“重试”是手动点按，退避窗口内被拦时给 toast
        // 提示（原 didTapFooter 的 manual: true 口径，主线脚部已改走
        // BearyLoadMoreFooterView 的 onRetry，语义随之搬过来）。
        timelineLoadMoreFooterView.onRetry = { [weak self] in self?.loadTimelineNextPage(manual: true) }
        let width = tableView.bounds.width > 0 ? tableView.bounds.width : view.bounds.width
        let signature = "\(state)-\(Int(width))"
        if signature == lastTimelineFooterSignature, tableView.tableFooterView != nil { return }
        lastTimelineFooterSignature = signature
        guard state != .hidden else {
            tableView.tableFooterView = nil
            return
        }
        timelineLoadMoreFooterView.frame = CGRect(x: 0, y: 0, width: width, height: BearyLoadMoreFooterView.height)
        tableView.tableFooterView = timelineLoadMoreFooterView
    }


    /// 分区级局部 diff（动效 A1/A2）：旧快照与当前分区按 dayKey＋同键
    /// 出现序认分区（当日面板与同日日期组可同键并存），分区增删走
    /// insert/deleteSections、行增删改走 insert/delete/reloadRows，
    /// 动画统一 BearyMotion.rowAnimation（减动效 .none）。
    /// 前提不成立一律返回 false 由调用方回落 reloadData：表未在屏、
    /// 已渲染行数与旧快照对不上、保留分区相对顺序变了、保留分区内
    /// 有无 id／重复 id、保留行相对顺序变了（重排不靠插删冒充）。
    /// 分区增删与行重刷同批时重刷坐标会随分区移位，延到批完成按新
    /// 坐标 reloadRows（行数再核一遍，对不上宁可不刷也不带病刷）。
    @discardableResult
    func applySectionDiff(oldSections: [DaySection], completion: (() -> Void)? = nil) -> Bool {
        guard view.window != nil, !view.isHidden else { return false }
        guard tableView.numberOfSections == oldSections.count else { return false }
        for section in oldSections.indices {
            guard tableView.numberOfRows(inSection: section)
                == expectedRowCount(for: section, entriesCount: oldSections[section].entries.count)
            else { return false }
        }
        let newSections = currentSections()
        func identities(_ sections: [DaySection]) -> [String] {
            var counts: [String: Int] = [:]
            return sections.map { section in
                let occurrence = counts[section.dayKey, default: 0]
                counts[section.dayKey] = occurrence + 1
                return "\(section.dayKey)#\(occurrence)"
            }
        }
        let oldIdentities = identities(oldSections)
        let newIdentities = identities(newSections)
        var newIndexByIdentity: [String: Int] = [:]
        for (index, identity) in newIdentities.enumerated() { newIndexByIdentity[identity] = index }
        var oldIndexByIdentity: [String: Int] = [:]
        for (index, identity) in oldIdentities.enumerated() { oldIndexByIdentity[identity] = index }
        // 当日面板与同日日期组双分区并存时出现序认身份，面板增删会
        // 让日期组身份漂移（2→1／1→2）——这种结构变化回落整表，
        // 不拿错配分区做行 diff。单分区增删（0↔1）身份不漂，照走。
        if let selectedKey = selectedDayKey, selectedTagFilter == nil {
            let oldSelectedCount = oldSections.filter { $0.dayKey == selectedKey }.count
            let newSelectedCount = newSections.filter { $0.dayKey == selectedKey }.count
            if oldSelectedCount != newSelectedCount,
               max(oldSelectedCount, newSelectedCount) >= 2 {
                return false
            }
        }
        let matchedOld = oldIdentities.filter { newIndexByIdentity[$0] != nil }
        let matchedNew = newIdentities.filter { oldIndexByIdentity[$0] != nil }
        guard matchedOld == matchedNew else { return false }
        var sectionDeletes = IndexSet()
        var sectionInserts = IndexSet()
        for (index, identity) in oldIdentities.enumerated() where newIndexByIdentity[identity] == nil {
            sectionDeletes.insert(index)
        }
        for (index, identity) in newIdentities.enumerated() where oldIndexByIdentity[identity] == nil {
            sectionInserts.insert(index)
        }
        var rowDeletes: [IndexPath] = []
        var rowInserts: [IndexPath] = []
        var rowReloadsOld: [IndexPath] = []
        var rowReloadsNew: [(path: IndexPath, entryId: String)] = []
        for (oldSection, identity) in oldIdentities.enumerated() {
            guard let newSection = newIndexByIdentity[identity] else { continue }
            let oldRows = oldSections[oldSection].entries
            let newRows = newSections[newSection].entries
            var oldRowById: [String: Int] = [:]
            for (row, entry) in oldRows.enumerated() {
                guard let entryId = entry.id, !entryId.isEmpty, oldRowById[entryId] == nil else { return false }
                oldRowById[entryId] = row
            }
            var newRowById: [String: Int] = [:]
            for (row, entry) in newRows.enumerated() {
                guard let entryId = entry.id, !entryId.isEmpty, newRowById[entryId] == nil else { return false }
                newRowById[entryId] = row
            }
            let commonOld = oldRows.compactMap { $0.id }.filter { newRowById[$0] != nil }
            let commonNew = newRows.compactMap { $0.id }.filter { oldRowById[$0] != nil }
            guard commonOld == commonNew else { return false }
            for (entryId, oldRow) in oldRowById where newRowById[entryId] == nil {
                rowDeletes.append(tableIndexPath(forEntryRow: oldRow, section: oldSection))
            }
            for (entryId, newRow) in newRowById {
                if let oldRow = oldRowById[entryId] {
                    let oldEntry = oldRows[oldRow]
                    let newEntry = newRows[newRow]
                    // 签名不含暗格／上锁／只留本机，单列比对，免得
                    // 锁态翻转被判无变化、行恒显旧遮罩。
                    if entrySignature(oldEntry) != entrySignature(newEntry)
                        || oldEntry.isArchived != newEntry.isArchived
                        || oldEntry.isFaceLocked != newEntry.isFaceLocked
                        || oldEntry.isDeviceOnly != newEntry.isDeviceOnly {
                        rowReloadsOld.append(tableIndexPath(forEntryRow: oldRow, section: oldSection))
                        rowReloadsNew.append((tableIndexPath(forEntryRow: newRow, section: newSection), entryId))
                    }
                } else {
                    rowInserts.append(tableIndexPath(forEntryRow: newRow, section: newSection))
                }
            }
        }
        if sectionDeletes.isEmpty, sectionInserts.isEmpty, rowDeletes.isEmpty,
           rowInserts.isEmpty, rowReloadsOld.isEmpty {
            completion?()
            return true
        }
        // 旧错峰队列的 indexPath 在分区增删后失效，清掉防在错行重播。
        staggerInsertOrder.removeAll()
        let animation = BearyMotion.rowAnimation
        // 同批有任何行/分区增删时 reload 旧坐标都可能随移位错行，
        // 一律延到批完成按新坐标+核 id 刷；纯 reload 批才同批刷。
        let deferReloads = !sectionDeletes.isEmpty || !sectionInserts.isEmpty
            || !rowDeletes.isEmpty || !rowInserts.isEmpty
        tableView.performBatchUpdates({
            if !sectionDeletes.isEmpty { self.tableView.deleteSections(sectionDeletes, with: animation) }
            if !sectionInserts.isEmpty { self.tableView.insertSections(sectionInserts, with: animation) }
            if !rowDeletes.isEmpty { self.tableView.deleteRows(at: rowDeletes, with: animation) }
            if !rowInserts.isEmpty { self.tableView.insertRows(at: rowInserts, with: animation) }
            if !deferReloads, !rowReloadsOld.isEmpty {
                self.tableView.reloadRows(at: rowReloadsOld, with: animation)
            }
        }, completion: { [weak self] _ in
            guard let self = self else { return }
            if deferReloads, !rowReloadsNew.isEmpty,
               self.tableView.numberOfSections == newSections.count {
                // 批完成前模型可能又变：按当前分区核行 id 仍在原位，
                // 对不上宁可不刷（下一次刷新自会纠正），不刷错行。
                let current = self.currentSections()
                let valid = rowReloadsNew.filter { item in
                    item.path.section < current.count
                        && item.path.row < current[item.path.section].entries.count
                        && current[item.path.section].entries[item.path.row].id == item.entryId
                        && self.tableView.numberOfRows(inSection: item.path.section)
                            == self.expectedRowCount(for: item.path.section,
                                                      entriesCount: current[item.path.section].entries.count)
                }
                if valid.count == rowReloadsNew.count {
                    self.tableView.reloadRows(at: valid.map { $0.path }, with: animation)
                }
            }
            completion?()
        })
        return true
    }

    /// 暗格隐私页变化同步（2026-12-09 暗格）：时间线／当日面板／日缓存里的
    /// 副本就地改 archived／archivedAt／
    /// deviceOnly；改动的日缓存同步写落盘，冷启动快照不复活旧态。改完重建
    /// 分区（放进暗格即从时间线拿走、移出即回来；只留本机开关只改标记
    /// 不离时间线）。容器在详情页隐私开关变化时调（放进暗格后容器另关详情）。
    func applyVaultChanged(_ updated: Entry) {
        guard let entryId = updated.id, !entryId.isEmpty else { return }
        // 动效 A1：变前拍旧分区，移入走单行／单分区退场、移出走
        // 插入，不再整表 reloadData 硬切；diff 前提不成立回落整表。
        let oldSections = currentSections()
        for index in timelineEntries.indices where timelineEntries[index].id == entryId {
            timelineEntries[index].archived = updated.archived
            timelineEntries[index].archivedAt = updated.archivedAt
            timelineEntries[index].deviceOnly = updated.deviceOnly
        }
        for index in dayEntries.indices where dayEntries[index].id == entryId {
            dayEntries[index].archived = updated.archived
            dayEntries[index].archivedAt = updated.archivedAt
            dayEntries[index].deviceOnly = updated.deviceOnly
        }
        for key in dayEntriesCache.keys {
            var list = dayEntriesCache[key] ?? []
            var changed = false
            for index in list.indices where list[index].id == entryId {
                list[index].archived = updated.archived
                list[index].archivedAt = updated.archivedAt
                list[index].deviceOnly = updated.deviceOnly
                changed = true
            }
            if changed {
                dayEntriesCache[key] = list
                cacheDayEntries(key: key, entries: list)
            }
        }
        cachedSections = nil
        if !applySectionDiff(oldSections: oldSections, completion: { [weak self] in
            self?.updateChrome()
        }) {
            tableView.reloadData()
            updateChrome()
        }
    }

    /// 日记上锁切换（2026-12-11）：先验 Face ID（上锁与取消上锁都要验，应用锁
    /// 开关同款），通过后写盘（BearyDiaryLock.setLocked：日文件就地改锁态＋
    /// bump updatedAt，锁态随同步出境），成功后三副本同步＋重刷；写盘失败
    /// 不改界面、只 toast。取消／失败静默留在原地。
    func handleLockToggle(_ entry: Entry) {
        guard let entryId = entry.id, !entryId.isEmpty else { return }
        // 审计 P2-23 同款纵深门控：上锁是作者动作——非作者不执行（时间线本只列
        // 本人日记，此为纵深门控）。
        let viewerId = SessionManager.shared.currentUser?.id
        guard entry.isMine == true || (entry.authorId != nil && viewerId != nil && entry.authorId == viewerId) else { return }
        let targetLocked = !entry.isFaceLocked
        BearyDiaryLock.requestAccessToChange(entry: entry) { [weak self] granted in
            guard let self = self else { return }
            guard granted else { return }
            guard let updated = BearyDiaryLock.setLocked(entry: entry, locked: targetLocked) else {
                self.showTimelineToast(message: BearyRepeatedCopy.operationFailedRetry)
                return
            }
            self.applyLockChanged(updated)
        }
    }

    /// 上锁变化同步（2026-12-11 日记上锁；applyVaultChanged 同款三副本口径）：
    /// 时间线／当日面板／日缓存里的副本就地改 faceLocked／faceLockedAt／
    /// updatedAt；改动的日缓存同步写落盘，冷启动快照不复活旧态。改完重建分区
    /// （上锁不离时间线，只换模糊＋小锁；解锁同理）。容器在详情页切换锁态时调。
    func applyLockChanged(_ updated: Entry) {
        guard let entryId = updated.id, !entryId.isEmpty else { return }
        // 动效 A1：同 applyVaultChanged，单行 reloadRows 换遮罩。
        let oldSections = currentSections()
        for index in timelineEntries.indices where timelineEntries[index].id == entryId {
            timelineEntries[index].faceLocked = updated.faceLocked
            timelineEntries[index].faceLockedAt = updated.faceLockedAt
            timelineEntries[index].updatedAt = updated.updatedAt
        }
        for index in dayEntries.indices where dayEntries[index].id == entryId {
            dayEntries[index].faceLocked = updated.faceLocked
            dayEntries[index].faceLockedAt = updated.faceLockedAt
            dayEntries[index].updatedAt = updated.updatedAt
        }
        for key in dayEntriesCache.keys {
            var list = dayEntriesCache[key] ?? []
            var changed = false
            for index in list.indices where list[index].id == entryId {
                list[index].faceLocked = updated.faceLocked
                list[index].faceLockedAt = updated.faceLockedAt
                list[index].updatedAt = updated.updatedAt
                changed = true
            }
            if changed {
                dayEntriesCache[key] = list
                cacheDayEntries(key: key, entries: list)
            }
        }
        cachedSections = nil
        if !applySectionDiff(oldSections: oldSections, completion: { [weak self] in
            self?.updateChrome()
        }) {
            tableView.reloadData()
            updateChrome()
        }
    }

    /// 归档失败 toast 文案（仿 BearyDiaryPin.errorMessage 口径；标签页／
    /// 日记本页放进暗格失败共用）：未登录走登录提示，其余走通用失败
    /// 文案，不编造服务端码。
    static func archiveErrorMessage(for error: APIError) -> String {
        if case .unauthorized = error {
            return BearyRepeatedCopy.loginRequired
        }
        return NSLocalizedString("diary.archive.failed", comment: "")
    }

    /// 快照列表（与详情页同款入口）：暗格篇不进（白名单）；恢复到编辑器时
    /// 先关快照列表再经 onRestoreSnapshotToEditor 交容器开编辑器
    /// （快照文字预填、手动保存；详情页同款“先关再弹”口径）。
    func presentSnapshotList(entry: Entry) {
        // 暗格篇不进快照（2026-12-09 白名单）：暗格篇不得打开快照列表。
        guard !entry.isArchived else { return }
        guard entry.id?.isEmpty == false else { return }
        // 日记上锁（2026-12-11）：已上锁的篇看快照先过 Face ID，与详情页
        // presentSnapshotList 同款门；取消／失败不打开。
        if entry.isFaceLocked {
            BearyDiaryLock.requestAccessIfLocked(entry: entry) { [weak self] granted in
                guard let self = self else { return }
                guard granted else { return }
                self.presentSnapshotListVerified(entry: entry)
            }
            return
        }
        presentSnapshotListVerified(entry: entry)
    }

    /// 快照列表本体（presentSnapshotList 验锁后的落点）。
    func presentSnapshotListVerified(entry: Entry) {
        BearySnapshotListViewController.show(from: self, entry: entry) { [weak self] snapshot in
            self?.dismiss(animated: BearyMotion.animated(true)) {
                self?.onRestoreSnapshotToEditor?(entry, snapshot)
            }
        }
    }

    /// 暗格隐私页（与详情页同款入口）：移入时选同步范围、已在暗格
    /// 移出或改同步范围；变化经 onVaultChanged 交容器刷新时间线＋
    /// 个人页（放进暗格即从时间线拿走、移出即回来；改同步范围只改
    /// 标记不离时间线）。
    func presentVaultSheet(entry: Entry) {
        guard entry.id?.isEmpty == false else { return }
        BearyDiaryVaultSheetViewController.show(from: self, entry: entry) { [weak self] updated in
            self?.onVaultChanged?(updated)
        }
    }

    /// 2026-11-11 改版：卡片右上角 ⋯ 菜单迁底部弹窗（BearyConfirmSheet；原文案/
    /// 顺序/语义全保留）——编辑内容／删除。编辑永久可改，不再按
    /// 15 分钟门控（冲突清单第 4 条）。
    /// 删除走原删除回调同一路（容器确认流程不变）；iPad popover 锚点随迁移删去。
    /// 2026-12-11：菜单收进共用 builder（BearyDiaryMoreMenu），与详情页
    /// 同一份 8 行，行与图标见该文件；本函数只给回调，顺序/语义不动。
    /// 暗格行随本次统一成进隐私页（时间线原来的一键放进作废）。
    func presentTimelineMoreMenu(entry: Entry) {
        let groups = BearyDiaryMoreMenu.groupedActions(for: entry, in: self, config: BearyDiaryMoreMenu.Config(
            onPinToggle: { [weak self] in self?.handlePinToggle(entry: entry) },
            onEdit: { [weak self] in self?.onEditEntry?(entry) },
            showSnapshot: !entry.isArchived,
            onSnapshot: { [weak self] in self?.presentSnapshotList(entry: entry) },
            onVaultSheet: { [weak self] in self?.presentVaultSheet(entry: entry) },
            isLocked: entry.isFaceLocked,
            onLockToggle: { [weak self] in self?.handleLockToggle(entry) },
            // 保存为图片（opt-A5）：与详情页同一开关页，时间线补接线凑齐 8 行。
            onSaveAsImage: { [weak self] in
                guard let self = self else { return }
                BearyShareImageOptionsViewController.show(from: self, entry: entry)
            },
            onDelete: { [weak self] in self?.onDeleteEntry?(entry) }
        ))
        // 审计-时间线：present 前统一守卫，已有弹窗时不叠页（筛子呈现留给 11b 气泡，本支不动）。
        guard presentedViewController == nil else { return }
        BearyConfirmSheet.showGrouped(from: self, title: "", message: nil, groups: groups)
    }
}
