import UIKit
import MapKit
import CoreLocation

// O-2 拆分：大头针＋选中组（自 BearyDiaryMapViewController.swift 纯搬移，零行为变化）

extension BearyDiaryMapViewController {

    /// 补一批已定位组（缓存批或单组编出）：坐标记入聚合输入，
    /// 刷新当前缩放档的逐级聚合（国家→省/州→城市→区→具体地点）。
    /// 只补标记、不调视角：首次视野由 applyGeocodedGroups 在整批初始
    /// 解析完成时按全部已定位坐标整体调整一次（审计四轮第 3 项），
    /// 此后不再抢用户正在看的区域。
    func addLocatedAnnotations(_ items: [(group: BearyLocationMapGroup, coordinate: CLLocationCoordinate2D)]) {
        guard !items.isEmpty else { return }
        for item in items {
            locatedCoordinates[item.group.id] = item.coordinate
            resolveGroupHierarchy(for: item.group)
        }
        refreshClusterAnnotations()
    }

    /// 组行政层级：组内各篇存量字段逐项取首个非空合并（同组同区，
    /// 国家/省/市通常一致）；逆地理补齐的结果优先（groupHierarchies）。
    func hierarchy(for group: BearyLocationMapGroup) -> DiaryLocation {
        if let resolved = groupHierarchies[group.id] { return resolved }
        var merged = DiaryLocation(name: nil, district: nil)
        for entry in group.entries {
            let location = DiaryLocation(entry: entry)
            if merged.name == nil { merged.name = location.name }
            if merged.district == nil { merged.district = location.district }
            if merged.country == nil { merged.country = location.country }
            if merged.region == nil { merged.region = location.region }
            if merged.city == nil { merged.city = location.city }
            if merged.street == nil { merged.street = location.street }
        }
        return merged
    }

    /// 有坐标的组补齐层级＋当语言展示名：旧篇只有名+区时，靠坐标
    /// 逆地理编码补国家/省/市，否则全国档会与新篇拆成两个针
    /// （一个标浙江省、一个标鄞州区）。组内有存量坐标走
    /// resolvedNames（自带缓存）；只有文本编码坐标的组直接逆编
    /// 该坐标。成功记下并刷新聚合与列表；失败留存量字段回退。
    /// 标题只翻译、不脱敏——本页仅本人入口，组标题沿用现行精确名
    /// 口径（卡片／详情的位置行仍走显示口径脱敏）。
    func resolveGroupHierarchy(for group: BearyLocationMapGroup) {
        guard groupHierarchies[group.id] == nil,
              !hierarchyResolveAttempted.contains(group.id),
              let entry = group.entries.first(where: { DiaryLocation(entry: $0).hasCoordinates }) ?? group.entries.first else { return }
        guard mapSource.isCurrent else { return }
        let generation = geocodeGeneration
        hierarchyResolveAttempted.insert(group.id)
        let apply: ((name: String?, district: String?, country: String?, region: String?, city: String?, street: String?)?) -> Void = { [weak self] names in
            guard let self = self, generation == self.geocodeGeneration, self.mapSource.isCurrent,
                  let names = names,
                  self.groups.contains(where: { $0.id == group.id }) else { return }
            self.groupHierarchies[group.id] = DiaryLocation(
                name: names.name, district: names.district,
                country: names.country, region: names.region,
                city: names.city, street: names.street)
            let title = names.name ?? names.district ?? group.key
            if self.groupDisplayNames[group.id] != title {
                self.groupDisplayNames[group.id] = title
            }
            self.refreshClusterAnnotations()
            self.tableView.reloadData()
        }
        if DiaryLocation(entry: entry).hasCoordinates {
            BearyLocationDisplayNames.resolvedNames(for: entry, map: mapLookups, completion: apply)
        } else if let coordinate = locatedCoordinates[group.id] {
            // 文本编码坐标补层级也走坐标级收口（L15-01 横扫）：共用
            // 成功／负缓存与自动定位开关闸，不再直发无缓存的反解；
            // 开关关／负缓存命中时 apply(nil)，层级留存量字段回退。
            BearyLocationDisplayNames.resolvedNames(
                latitude: coordinate.latitude, longitude: coordinate.longitude,
                map: mapLookups, completion: apply)
        }
    }

