import UIKit
import MapKit
import CoreLocation

// O-2 拆分：大头针＋选中组（自 BearyDiaryMapViewController.swift 纯搬移，零行为变化）

extension BearyDiaryMapViewController {

    /// 补一批标记（缓存批或单组编出）：按组 ID 增量更新（P2-9）——
    /// 已在地图上的组只就地更新坐标/标题/篇数，标记对象不重建，
    /// 选中态与气泡因此保持；新组才新建标记。
    /// 只补标记、不调视角：首次视野由 applyGeocodedGroups 在整批初始
    /// 解析完成时对全部已定位标记整体调整一次（审计四轮第 3 项），
    /// 此后不再抢用户正在看的区域。
    /// 大头针带组 ID（P1-6）：title 是展示名，同名不同区的两组
    /// title 相同，认组不靠 title（见 group(for:)）。
    func addLocatedAnnotations(_ items: [(group: BearyLocationMapGroup, coordinate: CLLocationCoordinate2D)]) {
        guard !items.isEmpty else { return }
        var newAnnotations: [MKPointAnnotation] = []
        for item in items {
            if let existing = locatedAnnotations[item.group.id] {
                existing.coordinate = item.coordinate
                existing.title = groupDisplayNames[item.group.id] ?? item.group.key
                existing.subtitle = String(format: NSLocalizedString("books.count", comment: ""), item.group.count)
                refreshGlyph(for: existing, count: item.group.count)
            } else {
                let annotation = DiaryMapAnnotation()
                annotation.groupId = item.group.id
                annotation.coordinate = item.coordinate
                annotation.title = groupDisplayNames[item.group.id] ?? item.group.key
                annotation.subtitle = String(format: NSLocalizedString("books.count", comment: ""), item.group.count)
                locatedAnnotations[item.group.id] = annotation
                newAnnotations.append(annotation)
            }
            resolveGroupDisplayName(for: item.group)
        }
        if !newAnnotations.isEmpty {
            mapView.addAnnotations(newAnnotations)
        }
    }

    /// 有坐标的组按当前语言重取展示名（2026-11-14 存经纬度）：用组内首篇的坐标解析，
    /// 取当语言精确名（无名退区级）；成功即记下、刷大头针标题与列表；失败／无坐标时
    /// 留组键（存量文本）不动。标题只翻译、不脱敏——本页仅本人入口，组标题沿用
    /// 现行精确名口径（卡片／详情的位置行仍走显示口径脱敏）。
    func resolveGroupDisplayName(for group: BearyLocationMapGroup) {
        guard groupDisplayNames[group.id] == nil, let entry = group.entries.first else { return }
        BearyLocationDisplayNames.resolvedNames(for: entry) { [weak self] names in
            guard let self = self, let names = names,
                  self.groups.contains(where: { $0.id == group.id }) else { return }
            let title = names.name ?? names.district ?? group.key
            guard self.groupDisplayNames[group.id] != title else { return }
            self.groupDisplayNames[group.id] = title
            if let annotation = self.locatedAnnotations[group.id] {
                annotation.title = title
            }
            self.tableView.reloadData()
        }
    }

    /// 选中组内日记行的当语言位置行（2026-11-14 存经纬度）：有坐标的篇按当前语言重取，
    /// 成功记下并只刷该行；失败／无坐标时留原存文本行。只活本页内存。
    func resolveSelectedEntryDisplayLine(for entry: Entry) {
        guard let entryId = entry.id, selectedEntryDisplayLines[entryId] == nil else { return }
        // 审计 #30：记下解析时的坐标；回调写入前核对当前坐标一致，
        // 编辑后发出的新解析未回包前，旧解析回包直接丢弃、不写缓存。
        let requestedLatitude = entry.locationLatitude
        let requestedLongitude = entry.locationLongitude
        BearyLocationDisplayNames.displayLine(for: entry) { [weak self] resolved in
            guard let self = self, let resolved = resolved,
                  let selected = self.selectedGroup,
                  let current = selected.entries.first(where: { $0.id == entryId }),
                  current.locationLatitude == requestedLatitude,
                  current.locationLongitude == requestedLongitude,
                  self.selectedEntryDisplayLines[entryId] != resolved else { return }
            self.selectedEntryDisplayLines[entryId] = resolved
            guard let mainSection = self.diaryMapSections.firstIndex(of: .main),
                  let row = selected.entries.firstIndex(where: { $0.id == entryId }) else { return }
            self.tableView.reloadRows(at: [IndexPath(row: row, section: mainSection)], with: .none)
        }
    }

