import UIKit
import MapKit
import CoreLocation

// O-2 拆分：聚合＋返回上下文（自 BearyDiaryMapViewController.swift 纯搬移，零行为变化）

extension BearyDiaryMapViewController {

    // MARK: - 聚合 + 现场地理编码（串行编未缓存的组键，不按篇编）
    // 审计 24：不等整批编完才成图——先按缓存即时成图、列表即时刷新，
    // 未缓存的组逐个编出即逐批补标记，编不出即逐个进“未能在地图上定位”。
    // 聚合规则、标记数据、编码查询词一律不动；只改成图时机与代次门控。

    /// 地图空态显隐（审查 G16）：只在组为空且不在加载中时亮；标题按“有没有日记”分两句；
    /// CTA 始终出现（只剩本人地图），点后走 onCompose 开编辑器。
    /// 亮空态时状态行文案由空态标题承接，statusLabel 清空，不与空态标题重复。
    func updateMapEmptyState() {
        guard groups.isEmpty, !isLoadingEntries else {
            if tableView.tableFooterView != nil, tableView.tableFooterView !== loadMoreFooterView {
                tableView.tableFooterView = nil
            }
            if groups.isEmpty { statusLabel.text = "" }
            return
        }
        statusLabel.text = ""
        let emptyView = mapEmptyFooterView
        configureMapEmptyContent()
        // 表尾滚动层：高 220 给 sheet 量高与状态居中（原 backgroundView
        // 贴表框，contentSize 为 0 还要 sheet 特判撑高，一并去掉）。
        let width = tableView.bounds.width > 0 ? tableView.bounds.width : view.bounds.width
        emptyView.frame = CGRect(x: 0, y: 0, width: width, height: 220)
        if tableView.tableFooterView !== emptyView {
            tableView.tableFooterView = emptyView
        }
    }

    func configureMapEmptyContent() {
        let title = NSLocalizedString(allEntries.isEmpty ? "map.empty.no_entries.title" : "map.empty.no_located.title", comment: "")
        let illustration = BearyIllustration.mapResult(
            complete: mapLoadCompleteForIllustration, loading: isLoadingEntries,
            hasEntries: !allEntries.isEmpty, hasGroups: !groups.isEmpty
        )
        mapEmptyStateView?.configure(kind: .empty, title: title, subtitle: nil, iconName: "icon_location", actionTitle: nil, mood: .map, illustration: illustration, onAction: nil)
    }

    func regroupAndGeocode() {
        guard mapSource.isCurrent else { return }
        mapView.isHidden = false
        tableView.isHidden = false
        // 扫荡 130：无在途快照时记下当前视野（取数驱动的重算已在
        // fetchAllEntries 记过，不覆盖——取数中途用户拖动才受保护）。
        if !didInitialGeocode, regionBeforeFirstGeocode == nil {
            regionBeforeFirstGeocode = mapView.region
        }
        // 重新加载先换代并取消上一轮在途编码：旧回调不得写回新一轮。
        let generation = cancelGeocoding()
        hierarchyResolveAttempted.removeAll()
        // 空→有内容才是真正的新行（骨架/空态后首批地点行）；已有组
        // 的数据刷新行身份不变，不淡入防每次回包闪一下。
        let hadGroups = !groups.isEmpty
        groups = BearyLocationMap.groups(entries: allEntries, viewerIsAuthor: true)
        // 已选组一律重绑到重算后的新分组对象：组 ID 还在时旧快照的篇目已过期
        // （删篇/翻私密后列表仍是旧篇、大头针已是新分组，两版本对不上）；
        // 组 ID 没了才回落到未选态，不留指向旧组的列表。
        // 按 id 不按 key 重绑：同名不同区的两组 key 相同，凭 key 会绑错组。
        if let selected = selectedGroup {
            selectedGroup = groups.first(where: { $0.id == selected.id })
        }
        if groups.isEmpty {
            // 骨架态不写空态文案（取数中“还没有日记”是假空态），状态行留空；
            // 取数完成仍为空时亮统一空态，状态行文案由空态标题承接。
            updateMapEmptyState()
            // 只撤聚合标记与坐标（逐级聚合输入一并清）。
            for annotation in clusterAnnotations.values {
                mapView.removeAnnotation(annotation)
            }
            clusterAnnotations.removeAll()
            pendingAnnotationFadeIds.removeAll()
            locatedCoordinates.removeAll()
            unlocatedGroups = []
            transientFailedGroups = []
            pendingGeocodeGroupIds = []
            // 审计第三轮 #6：变空时重置初始定位状态——下次由空恢复到非空时
            // addLocatedAnnotations 再自动定位一次；非空刷新不碰它，视角不动。
            didInitialGeocode = false
            tableView.reloadData()
            restoreMapReturnContextIfNeeded()
            refreshListSheetSizing()
            // 无组时地图没有可围的图钉：默认视野居中到用户当前城市
            // （只在用户没动过地图时做一次，见 centerOnUserLocationIfNeeded）。
            centerOnUserLocationIfNeeded(referenceRegion: regionBeforeFirstGeocode)
            return
        }
        if tableView.tableFooterView != nil, tableView.tableFooterView !== loadMoreFooterView {
            tableView.tableFooterView = nil
        }
        var status = NSString.localizedStringWithFormat(NSLocalizedString("map.status_format", comment: "") as NSString, groups.reduce(0) { $0 + $1.count }, groups.count) as String
        if fetchCapped {
            // 触顶明示（审计新一轮 03）：“篇数较多，仅展示最近拉取的
            // 500 篇”——续拉后总数会变，故用实际已加载数，不写死 500。
            status += " · " + String(format: NSLocalizedString("entries.recent_capped_count", comment: ""), allEntries.count)
        }
        statusLabel.text = status
        // 先展示已有列表与已命中的坐标缓存：坐标只留新分组里还有的组，
        // 聚合按当前缩放档增量刷新（标题/篇数随聚合走），列表即时刷新，
        // 缓存组一次成图；未缓存的组随后串行编码、逐批补标记。
        unlocatedGroups = []
        transientFailedGroups = []
        let groupIds = Set(groups.map { $0.id })
        locatedCoordinates = locatedCoordinates.filter { groupIds.contains($0.key) }
        refreshClusterAnnotations()
        var cachedLocated: [(group: BearyLocationMapGroup, coordinate: CLLocationCoordinate2D)] = []
        var pendingGroups: [BearyLocationMapGroup] = []
        for group in groups {
            if let stored = storedCoordinate(for: group) {
                // 审计第三轮 #29：实际坐标优先——组内存量坐标有则直接落钉；
                // 文字编码缓存按组 ID（名 + 区）记，地点名和区不变时 ID 不变，
                // 编辑新增实际经纬度后重算若先命中旧文字坐标，新坐标永远读不到。
                // 不进 geocodeCache——编辑改了坐标后重算须读新值，缓存会留旧钉。
                cachedLocated.append((group, stored))
            } else if let cached = geocodeCache[geocodeCacheKey(for: group)] {
                // 无存量坐标的组才复用文字编码缓存；其余无坐标的旧日记走文本编码链。
                cachedLocated.append((group, cached))
            } else {
                pendingGroups.append(group)
            }
        }
        pendingGeocodeGroupIds = Set(pendingGroups.map { $0.id })
        addLocatedAnnotations(cachedLocated)
        refreshClusterAnnotations()
        tableView.reloadData()
        restoreMapReturnContextIfNeeded()
        // 先定 sheet 高度再取可见行淡入，免得新露出的行漏淡。
        refreshListSheetSizing()
        if !hadGroups {
            fadeMainSectionCellsOnce()
        }
        geocodePendingGroups(pending: pendingGroups, index: 0, located: cachedLocated, unlocated: [], generation: generation)
    }

