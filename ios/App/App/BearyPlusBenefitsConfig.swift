//
//  BearyPlusBenefitsConfig.swift
//  beary
//
//  Plus 权益清单：展示文案与图标以本地 xcstrings／定版图标为准。
//  服务端 GET /api/account/plus-benefits 只取 id、顺序、显隐；
//  即使返回 title／desc 也不用于展示。有缓存先画缓存、后台再刷新；
//  没网／没拿到配置时用内置默认（15 项全量）兜底。价格与 Plus 门判断不在此。
//

import UIKit

/// 一条 Plus 权益。title／desc 始终来自当前语言的本地目录。
struct PlusBenefit: Equatable {
    let id: String
    let title: String
    let desc: String
    let icon: String
    let order: Int
    let visible: Bool
}

/// 展开页三组：分组只按 id 硬编码映射（配置里不加 group 字段）。
/// 未知 id 没有本地文案，投影时丢掉，不进「回顾与保障」。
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

/// Plus 权益清单 store：内置 15 项默认；启动读当前语言缓存、后台拉服务端刷新。
final class BearyPlusBenefitsStore {
    static let shared = BearyPlusBenefitsStore()
    /// 服务端刷新落地后发；Plus 页重建权益区。
    static let didUpdateNotification = Notification.Name("BearyPlusBenefitsDidUpdate")

    /// 权益清单刷新节流（专家审查 15）：24 小时内不重复拉服务端，
    /// 缓存／内置清单足够展示；过期才后台刷新，失败留旧值。
    private static let refreshTTL: TimeInterval = 24 * 3600
    // 端点走 BearyAPI 中央域名（R2-C P1-17），不另写一份硬编码
    // 域名；拉取走 BearyAPI 专用会话（共享 cookie 存储），与全 App
    // 网络口径一致。端点本身公开、游客可拉，见 refresh 注释。
    private let endpoint = BearyAPI.baseURL.appendingPathComponent("api/account/plus-benefits")

    /// 布局（id／顺序／显隐）。展示文案每次按当前语言从本地目录现取。
    private var layouts: [PlusBenefitLayout] = BearyPlusBenefitsProjection.defaultLayouts()

    /// 当前清单（已按 order 排好，含隐藏项）。文案随当前语言现取，不读缓存里的旧语言字串。
    var benefits: [PlusBenefit] {
        Self.displayBenefits(layouts: layouts)
    }

    /// Plus 页可见权益（按 order；paywall 取前 6 条做 3×2 网格）。
    var visibleBenefits: [PlusBenefit] {
        // 本层再按 order/id 排一次：不只靠 normalize 的上游约定，
        // paywall 取前 6 与展开分组顺序恒定。
        benefits.filter { $0.visible }
            .sorted { ($0.order, $0.id) < ($1.order, $1.id) }
    }

    /// 计划中的权益仍在目录内，但不计入当前可用数量或付费对比。
    var currentBenefits: [PlusBenefit] {
        // Do not advertise the retired annual report, even from stale server layouts.
        visibleBenefits.filter { BearyPlusBenefitsProjection.isCurrentBenefit(id: $0.id) }
    }

    var plannedBenefits: [PlusBenefit] {
        visibleBenefits.filter { BearyPlusBenefitsProjection.isPlannedBenefit(id: $0.id) }
    }

    var groupedBenefits: [(group: BearyPlusBenefitGroup, items: [PlusBenefit])] {
        let visible = currentBenefits
        return BearyPlusBenefitGroup.allCases.compactMap { group in
            let items = visible.filter { BearyPlusBenefitGroup.group(for: $0.id) == group }
            return items.isEmpty ? nil : (group, items)
        }
    }

    private init() {
        if let cached = loadCache() {
            layouts = cached
        }
        refresh()
    }

