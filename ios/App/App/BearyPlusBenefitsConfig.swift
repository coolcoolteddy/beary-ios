//
//  BearyPlusBenefitsConfig.swift
//  beary
//
//  Plus 权益清单（服务端可配置）：标题／说明／图标／顺序／显隐由 admin 改，
//  App 读 GET /api/account/plus-benefits；有缓存先画缓存、后台再刷新；
//  没网／没拿到配置时用内置默认（15 项全量）兜底。价格与 Plus 门判断不在此。
//  （2026-11-30：Plus 页权益清单 admin 可配置）
//

import UIKit

/// 一条 Plus 权益。服务端只给文案与顺序，价格仍走 StoreKit。
struct PlusBenefit: Codable, Equatable {
    let id: String
    let title: String
    let desc: String
    let icon: String
    let order: Int
    let visible: Bool
}

/// 展开页三组：分组只按 id 硬编码映射（配置里不加 group 字段），
/// admin 新增的未知 id 默认进「回顾与保障」，不丢。
enum BearyPlusBenefitGroup: String, CaseIterable {
    case diary
    case cover
    case review

    var nameKey: String {
        switch self {
        case .diary: return "plus.benefits.group.diary"
        case .cover: return "plus.benefits.group.cover"
        case .review: return "plus.benefits.group.review"
        }
    }

    static func group(for id: String) -> BearyPlusBenefitGroup {
        // 按定版 15 项映射（2026-12-20 加自定义图标／中号、大号小组件；
        // 2026-12-22 Li 定恢复「优先内测」，服务端清单已恢复 15 项）：
        // 写日记 6／封面与外观 3／回顾与保障 6；
        // 旧 id（upload／grid／calendar）已不在清单里，不再占映射。
        switch id {
        case "video_size", "pin", "tags", "diary_books", "mcp", "transcribe":
            return .diary
        case "image", "privacy_shield", "app_icon":
            return .cover
        case "chart", "trash", "beta", "snapshot_retention", "support", "widget":
            return .review
        default:
            return .review
        }
    }
}

/// Plus 权益清单 store：内置 15 项默认；启动读缓存、后台拉服务端刷新。
final class BearyPlusBenefitsStore {
    static let shared = BearyPlusBenefitsStore()
    /// 服务端刷新落地后发；Plus 页重建权益区。
    static let didUpdateNotification = Notification.Name("BearyPlusBenefitsDidUpdate")

    // v3（2026-12-22 恢复「优先内测」）：换 key 让旧 14 项缓存失效，升级后
    // 立即显内置 15 项并重新拉服务端，不等 24h 节流过期。
    private let cacheKey = "beary_plus_benefits_cache_v3"
    private let cacheAtKey = "beary_plus_benefits_cache_at_v3"
    /// 权益清单刷新节流（专家审查 15）：24 小时内不重复拉服务端，
    /// 缓存／内置清单足够展示；过期才后台刷新，失败留旧值。
    private static let refreshTTL: TimeInterval = 24 * 3600
    // 端点走 BearyAPI 中央域名（R2-C P1-17），不另写一份硬编码
    // 域名；拉取走 BearyAPI 专用会话（共享 cookie 存储），与全 App
    // 网络口径一致。端点本身公开、游客可拉，见 refresh 注释。
    private let endpoint = BearyAPI.baseURL.appendingPathComponent("api/account/plus-benefits")

    /// 当前清单（已按 order 排好，含隐藏项）；初始化时先读缓存。
    private(set) var benefits: [PlusBenefit] = BearyPlusBenefitsStore.defaultBenefits

    /// Plus 页可见权益（按 order；paywall 取前 6 条做 3×2 网格）。
    var visibleBenefits: [PlusBenefit] {
        // 本层再按 order/id 排一次：不只靠 normalize 的上游约定，
        // paywall 取前 6 与展开分组顺序恒定。
        benefits.filter { $0.visible }
            .sorted { ($0.order, $0.id) < ($1.order, $1.id) }
    }

    /// 展开页按组分的可见权益；空组不渲染。
    var groupedBenefits: [(group: BearyPlusBenefitGroup, items: [PlusBenefit])] {
        let visible = visibleBenefits
        return BearyPlusBenefitGroup.allCases.compactMap { group in
            let items = visible.filter { BearyPlusBenefitGroup.group(for: $0.id) == group }
            return items.isEmpty ? nil : (group, items)
        }
    }

    private init() {
        if let cached = loadCache() {
            benefits = cached
        }
        refresh()
    }

    /// 后台拉一次服务端配置；成功且有变化时写缓存并发通知；失败静默留旧值。
    func refresh() {
        // 端点公开不用登录（服务端注释「Plus 页未登录也能看」，已实测
        // 无登录 GET 200）：游客同样拉，admin 改清单游客 Plus 页也跟；
        // 旧注释「端点要登录、游客必 401」与服务端不符，已纠正。
        if let at = UserDefaults.standard.object(forKey: cacheAtKey) as? Date,
           Date().timeIntervalSince(at) < Self.refreshTTL { return }
        Task {
            do {
                let (data, _) = try await BearyAPI.shared.session.data(from: endpoint)
                let decoded = try JSONDecoder().decode(PlusBenefitsResponse.self, from: data)
                guard decoded.ok != false else { return }
                let list = Self.normalize(decoded.benefits)
                guard !list.isEmpty else { return }
                await MainActor.run {
                    // 无变化也记刷新时刻，否则 TTL 永不过期判定、每次都拉。
                    self.saveCache(list)
                    guard list != self.benefits else { return }
                    self.benefits = list
                    BearyBroadcast.post(name: Self.didUpdateNotification, object: nil)
                }
            } catch {
                // 没网／解析失败：留旧值，不留白、不转圈。
            }
        }
    }