    /// 当前缩放档的逐级聚合：已定位组按层级路径前缀分桶，针上
    /// 数字＝区域实际总篇数，标题＝该层地名（浙江省／宁波市／
    /// 鄞州区／具体地点），针位取离加权质心最近的真实组坐标
    /// （质心本身可能落海/落邻省）。全部同国时国家档折叠为省档。
    /// 标记按聚合 ID 增量 diff：留下的就地更新、消失的摘掉、
    /// 新出现的上图，同档拖动不调用本函数（见 regionDidChange）。
    func refreshClusterAnnotations() {
        guard mapSource.isCurrent else { return }
        let rawLevel = DiaryMapClusterLevel.level(forLatitudeDelta: mapView.region.span.latitudeDelta)
        lastClusterRawLevel = rawLevel
        let located = groups.compactMap { group -> (group: BearyLocationMapGroup, coordinate: CLLocationCoordinate2D)? in
            guard let coordinate = locatedCoordinates[group.id] else { return nil }
            return (group, coordinate)
        }
        // 层级字段（缺字段向细回退：旧篇补不齐时以已有最细地域名
        // 承接该档，不丢针、不猜上级）。
        func fields(for group: BearyLocationMapGroup) -> [String] {
            let h = hierarchy(for: group)
            let district = h.district ?? group.key
            let city = h.city ?? district
            let region = h.region ?? city
            let country = h.country ?? region
            return [country, region, city, district]
        }
        var level = rawLevel
        if level == .country, Set(located.map { fields(for: $0.group)[0] }).count <= 1 {
            level = .region
        }
        struct Bucket {
            var title: String
            var members: [(group: BearyLocationMapGroup, coordinate: CLLocationCoordinate2D)] = []
        }
        var buckets: [String: Bucket] = [:]
        for item in located {
            let path: [String]
            let title: String
            if level == .place {
                path = [item.group.id]
                title = groupDisplayNames[item.group.id] ?? item.group.key
            } else {
                let all = fields(for: item.group)
                path = Array(all.prefix(level.rawValue + 1))
                title = all[level.rawValue]
            }
            let clusterId = "\(level.rawValue)|" + path.joined(separator: "\u{1F}")
            if buckets[clusterId] == nil { buckets[clusterId] = Bucket(title: title) }
            buckets[clusterId]?.members.append(item)
        }
        removeClusterAnnotations(notIn: Set(buckets.keys))
        var newAnnotations: [DiaryMapAnnotation] = []
        for (clusterId, bucket) in buckets {
            let totalCount = bucket.members.reduce(0) { $0 + $1.group.count }
            let coordinate = clusterCoordinate(for: bucket.members)
            let annotation: DiaryMapAnnotation
            if let existing = clusterAnnotations[clusterId] {
                annotation = existing
            } else {
                annotation = DiaryMapAnnotation()
                annotation.clusterId = clusterId
                clusterAnnotations[clusterId] = annotation
                newAnnotations.append(annotation)
            }
            annotation.level = level
            annotation.memberGroupIds = bucket.members.map { $0.group.id }
            annotation.groupId = bucket.members.count == 1 ? bucket.members[0].group.id : ""
            annotation.totalCount = totalCount
            annotation.coordinate = coordinate
            annotation.title = bucket.title
            annotation.subtitle = NSString.localizedStringWithFormat(NSLocalizedString("books.count", comment: "") as NSString, totalCount) as String
            refreshGlyph(for: annotation, count: totalCount)
        }
        if !newAnnotations.isEmpty {
            // 新针登记待淡入（didAddAnnotationViews 消费）；就地更新的
            // 旧针不在此列，篇数/标题变化不重播入场。
            for annotation in newAnnotations {
                pendingAnnotationFadeIds.insert(annotation.clusterId)
            }
            mapView.addAnnotations(newAnnotations)
        }
    }

