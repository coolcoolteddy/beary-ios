import Foundation
import XCTest

final class BearyPlusBenefitsProjectionTests: XCTestCase {
    func testEmptyOrPlannedOnlyDisclosureCannotOfferPurchase() {
        XCTAssertFalse(BearyPlusBenefitsProjection.canOfferPurchase(currentBenefitCount: 0))
        XCTAssertTrue(BearyPlusBenefitsProjection.canOfferPurchase(currentBenefitCount: 1))
    }

    func testFallbackNeverRelistsExplicitlyRemovedProduct() {
        let fetched: Set<String> = ["monthly", "yearly", "lifetime"]
        XCTAssertEqual(BearyPlusBenefitsProjection.fallbackProductIDs(fetched: fetched, lastOffering: nil), fetched)
        XCTAssertEqual(BearyPlusBenefitsProjection.fallbackProductIDs(fetched: fetched, lastOffering: ["yearly"]), ["yearly"])
        XCTAssertTrue(BearyPlusBenefitsProjection.fallbackProductIDs(fetched: fetched, lastOffering: []).isEmpty)
        XCTAssertTrue(BearyPlusBenefitsProjection.fallbackProductIDs(fetched: [], lastOffering: ["yearly"]).isEmpty)
    }

    func testMissingChangedOrDifferentSelectionRequiresAnotherTap() {
        typealias Quote = BearyPlusBenefitsProjection.DisplayedQuote
        func quote(id: String = "yearly", revision: UInt64 = 7, amount: Decimal = 9,
                   regular: Decimal = 9, trial: String? = nil) -> Quote {
            .init(productID: id, catalogRevision: revision, regularAmount: regular, effectiveAmount: amount,
                  currencyCode: "TST", regularDisplay: String(describing: regular),
                  effectiveDisplay: String(describing: amount), trialText: trial)
        }
        let shown = quote()
        XCTAssertFalse(BearyPlusBenefitsProjection.matchesDisplayedQuote(nil, current: shown))
        XCTAssertFalse(BearyPlusBenefitsProjection.matchesDisplayedQuote(shown, current: nil))
        XCTAssertFalse(BearyPlusBenefitsProjection.matchesDisplayedQuote(shown, current: quote(id: "monthly")))
        XCTAssertFalse(BearyPlusBenefitsProjection.matchesDisplayedQuote(shown, current: quote(revision: 8)))
        XCTAssertFalse(BearyPlusBenefitsProjection.matchesDisplayedQuote(shown, current: quote(amount: 8)))
        XCTAssertFalse(BearyPlusBenefitsProjection.matchesDisplayedQuote(shown, current: quote(regular: 12)))
        XCTAssertFalse(BearyPlusBenefitsProjection.matchesDisplayedQuote(shown, current: quote(trial: "sample")))
        XCTAssertTrue(BearyPlusBenefitsProjection.matchesDisplayedQuote(shown, current: shown))
    }

    func testCoverBenefitRetainsItsSingleSlotAcrossAllFifteenBenefits() {
        let ids = ["video_size", "image", "privacy_shield", "pin", "chart", "tags", "trash", "beta",
                   "snapshot_retention", "diary_books", "mcp", "support", "transcribe", "app_icon", "widget"]
        let defaults = BearyPlusBenefitsProjection.defaultLayouts()
        XCTAssertEqual(defaults.map(\.id), ids)
        let items = defaults.map {
            PlusBenefitServerItem(id: $0.id, order: $0.order, visible: true, serverTitle: nil, serverDesc: nil)
        }
        XCTAssertEqual(BearyPlusBenefitsProjection.project(server: items + items).map(\.id), ids)
    }

    private let zhCatalog: [String: PlusBenefitLocalCopy] = [
        "video_size": PlusBenefitLocalCopy(title: "zh-video-title", desc: "zh-video-desc", icon: "icon_video"),
        "image": PlusBenefitLocalCopy(title: "zh-image-title", desc: "zh-image-desc", icon: "icon_image"),
        "pin": PlusBenefitLocalCopy(title: "zh-pin-title", desc: "zh-pin-desc", icon: "icon_pin"),
    ]

    private let enCatalog: [String: PlusBenefitLocalCopy] = [
        "video_size": PlusBenefitLocalCopy(title: "en-video-title", desc: "en-video-desc", icon: "icon_video"),
        "image": PlusBenefitLocalCopy(title: "en-image-title", desc: "en-image-desc", icon: "icon_image"),
        "pin": PlusBenefitLocalCopy(title: "en-pin-title", desc: "en-pin-desc", icon: "icon_pin"),
    ]

