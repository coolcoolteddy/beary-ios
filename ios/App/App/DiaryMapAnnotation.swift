import UIKit
import MapKit
import CoreLocation

// O-2 拆分：地图大头针（groupId 认组）（自 BearyDiaryMapViewController.swift 纯搬移，零行为变化）

/// 地图逐级聚合层级（2026-12-13 Li 定预览）：按缩放档逐级细化——
/// 国家 → 州/省 → 城市 → 区 → 具体地点，全球通用行政层级字段。
/// 全部日记同属一国时国家档折叠为州/省档（全国档直接标浙江省，
/// 不标中国）；多国时最大档才标国家，放大一档标州/省。
enum DiaryMapClusterLevel: Int {
    case country
    case region
    case city
    case district
    case place

    /// 纬度跨度分档（预览四格量测：全国档跨度约 30 标省、省档约 5
    /// 标市、市档约 0.4 标区、街区档标具体地点）。
    static func level(forLatitudeDelta delta: Double) -> DiaryMapClusterLevel {
        switch delta {
        case ..<0.12: return .place
        case ..<0.8: return .district
        case ..<8: return .city
        case ..<45: return .region
        default: return .country
        }
    }

    /// 点聚合放大到的目标跨度：落进下一档中段，不贴档界来回跳。
    var zoomInLatitudeDelta: Double {
        switch self {
        case .country: return 20
        case .region: return 4
        case .city: return 0.4
        case .district: return 0.05
        case .place: return 0.05
        }
    }
}

/// 地图大头针（P1-6）：同名不同区的两组展示名（key）可以相同，
/// 大头针不能再凭 title 认组；groupId 存组 ID，查组一律按它。
/// 逐级聚合后一针可代表多组：clusterId 认聚合、memberGroupIds
/// 存成员组、totalCount 为区域实际总篇数（针上数字）；具体地点
/// 档成员恒一组，groupId 即该组。
final class DiaryMapAnnotation: MKPointAnnotation {
    var groupId: String = ""
    var clusterId: String = ""
    var level: DiaryMapClusterLevel = .place
    var memberGroupIds: [String] = []
    var totalCount: Int = 0
}
