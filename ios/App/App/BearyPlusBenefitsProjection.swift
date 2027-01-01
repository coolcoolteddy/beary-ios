import Foundation

/// 服务端 Plus 权益条目里客户端真正消费的字段。
/// title／desc／icon 即使出现也只解码、不进入展示。
struct PlusBenefitServerItem: Equatable {
    let id: String
    let order: Int
    let visible: Bool
    /// 解码保留，供测试证明服务端文案不会被采用。
    let serverTitle: String?
    let serverDesc: String?
}

/// 缓存只存布局：id、顺序、显隐。不存已本地化的 title／desc。
struct PlusBenefitLayout: Codable, Equatable {
    let id: String
    let order: Int
    let visible: Bool
}

struct PlusBenefitLocalCopy: Equatable {
    let title: String
    let desc: String
    let icon: String
}

/// Plus 权益投影：服务端只决定 id／顺序／显隐，展示文案与图标来自本地目录。
enum BearyPlusBenefitsProjection {
    struct Spec: Equatable {
        let id: String
        let icon: String
        let order: Int
    }

    /// 定版 15 项的本地图标与默认顺序。未知 id 不在此表，也不进展示。
    static let defaultSpecs: [Spec] = [
        Spec(id: "video_size", icon: "ink_form_plus_video_size", order: 1),
        Spec(id: "image", icon: "icon_image", order: 2),
        Spec(id: "privacy_shield", icon: "icon_shield", order: 3),
        Spec(id: "pin", icon: "icon_pin", order: 4),
        Spec(id: "chart", icon: "icon_chart", order: 5),
        Spec(id: "tags", icon: "icon_tag", order: 6),
        Spec(id: "trash", icon: "icon_trash", order: 7),
        Spec(id: "beta", icon: "icon_bolt", order: 8),
        Spec(id: "snapshot_retention", icon: "icon_history", order: 9),
        Spec(id: "diary_books", icon: "icon_diary", order: 10),
        Spec(id: "mcp", icon: "ink_form_plus_mcp", order: 11),
        Spec(id: "support", icon: "icon_heart", order: 12),
        Spec(id: "transcribe", icon: "icon_voice_transcribe", order: 13),
        Spec(id: "app_icon", icon: "icon_app_icon_custom", order: 14),
        Spec(id: "widget", icon: "icon_widget_panel", order: 15),
    ]

    // No reviewed in-app early-access feature has been opened in this build.
    static func isPlannedBenefit(id: String) -> Bool { id == "beta" }

    static func isCurrentBenefit(id: String) -> Bool {
        id != "chart" && !isPlannedBenefit(id: id)
    }

    /// Display receipt only; never a payment authorization. Match the
    /// specific selection, the catalog response and both displayed prices.
    struct DisplayedQuote: Equatable {
        let productID: String
        let catalogRevision: UInt64
        let regularAmount: Decimal
        let effectiveAmount: Decimal
        let currencyCode: String
        let regularDisplay: String
        let effectiveDisplay: String
        let trialText: String?
    }

    static func matchesDisplayedQuote(_ shown: DisplayedQuote?, current: DisplayedQuote?) -> Bool {
        guard let shown, let current else { return false }
        return !shown.effectiveDisplay.isEmpty && shown == current
    }

    /// A direct-product read is still a fallback for a failed offering request.
    /// It cannot reintroduce an ID explicitly omitted by the last successful
    /// offering (including an authoritative empty offering).
    static func fallbackProductIDs(fetched: Set<String>, lastOffering: Set<String>?) -> Set<String> {
        lastOffering.map { fetched.intersection($0) } ?? fetched
    }

    static func canOfferPurchase(currentBenefitCount: Int) -> Bool { currentBenefitCount > 0 }

    static var catalogIDs: Set<String> {
        Set(defaultSpecs.map(\.id))
    }

    static func cacheKey(language: String) -> String {
        "beary_plus_benefits_cache_v4_" + language
    }

    static func cacheAtKey(language: String) -> String {
        "beary_plus_benefits_cache_at_v4_" + language
    }

    /// 缓存语言必须与当前语言一致，否则当作未命中。
    static func acceptCachedLayouts(
        _ layouts: [PlusBenefitLayout],
        cachedLanguage: String,
        currentLanguage: String
    ) -> [PlusBenefitLayout]? {
        guard cachedLanguage == currentLanguage, !layouts.isEmpty else { return nil }
        return layouts
    }

    /// 服务端清单 → 布局。只取 id／顺序／显隐；未知 id、空 id、重复、
    /// 永久免费 id 丢掉。服务端缺项不补回默认项（显隐与在场以服务端为准）。
    /// 投影结果为空时由调用方保留旧布局或内置默认。
    static func project(server: [PlusBenefitServerItem]) -> [PlusBenefitLayout] {
        var seen = Set<String>()
        var layouts: [PlusBenefitLayout] = []
        for item in server {
            guard let id = blankToNil(item.id), seen.insert(id).inserted else { continue }
            guard catalogIDs.contains(id) else { continue }
            guard !BearyPlusGateLogic.isFreeForeverBenefitID(id) else { continue }
            layouts.append(PlusBenefitLayout(id: id, order: item.order, visible: item.visible))
        }
        return layouts.sorted { ($0.order, $0.id) < ($1.order, $1.id) }
    }

    /// 用本地目录补上文案与图标。目录缺 title／desc／icon 的项不展示。
    static func localize(
        _ layouts: [PlusBenefitLayout],
        catalog: [String: PlusBenefitLocalCopy]
    ) -> [(layout: PlusBenefitLayout, copy: PlusBenefitLocalCopy)] {
        layouts.compactMap { layout in
            guard let copy = catalog[layout.id],
                  blankToNil(copy.title) != nil,
                  blankToNil(copy.desc) != nil,
                  blankToNil(copy.icon) != nil else { return nil }
            return (layout, copy)
        }
    }

    static func defaultLayouts() -> [PlusBenefitLayout] {
        defaultSpecs.map { PlusBenefitLayout(id: $0.id, order: $0.order, visible: true) }
    }

    private static func blankToNil(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