    /// 摘掉不在 wantedIds 里的标记（P2-9 增量 diff 的删的一半）：
    /// 先收键再删，删字典时不遍历字典本身。
    func removeLocatedAnnotations(notIn wantedIds: Set<String>) {
        let staleIds = locatedAnnotations.keys.filter { !wantedIds.contains($0) }
        for id in staleIds {
            if let annotation = locatedAnnotations.removeValue(forKey: id) {
                mapView.removeAnnotation(annotation)
            }
        }
    }

    /// 就地更新后刷大头针字形（篇数）：视图已存在时 viewFor 不会
    /// 重走，字形须手动跟上新篇数；视图尚未建好时 viewFor 会按新组取值。
    func refreshGlyph(for annotation: MKPointAnnotation, count: Int) {
        if let marker = mapView.view(for: annotation) as? MKMarkerAnnotationView {
            marker.glyphText = "\(count)"
        }
    }

    /// 终态对齐：按组 ID 增量更新（P2-9）——只摘掉最终 located 里
    /// 已没有的组的标记，其余标记就地更新、不拆建；整批解析完成时
    /// 用户正在看的选中点与气泡保持不动。
    /// 审计四轮第 3 项：首次视野等整批初始解析完成后再整体调整一次——
    /// 对全部已定位标记调一次 showAnnotations，而不是只看第一批编出的
    /// 地点（此前首批通常只有一个地点，视野只围着它）；首次整体调整
    /// 后不再动视角，保留「之后批次不再抢用户正在看的区域」的原意。
    /// located 为空（整批都编不出）时不围图钉、改居中用户当前城市
    /// （见 centerOnUserLocationIfNeeded），不立旗标，下次有定位结果
    /// 的新一轮再调。
    func applyGeocodedGroups(located: [(group: BearyLocationMapGroup, coordinate: CLLocationCoordinate2D)], unlocated: [BearyLocationMapGroup]) {
        unlocatedGroups = unlocated
        removeLocatedAnnotations(notIn: Set(located.map { $0.group.id }))
        addLocatedAnnotations(located)
        // 首次视野：有图钉围住全部图钉，无图钉居中用户当前城市——两种
        // 都只在用户自本轮开始没动过地图时做一次。
        let userMovedMap = regionBeforeFirstGeocode.map { !regionsEqual($0, mapView.region) } ?? false
        if !didInitialGeocode, !located.isEmpty {
            didInitialGeocode = true
            // 扫荡 130：只有用户自本轮开始没动过地图，才整体调整视野——
            // 串行编码要走一阵子（切账号后缓存清空、全组未命中时更久），
            // 期间用户拖动／缩放过，链尾再 showAnnotations 就是抢视角。
            // 旗标照样立（本次机会已过，之后批次不再抢区域）。
            if !userMovedMap {
                let annotations = located.compactMap { locatedAnnotations[$0.group.id] }
                if !annotations.isEmpty {
                    mapView.showAnnotations(annotations, animated: false)
                }
            }
        } else if !didInitialGeocode, located.isEmpty, !userMovedMap {
            centerOnUserLocationIfNeeded(referenceRegion: regionBeforeFirstGeocode)
        }
        // 链尾消费快照（位于空也消费：下次有定位结果的新一轮重新取）。
        regionBeforeFirstGeocode = nil
        tableView.reloadData()
        refreshListSheetSizing()
    }