    /// 后台拉一次服务端配置；成功且有变化时写缓存并发通知；失败静默留旧值。
    func refresh() {
        // 端点公开不用登录（服务端注释「Plus 页未登录也能看」，已实测
        // 无登录 GET 200）：游客同样拉，admin 改清单游客 Plus 页也跟；
        // 旧注释「端点要登录、游客必 401」与服务端不符，已纠正。
        let language = BearyLanguageResolver.currentLanguageIdentifier
        let cacheAtKey = BearyPlusBenefitsProjection.cacheAtKey(language: language)
        if let at = UserDefaults.standard.object(forKey: cacheAtKey) as? Date,
           Date().timeIntervalSince(at) < Self.refreshTTL { return }
        Task {
            do {
                let (data, _) = try await BearyAPI.shared.session.data(from: endpoint)
                let decoded = try JSONDecoder().decode(PlusBenefitsResponse.self, from: data)
                guard decoded.ok != false else { return }
                let projected = BearyPlusBenefitsProjection.project(server: decoded.benefits.map(\.serverItem))
                guard !projected.isEmpty else { return }
                await MainActor.run {
                    // 无变化也记刷新时刻，否则 TTL 永不过期判定、每次都拉。
                    // 写入发起刷新时的语言键；切语言后不会读到这份布局当作文案缓存。
                    self.saveCache(projected, language: language)
                    let previous = self.benefits
                    self.layouts = projected
                    guard self.benefits != previous else { return }
                    BearyBroadcast.post(name: Self.didUpdateNotification, object: nil)
                }
            } catch {
                // 没网／解析失败：留旧值，不留白、不转圈。
            }
        }
    }

    private func loadCache() -> [PlusBenefitLayout]? {
        let language = BearyLanguageResolver.currentLanguageIdentifier
        let cacheKey = BearyPlusBenefitsProjection.cacheKey(language: language)
        guard let data = UserDefaults.standard.data(forKey: cacheKey) else { return nil }
        guard let record = try? JSONDecoder().decode(PlusBenefitCacheRecord.self, from: data) else { return nil }
        guard let layouts = BearyPlusBenefitsProjection.acceptCachedLayouts(
            record.items, cachedLanguage: record.language, currentLanguage: language
        ) else { return nil }
        let projected = BearyPlusBenefitsProjection.project(server: layouts.map {
            PlusBenefitServerItem(id: $0.id, order: $0.order, visible: $0.visible, serverTitle: nil, serverDesc: nil)
        })
        guard !projected.isEmpty else { return nil }
        return projected
    }

    private func saveCache(_ layouts: [PlusBenefitLayout], language: String) {
        let record = PlusBenefitCacheRecord(language: language, items: layouts)
        if let data = try? JSONEncoder().encode(record) {
            UserDefaults.standard.set(data, forKey: BearyPlusBenefitsProjection.cacheKey(language: language))
            UserDefaults.standard.set(Date(), forKey: BearyPlusBenefitsProjection.cacheAtKey(language: language))
        }
    }

    private static func displayBenefits(layouts: [PlusBenefitLayout]) -> [PlusBenefit] {
        let catalog = currentCatalog()
        return BearyPlusBenefitsProjection.localize(layouts, catalog: catalog).map { entry in
            PlusBenefit(
                id: entry.layout.id,
                title: entry.copy.title,
                desc: entry.copy.desc,
                icon: entry.copy.icon,
                order: entry.layout.order,
                visible: entry.layout.visible
            )
        }
    }

    /// 每次按当前语言读 xcstrings；切语言后不会沿用上一语言的 title／desc。
    static func currentCatalog() -> [String: PlusBenefitLocalCopy] {
        var catalog: [String: PlusBenefitLocalCopy] = [:]
        for spec in BearyPlusBenefitsProjection.defaultSpecs {
            catalog[spec.id] = PlusBenefitLocalCopy(
                title: NSLocalizedString("plus.benefit.\(spec.id)", comment: ""),
                desc: NSLocalizedString("plus.benefit.\(spec.id)_desc", comment: ""),
                icon: spec.icon
            )
        }
        return catalog
    }
}

private struct PlusBenefitCacheRecord: Codable {
    let language: String
    let items: [PlusBenefitLayout]
}

private struct PlusBenefitsResponse: Decodable {
    let ok: Bool?
    let benefits: [PlusBenefitWire]
}

/// 服务端线格式。title／desc／icon 可缺可在，解码后不进入投影。
private struct PlusBenefitWire: Decodable {
    let id: String
    let title: String?
    let desc: String?
    let icon: String?
    let order: Int
    let visible: Bool

    var serverItem: PlusBenefitServerItem {
        PlusBenefitServerItem(id: id, order: order, visible: visible, serverTitle: title, serverDesc: desc)
    }
}

extension BearyPlusBenefitsStore {
    /// 内置默认＝定版 15 项（2026-12-20 加自定义图标／中号、大号小组件，
    /// order 14/15 只进展开页；paywall 前 6 项 3×2 不变；order 8 的
    /// 「优先内测」2026-12-22 恢复）。文案每次从当前语言 xcstrings 现取。
    static var defaultBenefits: [PlusBenefit] {
        displayBenefits(layouts: BearyPlusBenefitsProjection.defaultLayouts())
    }
}
