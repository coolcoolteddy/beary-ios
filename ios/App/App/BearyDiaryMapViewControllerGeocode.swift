import UIKit
import MapKit
import CoreLocation

// O-2 拆分：现场地理编码（自 BearyDiaryMapViewController.swift 纯搬移，零行为变化）

extension BearyDiaryMapViewController {

    /// 串行编码未缓存的组：每组编出即补一个标记、编不出即进未定位列表，
    /// 不等整批编完；代次不对（重算/切账号/退出）时整条旧链直接停掉。
    func geocodePendingGroups(pending: [BearyLocationMapGroup], index: Int, located: [(group: BearyLocationMapGroup, coordinate: CLLocationCoordinate2D)], unlocated: [BearyLocationMapGroup], generation: Int) {
        guard mapSource.isCurrent, generation == geocodeGeneration else { return }
        guard index < pending.count else {
            applyGeocodedGroups(located: located, unlocated: unlocated)
            return
        }
        let group = pending[index]
        // 2026-11-14 切语言定位修：先把本组期望区级编成当语言行政名集合，
        // 再跑候选链——回包字段（当语言）与存量区级（旧语言）直接比对不上，
        // 须以当语言的同区行政名作补充期望集，否则切语言后全部候选都被拒。
        // 无期望区级（组内无区级记录）时不解析，沿旧口径不校验。
        guard let expected = expectedDistrict(for: group) else {
            geocodeGroupCandidates(
                group: group, pending: pending, pendingIndex: index,
                candidates: geocodeCandidates(for: group), candidateIndex: 0,
                located: located, unlocated: unlocated, districtLocaleNames: [], generation: generation)
            return
        }
        if let cached = districtLocaleNamesCache[expected] {
            geocodeGroupCandidates(
                group: group, pending: pending, pendingIndex: index,
                candidates: geocodeCandidates(for: group), candidateIndex: 0,
                located: located, unlocated: unlocated, districtLocaleNames: cached, generation: generation)
            return
        }
        resolveDistrictLocaleNames(district: expected, generation: generation) { [weak self] names in
            guard let self = self, generation == self.geocodeGeneration, self.mapSource.isCurrent else { return }
            self.geocodeGroupCandidates(
                group: group, pending: pending, pendingIndex: index,
                candidates: self.geocodeCandidates(for: group), candidateIndex: 0,
                located: located, unlocated: unlocated, districtLocaleNames: names, generation: generation)
        }
    }

