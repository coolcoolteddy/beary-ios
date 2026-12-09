import UIKit
import MapKit
import CoreLocation

// O-2 拆分：地图大头针（groupId 认组）（自 BearyDiaryMapViewController.swift 纯搬移，零行为变化）

/// 地图大头针（P1-6）：同名不同区的两组展示名（key）可以相同，
/// 大头针不能再凭 title 认组；groupId 存组 ID，查组一律按它。
final class DiaryMapAnnotation: MKPointAnnotation {
    var groupId: String = ""
}