    func testServerTitleAndDescDoNotOverrideLocalCopy() {
        let server = [
            PlusBenefitServerItem(
                id: "video_size", order: 1, visible: true,
                serverTitle: "SERVER TITLE", serverDesc: "SERVER DESC"
            ),
        ]
        let layouts = BearyPlusBenefitsProjection.project(server: server)
        let rows = BearyPlusBenefitsProjection.localize(layouts, catalog: zhCatalog)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].copy.title, "zh-video-title")
        XCTAssertEqual(rows[0].copy.desc, "zh-video-desc")
        XCTAssertNotEqual(rows[0].copy.title, server[0].serverTitle)
        XCTAssertNotEqual(rows[0].copy.desc, server[0].serverDesc)
    }

    func testActiveCatalogExcludesPlannedAndRetiredRows() {
        let visible = BearyPlusBenefitsProjection.defaultLayouts().filter {
            $0.visible && BearyPlusBenefitsProjection.isCurrentBenefit(id: $0.id)
        }
        XCTAssertEqual(visible.count, 13)
        XCTAssertFalse(visible.contains { $0.id == "chart" || $0.id == "beta" })
        XCTAssertTrue(visible.contains { $0.id == "support" })
    }

    func testBetaRemainsCataloguedButCannotCountAsCurrent() {
        let defaults = BearyPlusBenefitsProjection.defaultLayouts()
        XCTAssertEqual(defaults.filter { BearyPlusBenefitsProjection.isPlannedBenefit(id: $0.id) }.map(\.id), ["beta"])
        XCTAssertEqual(defaults.count, 15)
        XCTAssertEqual(defaults.filter { $0.visible && BearyPlusBenefitsProjection.isCurrentBenefit(id: $0.id) }.count, 13)
        let reordered = BearyPlusBenefitsProjection.project(server: [
            PlusBenefitServerItem(id: "chart", order: -1, visible: true, serverTitle: nil, serverDesc: nil),
            PlusBenefitServerItem(id: "beta", order: 0, visible: true, serverTitle: "A live paid perk", serverDesc: "now"),
            PlusBenefitServerItem(id: "pin", order: 1, visible: true, serverTitle: nil, serverDesc: nil)
        ])
        XCTAssertEqual(reordered.filter { $0.visible && BearyPlusBenefitsProjection.isCurrentBenefit(id: $0.id) }.map(\.id), ["pin"])
        XCTAssertEqual(reordered.filter { $0.visible && BearyPlusBenefitsProjection.isPlannedBenefit(id: $0.id) }.map(\.id), ["beta"])
    }

    func testOrderAndVisibilityFollowServer() {
        let server = [
            PlusBenefitServerItem(id: "pin", order: 1, visible: true, serverTitle: "x", serverDesc: "y"),
            PlusBenefitServerItem(id: "video_size", order: 2, visible: false, serverTitle: "x", serverDesc: "y"),
            PlusBenefitServerItem(id: "image", order: 3, visible: true, serverTitle: "x", serverDesc: "y"),
        ]
        let layouts = BearyPlusBenefitsProjection.project(server: server)
        XCTAssertEqual(layouts.map(\.id), ["pin", "video_size", "image"])
        XCTAssertEqual(layouts.map(\.visible), [true, false, true])
        XCTAssertEqual(layouts.map(\.order), [1, 2, 3])
        let visible = BearyPlusBenefitsProjection.localize(layouts, catalog: zhCatalog).filter { $0.layout.visible }
        XCTAssertEqual(visible.map(\.layout.id), ["pin", "image"])
    }

    func testLanguageSwitchDoesNotReusePreviousLanguageCopyOrCache() {
        let server = [
            PlusBenefitServerItem(id: "video_size", order: 1, visible: true, serverTitle: "server-old-title", serverDesc: "server-old-desc"),
        ]
        let layouts = BearyPlusBenefitsProjection.project(server: server)
        let zhRows = BearyPlusBenefitsProjection.localize(layouts, catalog: zhCatalog)
        let enRows = BearyPlusBenefitsProjection.localize(layouts, catalog: enCatalog)
        XCTAssertEqual(zhRows[0].copy.title, "zh-video-title")
        XCTAssertEqual(enRows[0].copy.title, "en-video-title")
        XCTAssertNotEqual(zhRows[0].copy.title, enRows[0].copy.title)

        XCTAssertNotEqual(
            BearyPlusBenefitsProjection.cacheKey(language: "zh-Hans"),
            BearyPlusBenefitsProjection.cacheKey(language: "en")
        )
        XCTAssertNil(
            BearyPlusBenefitsProjection.acceptCachedLayouts(
                layouts, cachedLanguage: "zh-Hans", currentLanguage: "en"
            )
        )
        XCTAssertEqual(
            BearyPlusBenefitsProjection.acceptCachedLayouts(
                layouts, cachedLanguage: "en", currentLanguage: "en"
            ),
            layouts
        )

        let encoded = try! JSONEncoder().encode(PlusBenefitCacheProbe(language: "zh-Hans", items: layouts))
        let json = String(data: encoded, encoding: .utf8) ?? ""
        XCTAssertFalse(json.contains("zh-video-title"))
        XCTAssertFalse(json.contains("server-old-title"))
        XCTAssertFalse(json.contains("title"))
        XCTAssertFalse(json.contains("desc"))
    }

    func testUnknownMissingAndExtraItemsDegrade() {
        let server = [
            PlusBenefitServerItem(id: "video_size", order: 2, visible: true, serverTitle: "server-title", serverDesc: "server-desc"),
            PlusBenefitServerItem(id: "brand_new_admin_id", order: 1, visible: true, serverTitle: "new-title", serverDesc: "new-desc"),
            PlusBenefitServerItem(id: "lock", order: 3, visible: true, serverTitle: "lock-title", serverDesc: "free"),
        ]
        let layouts = BearyPlusBenefitsProjection.project(server: server)
        // Unknown ids and free-forever ids are dropped; missing image/pin are not filled back in.
        XCTAssertEqual(layouts.map(\.id), ["video_size"])
        let rows = BearyPlusBenefitsProjection.localize(layouts, catalog: zhCatalog)
        XCTAssertEqual(rows.map(\.copy.title), ["zh-video-title"])
    }
}

private struct PlusBenefitCacheProbe: Codable {
    let language: String
    let items: [PlusBenefitLayout]
}
