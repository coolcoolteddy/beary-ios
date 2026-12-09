import UIKit
import MapKit
import CoreLocation

// O-2 拆分：MKMapViewDelegate（自 BearyDiaryMapViewController.swift 纯搬移，零行为变化）

extension BearyDiaryMapViewController {

    // MARK: - MKMapViewDelegate

    func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
        guard annotation is MKPointAnnotation else { return nil }
        let reuseId = "DiaryMapPin"
        let marker: MKMarkerAnnotationView
        if let reused = mapView.dequeueReusableAnnotationView(withIdentifier: reuseId) as? MKMarkerAnnotationView {
            marker = reused
        } else {
            marker = MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: reuseId)
        }
        marker.annotation = annotation
        marker.canShowCallout = true
        marker.markerTintColor = BearyColors.orange
        // 22a：大头针字形（篇数）由 MapKit 绘制、默认白色，落在橙色针体上；
        // 字形色是 App 可控属性，随橙底前景口径改 onBrand 恒墨色。
        marker.glyphTintColor = BearyColors.onBrand
        if let group = group(for: annotation) {
            marker.glyphText = "\(group.count)"
            // 展示审计 G12-L11：篇数只画在针体字形里，读屏只读地点名——label 拼入篇数。
            let placeName = (annotation.title ?? nil) ?? group.key
            marker.accessibilityLabel = String(format: NSLocalizedString("map.pin_a11y_format", comment: ""), placeName, group.count)
        } else {
            marker.glyphText = nil
            marker.accessibilityLabel = nil
        }
        return marker
    }

    func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
        guard let annotation = view.annotation else { return }
        guard let group = group(for: annotation) else { return }
        selectGroup(group)
    }
}
