import UIKit
import MapKit
import CoreLocation

// O-2 拆分：MKMapViewDelegate（自 BearyDiaryMapViewController.swift 纯搬移，零行为变化）

extension BearyDiaryMapViewController {

    // MARK: - MKMapViewDelegate

    private func ownsAnnotation(_ annotation: MKAnnotation) -> Bool {
        guard mapSource.isCurrent else { return false }
        if let cluster = annotation as? MKClusterAnnotation {
            return !cluster.memberAnnotations.isEmpty && cluster.memberAnnotations.allSatisfy(ownsAnnotation)
        }
        guard let pin = annotation as? DiaryMapAnnotation else { return false }
        return clusterAnnotations[pin.clusterId] === pin
    }

    func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
        guard ownsAnnotation(annotation) else { return nil }
        // 聚合针（2026-12-13 数字恒为 1 修）：大范围下同城各组大头针互相遮盖，
        // 只看见最上面一根的组内篇数（常为 1）。开系统 clustering，簇针数字
        // = 簇内各组篇数之和（区域总篇数），不是簇内针数；放大逐级散开，
        // 与省→市→区→具体点的逐级聚合口径衔接。
        if let cluster = annotation as? MKClusterAnnotation {
            let reuseId = "DiaryMapCluster"
            let marker: MKMarkerAnnotationView
            if let reused = mapView.dequeueReusableAnnotationView(withIdentifier: reuseId) as? MKMarkerAnnotationView {
                marker = reused
            } else {
                marker = MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: reuseId)
            }
            marker.annotation = annotation
            // 复用池复位：上一根针的淡入残值（alpha/transform）不带
            // 进簇针；簇针本身不播淡入，不与系统聚合动画打架。
            marker.alpha = 1
            marker.transform = .identity
            marker.canShowCallout = false
            marker.markerTintColor = BearyColors.orange
            marker.glyphTintColor = BearyColors.onBrand
            let total = cluster.memberAnnotations.reduce(0) { sum, member in
                sum + DiaryMapPinGlyph.representedCount(aggregateCount: (member as? DiaryMapAnnotation)?.totalCount) {
                    group(for: member)?.count
                }
            }
            marker.glyphText = DiaryMapPinGlyph.text(count: total)
            marker.accessibilityLabel = NSString.localizedStringWithFormat(NSLocalizedString("books.count", comment: "") as NSString, total) as String
            return marker
        }
        guard annotation is MKPointAnnotation else { return nil }
        let reuseId = "DiaryMapPin"
        let marker: MKMarkerAnnotationView
        if let reused = mapView.dequeueReusableAnnotationView(withIdentifier: reuseId) as? MKMarkerAnnotationView {
            marker = reused
        } else {
            marker = MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: reuseId)
        }
        marker.annotation = annotation
        // 复用池复位：上一根针淡入未跑完就被复用时，alpha/transform
        // 先落终值；本针是不是新针、要不要淡入由 didAdd 凭
        // pendingAnnotationFadeIds 决定，不在 viewFor 里播（此时
        // 视图还没进地图层级）。
        marker.alpha = 1
        marker.transform = .identity
        marker.clusteringIdentifier = "DiaryMapPin"
        marker.canShowCallout = true
        // 预览口径：层级名常显在针下（浙江省／宁波市／鄞州区／具体地点）。
        marker.titleVisibility = .visible
        marker.markerTintColor = BearyColors.orange
        // 22a：大头针字形（篇数）由 MapKit 绘制、默认白色，落在橙色针体上；
        // 字形色是 App 可控属性，随橙底前景口径改 onBrand 恒墨色。
        marker.glyphTintColor = BearyColors.onBrand
        // 逐级聚合：字形＝该区域实际总篇数（超 99 显 99+），标题＝
        // 该层地名（浙江省／宁波市／鄞州区／具体地点）。
        if let pin = annotation as? DiaryMapAnnotation {
            configurePinDisplay(marker, annotation: pin, count: pin.totalCount)
        } else {
            marker.glyphText = nil
            marker.accessibilityLabel = nil
        }
        return marker
    }

    func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
        guard let annotation = view.annotation, ownsAnnotation(annotation) else { return }
        if let cluster = annotation as? MKClusterAnnotation {
            mapView.deselectAnnotation(annotation, animated: false)
            zoomIntoCluster(cluster)
            return
        }
        // 逐级聚合：点区域聚合放大到下一档（以针为中心），
        // 点具体地点进该组日记列表（现行 selectGroup）。
        if let pin = annotation as? DiaryMapAnnotation, pin.level != .place {
            mapView.deselectAnnotation(annotation, animated: false)
            let delta = pin.level.zoomInLatitudeDelta
            let region = MKCoordinateRegion(
                center: pin.coordinate,
                span: MKCoordinateSpan(latitudeDelta: delta, longitudeDelta: delta))
            mapView.setRegion(region, animated: BearyMotion.animated(true))
            return
        }
        guard let group = group(for: annotation) else { return }
        selectGroup(group)
    }

    /// 点聚合针逐级放大：围住簇内成员再留边距，放大后系统自动拆簇。
    /// 成员坐标完全重合（同区中心编码）时放大也散不开，改弹地点列表让用户选组，
    /// 不让簇针点了没反应。
    func zoomIntoCluster(_ cluster: MKClusterAnnotation) {
        let coords = cluster.memberAnnotations.map { $0.coordinate }
        guard let first = coords.first else { return }
        var minLat = first.latitude, maxLat = first.latitude
        var minLng = first.longitude, maxLng = first.longitude
        for c in coords {
            minLat = min(minLat, c.latitude); maxLat = max(maxLat, c.latitude)
            minLng = min(minLng, c.longitude); maxLng = max(maxLng, c.longitude)
        }
        let latSpan = maxLat - minLat
        let lngSpan = maxLng - minLng
        if latSpan < 0.001 && lngSpan < 0.001 {
            // 借道回地点列表弹 sheet，不是回全图：区域不飞。
            showAllLocations(flyToFit: false)
            presentListSheet()
            return
        }
        let center = CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2, longitude: (minLng + maxLng) / 2)
        let span = MKCoordinateSpan(latitudeDelta: max(latSpan * 1.6, 0.01), longitudeDelta: max(lngSpan * 1.6, 0.01))
        mapView.setRegion(MKCoordinateRegion(center: center, span: span), animated: BearyMotion.animated(true))
    }

    /// 新针淡入落定（动效预览⑤）：只淡 refreshClusterAnnotations
    /// 登记过的新聚合针（首批成图、逐批编出、跨档换档的新针），
    /// alpha＋轻缩放 normal 档，只动 opacity/transform，可打断；
    /// 已在图的针与系统簇针不在登记表里，平移重现、聚合拆合都
    /// 不重播。减动效直接显（登记照样消费，不留给下次）。
    func mapView(_ mapView: MKMapView, didAdd views: [MKAnnotationView]) {
        for view in views {
            guard let pin = view.annotation as? DiaryMapAnnotation, ownsAnnotation(pin),
                  pendingAnnotationFadeIds.remove(pin.clusterId) != nil else { continue }
            guard BearyMotion.animated(true) else {
                view.alpha = 1
                view.transform = .identity
                continue
            }
            // 只淡入不缩放：绕中心缩放会让针尖漂移离坐标点；
            // 首次视野飞行是主角，针不再叠第二套缩放动画。
            view.alpha = 0
            view.transform = .identity
            UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction], animations: {
                view.alpha = 1
            })
        }
    }

    /// 缩放跨档才重建聚合（国家→省/州→城市→区→具体地点逐级细化）；
    /// 同档拖动不碰标记，防闪烁、保选中气泡。
    func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
        let rawLevel = DiaryMapClusterLevel.level(forLatitudeDelta: mapView.region.span.latitudeDelta)
        guard rawLevel != lastClusterRawLevel else { return }
        refreshClusterAnnotations()
    }
}