    /// 无图钉时默认视野（2026-12-01 地图改版）：不要停在 MKMapView
    /// 默认的整个亚洲视野，居中到用户当前城市（城市级跨度 5000 米，
    /// 选地点页同款口径）。只在已授权定位时取一次当前位置，不新弹
    /// 权限框（未决定／拒绝／受限时直接留默认视野）；回包时用户已动
    /// 过地图、有图钉落下或页面已退出时都不抢视角；每个账号只做一次。
    func centerOnUserLocationIfNeeded(referenceRegion: MKCoordinateRegion?) {
        guard !didCenterOnUserLocation else { return }
        guard let referenceRegion else { return }
        guard regionsEqual(referenceRegion, mapView.region) else { return }
        guard CLLocationManager.authorizationStatus() == .authorizedWhenInUse
            || CLLocationManager.authorizationStatus() == .authorizedAlways else { return }
        didCenterOnUserLocation = true
        let regionAtRequest = mapView.region
        BearyOneShotLocation.request { [weak self] result in
            guard let self = self, self.view.window != nil else { return }
            guard case let .coordinate(latitude, longitude) = result else { return }
            guard self.locatedAnnotations.isEmpty, !self.didInitialGeocode else { return }
            guard self.regionsEqual(regionAtRequest, self.mapView.region) else { return }
            let region = MKCoordinateRegion(
                center: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
                latitudinalMeters: 5000, longitudinalMeters: 5000)
            self.mapView.setRegion(region, animated: false)
        }
    }

    /// 两视野是否同一视野（中心与跨度都几乎相等）：MapKit 自身不改视野，
    /// 只有用户手势或 showAnnotations 会改；链尾据此判断用户是否动过地图。
    func regionsEqual(_ a: MKCoordinateRegion, _ b: MKCoordinateRegion) -> Bool {
        let eps = 1e-9
        return abs(a.center.latitude - b.center.latitude) < eps
            && abs(a.center.longitude - b.center.longitude) < eps
            && abs(a.span.latitudeDelta - b.span.latitudeDelta) < eps
            && abs(a.span.longitudeDelta - b.span.longitudeDelta) < eps
    }

    /// 按大头针找组：先认 groupId（P1-6 同名换区后展示名可重名，
    /// title 不再唯一）；无 groupId 的旧式大头针才退到 title 匹配。
    func group(for annotation: MKAnnotation) -> BearyLocationMapGroup? {
        if let pin = annotation as? DiaryMapAnnotation, !pin.groupId.isEmpty,
           let group = groups.first(where: { $0.id == pin.groupId }) {
            return group
        }
        if let title = annotation.title ?? nil {
            return groups.first(where: { $0.key == title })
        }
        return nil
    }

    func selectGroup(_ group: BearyLocationMapGroup) {
        // 跳动审计第三批 #6：用户选了新组，旧的详情返回记忆作废——
        // 不清的话下一次重算会把选中组与列表位置拉回旧状态。
        clearMapReturnContext()
        selectedGroup = group
        selectedEntryDisplayLines.removeAll()
        tableView.reloadData()
        refreshListSheetSizing()
        // 点图钉进组时列表可能收着：先弹出底部弹窗，再把列表顶到可见区。
        presentListSheet()
        // 选中后把列表顶到可见区，不用用户再往下翻找。
        if tableView.numberOfSections > 0, tableView.numberOfRows(inSection: 0) > 0 {
            tableView.scrollToRow(at: IndexPath(row: 0, section: 0), at: .top, animated: BearyMotion.animated(true))
        }
    }

    /// 标题旁「所有地点」：清除选中、回到地点列表。点标记／点地点行
    /// 进入同一组日记（selectGroup），这是唯一的返回入口——此前
    /// selectedGroup = nil 只在切账号时出现，无用户可点的清除选中。
    @objc func didTapShowAllLocations() {
        // 同上：清除选中即用户新操作，旧返回记忆作废。
        clearMapReturnContext()
        selectedGroup = nil
        tableView.reloadData()
        refreshListSheetSizing()
        if tableView.numberOfSections > 0, tableView.numberOfRows(inSection: 0) > 0 {
            tableView.scrollToRow(at: IndexPath(row: 0, section: 0), at: .top, animated: BearyMotion.animated(true))
        }
    }
}