    /// 切账号后旧身份的返回记忆作废，不带到新身份。
    func clearMapReturnContext() {
        returnGroupId = nil
        returnTableOffset = nil
        returnGroupEntryIds = nil
        pendingMapReturnRestore = false
        // 旧恢复的异步补设（若有在途）随代次作废。
        returnRestoreGeneration += 1
    }

    /// r17-m3：从详情只读返回后的恢复——选中组（regroup 已按 id 重绑）
    /// 与列表位置按记忆恢复；组内篇变了／组没了才给该地点列表一次
    /// 淡入（其余组与地图不动、不重播）。
    func restoreMapReturnContextIfNeeded() {
        guard mapSource.isCurrent, pendingMapReturnRestore else { return }
        pendingMapReturnRestore = false
        guard let offset = returnTableOffset else { return }
        // 列表位置：先恢复（reloadData 后内容高已定，下一帧再校一次）。
        // 下一帧补设前先对代次：用户已选新组／开始拖动、或进了新一次
        // 详情，代次已变，过期补设直接丢弃，不覆盖新的位置。
        let generation = returnRestoreGeneration
        let restoreOffset = { [weak self] in
            guard let self = self else { return }
            self.tableView.setContentOffset(offset, animated: false)
        }
        restoreOffset()
        DispatchQueue.main.async { [weak self] in
            guard let self = self, generation == self.returnRestoreGeneration, self.mapSource.isCurrent else { return }
            restoreOffset()
        }
        guard let groupId = returnGroupId else { return }
        if let group = groups.first(where: { $0.id == groupId }) {
            selectedGroup = group
            let currentIds = group.entries.compactMap { $0.id }
            if currentIds != returnGroupEntryIds {
                fadeMainSectionCellsOnce()
            }
        } else {
            // 记住的地点组没了：选中态已回落，列表淡变一次提示变化。
            fadeMainSectionCellsOnce()
        }
    }

    /// 只给主 section 可见行一次淡入（列表新行 normal 档，只动
    /// opacity，可打断、快速连切以最后一次为准）；减动效或未进
    /// 窗口时不动（未进窗口时行随 sheet 入场一起到）。reloadData
    /// 后先 layoutIfNeeded 让可见行落位再取，免得淡的是旧行。
    /// 滚动中新露出的行由 willDisplay 复位 alpha，不带淡入残值
    /// 进复用池。
    func fadeMainSectionCellsOnce() {
        guard BearyMotion.animated(true), tableView.window != nil else { return }
        guard let mainSection = diaryMapSections.firstIndex(of: .main) else { return }
        tableView.layoutIfNeeded()
        let cells = tableView.visibleCells.filter { cell in
            guard let indexPath = tableView.indexPath(for: cell) else { return false }
            return indexPath.section == mainSection
        }
        guard !cells.isEmpty else { return }
        for cell in cells { cell.contentView.alpha = 0 }
        UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction], animations: {
            for cell in cells { cell.contentView.alpha = 1 }
        }, completion: { finished in
            // 跑完兜底落终值；被新一轮淡入打断（finished=false）不碰，
            // 以新动画的终值为准。
            if finished {
                for cell in cells { cell.contentView.alpha = 1 }
            }
        })
    }
}