    /// 把存量区级文本编成当语言行政名集合（2026-11-14 切语言定位修）：
    /// 只编一次区级本身、取首个回包的行政字段（名／子区／区县／市），不含省级
    /// ——省级太宽（同省异市的回包也会含同一省名），会放过同名异地的误落钉；
    /// 区级本身的当语言名已足以让同区候选通过校验。编不到／无回包时给空集，
    /// 校验退回只比存量文本（= 修前行为），不因此丢组。本页内存缓存，同区
    /// 与地点组串行，失效时一并取消。
    func resolveDistrictLocaleNames(district: String, generation: Int, completion: @escaping (Set<String>) -> Void) {
        if let cached = districtLocaleNamesCache[district] {
            completion(cached)
            return
        }
        let geocoder = CLGeocoder()
        activeGeocoder = geocoder
        // 2026-12-13 地图只显一钉修：编码请求无超时时一条链可无限
        // 挂起，后面整组都不上图、行内也无注记。8 秒未回即取消，
        // 按编不到处理继续走链（校验退回存量文本，不丢组）。
        var settled = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self = self, !settled, generation == self.geocodeGeneration, self.mapSource.isCurrent else { return }
            settled = true
            geocoder.cancelGeocode()
            self.districtLocaleNamesCache[district] = []
            completion([])
        }
        mapSource.submitIfCurrent {
            geocoder.geocodeAddressString(district) { [weak self] placemarks, _ in
                DispatchQueue.main.async {
                    guard let self = self, !settled, generation == self.geocodeGeneration, self.mapSource.isCurrent else { return }
                    settled = true
                    var names = Set<String>()
                    if let placemark = placemarks?.first {
                        for field in [placemark.name, placemark.subLocality, placemark.subAdministrativeArea, placemark.locality] {
                            if let value = field?.trimmed, !value.isEmpty {
                                names.insert(value)
                            }
                        }
                    }
                    self.districtLocaleNamesCache[district] = names
                    completion(names)
                }
            }
        }
    }

    /// 地理编码缓存键：组 ID 本身。作者组 ID 已含区级
    /// （名 + 区；只有地点名的组 ID 只有名），同名换区是不同 ID，
    /// 各自编各自的坐标、旧坐标不再被复用；他人组 ID 本身就是区级。
    func geocodeCacheKey(for group: BearyLocationMapGroup) -> String {
        return group.id
    }

    /// 组内存量坐标（2026-11-14 存经纬度）：组内首篇带有效经纬度的即取用；
    /// 同名同区的多篇坐标可能略有出入，文本级聚合点取首篇即可。无坐标返回 nil，
    /// 调用方走文本编码链。
    func storedCoordinate(for group: BearyLocationMapGroup) -> CLLocationCoordinate2D? {
        for entry in group.entries {
            let location = DiaryLocation(entry: entry)
            guard location.hasCoordinates, let lat = location.latitude, let lng = location.longitude else { continue }
            return CLLocationCoordinate2D(latitude: lat, longitude: lng)
        }
        return nil
    }

    /// 编码查询词（只活本页内存）：作者组 = 区级+名 → 裸名 → 区级。
    /// 分组已按区级拆开（见 BearyLocationMap.groups），组内区级至多一个，
    /// districts.first 即本组唯一区级——同名换区后每组用自己的区拼查询词，
    /// 不再只有首个区级能拼、其余区被丢掉。
    func geocodeCandidates(for group: BearyLocationMapGroup) -> [String] {
        var seen = Set<String>()
        var districts: [String] = []
        for entry in group.entries {
            let d = (entry.locationDistrict ?? "").trimmed
            if !d.isEmpty, seen.insert(d).inserted { districts.append(d) }
        }
        guard let district = districts.first, district != group.key else { return [group.key] }
        if group.key.hasPrefix(district) { return [group.key, district] }
        return ["\(district)\(group.key)", group.key, district]
    }

    /// 校验用期望区级（审计四轮第 4 项）：作者组 = 组内唯一的区级
    /// （与 geocodeCandidates 同口径）。
    /// 组内完全没有区级记录时返回 nil，调用方沿旧口径不校验。
    func expectedDistrict(for group: BearyLocationMapGroup) -> String? {
        var seen = Set<String>()
        for entry in group.entries {
            let d = (entry.locationDistrict ?? "").trimmed
            if !d.isEmpty, seen.insert(d).inserted { return d }
        }
        return nil
    }

    /// 回包 placemark 的行政区划是否与日记记录的区级一致（审计四轮第 4 项）：
    /// 去空白后精确比对回包的行政字段（名／区／市／省）中任一是否等于期望区级。
    /// 期望区级为空时不校验（组内无区级记录）；回包没有任何行政字段等于期望区级
    /// 时算不一致——不凭无校验的回包落钉。精确比对而不用包含匹配，避免“东区”
    /// 误中“浦东新区”这类子串撞名；写入时区级本就取自同一派生口径
    /// （BearyLocationDisplay.district(from:)），同区回包的字段应当能对上。
    /// additionalNames（2026-11-14 切语言定位修）：期望区级按当前语言编出的
    /// 当语言行政名集合——存量区级是旧语言写的，回包字段是当前语言的，两边
    /// 直接比对不上；当语言的同区行政名也算一致。仍是精确相等，不放宽。
    func placemarkMatchesDistrict(_ placemark: CLPlacemark, expectedDistrict: String?, additionalNames: Set<String> = []) -> Bool {
        guard let expected = expectedDistrict?.trimmed, !expected.isEmpty else { return true }
        let fields = [placemark.name, placemark.subLocality, placemark.subAdministrativeArea, placemark.locality, placemark.administrativeArea]
        for field in fields {
            guard let value = field?.trimmed, !value.isEmpty else { continue }
            if value == expected || additionalNames.contains(value) { return true }
        }
        return false
    }

    /// 同一批回包里第一个区级一致且带坐标的候选（审计四轮第 4 项）：
    /// 按回包顺序逐个校验，不一致的跳过；全部不一致时返回 nil，调用方
    /// 改试下一级兜底，候选穷尽后不落钉、不凭空编坐标。
    func firstMatchingCoordinate(for group: BearyLocationMapGroup, in placemarks: [CLPlacemark]?, districtLocaleNames: Set<String> = []) -> CLLocationCoordinate2D? {
        guard let placemarks else { return nil }
        let expected = expectedDistrict(for: group)
        for placemark in placemarks {
            guard let coordinate = placemark.location?.coordinate else { continue }
            guard placemarkMatchesDistrict(placemark, expectedDistrict: expected, additionalNames: districtLocaleNames) else { continue }
            return coordinate
        }
        return nil
    }

    /// 暂时失败判定：只认网络类错误（CLGeocoder 的 .network，底层
    /// URLError 的断网／超时／连接丢失）。无匹配（geocodeFoundNoResult、
    /// 空结果无错误）不是暂时失败，继续试下一候选；被取消的请求
    /// 已由代次门控丢弃，不会走到这里。
    func isTransientGeocodeError(_ error: Error?) -> Bool {
        guard let error = error else { return false }
        if let clError = error as? CLError {
            return clError.code == .network
        }
        if let urlError = error as? URLError {
            return urlError.code == .notConnectedToInternet
                || urlError.code == .timedOut
                || urlError.code == .networkConnectionLost
        }
        return false
    }

    /// 逐级兜底编码：某一级编出区级一致的坐标即进 located，全部编不出
    /// 才进 unlocated。同一批回包按顺序逐个校验行政区划（审计四轮第 4 项），
    /// 不一致的跳过、不直接取 first；本级全不一致才试下一级兜底。
    /// 代次门控：重算/切账号/退出后代次已变，旧回调（含被取消请求的回调）
    /// 到达时直接丢弃，不写缓存、不补标记、不续跑下一组。
    /// 查询词口径不动（见 geocodeCandidates）：作者组 = 区级+名 → 裸名 → 区级；
    /// 他人组键本身就是区级，只编一格。
    /// districtLocaleNames（2026-11-14 切语言定位修）：调用方事先把期望区级
    /// 编成的当语言行政名集合，校验时与存量区级并列接受，见 placemarkMatchesDistrict。
    func geocodeGroupCandidates(
        group: BearyLocationMapGroup, pending: [BearyLocationMapGroup], pendingIndex: Int,
        candidates: [String], candidateIndex: Int,
        located: [(group: BearyLocationMapGroup, coordinate: CLLocationCoordinate2D)],
        unlocated: [BearyLocationMapGroup],
        districtLocaleNames: Set<String>,
        generation: Int
    ) {
        guard mapSource.isCurrent, generation == geocodeGeneration else { return }
        guard candidateIndex < candidates.count else {
            // 2026-12-13 地图只显一钉修：CLGeocoder 对店名／小区名
            // 这类 POI 文本常编不出或区级校验全拒，组就静默不上图。
            // 候选穷尽后改走 MKLocalSearch（POI 搜索）兜底一轮，
            // 区级校验同口径；仍编不出才进未定位注记。
            localSearchFallback(
                group: group, pending: pending, pendingIndex: pendingIndex,
                candidates: candidates, located: located, unlocated: unlocated,
                districtLocaleNames: districtLocaleNames, generation: generation)
            return
        }
        let geocoder = CLGeocoder()
        activeGeocoder = geocoder
        var settled = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self = self, !settled, generation == self.geocodeGeneration, self.mapSource.isCurrent else { return }
            settled = true
            geocoder.cancelGeocode()
            if self.activeGeocoder === geocoder { self.activeGeocoder = nil }
            // 超时按暂时失败记（可点按重试），链继续走下一组，
            // 链尾照常整体调整视野，不再停在默认亚洲视野。
            self.pendingGeocodeGroupIds.remove(group.id)
            self.transientFailedGroups.append(group)
            self.tableView.reloadData()
            self.refreshListSheetSizing()
            self.geocodePendingGroups(pending: pending, index: pendingIndex + 1, located: located, unlocated: unlocated, generation: generation)
        }
        mapSource.submitIfCurrent {
            geocoder.geocodeAddressString(candidates[candidateIndex]) { [weak self] placemarks, error in
                DispatchQueue.main.async {
                    guard let self = self, !settled, generation == self.geocodeGeneration, self.mapSource.isCurrent else { return }
                    settled = true
                    if self.activeGeocoder === geocoder { self.activeGeocoder = nil }
                    if self.isTransientGeocodeError(error) {
                        // 暂时失败（网络问题）：不再试下一候选（同网络下同样失败），
                        // 也不进“未能在地图上定位”；单独成组、点按可重试。
                        // 只有全部候选都无匹配时，才在候选穷尽分支进未定位列表。
                        self.pendingGeocodeGroupIds.remove(group.id)
                        self.transientFailedGroups.append(group)
                        self.tableView.reloadData()
                        self.refreshListSheetSizing()
                        self.geocodePendingGroups(pending: pending, index: pendingIndex + 1, located: located, unlocated: unlocated, generation: generation)
                        return
                    }
                    if let coordinate = self.firstMatchingCoordinate(for: group, in: placemarks, districtLocaleNames: districtLocaleNames) {
                        self.pendingGeocodeGroupIds.remove(group.id)
                        self.geocodeCache[self.geocodeCacheKey(for: group)] = coordinate
                        var nextLocated = located
                        nextLocated.append((group, coordinate))
                        // 编出即逐批补标记，不等整批编完。
                        self.addLocatedAnnotations([(group, coordinate)])
                        self.unlocatedGroups = unlocated
                        self.tableView.reloadData()
                        self.refreshListSheetSizing()
                        self.geocodePendingGroups(pending: pending, index: pendingIndex + 1, located: nextLocated, unlocated: unlocated, generation: generation)
                    } else {
                        self.geocodeGroupCandidates(
                            group: group, pending: pending, pendingIndex: pendingIndex,
                            candidates: candidates, candidateIndex: candidateIndex + 1,
                            located: located, unlocated: unlocated, districtLocaleNames: districtLocaleNames, generation: generation)
                    }
                }
            }
        }
    }

    /// MKLocalSearch 兜底（2026-12-13 地图只显一钉修）：CLGeocoder
    /// 候选穷尽后，用首选查询词（区级＋名）搜 POI／地址；回包仍过
    /// 区级精确校验，不凭同名异地落钉。8 秒超时取消；编出即补标记
    /// 续链，编不出进未定位注记续链——任何一头都不静默消失。
    func localSearchFallback(
        group: BearyLocationMapGroup, pending: [BearyLocationMapGroup], pendingIndex: Int,
        candidates: [String],
        located: [(group: BearyLocationMapGroup, coordinate: CLLocationCoordinate2D)],
        unlocated: [BearyLocationMapGroup],
        districtLocaleNames: Set<String>,
        generation: Int
    ) {
        let finishUnlocated = { [weak self] in
            guard let self = self, generation == self.geocodeGeneration, self.mapSource.isCurrent else { return }
            var nextUnlocated = unlocated
            nextUnlocated.append(group)
            self.pendingGeocodeGroupIds.remove(group.id)
            self.unlocatedGroups = nextUnlocated
            self.tableView.reloadData()
            self.refreshListSheetSizing()
            self.geocodePendingGroups(pending: pending, index: pendingIndex + 1, located: located, unlocated: nextUnlocated, generation: generation)
        }
        guard mapSource.isCurrent, generation == geocodeGeneration else { return }
        guard let query = candidates.first, !query.isEmpty else {
            finishUnlocated()
            return
        }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        request.resultTypes = [.address, .pointOfInterest]
        let search = MKLocalSearch(request: request)
        cancelLocalSearch = { search.cancel() }
        var settled = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
            guard !settled else { return }
            settled = true
            search.cancel()
            finishUnlocated()
        }
        mapSource.submitIfCurrent {
            search.start { [weak self] response, _ in
                DispatchQueue.main.async {
                    guard let self = self, !settled, generation == self.geocodeGeneration, self.mapSource.isCurrent else { return }
                    settled = true
                    self.cancelLocalSearch = nil
                    let placemarks = response?.mapItems.map { $0.placemark }
                    guard let coordinate = self.firstMatchingCoordinate(for: group, in: placemarks, districtLocaleNames: districtLocaleNames) else {
                        finishUnlocated()
                        return
                    }
                    self.pendingGeocodeGroupIds.remove(group.id)
                    self.geocodeCache[self.geocodeCacheKey(for: group)] = coordinate
                    var nextLocated = located
                    nextLocated.append((group, coordinate))
                    self.addLocatedAnnotations([(group, coordinate)])
                    self.unlocatedGroups = unlocated
                    self.tableView.reloadData()
                    self.refreshListSheetSizing()
                    self.geocodePendingGroups(pending: pending, index: pendingIndex + 1, located: nextLocated, unlocated: unlocated, generation: generation)
                }
            }
        }
    }
}
