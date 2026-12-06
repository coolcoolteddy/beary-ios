//
//  BearyPlusBenefitsConfig.swift
//  beary
//
//  Plus 权益清单（服务端可配置）：标题／说明／图标／顺序／显隐由 admin 改，
//  App 读 GET /api/account/plus-benefits；有缓存先画缓存、后台再刷新；
//  没网／没拿到配置时用内置默认（17 项全量）兜底。价格与 Plus 门判断不在此。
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
        switch id {
        case "upload", "edit", "pin", "privacy_shield", "grid", "tags":
            return .diary
        case "image", "calendar":
            return .cover
        default:
            return .review
        }
    }
}

/// Plus 权益清单 store：内置 17 项默认；启动读缓存、后台拉服务端刷新。
final class BearyPlusBenefitsStore {
    static let shared = BearyPlusBenefitsStore()
    /// 服务端刷新落地后发；Plus 页重建权益区。
    static let didUpdateNotification = Notification.Name("BearyPlusBenefitsDidUpdate")

    private let cacheKey = "beary_plus_benefits_cache"
    private let endpoint = URL(string: "https://teddyhn.com/api/account/plus-benefits")

    /// 当前清单（已按 order 排好，含隐藏项）；初始化时先读缓存。
    private(set) var benefits: [PlusBenefit] = BearyPlusBenefitsStore.defaultBenefits

    /// Plus 页 3×2 网格用的可见权益（按 order）。
    var visibleBenefits: [PlusBenefit] {
        benefits.filter { $0.visible }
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
        guard let endpoint else { return }
        Task {
            do {
                let (data, _) = try await URLSession.shared.data(from: endpoint)
                let decoded = try JSONDecoder().decode(PlusBenefitsResponse.self, from: data)
                guard decoded.ok != false else { return }
                let list = Self.normalize(decoded.benefits)
                guard !list.isEmpty else { return }
                await MainActor.run {
                    guard list != self.benefits else { return }
                    self.benefits = list
                    self.saveCache(list)
                    NotificationCenter.default.post(name: Self.didUpdateNotification, object: nil)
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
            let id = item.id.trimmingCharacters(in: .whitespaces)
            guard !id.isEmpty, seen.insert(id).inserted else { continue }
            guard !item.title.trimmingCharacters(in: .whitespaces).isEmpty,
                  !item.desc.trimmingCharacters(in: .whitespaces).isEmpty,
                  !item.icon.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            out.append(item)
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
        }
    }
}

private struct PlusBenefitsResponse: Decodable {
    let ok: Bool?
    let benefits: [PlusBenefit]
}

extension BearyPlusBenefitsStore {
    /// 内置默认＝服务端现行 17 项逐 id 对齐（order 7 服务端亦跳号，无该项；HDR 上传
    /// 文案取服务端现行值）。支持Beary持续发展文案是 agent 拟稿、非 Li 定版；
    /// 优先内测文案 Li 2026-11-30 定版。
    /// 文案走 xcstrings（与现行 Plus 页同一批 key），顺序与图标与服务端一致；
    /// 后 4 项默认隐藏，admin 打开才显示。
    static let defaultBenefits: [PlusBenefit] = [
        PlusBenefit(id: "upload", title: NSLocalizedString("plus.benefit.upload", comment: ""), desc: NSLocalizedString("plus.benefit.upload_desc", comment: ""), icon: "icon_upload", order: 1, visible: true),
        PlusBenefit(id: "edit", title: NSLocalizedString("plus.benefit.edit", comment: ""), desc: NSLocalizedString("plus.benefit.edit_desc", comment: ""), icon: "icon_edit", order: 2, visible: true),
        PlusBenefit(id: "pin", title: NSLocalizedString("plus.benefit.pin", comment: ""), desc: NSLocalizedString("plus.benefit.pin_desc", comment: ""), icon: "icon_pin", order: 3, visible: true),
        PlusBenefit(id: "privacy_shield", title: NSLocalizedString("plus.benefit.privacy_shield", comment: ""), desc: NSLocalizedString("plus.benefit.privacy_shield_desc", comment: ""), icon: "icon_eye_off", order: 4, visible: true),
        PlusBenefit(id: "image", title: NSLocalizedString("plus.benefit.image", comment: ""), desc: NSLocalizedString("plus.benefit.image_desc", comment: ""), icon: "icon_image", order: 5, visible: true),
        PlusBenefit(id: "calendar", title: NSLocalizedString("plus.benefit.calendar", comment: ""), desc: NSLocalizedString("plus.benefit.calendar_desc", comment: ""), icon: "icon_calendar", order: 6, visible: false),
        PlusBenefit(id: "chart", title: NSLocalizedString("plus.benefit.chart", comment: ""), desc: NSLocalizedString("plus.benefit.chart_desc", comment: ""), icon: "icon_chart", order: 8, visible: true),
        PlusBenefit(id: "mail", title: NSLocalizedString("plus.benefit.mail", comment: ""), desc: NSLocalizedString("plus.benefit.mail_desc", comment: ""), icon: "icon_mail", order: 9, visible: true),
        PlusBenefit(id: "sparkles", title: NSLocalizedString("plus.benefit.sparkles", comment: ""), desc: NSLocalizedString("plus.benefit.sparkles_desc", comment: ""), icon: "icon_sparkles", order: 10, visible: true),
        PlusBenefit(id: "trash", title: NSLocalizedString("plus.benefit.trash", comment: ""), desc: NSLocalizedString("plus.benefit.trash_desc", comment: ""), icon: "icon_trash", order: 11, visible: true),
        PlusBenefit(id: "support", title: NSLocalizedString("plus.benefit.support", comment: ""), desc: NSLocalizedString("plus.benefit.support_desc", comment: ""), icon: "icon_heart", order: 12, visible: true),
        PlusBenefit(id: "beta", title: NSLocalizedString("plus.benefit.beta", comment: ""), desc: NSLocalizedString("plus.benefit.beta_desc", comment: ""), icon: "icon_bolt", order: 13, visible: true),
        PlusBenefit(id: "grid", title: NSLocalizedString("plus.benefit.grid", comment: ""), desc: NSLocalizedString("plus.benefit.grid_desc", comment: ""), icon: "icon_grid", order: 14, visible: false),
        PlusBenefit(id: "tags", title: NSLocalizedString("plus.benefit.tags", comment: ""), desc: NSLocalizedString("plus.benefit.tags_desc", comment: ""), icon: "icon_tag", order: 15, visible: false),
        PlusBenefit(id: "snapshot_retention", title: NSLocalizedString("plus.benefit.snapshot_retention", comment: ""), desc: NSLocalizedString("plus.benefit.snapshot_retention_desc", comment: ""), icon: "icon_history", order: 16, visible: false),
        PlusBenefit(id: "snapshot", title: NSLocalizedString("plus.benefit.snapshot", comment: ""), desc: NSLocalizedString("plus.benefit.snapshot_desc", comment: ""), icon: "icon_camera", order: 17, visible: false),
        PlusBenefit(id: "hdr_upload", title: NSLocalizedString("plus.benefit.hdr_upload", comment: ""), desc: NSLocalizedString("plus.benefit.hdr_upload_desc", comment: ""), icon: "icon_sun", order: 18, visible: true),
    ]
}