    /// 校验：丢空 id／空标题／空说明／空图标、去重、按 order 排。
    private static func normalize(_ list: [PlusBenefit]) -> [PlusBenefit] {
        var seen = Set<String>()
        var out: [PlusBenefit] = []
        for item in list {
            // N102：trimmed（含换行）判空并存归一值，换行-only 不进宫格。
            guard let id = item.id.nonBlank, seen.insert(id).inserted,
                  let title = item.title.nonBlank,
                  let desc = item.desc.nonBlank,
                  let icon = item.icon.nonBlank else { continue }
            // 上锁／暗格永久免费（2026-12-21 Li 定）：服务端清单误加 lock/vault 类 id 也滤掉。
            guard !BearyPlusGateLogic.isFreeForeverBenefitID(id) else { continue }
            out.append(PlusBenefit(id: id, title: title, desc: desc, icon: icon, order: item.order, visible: item.visible))
        }
        return out.sorted { $0.order < $1.order }
    }

    private func loadCache() -> [PlusBenefit]? {
        guard let data = UserDefaults.standard.data(forKey: cacheKey) else { return nil }
        guard let list = try? JSONDecoder().decode([PlusBenefit].self, from: data),
              !list.isEmpty else { return nil }
        return Self.normalize(list)
    }

    private func saveCache(_ list: [PlusBenefit]) {
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: cacheKey)
            UserDefaults.standard.set(Date(), forKey: cacheAtKey)
        }
    }
}

private struct PlusBenefitsResponse: Decodable {
    let ok: Bool?
    let benefits: [PlusBenefit]
}

extension BearyPlusBenefitsStore {
    /// 内置默认＝定版 15 项（2026-12-20 加自定义图标／中号、大号小组件，
    /// order 14/15 只进展开页；paywall 前 6 项 3×2 不变；order 8 的
    /// 「优先内测」2026-12-22 恢复，与服务端清单同序同文案）。
    /// 文案走 xcstrings；
    /// 服务端配置若仍是旧顺序／旧文案，须同步到这份定版后下发。
    static let defaultBenefits: [PlusBenefit] = [
        PlusBenefit(id: "video_size", title: NSLocalizedString("plus.benefit.video_size", comment: ""), desc: NSLocalizedString("plus.benefit.video_size_desc", comment: ""), icon: "icon_video", order: 1, visible: true),
        PlusBenefit(id: "image", title: NSLocalizedString("plus.benefit.image", comment: ""), desc: NSLocalizedString("plus.benefit.image_desc", comment: ""), icon: "icon_image", order: 2, visible: true),
        PlusBenefit(id: "privacy_shield", title: NSLocalizedString("plus.benefit.privacy_shield", comment: ""), desc: NSLocalizedString("plus.benefit.privacy_shield_desc", comment: ""), icon: "icon_eye_off", order: 3, visible: true),
        PlusBenefit(id: "pin", title: NSLocalizedString("plus.benefit.pin", comment: ""), desc: NSLocalizedString("plus.benefit.pin_desc", comment: ""), icon: "icon_pin", order: 4, visible: true),
        PlusBenefit(id: "chart", title: NSLocalizedString("plus.benefit.chart", comment: ""), desc: NSLocalizedString("plus.benefit.chart_desc", comment: ""), icon: "icon_chart", order: 5, visible: true),
        PlusBenefit(id: "tags", title: NSLocalizedString("plus.benefit.tags", comment: ""), desc: NSLocalizedString("plus.benefit.tags_desc", comment: ""), icon: "icon_tag", order: 6, visible: true),
        PlusBenefit(id: "trash", title: NSLocalizedString("plus.benefit.trash", comment: ""), desc: NSLocalizedString("plus.benefit.trash_desc", comment: ""), icon: "icon_trash", order: 7, visible: true),
        PlusBenefit(id: "beta", title: NSLocalizedString("plus.benefit.beta", comment: ""), desc: NSLocalizedString("plus.benefit.beta_desc", comment: ""), icon: "icon_bolt", order: 8, visible: true),
        PlusBenefit(id: "snapshot_retention", title: NSLocalizedString("plus.benefit.snapshot_retention", comment: ""), desc: NSLocalizedString("plus.benefit.snapshot_retention_desc", comment: ""), icon: "icon_history", order: 9, visible: true),
        PlusBenefit(id: "diary_books", title: NSLocalizedString("plus.benefit.diary_books", comment: ""), desc: NSLocalizedString("plus.benefit.diary_books_desc", comment: ""), icon: "icon_diary", order: 10, visible: true),
        PlusBenefit(id: "mcp", title: NSLocalizedString("plus.benefit.mcp", comment: ""), desc: NSLocalizedString("plus.benefit.mcp_desc", comment: ""), icon: "icon_key", order: 11, visible: true),
        PlusBenefit(id: "support", title: NSLocalizedString("plus.benefit.support", comment: ""), desc: NSLocalizedString("plus.benefit.support_desc", comment: ""), icon: "icon_heart", order: 12, visible: true),
        PlusBenefit(id: "transcribe", title: NSLocalizedString("plus.benefit.transcribe", comment: ""), desc: NSLocalizedString("plus.benefit.transcribe_desc", comment: ""), icon: "icon_mic", order: 13, visible: true),
        PlusBenefit(id: "app_icon", title: NSLocalizedString("plus.benefit.app_icon", comment: ""), desc: NSLocalizedString("plus.benefit.app_icon_desc", comment: ""), icon: "icon_mood", order: 14, visible: true),
        PlusBenefit(id: "widget", title: NSLocalizedString("plus.benefit.widget", comment: ""), desc: NSLocalizedString("plus.benefit.widget_desc", comment: ""), icon: "icon_widget", order: 15, visible: true),
    ]
}