    /// 聚合针位：按篇数加权质心最近的真实组坐标（针落在真地点上，
    /// 不落海、不落邻省）。
    func clusterCoordinate(for members: [(group: BearyLocationMapGroup, coordinate: CLLocationCoordinate2D)]) -> CLLocationCoordinate2D {
        guard members.count > 1 else { return members[0].coordinate }
        let total = Double(members.reduce(0) { $0 + $1.group.count })
        let centroid = CLLocationCoordinate2D(
            latitude: members.reduce(0) { $0 + $1.coordinate.latitude * Double($1.group.count) } / total,
            longitude: members.reduce(0) { $0 + $1.coordinate.longitude * Double($1.group.count) } / total)
        return members.min { a, b in
            let da = pow(a.coordinate.latitude - centroid.latitude, 2) + pow(a.coordinate.longitude - centroid.longitude, 2)
            let db = pow(b.coordinate.latitude - centroid.latitude, 2) + pow(b.coordinate.longitude - centroid.longitude, 2)
            return da < db
        }?.coordinate ?? centroid
    }

    /// 摘掉不在 wantedIds 里的聚合标记（增量 diff 的删的一半）。
    func removeClusterAnnotations(notIn wantedIds: Set<String>) {
        let staleIds = clusterAnnotations.keys.filter { !wantedIds.contains($0) }
        for id in staleIds {
            pendingAnnotationFadeIds.remove(id)
            if let annotation = clusterAnnotations.removeValue(forKey: id) {
                mapView.removeAnnotation(annotation)
            }
        }
    }

    /// 选中组内日记行的当语言位置行（2026-11-14 存经纬度）：有坐标的篇按当前语言重取，
    /// 成功记下并只刷该行；失败／无坐标时留原存文本行。只活本页内存。
    func resolveSelectedEntryDisplayLine(for entry: Entry) {
        guard let entryId = entry.id, selectedEntryDisplayLines[entryId] == nil else { return }
        // 审计 #30：记下解析时的坐标；回调写入前核对当前坐标一致，
        // 编辑后发出的新解析未回包前，旧解析回包直接丢弃、不写缓存。
        guard mapSource.isCurrent, entry.isMapEligible else { return }
        let generation = geocodeGeneration
        let requestedLatitude = entry.locationLatitude
        let requestedLongitude = entry.locationLongitude
        BearyLocationDisplayNames.displayLine(for: entry, map: mapLookups) { [weak self] resolved in
            guard let self = self, generation == self.geocodeGeneration, self.mapSource.isCurrent,
                  let resolved = resolved,
                  let selected = self.selectedGroup,
                  let current = selected.entries.first(where: { $0.id == entryId }),
                  current.locationLatitude == requestedLatitude,
                  current.locationLongitude == requestedLongitude,
                  self.selectedEntryDisplayLines[entryId] != resolved else { return }
            self.selectedEntryDisplayLines[entryId] = resolved
            guard let mainSection = self.diaryMapSections.firstIndex(of: .main),
                  let row = selected.entries.firstIndex(where: { $0.id == entryId }) else { return }
            self.tableView.reloadRows(at: [IndexPath(row: row, section: mainSection)], with: BearyMotion.animated(true) ? .fade : .none)
        }
    }

    /// Reuse the same display update on initial presentation and in-place refresh.
    /// The compact glyph may cap, but VoiceOver always gets the current place/count.
    func configurePinDisplay(_ marker: MKMarkerAnnotationView, annotation: MKPointAnnotation, count: Int) {
        guard count > 0 else {
            marker.glyphText = nil
            marker.accessibilityLabel = nil
            return
        }
        marker.glyphText = DiaryMapPinGlyph.text(count: count)
        marker.accessibilityLabel = DiaryMapPinGlyph.accessibilityText(
            placeName: annotation.title ?? "", count: count,
            format: NSLocalizedString("map.pin_a11y_format", comment: ""))
    }

    /// Existing marker views do not run viewFor again when their count/title changes.
    func refreshGlyph(for annotation: MKPointAnnotation, count: Int) {
        if let marker = mapView.view(for: annotation) as? MKMarkerAnnotationView {
            configurePinDisplay(marker, annotation: annotation, count: count)
        }
    }

