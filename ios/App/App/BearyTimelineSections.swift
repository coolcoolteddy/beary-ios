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
            sections.append(DaySection(dayKey: key, title: dayPanelTitle(key: key), entries: dayEntries.filter { !$0.isArchived }))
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
        // 置顶篇只在置顶区出现：从当日面板／日期分区里摘掉；摘空的日期组
        // 整个去掉（当日面板恒留位，写一笔行住在里面）。后置摘除不改上方
        // 追加行与循环内 guard 的原文，与归档（#3103）的同函数改动零重叠。
        if !pinned.isEmpty {
            let pinnedIds = Set(pinned.compactMap { $0.id })
            for index in sections.indices where sections[index].dayKey != Self.pinnedSectionDayKey {
                sections[index].entries.removeAll { $0.id.map { pinnedIds.contains($0) } == true }
            }
            sections.removeAll { $0.entries.isEmpty && $0.dayKey != Self.pinnedSectionDayKey && $0.dayKey != selectedDayKey }
        }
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
            stateView.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            stateView.leadingAnchor.constraint(greaterThanOrEqualTo: container.leadingAnchor, constant: 20),
            stateView.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -20),
        ])
        return container
    }

    func updateChrome() {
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
                tableView.backgroundView = emptyView(title: NSLocalizedString("timeline.load_failed_title", comment: ""), subtitle: NSLocalizedString("timeline.load_failed_retry", comment: ""), actionTitle: NSLocalizedString("common.retry", comment: ""), action: { [weak self] in
                    self?.reloadTimeline()
                }, iconName: "icon_wifi_off", kind: .error)
                newBackgroundKind = "failed"
            }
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
        // 本批 4b：空态切换补入场动效——种类变化且新背景非空时淡入
        // （6-7 收敛到 0.26s alpha 过渡；只动 backgroundView 的 alpha，
        // 已有表行不重播、不重载）。
        if let backgroundView = tableView.backgroundView,
           newBackgroundKind != "none",
           newBackgroundKind != lastChromeBackgroundKind,
           UIAccessibility.isReduceMotionEnabled == false {
            backgroundView.alpha = 0
            UIView.animate(withDuration: BearyMotion.normal, animations: {
                backgroundView.alpha = 1
            }, completion: nil)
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
        refreshFailedBanner.setVisible(visible, animated: false)
        tableViewTopToViewTopConstraint?.isActive = !visible
        tableViewTopToBannerConstraint?.isActive = visible
        updateStickyHeader()
    }

    func updateFooter() {
        // 脚部只属于时间线翻页；当日面板的加载/失败态在面板表头里。
        // 加载三件套·底部脚部：加载中 3 个跳动圆点、末页“没有更多了”、
        // 分页失败重试；手动“加载更多”按钮已由离底部一屏自动预加载取代。
        let state: BearyLoadMoreFooterView.State = {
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


    /// 归档（2026-12-07）：时间线卡片 ••• 菜单「归档」，只藏时间线、不删除。
    /// 乐观更新：先就地改 archived 字段、行即从时间线
    /// 消失（buildSections 滤掉已归档篇），成功后以服务端回包为准再对一次；
    /// 失败回滚原态 + toast。统计计数不变（归档不改公私、不改总量）。
    func handleArchiveEntry(_ entry: Entry) {
        guard let entryId = entry.id, !entryId.isEmpty else { return }
        // 审计 P2-23 同款纵深门控：归档是作者动作——非作者不执行（时间线本只列
        // 本人日记，此为纵深门控）。
        let viewerId = SessionManager.shared.currentUser?.id
        guard entry.isMine == true || (entry.authorId != nil && viewerId != nil && entry.authorId == viewerId) else { return }
        if archiveBusyIds.contains(entryId) { return }
        archiveBusyIds.insert(entryId)
        let originalArchived = entry.archived
        let originalArchivedAt = entry.archivedAt
        // 先行：目标态立即落地（模型 + 整表重刷，行即消失）。
        applyArchiveLocally(entryId: entryId, archived: 1, archivedAt: Date.nowMs)
        cachedSections = nil
        tableView.reloadData()
        BearyAPI.shared.archiveEntry(id: entryId) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                strongSelf.archiveBusyIds.remove(entryId)
                switch result {
                case .success(let resp):
                    strongSelf.applyArchiveLocally(entryId: entryId, archived: resp.archived == true ? 1 : 0, archivedAt: resp.archivedAt)
                    strongSelf.cachedSections = nil
                    strongSelf.tableView.reloadData()
                case .failure(let err):
                    strongSelf.applyArchiveLocally(entryId: entryId, archived: originalArchived, archivedAt: originalArchivedAt)
                    strongSelf.cachedSections = nil
                    strongSelf.tableView.reloadData()
                    strongSelf.showTimelineToast(message: Self.archiveErrorMessage(for: err))
                }
            }
        }
    }

    /// 归档失败 toast 文案（仿 BearyDiaryPin.errorMessage 口径）：未登录走
    /// 登录提示，其余走通用失败文案，不编造服务端码。
    static func archiveErrorMessage(for error: APIError) -> String {
        if case .unauthorized = error {
            return BearyRepeatedCopy.loginRequired
        }
        return NSLocalizedString("diary.archive.failed", comment: "")
    }

    /// 归档本地同步（三副本口径，改的是归档字段
    /// 不是可见性）：timeline/day 列表与日缓存里的副本就地改 archived／
    /// archivedAt；改动的日缓存同步写落盘，冷启动快照不复活旧态。
    func applyArchiveLocally(entryId: String, archived: Int?, archivedAt: Int?) {
        for index in timelineEntries.indices where timelineEntries[index].id == entryId {
            timelineEntries[index].archived = archived
            timelineEntries[index].archivedAt = archivedAt
        }
        for index in dayEntries.indices where dayEntries[index].id == entryId {
            dayEntries[index].archived = archived
            dayEntries[index].archivedAt = archivedAt
        }
        for key in dayEntriesCache.keys {
            var list = dayEntriesCache[key] ?? []
            var changed = false
            for index in list.indices where list[index].id == entryId {
                list[index].archived = archived
                list[index].archivedAt = archivedAt
                changed = true
            }
            if changed {
                dayEntriesCache[key] = list
                cacheDayEntries(key: key, entries: list)
            }
        }
    }

    /// 暗格隐私页变化同步（2026-12-09 暗格；applyArchiveLocally 同款三副本
    /// 口径）：时间线／当日面板／日缓存里的副本就地改 archived／archivedAt／
    /// deviceOnly；改动的日缓存同步写落盘，冷启动快照不复活旧态。改完重建
    /// 分区（放进暗格即从时间线拿走、移出即回来；只留本机开关只改标记
    /// 不离时间线）。容器在详情页隐私开关变化时调（放进暗格后容器另关详情）。
    func applyVaultChanged(_ updated: Entry) {
        guard let entryId = updated.id, !entryId.isEmpty else { return }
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
        tableView.reloadData()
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
        tableView.reloadData()
    }

    /// 2026-11-11 改版：卡片右上角 ⋯ 菜单迁底部弹窗（BearyConfirmSheet；原文案/
    /// 顺序/语义全保留）——编辑内容／删除。编辑永久可改，不再按
    /// 15 分钟门控（冲突清单第 4 条）。
    /// 删除走原删除回调同一路（容器确认流程不变）；iPad popover 锚点随迁移删去。
    /// 收藏项（2026-12-10 Li 定：收藏只进 ⋯ 菜单，不做可见钮）：第 2 位，
    /// 唯一带行首图标的项（书签空心／实心，按是否已收藏）。
    func presentTimelineMoreMenu(entry: Entry) {
        var actions: [BearyConfirmSheet.Action] = []
        // 置顶行（2026-12-07 头全撤：置顶入口由个人页卡片菜单搬来此处；
        // 时间线行均为本人行；图钉只出现在卡片置顶标识上）：
        // 未置顶显“置顶”，已置顶显“取消置顶”。
        actions.append(BearyConfirmSheet.Action(title: entry.isPinned ? "取消置顶" : "置顶", style: .default) { [weak self] in
            self?.handlePinToggle(entry: entry)
        })
        actions.append(BearyBookmarkStore.menuAction(for: entry, in: self))
        actions.append(BearyConfirmSheet.Action(title: "编辑内容", style: .default) { [weak self] in
            self?.onEditEntry?(entry)
        })
        actions.append(BearyConfirmSheet.Action(title: NSLocalizedString("diary.archive", comment: ""), style: .default) { [weak self] in
            self?.handleArchiveEntry(entry)
        })
        // 日记上锁（2026-12-11）：放进暗格之后、删除之前；已上锁显“取消上锁”。
        // 行首图标照 2026-12-11 01:53 定版（上锁 icon_lock、取消上锁 icon_lock_open）。
        // Action 的 handler 在 iconName 之后不能走尾随闭包（编译器把它认成 iconName 的
        // 参数），须显式传 handler:（BearyBookmarkStore.menuAction 同款写法）。
        actions.append(BearyConfirmSheet.Action(title: NSLocalizedString(entry.isFaceLocked ? "diary.unlock" : "diary.lock", comment: ""), style: .default, handler: { [weak self] in
            self?.handleLockToggle(entry)
        }, iconName: entry.isFaceLocked ? "icon_lock_open" : "icon_lock"))
        actions.append(BearyConfirmSheet.Action(title: "删除", style: .destructive) { [weak self] in
            self?.onDeleteEntry?(entry)
        })
        // 审计-时间线：present 前统一守卫，已有弹窗时不叠页（筛子呈现留给 11b 气泡，本支不动）。
        guard presentedViewController == nil else { return }
        BearyConfirmSheet.show(from: self, title: "", message: nil, actions: actions)
    }
}
