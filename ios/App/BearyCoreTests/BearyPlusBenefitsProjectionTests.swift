import XCTest

final class BearyPlusBenefitsProjectionTests: XCTestCase {
    private let zhCatalog: [String: PlusBenefitLocalCopy] = [
        "video_size": PlusBenefitLocalCopy(title: "长视频不限", desc: "免费 60 秒", icon: "icon_video"),
        "image": PlusBenefitLocalCopy(title: "景深封面", desc: "免费默认 1 款", icon: "icon_image"),
        "pin": PlusBenefitLocalCopy(title: "置顶不限", desc: "免费置顶 3 篇", icon: "icon_pin"),
    ]

    private let enCatalog: [String: PlusBenefitLocalCopy] = [
        "video_size": PlusBenefitLocalCopy(title: "Unlimited long videos", desc: "Free up to 60s", icon: "icon_video"),
        "image": PlusBenefitLocalCopy(title: "Depth covers", desc: "1 default cover free", icon: "icon_image"),
        "pin": PlusBenefitLocalCopy(title: "Unlimited pins", desc: "Pin 3 diaries free", icon: "icon_pin"),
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
        XCTAssertEqual(rows[0].copy.title, "长视频不限")
        XCTAssertEqual(rows[0].copy.desc, "免费 60 秒")
        XCTAssertNotEqual(rows[0].copy.title, server[0].serverTitle)
        XCTAssertNotEqual(rows[0].copy.desc, server[0].serverDesc)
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
            PlusBenefitServerItem(id: "video_size", order: 1, visible: true, serverTitle: "旧文案", serverDesc: "旧说明"),
        ]
        let layouts = BearyPlusBenefitsProjection.project(server: server)
        let zhRows = BearyPlusBenefitsProjection.localize(layouts, catalog: zhCatalog)
        let enRows = BearyPlusBenefitsProjection.localize(layouts, catalog: enCatalog)
        XCTAssertEqual(zhRows[0].copy.title, "长视频不限")
        XCTAssertEqual(enRows[0].copy.title, "Unlimited long videos")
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
        XCTAssertFalse(json.contains("长视频不限"))
        XCTAssertFalse(json.contains("旧文案"))
        XCTAssertFalse(json.contains("title"))
        XCTAssertFalse(json.contains("desc"))
    }

    func testUnknownMissingAndExtraItemsDegrade() {
        let server = [
            PlusBenefitServerItem(id: "video_size", order: 2, visible: true, serverTitle: "服务端标题", serverDesc: "服务端说明"),
            PlusBenefitServerItem(id: "brand_new_admin_id", order: 1, visible: true, serverTitle: "新权益", serverDesc: "新说明"),
            PlusBenefitServerItem(id: "lock", order: 3, visible: true, serverTitle: "上锁", serverDesc: "免费"),
        ]
        let layouts = BearyPlusBenefitsProjection.project(server: server)
        // 未知 id 与永久免费 id 丢掉；服务端缺的 image／pin 不补回。
        XCTAssertEqual(layouts.map(\.id), ["video_size"])
        let rows = BearyPlusBenefitsProjection.localize(layouts, catalog: zhCatalog)
        XCTAssertEqual(rows.map(\.copy.title), ["长视频不限"])
    }
}

private struct PlusBenefitCacheProbe: Codable {
    let language: String
    let items: [PlusBenefitLayout]
}