    /// 终态对齐：坐标只留最终 located 里的组，聚合增量刷新；
    /// 整批解析完成时用户正在看的选中点与气泡保持不动。
    /// 审计四轮第 3 项：首次视野等整批初始解析完成后再整体调整一次——
    /// 按全部已定位坐标围视野，而不是只看第一批编出的地点（此前首批
    /// 通常只有一个地点，视野只围着它）；逐级聚合后不能对聚合针
    /// showAnnotations（只剩一针时会直接 zoom 到街区档），改按成员
    /// 坐标跨度定视野。首次整体调整后不再动视角，保留「之后批次
    /// 不再抢用户正在看的区域」的原意。
    /// located 为空（整批都编不出）时不围图钉、改居中用户当前城市
    /// （见 centerOnUserLocationIfNeeded），不立旗标，下次有定位结果
    /// 的新一轮再调。
    func applyGeocodedGroups(located: [(group: BearyLocationMapGroup, coordinate: CLLocationCoordinate2D)], unlocated: [BearyLocationMapGroup]) {
        unlocatedGroups = unlocated
        let locatedIds = Set(located.map { $0.group.id })
        locatedCoordinates = locatedCoordinates.filter { locatedIds.contains($0.key) }
        addLocatedAnnotations(located)
        refreshClusterAnnotations()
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
                // 动效预览⑤：首次视野平滑飞过去（screen 档语义；MapKit
                // 自带动画时长不可控，不另造时长 token），减动效瞬移。
                // 飞行中用户拖图即打断（MapKit 取消动画），之后批次
                // 本就不抢区域。紧接着的 refreshClusterAnnotations 按
                // 飞行前跨度算档，落定后 regionDidChange 跨档再刷一次，
                // 新档针在落定后淡入，不在飞行途中闪换。
                mapView.setRegion(fitRegion(for: located.map { $0.coordinate }), animated: BearyMotion.animated(true))
                refreshClusterAnnotations()
            }
        } else if !didInitialGeocode, located.isEmpty, !userMovedMap {
            centerOnUserLocationIfNeeded(referenceRegion: regionBeforeFirstGeocode)
        }
        // 链尾消费快照（位于空也消费：下次有定位结果的新一轮重新取）。
        regionBeforeFirstGeocode = nil
        tableView.reloadData()
        refreshListSheetSizing()
    }

    /// 首次视野：围住全部已定位坐标，跨度留边；单点给区档跨度
    /// （标区名、放大一档看具体地点），不直接落街区档。
    func fitRegion(for coordinates: [CLLocationCoordinate2D]) -> MKCoordinateRegion {
        guard let first = coordinates.first else { return mapView.region }
        var minLat = first.latitude, maxLat = first.latitude
        var minLng = first.longitude, maxLng = first.longitude
        for coordinate in coordinates {
            minLat = min(minLat, coordinate.latitude)
            maxLat = max(maxLat, coordinate.latitude)
            minLng = min(minLng, coordinate.longitude)
            maxLng = max(maxLng, coordinate.longitude)
        }
        let center = CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2, longitude: (minLng + maxLng) / 2)
        let span = MKCoordinateSpan(
            latitudeDelta: min(max((maxLat - minLat) * 1.6, 0.5), 60),
            longitudeDelta: min(max((maxLng - minLng) * 1.6, 0.5), 90))
        return MKCoordinateRegion(center: center, span: span)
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
        guard mapSource.isCurrent else { return }
        let generation = geocodeGeneration
        BearyOneShotLocation.request { [weak self] result in
            guard let self = self, generation == self.geocodeGeneration, self.mapSource.isCurrent,
                  self.view.window != nil else { return }
            guard case let .coordinate(latitude, longitude, _) = result else { return }
            guard self.locatedCoordinates.isEmpty, !self.didInitialGeocode else { return }
            guard self.regionsEqual(regionAtRequest, self.mapView.region) else { return }
            let region = MKCoordinateRegion(
                center: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
                latitudinalMeters: 5000, longitudinalMeters: 5000)
            // 无图钉居中当前城市同走区域飞行（screen 档语义，MapKit
            // 自带时长）；授权/未动过地图/只做一次的守卫一字不动，
            // 减动效瞬移。
            self.mapView.setRegion(region, animated: BearyMotion.animated(true))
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
        guard mapSource.isCurrent else { return }
        // 跳动审计第三批 #6：用户选了新组，旧的详情返回记忆作废——
        // 不清的话下一次重算会把选中组与列表位置拉回旧状态。
        clearMapReturnContext()
        selectedGroup = group
        selectedEntryDisplayLines.removeAll()
        tableView.reloadData()
        refreshListSheetSizing()
        flyToGroupIfNeeded(group)
        // 点图钉进组时列表可能收着：先弹出底部弹窗，再把列表顶到可见区。
        presentListSheet()
        // 选中后把列表顶到可见区，不用用户再往下翻找。
        if tableView.numberOfSections > 0, tableView.numberOfRows(inSection: 0) > 0 {
            tableView.scrollToRow(at: IndexPath(row: 0, section: 0), at: .top, animated: BearyMotion.animated(true))
        }
        // 新组日记行淡入（sheet 刚弹出时列表未进窗口，行随 sheet
        // 入场一起到，不另播；sheet 已开着时可见行淡入）。
        fadeMainSectionCellsOnce()
    }

    /// 动效预览⑤ 切组区域飞行（screen 档语义，MapKit 自带动画
    /// 时长不可控，减动效瞬移）：组有坐标、且当前视野还没把该地点
    /// 看清时才飞——跨度大于区档（0.5，与 fitRegion 单点跨度同口径）
    /// 时收进区档，已在区档以内只平移居中、保留用户缩放；地点已在
    /// 当前视野内且跨度够细（如点具体地点针进组）不动视角，针不被
    /// 居中到 sheet 底下。无坐标（未定位/定位中）不飞，列表照常进。
    /// 这是用户点选触发的飞行，与数据刷新不抢区域是两回事：刷新
    /// 路径不调本函数。
    func flyToGroupIfNeeded(_ group: BearyLocationMapGroup) {
        guard let coordinate = locatedCoordinates[group.id] else { return }
        let region = mapView.region
        let insideRegion = abs(coordinate.latitude - region.center.latitude) <= region.span.latitudeDelta / 2
            && abs(coordinate.longitude - region.center.longitude) <= region.span.longitudeDelta / 2
        guard region.span.latitudeDelta > 0.5 || !insideRegion else { return }
        let span = MKCoordinateSpan(
            latitudeDelta: min(region.span.latitudeDelta, 0.5),
            longitudeDelta: min(region.span.longitudeDelta, 0.5))
        mapView.setRegion(MKCoordinateRegion(center: coordinate, span: span), animated: BearyMotion.animated(true))
    }

    /// 回「所有地点」时区域飞回围住全部已定位组（screen 档语义，
    /// MapKit 自带时长，减动效瞬移）；无已定位组不飞。用户点按
    /// 触发，飞行可被拖图打断；数据刷新不调本函数、不抢区域。
    func flyToAllLocatedGroups() {
        let coordinates = groups.compactMap { locatedCoordinates[$0.id] }
        guard !coordinates.isEmpty else { return }
        mapView.setRegion(fitRegion(for: coordinates), animated: BearyMotion.animated(true))
    }

    /// 标题旁「所有地点」：清除选中、回到地点列表。点标记／点地点行
    /// 进入同一组日记（selectGroup），这是唯一的返回入口——此前
    /// selectedGroup = nil 只在切账号时出现，无用户可点的清除选中。
    @objc func didTapShowAllLocations() {
        showAllLocations(flyToFit: true)
    }

    /// 清除选中回地点列表。flyToFit 只给标题旁「所有地点」点按：
    /// 簇针成员重合时借道本函数弹列表（zoomIntoCluster），那不是
    /// 用户要回全图，区域不动、不把人从簇针处甩回全图。
    func showAllLocations(flyToFit: Bool) {
        // 同上：清除选中即用户新操作，旧返回记忆作废。
        clearMapReturnContext()
        selectedGroup = nil
        tableView.reloadData()
        refreshListSheetSizing()
        if flyToFit {
            flyToAllLocatedGroups()
        }
        if tableView.numberOfSections > 0, tableView.numberOfRows(inSection: 0) > 0 {
            tableView.scrollToRow(at: IndexPath(row: 0, section: 0), at: .top, animated: BearyMotion.animated(true))
        }
        fadeMainSectionCellsOnce()
    }
}
