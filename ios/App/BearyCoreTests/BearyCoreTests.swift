import XCTest
import UIKit

// ===== 第一阶段单测：路由解析 + 模型解码 + Scope =====
// 注意：测试 target 不带宿主 App，直接把 BearyAPI.swift 与 BearyNavigator.swift 编进测试包，
// 因此这里不 import App、不走 @testable；跑法见 workflow 的 test 任务。
// 审计三轮第 18 项另把 BearyDraftFiles.swift、BearyEntrySync.swift、BearyDiaryPin.swift
// 编进测试包（pbxproj 同款做法），替身说明见文件末尾“第 18 项”一节。

private func bearyDecoder() -> JSONDecoder {
    let d = JSONDecoder()
    d.keyDecodingStrategy = .convertFromSnakeCase
    return d
}

final class BearyRouteTests: XCTestCase {
    func testParsePages() {
        XCTAssertEqual(BearyRoute.parse(url: URL(string: "https://teddyhn.com/beary")!), .home)
        XCTAssertEqual(BearyRoute.parse(url: URL(string: "https://teddyhn.com/beary/")!), .home)
        XCTAssertNil(BearyRoute.parse(url: URL(string: "https://teddyhn.com/beary/notifications")!))
        XCTAssertEqual(BearyRoute.parse(url: URL(string: "https://teddyhn.com/beary/timeline")!), .timeline)
        XCTAssertEqual(BearyRoute.parse(url: URL(string: "https://teddyhn.com/beary/profile")!), .profile)
        XCTAssertEqual(BearyRoute.parse(url: URL(string: "https://teddyhn.com/beary/search")!), .search)
    }

    func testParseDeepLinks() {
        XCTAssertEqual(BearyRoute.parse(url: URL(string: "https://teddyhn.com/beary/d/b_abc123")!), .entry("b_abc123"))
        XCTAssertNil(BearyRoute.parse(url: URL(string: "https://teddyhn.com/beary/@lele")!))
        XCTAssertNil(BearyRoute.parse(url: URL(string: "https://teddyhn.com/beary/u/27")!))
    }

    func testParseRejects() {
        XCTAssertNil(BearyRoute.parse(url: URL(string: "https://teddyhn.com/beary/d/")!))
        XCTAssertNil(BearyRoute.parse(url: URL(string: "https://teddyhn.com/beary/@")!))
        XCTAssertNil(BearyRoute.parse(url: URL(string: "https://teddyhn.com/beary/u/abc")!))
        XCTAssertNil(BearyRoute.parse(url: URL(string: "https://teddyhn.com/beary/unknown")!))
        XCTAssertNil(BearyRoute.parse(url: URL(string: "https://example.com/beary")!))
    }

    func testWebURLs() {
        XCTAssertNil(BearyRoute.entry("b_x").webURL)
    }

    func testParseRejectsNonHttpsScheme() {
        XCTAssertNil(BearyRoute.parse(url: URL(string: "http://teddyhn.com/beary/trash")!))
        XCTAssertNil(BearyRoute.parse(url: URL(string: "ftp://teddyhn.com/beary/d/b_abc123")!))
    }
}

final class BearyDecodingTests: XCTestCase {
    func testFullEntry() throws {
        let json = """
        {"id":"b_test1","author_id":27,"author_name":"乐乐","author_avatar":"/beary/api/users/27/avatar?v=3",
        "author_cover":null,"author_plus":1,"content":"今天写的第一篇",
        "images":["img1.jpg"],"img_dims":{"img1.jpg":[1200,900]},"weather":"sunny",
        "quote_id":null,"quote":null,"created_at":1761000000000,"publish_at":1761604800000,
        "edit_deadline":1761000900000,"is_public":true,"is_locked":true,"is_mine":false,
        "bookmarked_by_me":false,"recipient_id":null,
        "recipient_name":null,"emotes":[{"emote":"love","count":2,"mine":true}]}
        """
        let e = try bearyDecoder().decode(Entry.self, from: Data(json.utf8))
        XCTAssertEqual(e.id, "b_test1")
        XCTAssertEqual(e.authorId, 27)
        XCTAssertEqual(e.images, ["img1.jpg"])
        XCTAssertEqual(e.imgDims?["img1.jpg"], [1200, 900])
        XCTAssertEqual(e.emotes?.first?.emote, "love")
        XCTAssertEqual(e.emotes?.first?.mine, true)
    }

    func testSlimSearchEntry() throws {
        // 搜索返回的瘦条目只有 9 个字段，解码不能因为缺字段而失败
        let json = """
        {"id":"b_s1","content":"带猫的一天","images":[],"created_at":1761000000000,
        "author_id":1,"author_name":"Teddy","author_avatar":null}
        """
        let e = try bearyDecoder().decode(Entry.self, from: Data(json.utf8))
        XCTAssertEqual(e.id, "b_s1")
        XCTAssertNil(e.publishAt)
    }

    func testArchivedEntryDecodes() throws {
        // 归档字段（2026-12-07）：服务端下发 archived 0/1 与 archived_at（毫秒）；
        // 旧回包缺字段时按未归档算（isArchived 只认显式 1）。
        let archivedJSON = """
        {"id":"b_a1","content":"已归档的一篇","created_at":1761000000000,
        "author_id":1,"author_name":"Teddy","archived":1,"archived_at":1761000100000}
        """
        let archived = try bearyDecoder().decode(Entry.self, from: Data(archivedJSON.utf8))
        XCTAssertEqual(archived.archived, 1)
        XCTAssertEqual(archived.archivedAt, 1761000100000)
        XCTAssertTrue(archived.isArchived)
        let plainJSON = """
        {"id":"b_a2","content":"没归档的一篇","created_at":1761000000000,
        "author_id":1,"author_name":"Teddy"}
        """
        let plain = try bearyDecoder().decode(Entry.self, from: Data(plainJSON.utf8))
        XCTAssertNil(plain.archived)
        XCTAssertFalse(plain.isArchived)
    }

    func testEntryListDecodes() throws {
        let listJSON = """
        {"entries":[],"mailbox_count":2,"trash_count":0,"tl_counts":{"total":10,"priv":1,"pub":9,"next_pub":1762000000000},"delivered_total":null}
        """
        let list = try bearyDecoder().decode(EntryList.self, from: Data(listJSON.utf8))
        XCTAssertEqual(list.entries?.count, 0)
        XCTAssertEqual(list.mailboxCount, 2)
        XCTAssertEqual(list.tlCounts?.pub, 9)
        XCTAssertEqual(list.tlCounts?.nextPub, 1762000000000)
    }

    func testSearchAndMe() throws {
        let sJSON = """
        {"users":[{"id":27,"display_name":"乐乐","handle":"lele","avatar_url":"/beary/api/users/27/avatar?v=3","cover_url":null}],
        "entries":[],"mine":null}
        """
        let s = try bearyDecoder().decode(SearchResult.self, from: Data(sJSON.utf8))
        XCTAssertEqual(s.users?.first?.handle, "lele")
        XCTAssertNil(s.mine)

        let meJSON = """
        {"user":{"id":1,"email":"hi@teddyhn.com","display_name":"Teddy","handle":"teddy",
        "avatar":null,"cover_ver":0,"created_at":1759000000000,"plus":true,
        "plus_until":1801324799000,"plus_free":false,"is_admin":true}}
        """
        let me = try bearyDecoder().decode(MeResponse.self, from: Data(meJSON.utf8))
        XCTAssertEqual(me.user?.handle, "teddy")
        XCTAssertEqual(me.user?.isAdmin, true)
        XCTAssertEqual(me.user?.plusUntil, 1801324799000)
    }
}

// ===== 第十轮 03：TrashItem 编码—解码往返 =====
// saveAll 经 convertToSnakeCase 编码写 trash.json，loadAll 经
// convertFromSnakeCase 解码读回；旧版 encode 漏了 title 与 imageKeys，
// 往返即丢——回收站标题退化、彻底删除后图片缓存精确逐出失效。
final class BearyTrashItemTests: XCTestCase {
    func testRoundTripKeepsTitleAndImageKeys() throws {
        let json = """
        {"id":"b_trash1","content":"今天写的第一篇","title":"带猫的一天",
        "images":["1/abc.jpg","1/def.jpg"],"created_at":1761000000000,
        "publish_at":1761604800000,"published":1,"visibility":"public",
        "deleted_at":1761700000000,"days_left":29}
        """
        let decoded = try bearyDecoder().decode(TrashItem.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.title, "带猫的一天")
        XCTAssertEqual(decoded.imageKeys, ["1/abc.jpg", "1/def.jpg"])

        // 与 BearyJSON.encoder 同口径：convertToSnakeCase
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let data = try encoder.encode(decoded)
        let raw = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(raw.contains("\"title\""))
        XCTAssertTrue(raw.contains("\"images\""))

        let roundTripped = try bearyDecoder().decode(TrashItem.self, from: data)
        XCTAssertEqual(roundTripped.id, "b_trash1")
        XCTAssertEqual(roundTripped.title, "带猫的一天")
        XCTAssertEqual(roundTripped.imageKeys, ["1/abc.jpg", "1/def.jpg"])
        XCTAssertEqual(roundTripped.content, "今天写的第一篇")
        XCTAssertEqual(roundTripped.daysLeft, 29)
    }

    func testOldCacheWithoutTitleAndImagesStillDecodes() throws {
        // 旧版 trash.json 缺 title 与 images 两键，仍须能解码（按 nil 读）
        let json = """
        {"id":"b_old1","content":"旧缓存的一篇","created_at":1761000000000,
        "deleted_at":1761700000000,"days_left":12}
        """
        let decoded = try bearyDecoder().decode(TrashItem.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.id, "b_old1")
        XCTAssertNil(decoded.title)
        XCTAssertNil(decoded.imageKeys)
        XCTAssertEqual(decoded.daysLeft, 12)
    }

    // 质保三轮 T3-C1：本地构造（prependDeleted 入桶）须带齐 title/imageKeys/
    // visibility/published 四字段；旧版只传 6 字段，同步完成前标题退化、图片逐出失效。
    func testLocalInitKeepsTrashFields() throws {
        let item = TrashItem(id: "b_local1", content: "本地删的一篇",
                             createdAt: 1761000000000, publishAt: 1761604800000,
                             deletedAt: 1761700000000, daysLeft: 30,
                             published: 1, visibility: "public",
                             title: "带猫的一天", imageKeys: ["1/abc.jpg", "1/def.jpg"])
        XCTAssertEqual(item.title, "带猫的一天")
        XCTAssertEqual(item.imageKeys, ["1/abc.jpg", "1/def.jpg"])
        XCTAssertEqual(item.visibility, "public")
        XCTAssertEqual(item.published, 1)

        // 与 BearyJSON.encoder 同口径：convertToSnakeCase
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let data = try encoder.encode(item)
        let roundTripped = try bearyDecoder().decode(TrashItem.self, from: data)
        XCTAssertEqual(roundTripped.title, "带猫的一天")
        XCTAssertEqual(roundTripped.imageKeys, ["1/abc.jpg", "1/def.jpg"])
        XCTAssertEqual(roundTripped.visibility, "public")
        XCTAssertEqual(roundTripped.published, 1)
    }

    func testFaceLockedMaskRoundTripsAndOldCacheDefaultsFalse() throws {
        // 上锁遮罩是纯本地标记：往返不丢；旧 trash.json 缺键按 false 读。
        let item = TrashItem(id: "b_locked1", content: "正文", createdAt: 1761000000000,
                             publishAt: nil, deletedAt: 1761700000000, daysLeft: 30,
                             title: "标题", isFaceLocked: true)
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let roundTripped = try bearyDecoder().decode(TrashItem.self, from: encoder.encode(item))
        XCTAssertTrue(roundTripped.isFaceLocked)
        let old = try bearyDecoder().decode(TrashItem.self, from: Data("{\"id\":\"b_old2\"}".utf8))
        XCTAssertFalse(old.isFaceLocked)
        XCTAssertFalse(old.isVaulted)
    }
}

final class BearyScopeTests: XCTestCase {
    func testScopeValues() {
        XCTAssertEqual(BearyAPI.Scope.timeline.rawValue, "timeline")
        XCTAssertEqual(BearyAPI.Scope.mine.rawValue, "mine")
        XCTAssertEqual(BearyAPI.Scope.author(27).authorId, 27)
        XCTAssertNil(BearyAPI.Scope.timeline.authorId)
        XCTAssertEqual(BearyAPI.Scope.tag("日记").rawValue, "tag")
        XCTAssertEqual(BearyAPI.Scope.tag("日记").tagValue, "日记")
    }
}

// ===== 批 E 日记位置：模型解码（只验服务端透传字段的解码；展示脱敏与地图聚合
// 在 BearyLocation.swift，不编进本测试包，见 BearyLocationDisplay / BearyLocationMap）=====
final class BearyLocationDecodingTests: XCTestCase {
    func testEntryLocationFields() throws {
        let json = """
        {"id":"b_loc1","author_id":1,"content":"今天在这家店坐了一下午。",
        "location_name":"某某路 123 号 · 示例咖啡馆","location_district":"鄞州区",
        "created_at":1761000000000,"is_public":true}
        """
        let e = try bearyDecoder().decode(Entry.self, from: Data(json.utf8))
        XCTAssertEqual(e.locationName, "某某路 123 号 · 示例咖啡馆")
        XCTAssertEqual(e.locationDistrict, "鄞州区")
    }

    func testEntryLocationFieldsMissing() throws {
        // 老日记/服务端未透传时两字段缺省为 nil，展示层按无位置处理，不崩解码。
        let json = """
        {"id":"b_loc2","author_id":1,"content":"没有位置的日记。",
        "created_at":1761000000000,"is_public":false}
        """
        let e = try bearyDecoder().decode(Entry.self, from: Data(json.utf8))
        XCTAssertNil(e.locationName)
        XCTAssertNil(e.locationDistrict)
    }
}


// ===== 与过去的自己对话：日期 / 串状态 / 可见性 / 存储（纯逻辑；UI 在 ProfileVC）=====
final class BearyPastSelfTests: XCTestCase {
    private var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }

    private func message(id: String, chain: String, createdMs: Int, deliverOn: String, revokedMs: Int? = nil) -> PastSelfMessage {
        PastSelfMessage(id: id, originEntryId: chain, chainId: chain, authorId: 1, body: "留话 \(id)",
                        createdAtMs: createdMs, deliverOn: deliverOn, revokedAtMs: revokedMs,
                        replyToMessageId: nil, localOnly: false)
    }

    func testNextYearNormalAndLeapDay() {
        XCTAssertEqual(PastSelfLogic.nextYearDateString(fromMs: BearyCoreTestHelpers.ms(year: 2025, month: 10, day: 30, calendar: calendar), calendar: calendar), "2026-10-30")
        // 2 月 29 日不跳 3 月 1 日、不丢推送，退到 2 月 28 日。
        XCTAssertEqual(PastSelfLogic.nextYearDateString(fromMs: BearyCoreTestHelpers.ms(year: 2024, month: 2, day: 29, calendar: calendar), calendar: calendar), "2025-02-28")
    }

    func testThreadStateTransitions() {
        let first = message(id: "m1", chain: "b_1", createdMs: BearyCoreTestHelpers.ms(year: 2025, month: 10, day: 30, calendar: calendar), deliverOn: "2026-10-30")
        // 未到送达日：等待态（那年今日卡内「已留话 · 明年见」，不进送达卡）。
        if case .waiting(let waiting) = PastSelfLogic.threadState([first], chainId: "b_1", today: "2026-10-29") {
            XCTAssertEqual(waiting.id, "m1")
        } else {
            XCTFail("expected waiting before deliver day")
        }
        // 送达日当天及之后：送达态一直保留，直到再回一句（不只推一天）。
        if case .due(_, let latest) = PastSelfLogic.threadState([first], chainId: "b_1", today: "2026-11-05") {
            XCTAssertEqual(latest.id, "m1")
        } else {
            XCTFail("expected due after deliver day")
        }
        // 再回一句后：最新行等明年，此前有已送达行 → 已回态（不再出「再回一句」）。
        let second = message(id: "m2", chain: "b_1", createdMs: BearyCoreTestHelpers.ms(year: 2026, month: 10, day: 30, calendar: calendar), deliverOn: "2027-10-30")
        if case .answered(let waiting, let chain) = PastSelfLogic.threadState([first, second], chainId: "b_1", today: "2026-11-05") {
            XCTAssertEqual(waiting.id, "m2")
            XCTAssertEqual(chain.count, 2)
        } else {
            XCTFail("expected answered after reply")
        }
        // 撤回行不计入链。
        let revoked = message(id: "m3", chain: "b_1", createdMs: BearyCoreTestHelpers.ms(year: 2026, month: 10, day: 31, calendar: calendar), deliverOn: "2027-10-31", revokedMs: 1)
        XCTAssertEqual(PastSelfLogic.liveChainMessages([first, second, revoked], chainId: "b_1").map { $0.id }, ["m1", "m2"])
    }

    func testVisibilityFailClosed() throws {
        // 语料未到齐不猜：返回 nil，调用方不渲染。
        XCTAssertNil(PastSelfVisibility.viewerVisibility(origin: nil, viewerIsAuthor: true, corpusComplete: false))
        // 到齐仍无原篇 = 已删（作者与他人都只见占位，内容不渲染）。
        XCTAssertEqual(PastSelfVisibility.viewerVisibility(origin: nil, viewerIsAuthor: true, corpusComplete: true), .deleted)
        // 他人永远只见占位，即使原篇公开（对话只推本人）。
        var publicEntry = try bearyDecoder().decode(Entry.self, from: Data("{\"id\":\"b_1\",\"is_public\":true}".utf8))
        XCTAssertEqual(PastSelfVisibility.viewerVisibility(origin: publicEntry, viewerIsAuthor: false, corpusComplete: true), .authorOnly)
        XCTAssertEqual(PastSelfVisibility.viewerVisibility(origin: publicEntry, viewerIsAuthor: true, corpusComplete: true), .full)
        // 作者看自己的私密原篇：全文 + 私密提示。
        publicEntry.isPublic = false
        XCTAssertEqual(PastSelfVisibility.viewerVisibility(origin: publicEntry, viewerIsAuthor: true, corpusComplete: true), .privateNote)
        // iCity 私密占位同样按私密处理。
        publicEntry.placeholder = true
        XCTAssertEqual(PastSelfVisibility.viewerVisibility(origin: publicEntry, viewerIsAuthor: true, corpusComplete: true), .privateNote)
    }

    func testStoreDuplicateWaitingAndRevoke() throws {
        let suite = UserDefaults(suiteName: "beary.pastself.tests")!
        suite.removePersistentDomain(forName: "beary.pastself.tests")
        let store = PastSelfStore(userId: 99, defaults: suite)
        let created = BearyCoreTestHelpers.ms(year: 2025, month: 10, day: 30, calendar: calendar)
        let first = store.add(originEntryId: "b_9", body: "第一句", createdAtMs: created, calendar: calendar)
        XCTAssertNotNil(first)
        XCTAssertEqual(first?.deliverOn, "2026-10-30")
        // 同一链已有等待中的留话时，第二句被拒（防同一天堆两条同日送达）。
        XCTAssertNil(store.add(originEntryId: "b_9", body: "第二句", createdAtMs: created, calendar: calendar))
        // 撤回等待中的最新行成功；已送达行不可撤回。
        XCTAssertTrue(store.revoke(messageId: first!.id, nowMs: created, today: "2026-01-01"))
        XCTAssertFalse(store.revoke(messageId: first!.id, nowMs: created, today: "2026-01-01"))
        let delivered = store.add(originEntryId: "b_8", body: "旧句", createdAtMs: created, calendar: calendar)!
        XCTAssertFalse(store.revoke(messageId: delivered.id, nowMs: created, today: "2026-10-30"))
        // 单桶：日记不认账号，换账号仍看得到同一份留话。
        XCTAssertEqual(PastSelfStore(userId: 100, defaults: suite).loadAll().count, 2)
        suite.removePersistentDomain(forName: "beary.pastself.tests")
    }

    func testMergePreservesLocalRevoke() throws {
        let suite = UserDefaults(suiteName: "beary.pastself.tests")!
        suite.removePersistentDomain(forName: "beary.pastself.tests")
        let store = PastSelfStore(userId: 98, defaults: suite)
        let created = BearyCoreTestHelpers.ms(year: 2025, month: 10, day: 30, calendar: calendar)
        let local = store.add(originEntryId: "b_7", body: "待同步句", createdAtMs: created, calendar: calendar)!
        XCTAssertTrue(store.revoke(messageId: local.id, nowMs: created, today: "2026-01-01"))
        // 服务端回包仍是未撤回旧态时，本地撤回标记不被冲掉。
        var serverRow = local
        serverRow.revokedAtMs = nil
        serverRow.localOnly = false
        store.mergeServerRows([serverRow])
        XCTAssertEqual(store.loadAll().first?.revokedAtMs, created)
        suite.removePersistentDomain(forName: "beary.pastself.tests")
    }

    func testReplaceLocalRowDedupsByServerId() throws {
        // 第 13 轮审计 2：列表回包先到、创建回包后到时，同服务端 id 不存两份；
        // 本地已撤回的待同步撤回态保留，revokeSynced 仍为 false，待同步循环补推。
        let suite = UserDefaults(suiteName: "beary.pastself.tests")!
        suite.removePersistentDomain(forName: "beary.pastself.tests")
        let store = PastSelfStore(userId: 93, defaults: suite)
        let created = BearyCoreTestHelpers.ms(year: 2025, month: 10, day: 30, calendar: calendar)
        let local = store.add(originEntryId: "b_7", body: "待同步句", createdAtMs: created, calendar: calendar)!
        XCTAssertTrue(store.revoke(messageId: local.id, nowMs: created, today: "2026-01-01"))
        // 列表回包先到：服务端行插进来，临时行保留。
        var serverRow = message(id: "ps_s2", chain: "b_7", createdMs: created, deliverOn: "2026-10-30")
        serverRow.authorId = 93
        store.mergeServerRows([serverRow])
        XCTAssertEqual(store.loadAll().count, 2)
        // 创建回包后到：按临时 id 替换，列表里只剩一行。
        store.replaceLocalRow(localId: local.id, with: serverRow)
        let rows = store.loadAll()
        XCTAssertEqual(rows.map { $0.id }, ["ps_s2"])
        XCTAssertEqual(rows.first?.revokedAtMs, created)
        XCTAssertFalse(rows.first?.localOnly ?? true)
        XCTAssertFalse(rows.first?.revokeSynced ?? true)
        suite.removePersistentDomain(forName: "beary.pastself.tests")
    }

    func testReplaceLocalRowKeepsServerConfirmedRevoke() throws {
        // 服务端行自带 revoked_at 时，替换后撤回已确认，不再重发。
        let suite = UserDefaults(suiteName: "beary.pastself.tests")!
        suite.removePersistentDomain(forName: "beary.pastself.tests")
        let store = PastSelfStore(userId: 92, defaults: suite)
        let created = BearyCoreTestHelpers.ms(year: 2025, month: 10, day: 30, calendar: calendar)
        let local = store.add(originEntryId: "b_7", body: "待同步句", createdAtMs: created, calendar: calendar)!
        var serverRow = message(id: "ps_s3", chain: "b_7", createdMs: created, deliverOn: "2026-10-30", revokedMs: created)
        serverRow.authorId = 92
        store.mergeServerRows([serverRow])
        store.replaceLocalRow(localId: local.id, with: serverRow)
        let rows = store.loadAll()
        XCTAssertEqual(rows.map { $0.id }, ["ps_s3"])
        XCTAssertEqual(rows.first?.revokedAtMs, created)
        XCTAssertTrue(rows.first?.revokeSynced ?? false)
        suite.removePersistentDomain(forName: "beary.pastself.tests")
    }

    func testUnsyncedCountCountsLocalOnlyRows() throws {
        // 数据状态页「留话」分项：只计未同步行；服务端确认后清零；
        // 已撤回未同步行也计入（撤回本身未同步，同步扫描会补推）。
        let suite = UserDefaults(suiteName: "beary.pastself.tests")!
        suite.removePersistentDomain(forName: "beary.pastself.tests")
        let store = PastSelfStore(userId: 91, defaults: suite)
        let created = BearyCoreTestHelpers.ms(year: 2025, month: 10, day: 30, calendar: calendar)
        XCTAssertEqual(store.unsyncedCount, 0)
        let local = store.add(originEntryId: "b_6", body: "待同步句", createdAtMs: created, calendar: calendar)!
        XCTAssertEqual(store.unsyncedCount, 1)
        var serverRow = local
        serverRow.localOnly = false
        store.mergeServerRows([serverRow])
        XCTAssertEqual(store.unsyncedCount, 0)
        let second = store.add(originEntryId: "b_5", body: "第二句", createdAtMs: created, calendar: calendar)!
        XCTAssertTrue(store.revoke(messageId: second.id, nowMs: created, today: "2026-01-01"))
        XCTAssertEqual(store.unsyncedCount, 1)
        suite.removePersistentDomain(forName: "beary.pastself.tests")
    }

    func testMergeAdoptsLocalOnlyRowWhenServerHasIdenticalContent() throws {
        // #37 回包丢失兜底：创建回包丢了时，本地 ps_… 行仍 localOnly；
        // 下次同步拉回内容全等的服务端行时，本地行认领服务端 id，
        // 只留一行、不再重推；本地已撤回标记保留，待同步补推撤回。
        let suite = UserDefaults(suiteName: "beary.pastself.tests")!
        suite.removePersistentDomain(forName: "beary.pastself.tests")
        let store = PastSelfStore(userId: 91, defaults: suite)
        let created = BearyCoreTestHelpers.ms(year: 2025, month: 10, day: 30, calendar: calendar)
        let local = store.add(originEntryId: "b_7", body: "待同步句", createdAtMs: created, calendar: calendar)!
        XCTAssertTrue(store.revoke(messageId: local.id, nowMs: created, today: "2026-01-01"))
        let serverRow = PastSelfMessage(id: "srv_1", originEntryId: "b_7", chainId: "b_7", authorId: 91, body: "待同步句",
                                        createdAtMs: created, deliverOn: "2026-10-30", revokedAtMs: nil,
                                        replyToMessageId: nil, localOnly: false)
        store.mergeServerRows([serverRow])
        let rows = store.loadAll()
        XCTAssertEqual(rows.map { $0.id }, ["srv_1"])
        XCTAssertFalse(rows.first?.localOnly ?? true)
        XCTAssertEqual(rows.first?.revokedAtMs, created)
        XCTAssertFalse(rows.first?.revokeSynced ?? true)
        suite.removePersistentDomain(forName: "beary.pastself.tests")
    }

    func testCorruptStoreBlocksAllWrites() throws {
        // 审计新一轮 05：存储损坏后，add / revoke / merge / replace / remove
        // 全都不覆盖，原始数据原样保留。
        let suite = UserDefaults(suiteName: "beary.pastself.tests")!
        suite.removePersistentDomain(forName: "beary.pastself.tests")
        let store = PastSelfStore(userId: 97, defaults: suite)
        let created = BearyCoreTestHelpers.ms(year: 2025, month: 10, day: 30, calendar: calendar)
        let first = store.add(originEntryId: "b_6", body: "别丢我", createdAtMs: created, calendar: calendar)!
        let mainKey = "beary.pastSelf.v1.-1"
        // 模拟损坏：主 key 写进解不出的字节。
        suite.set(Data("坏了".utf8), forKey: mainKey)
        if case .corrupt = store.loadOutcome() {} else {
            XCTFail("损坏的存储应判为 corrupt")
        }
        XCTAssertTrue(store.isStoreCorrupt)
        // 新增被拒，且原因可区分（不是“已有等待中”也不是“已满”）。
        XCTAssertNil(store.add(originEntryId: "b_5", body: "新一句", createdAtMs: created, calendar: calendar))
        XCTAssertEqual(store.lastRejection, .storeCorrupt)
        // 其余写路径同样不覆盖：原始坏字节原样保留。
        XCTAssertFalse(store.revoke(messageId: first.id, nowMs: created, today: "2026-01-01"))
        store.mergeServerRows([first])
        store.replaceLocalRow(localId: first.id, with: first)
        store.removeLocalRow(id: first.id)
        XCTAssertEqual(suite.data(forKey: mainKey), Data("坏了".utf8))
        suite.removePersistentDomain(forName: "beary.pastself.tests")
    }

    func testMergeIntoEmptyStoreImportsServerRows() throws {
        // 回炉：空库（.empty）与损坏（.corrupt）走不同路——空库时服务端
        // 行能正常合进来（新设备首次同步从服务端拉回留话），损坏时才拦。
        let suite = UserDefaults(suiteName: "beary.pastself.tests")!
        suite.removePersistentDomain(forName: "beary.pastself.tests")
        let store = PastSelfStore(userId: 94, defaults: suite)
        let created = BearyCoreTestHelpers.ms(year: 2025, month: 10, day: 30, calendar: calendar)
        if case .empty = store.loadOutcome() {} else {
            XCTFail("空库应判为 empty")
        }
        var serverRow = message(id: "ps_s1", chain: "b_2", createdMs: created, deliverOn: "2026-10-30")
        serverRow.authorId = 94
        store.mergeServerRows([serverRow])
        XCTAssertEqual(store.loadAll().map { $0.id }, ["ps_s1"])
        suite.removePersistentDomain(forName: "beary.pastself.tests")
    }

    func testMergeDoesNotRetrimRestoredRows() throws {
        // 合并路径跳过裁剪：本地 100 行（50 条链 × 新旧两行已送达）+ 服务端
        // 下发 101 行，合并后 201 行已超 200 上限；旧行为是 merge 末尾的
        // save 立刻裁掉最旧可丢行（local-0-0），恢复不持久；新行为是
        // 合并跳过裁剪，刚拉回的行全留下来，等下次本地新增时再裁。
        let suite = UserDefaults(suiteName: "beary.pastself.tests")!
        suite.removePersistentDomain(forName: "beary.pastself.tests")
        let store = PastSelfStore(userId: 91, defaults: suite)
        let base = BearyCoreTestHelpers.ms(year: 2020, month: 1, day: 1, calendar: calendar)
        var local: [PastSelfMessage] = []
        for chain in 0..<50 {
            for j in 0..<2 {
                var row = message(id: "local-\(chain)-\(j)", chain: "c\(chain)",
                                  createdMs: base + (chain * 2 + j) * 86_400_000, deliverOn: "2020-01-01")
                row.authorId = 91
                local.append(row)
            }
        }
        suite.set(try JSONEncoder().encode(local), forKey: "beary.pastSelf.v1.-1")
        var server: [PastSelfMessage] = []
        for chain in 0..<50 {
            for j in 0..<2 {
                var row = message(id: "srv-\(chain)-\(j)", chain: "d\(chain)",
                                  createdMs: base + (100 + chain * 2 + j) * 86_400_000, deliverOn: "2020-01-01")
                row.authorId = 91
                server.append(row)
            }
        }
        var last = message(id: "srv-50-0", chain: "d50", createdMs: base + 200 * 86_400_000, deliverOn: "2020-01-01")
        last.authorId = 91
        server.append(last)
        store.mergeServerRows(server)
        let ids = store.loadAll().map { $0.id }
        XCTAssertEqual(ids.count, 201)
        XCTAssertTrue(ids.contains("local-0-0"))
        XCTAssertTrue(ids.contains("srv-0-0"))
        XCTAssertEqual(store.takeTrimmedCount(), 0)
        suite.removePersistentDomain(forName: "beary.pastself.tests")
    }

    func testTrimKeepsLocalOnlyDeliveredAndReportsCount() throws {
        // 真丢口径：一条已送达但从未同步过的本地留话（localOnly），若不是
        // 链最新，旧裁剪会把它裁掉且服务端从未见过它、永久丢失；新口径下
        // 它永不参与淘汰，裁剪改裁最旧的已同步可丢行；裁剪计数可供调用方
        // 读一次、给一次提示（takeTrimmedCount 读后清零）。
        let suite = UserDefaults(suiteName: "beary.pastself.tests")!
        suite.removePersistentDomain(forName: "beary.pastself.tests")
        let store = PastSelfStore(userId: 90, defaults: suite)
        let base = BearyCoreTestHelpers.ms(year: 2020, month: 1, day: 1, calendar: calendar)
        var rows: [PastSelfMessage] = []
        var idx = 0
        func delivered(id: String, chain: String, localOnly: Bool) -> PastSelfMessage {
            var row = message(id: id, chain: chain, createdMs: base + idx * 86_400_000, deliverOn: "2020-01-01")
            row.authorId = 90
            row.localOnly = localOnly
            idx += 1
            return row
        }
        rows.append(delivered(id: "old-local", chain: "c0", localOnly: true))
        rows.append(delivered(id: "c0-new", chain: "c0", localOnly: false))
        for chain in 1..<100 {
            rows.append(delivered(id: "c\(chain)-old", chain: "c\(chain)", localOnly: false))
            rows.append(delivered(id: "c\(chain)-new", chain: "c\(chain)", localOnly: false))
        }
        rows.append(delivered(id: "c100-only", chain: "c100", localOnly: false))
        XCTAssertEqual(rows.count, 201)
        suite.set(try JSONEncoder().encode(rows), forKey: "beary.pastSelf.v1.-1")
        let added = store.add(originEntryId: "b_new", body: "新一句",
                              createdAtMs: BearyCoreTestHelpers.ms(year: 2026, month: 1, day: 1, calendar: calendar), calendar: calendar)
        XCTAssertNotNil(added)
        let ids = store.loadAll().map { $0.id }
        XCTAssertEqual(ids.count, 200)
        // 未同步的已送达旧行保住了；改裁最旧的两条已同步可丢行。
        XCTAssertTrue(ids.contains("old-local"))
        XCTAssertFalse(ids.contains("c1-old"))
        XCTAssertFalse(ids.contains("c2-old"))
        XCTAssertEqual(store.takeTrimmedCount(), 2)
        XCTAssertEqual(store.takeTrimmedCount(), 0)
        suite.removePersistentDomain(forName: "beary.pastself.tests")
    }

    func testBackupKeepsLastGoodAndRestores() throws {
        // 审计新一轮 05：每次成功写入前，上一份好数据进独立备份 key；
        // 主 key 损坏后可从备份恢复，无备份时恢复失败、主 key 不动。
        let suite = UserDefaults(suiteName: "beary.pastself.tests")!
        suite.removePersistentDomain(forName: "beary.pastself.tests")
        let store = PastSelfStore(userId: 96, defaults: suite)
        let created = BearyCoreTestHelpers.ms(year: 2025, month: 10, day: 30, calendar: calendar)
        let first = store.add(originEntryId: "b_4", body: "第一句", createdAtMs: created, calendar: calendar)!
        // 首写无旧数据，备份 key 还是空的。
        XCTAssertNil(suite.data(forKey: "beary.pastSelf.v1.-1.bak"))
        XCTAssertNotNil(store.add(originEntryId: "b_3", body: "第二句", createdAtMs: created, calendar: calendar))
        // 第二次写入前，上一份好数据（只有第一句）已进备份 key。
        let backup = try XCTUnwrap(BearyStoreSchema.decodeArrayStrict(PastSelfMessage.self, from: suite.data(forKey: "beary.pastSelf.v1.-1.bak")!, decoder: JSONDecoder()))
        XCTAssertEqual(backup.map { $0.id }, [first.id])
        // 主 key 损坏 → 从备份恢复，回到上一份好数据；损坏后新写被拒，备份不被坏数据污染。
        suite.set(Data("坏了".utf8), forKey: "beary.pastSelf.v1.-1")
        XCTAssertNil(store.add(originEntryId: "b_2", body: "第三句", createdAtMs: created, calendar: calendar))
        XCTAssertTrue(store.restoreFromBackup())
        XCTAssertEqual(store.loadAll().map { $0.id }, [first.id])
        // 无备份时恢复失败，主 key 原样不动（单桶：先清掉备份 key）。
        suite.removeObject(forKey: "beary.pastSelf.v1.-1.bak")
        suite.set(Data("坏了".utf8), forKey: "beary.pastSelf.v1.-1")
        XCTAssertFalse(PastSelfStore(userId: 95, defaults: suite).restoreFromBackup())
        XCTAssertEqual(suite.data(forKey: "beary.pastSelf.v1.-1"), Data("坏了".utf8))
        suite.removePersistentDomain(forName: "beary.pastself.tests")
    }

    func testMessageDecoding() throws {
        let json = """
        {"id":"ps_1","origin_entry_id":"b_1","chain_id":"b_1","author_id":1,"body":"少熬一点夜",
        "created_at":1761780000000,"deliver_on":"2026-10-30","revoked_at":null,"reply_to_message_id":null}
        """
        // PastSelfMessage 用显式 snake_case CodingKeys，与 convertFromSnakeCase
        // 叠加会 keyNotFound；产品侧 PastSelf 三个端点同样走 plain 解码器
        // （BearyAPI.pastSelfDecoder），此处与产品口径一致。共享的
        // bearyDecoder() 本身不动（其余类型依赖 convert 策略）。
        let decoded = try JSONDecoder().decode(PastSelfMessage.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.originEntryId, "b_1")
        XCTAssertEqual(decoded.body, "少熬一点夜")
        XCTAssertEqual(decoded.createdAtMs, 1761780000000)
        XCTAssertEqual(decoded.deliverOn, "2026-10-30")
        XCTAssertFalse(decoded.localOnly)
    }

    func testAddAssignsStableClientRequestId() throws {
        // #37 完整修复：创建本地行时生成稳定客户端请求 ID，随行持久化；
        // 重读后仍是同一个，两行 ID 不同。
        let suite = UserDefaults(suiteName: "beary.pastself.tests")!
        suite.removePersistentDomain(forName: "beary.pastself.tests")
        let store = PastSelfStore(userId: 90, defaults: suite)
        let created = BearyCoreTestHelpers.ms(year: 2025, month: 10, day: 30, calendar: calendar)
        let first = store.add(originEntryId: "b_7", body: "第一句", createdAtMs: created, calendar: calendar)!
        let reqId = first.clientRequestId
        XCTAssertNotNil(reqId)
        XCTAssertFalse(reqId!.isEmpty)
        XCTAssertEqual(PastSelfStore(userId: 90, defaults: suite).loadAll().first?.clientRequestId, reqId)
        let second = store.add(originEntryId: "b_8", body: "第二句", createdAtMs: created, calendar: calendar)!
        XCTAssertNotEqual(second.clientRequestId, reqId)
        suite.removePersistentDomain(forName: "beary.pastself.tests")
    }

    func testEnsureClientRequestIdBackfillsOldRow() throws {
        // #37 完整修复：本支之前创建的老行没有 client_req；同步时现生成
        // 一个并落盘，之后所有重试都复用它，重启后不变。
        let suite = UserDefaults(suiteName: "beary.pastself.tests")!
        suite.removePersistentDomain(forName: "beary.pastself.tests")
        let store = PastSelfStore(userId: 90, defaults: suite)
        let oldJson = """
        [{"id":"ps_old","origin_entry_id":"b_7","chain_id":"b_7","author_id":90,"body":"老行","created_at":1761780000000,"deliver_on":"2026-10-30","revoked_at":null,"reply_to_message_id":null,"local_only":true}]
        """
        suite.set(Data(oldJson.utf8), forKey: "beary.pastSelf.v1.-1")
        XCTAssertNil(store.loadAll().first?.clientRequestId)
        let first = store.ensureClientRequestId(forLocalId: "ps_old")
        XCTAssertNotNil(first)
        XCTAssertFalse(first!.isEmpty)
        XCTAssertEqual(store.ensureClientRequestId(forLocalId: "ps_old"), first)
        XCTAssertEqual(store.loadAll().first?.clientRequestId, first)
        XCTAssertNil(store.ensureClientRequestId(forLocalId: "ps_missing"))
        suite.removePersistentDomain(forName: "beary.pastself.tests")
    }

    func testMergeAdoptsLocalOnlyRowByClientRequestId() throws {
        // #37 完整修复：创建回包丢了时本地 ps_… 行仍 localOnly；下次同步
        // 拉回带同一 client_req 的服务端行时，本地行认领服务端 id，只留
        // 一行、不再重推；本地已撤回标记保留，待同步补推撤回。
        let suite = UserDefaults(suiteName: "beary.pastself.tests")!
        suite.removePersistentDomain(forName: "beary.pastself.tests")
        let store = PastSelfStore(userId: 90, defaults: suite)
        let created = BearyCoreTestHelpers.ms(year: 2025, month: 10, day: 30, calendar: calendar)
        let local = store.add(originEntryId: "b_7", body: "待同步句", createdAtMs: created, calendar: calendar)!
        XCTAssertTrue(store.revoke(messageId: local.id, nowMs: created, today: "2026-01-01"))
        let serverRow = PastSelfMessage(id: "42", originEntryId: "b_7", chainId: "b_7", authorId: 90, body: "待同步句",
                                        createdAtMs: created, deliverOn: "2026-10-30", revokedAtMs: nil,
                                        replyToMessageId: nil, clientRequestId: local.clientRequestId, localOnly: false)
        store.mergeServerRows([serverRow])
        let rows = store.loadAll()
        XCTAssertEqual(rows.map { $0.id }, ["42"])
        XCTAssertFalse(rows.first?.localOnly ?? true)
        XCTAssertEqual(rows.first?.revokedAtMs, created)
        XCTAssertFalse(rows.first?.revokeSynced ?? true)
        suite.removePersistentDomain(forName: "beary.pastself.tests")
    }

    func testMergeByClientRequestIdIgnoresContentMismatch() throws {
        // #37 完整修复：请求 ID 是创建时唯一确定的键，不依赖正文；服务端
        // 保证同一（作者，client_req）只对应一行，故正文不同仍认领——
        // 三元组兜底（#1923）才看正文。
        let suite = UserDefaults(suiteName: "beary.pastself.tests")!
        suite.removePersistentDomain(forName: "beary.pastself.tests")
        let store = PastSelfStore(userId: 90, defaults: suite)
        let created = BearyCoreTestHelpers.ms(year: 2025, month: 10, day: 30, calendar: calendar)
        let local = store.add(originEntryId: "b_7", body: "甲", createdAtMs: created, calendar: calendar)!
        let serverRow = PastSelfMessage(id: "43", originEntryId: "b_7", chainId: "b_7", authorId: 90, body: "乙",
                                        createdAtMs: created, deliverOn: "2026-10-30", revokedAtMs: nil,
                                        replyToMessageId: nil, clientRequestId: local.clientRequestId, localOnly: false)
        store.mergeServerRows([serverRow])
        let rows = store.loadAll()
        XCTAssertEqual(rows.map { $0.id }, ["43"])
        XCTAssertEqual(rows.first?.body, "乙")
        XCTAssertFalse(rows.first?.localOnly ?? true)
        suite.removePersistentDomain(forName: "beary.pastself.tests")
    }

    func testClientRequestIdDecodesFromServerJson() throws {
        // #37 完整修复：服务端回包带 client_req 时解出它；老服务端回包
        // 没有该字段时解为 nil，不报错（部署前后都兼容）。
        let withReq = """
        {"id":"42","origin_entry_id":"b_1","chain_id":"b_1","author_id":90,"body":"一句","created_at":1761780000000,"deliver_on":"2026-10-30","revoked_at":null,"reply_to_message_id":null,"client_req":"550e8400-e29b-41d4-a716-446655440000"}
        """
        let decoded = try JSONDecoder().decode(PastSelfMessage.self, from: Data(withReq.utf8))
        XCTAssertEqual(decoded.clientRequestId, "550e8400-e29b-41d4-a716-446655440000")
        let withoutReq = """
        {"id":"42","origin_entry_id":"b_1","chain_id":"b_1","author_id":90,"body":"一句","created_at":1761780000000,"deliver_on":"2026-10-30","revoked_at":null,"reply_to_message_id":null}
        """
        XCTAssertNil(try JSONDecoder().decode(PastSelfMessage.self, from: Data(withoutReq.utf8)).clientRequestId)
    }
}

// ===== 秒开-网络层：API 专用会话配置 =====
// 只断言配置本身（连接复用口径 + 账号无关缓存关闭 + 共享 cookie 桶），
// 不发真实网络；BearyAPI.swift 本就编进测试包，BearyNetwork 配置
// 不依赖 NativeCommon，故测试目标无需新增文件。
final class BearyNetworkTests: XCTestCase {
    func testDedicatedSessionConfig() {
        let session = BearyAPI.makeDedicatedSession()
        XCTAssertEqual(session.configuration.httpMaximumConnectionsPerHost, 6)
        XCTAssertNil(session.configuration.urlCache)
        XCTAssertTrue(session.configuration.httpCookieStorage === HTTPCookieStorage.shared)
        XCTAssertTrue(session.configuration.httpShouldSetCookies)
    }
}

// ===== 第 7 轮 #7：会话列表 A→B→A 快切，旧请求回包过期判定 =====
// 只比账号 ID 的旧口径下，A→B→A 后旧 A 请求回包时账号 ID 再次相等，
// 会通过校验、把过期会话写回新列表；本测试用可控的代次推进复现：
// 不发真实网络，只推进 (账号 ID, authEpoch) 这一对判定输入——
// 旧请求发起时捕获 (A, 5)，切到 B 再切回 A 后当前为 (A, 7)，
// 账号 ID 相同但代次已变，判定必须为过期。
final class BearyAccountLoadStalenessTests: XCTestCase {
    func testSameAccountSameEpochIsFresh() {
        XCTAssertFalse(BearyAPI.isStaleAccountLoad(requestAccountId: 1, requestEpoch: 5, currentAccountId: 1, currentEpoch: 5))
    }

    func testAccountChangedIsStale() {
        XCTAssertTrue(BearyAPI.isStaleAccountLoad(requestAccountId: 1, requestEpoch: 5, currentAccountId: 2, currentEpoch: 6))
    }

    func testABABackToAWithAdvancedEpochIsStale() {
        // 复现：A 发起加载 (A, epoch 5) 后切到 B (epoch 6)，再切回 A (epoch 7)；
        // 旧 A 请求此时回包——账号 ID 再次相等（旧口径会放行），代次不等必须丢弃。
        let requestAccountId = 1
        let requestEpoch = 5
        let currentAccountId = 1
        let currentEpoch = 7
        XCTAssertEqual(currentAccountId, requestAccountId, "旧口径只比账号 ID：此时相等，会误放行旧回包")
        XCTAssertTrue(BearyAPI.isStaleAccountLoad(requestAccountId: requestAccountId, requestEpoch: requestEpoch, currentAccountId: currentAccountId, currentEpoch: currentEpoch))
    }

    func testLoggedOutIsStale() {
        XCTAssertTrue(BearyAPI.isStaleAccountLoad(requestAccountId: 1, requestEpoch: 5, currentAccountId: nil, currentEpoch: 6))
    }
}

// ===== 审计三轮第 18 项：损坏与恢复路径回归测试（PR #1037 / #1034 / #1039 / #1043 / #1045）=====
// 覆盖：草稿损坏保护（#1037）、回收站编解码往返（#1034）、离线同步写盘失败
// （#1039）、导出缺失游标（#1043）、切号后置顶状态（#1045）。
// 测试 target 不带宿主 App：为编进被测生产文件，本 PR 把 BearyDraftFiles.swift、
// BearyEntrySync.swift、BearyDiaryPin.swift 加进 BearyCoreTests target（与
// BearyAPI.swift 同款做法，见 project.pbxproj）；其余生产文件不动。
// 上述三文件在 App target 内依赖的 SessionManager / DiagFile 不进测试
// target，原因：SessionManager 是登录中枢（signOut 时清十余个缓存与页面类型），
// 整文件编进测试包会把近全 App 拖进来；DiagFile 在 SceneDelegate.swift 内，
// 同样整文件进包即近全 App。故本节给这两个符号各立一个最小测试替身，
// 只镜像被测文件实际用到的 API 口径：
//   - SessionManager.shared.currentUser（MeUser?，可写；生产侧为 private(set)，
//     测试直接赋值模拟切号——替身口径与生产不一致时，被测文件随替身一起
//     编译失败，不会静默通过）；
//   - DiagFile.mark(_:)（空实现；被测路径只在有残留旧图时记诊断日志）。
// 2026-12-09 置顶改最多 3 篇：BearyDiaryPin 的替换确认（confirmReplacement）
// 已删，BearyConfirmSheet 替身随之撤掉（生产侧不再依赖它）。
// BearyBeijingDay 已是独立文件且已编进测试包（第四轮审计 17），不用替身。
// 2026-11-10 变基适配（主线已变，被测口径以现行主线为准）：#933 把 saveDay /
// commitFullSync / TrashSyncStore.saveAll 由 Result 改成 Bool；#941 起回收站
// 写盘代际先记后写（失败也 +1）；#1069 全量提交改 staging 换盘，旧日文件留
// 空数组不删除；#1079 备份失败不再落回 corruptStore，改走 partialSaveFailed；
// #1046 置顶替换确认改走 BearyConfirmSheet.show。原注 #1037 / #1039 / #1045
// 未合入（分别被 #1079、#941、#975 覆盖），此处测的是现行主线的同款行为。
// 替身行为不参与任何断言；生产侧改了这些 API 的签名，被测文件在测试包内
// 编译即失败（大声失败，非静默通过）。
// 未覆盖（诚实说明）：
//   - #1043 的 fetchScopePage 是 BearySettingsViewController 的 private 方法，
//     整页编进测试包不现实；此处只 pin 住它两道 guard 依赖的模型契约
//     （缺 entries 键解成 nil、末条缺 createdAt 解成 nil），保证 guard
//     不被未来的解码改动悄悄架空；
//   - #1039 的 syncedAccountIdThisLaunch / trashSyncedAccountIdThisLaunch
//     只在联网全量同步的成功分支里置位，无网测不到；此处测作为其门控的
//     store 层 Bool 契约（失败即 false、旧快照保留；回收站代际先记后写，
//     失败也 +1，见 #941）。
// 所有落盘测试都用测试专用账号 id（987xxx），只读写测试运行器自己沙箱的
// Application Support，不碰用户真实数据目录；用完即删。

// MARK: - 第 18 项测试替身（test doubles，见节首说明）

/// 生产 SessionManager（SessionManager.swift，不进测试 target）的最小口径：
/// 只含 BearyEntrySync / BearyDiaryPin / BearyDraftFiles / BearyDraftSync /
/// BearySharedEntryLoader 用到的 shared + currentUser + localAccountId +
/// hasPriorSession + identityResolved。localAccountId 须与生产值（-1）一致，
/// 否则本地桶迁移／同步守卫的测试走错桶。
/// 登录/切号/持久化等行为不在此替身内；测试直接置 currentUser 模拟切号。
final class SessionManager {
    static let shared = SessionManager()
    static let localAccountId = -1
    var currentUser: MeUser?
    /// 生产口径为钥匙串有存量账号；替身恒 false（从未登录游客），
    /// 地图游客读 -1 桶的守卫在测试里按游客口径走。
    var hasPriorSession = false
    /// 生产口径：身份已确认（登录成功／确认游客等）才 true，冷启动
    /// 未回包 false，展示读口此时回 nil 不冒充游客。替身默认 true
    /// （已确认游客，与用例置 currentUser=nil 模拟游客同口径）；
    /// 需要未确认态的用例直接置 false，置完须自行复位。
    var identityResolved = true
}

/// 生产 BearyPlusGate（BearyPlusGate.swift，不进测试 target）的最小口径：
/// BearyDiaryPin.isAtPinLimit 接统一门后需要 canUsePlusFeature。替身恒回
/// false（免费档），置顶上限测试按免费档口径断言。
/// freePinLimit 与生产 BearyPlusGate 限额表同值，改限额两处同步。
enum BearyPlusGate {
    static let freePinLimit = 3
    static func canUsePlusFeature(user: MeUser?) -> Bool { false }
}

/// 生产 DiagFile.mark（SceneDelegate.swift，不进测试 target）：被测路径只在
/// 有残留旧图时记一条诊断日志；替身空实现，不参与断言。
enum DiagFile {
    static func mark(_ stage: String) {}
}

// MARK: - 第 18 项测试辅助

private func bearyTestEntry(id: String, createdAt: Int?, title: String? = nil, images: [String]? = nil, visibility: String? = nil, pinned: Int? = nil) throws -> Entry {
    var dict: [String: Any] = ["id": id, "content": "正文 \(id)", "is_public": true]
    if let created = createdAt { dict["created_at"] = created }
    if let t = title { dict["title"] = t }
    if let imgs = images { dict["images"] = imgs }
    if let v = visibility { dict["visibility"] = v }
    if let p = pinned { dict["pinned"] = p }
    return try bearyDecoder().decode(Entry.self, from: JSONSerialization.data(withJSONObject: dict))
}

private func bearyTestUser(id: Int) throws -> MeUser {
    let me = try bearyDecoder().decode(MeResponse.self, from: Data("{\"user\":{\"id\":\(id)}}".utf8))
    return try XCTUnwrap(me.user)
}

// MARK: - 第 18 项用例 1：草稿损坏保护（#1037）

final class BearyDraftBackupTests: XCTestCase {
    private let draftTestUid = -1

    private var baseURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
    }

    private var storeURL: URL {
        baseURL.appendingPathComponent("beary_draft_v3_\(draftTestUid).json")
    }

    private var backupURLs: [URL] {
        let all = (try? FileManager.default.contentsOfDirectory(at: baseURL, includingPropertiesForKeys: nil)) ?? []
        return all.filter { $0.lastPathComponent.hasPrefix("beary_draft_v3_\(draftTestUid).json.corrupt-") }
    }

    private func cleanupDraftTestFiles() {
        // 先恢复目录权限（失败测试里改过），再删文件——删目录内文件要写权限。
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: baseURL.path)
        try? FileManager.default.removeItem(at: storeURL)
        for url in backupURLs { try? FileManager.default.removeItem(at: url) }
    }

    private func writeCorruptDraftStore() throws -> Data {
        // 用生产类型本身编码“好草稿”（与 saveAll 同款 JSONEncoder），再混一条
        // 坏数据拼成损坏库——文件里的好草稿保证是 BearyDraft 能解出的形状；
        // 写完当场自检：首条必须解出 BearyDraft，否则测试搭的库本身就不触发
        // “逐条恢复”分支（自检失败会在此报错，而不是在 loadAllResult 处误报）。
        let goodDraft = BearyDraft(draftId: "d_good", content: "good draft body", images: [], clientReq: "req-1", updatedAt: 1762000000, quoteImages: [], quoteDeleted: false)
        let goodObject = try JSONSerialization.jsonObject(with: JSONEncoder().encode(goodDraft))
        let bad: [String: Any] = ["__notADraft": true]
        let data = try JSONSerialization.data(withJSONObject: [goodObject, bad])
        try data.write(to: storeURL, options: .atomic)
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: storeURL)) as? [Any])
        XCTAssertEqual(raw.count, 2)
        let goodData = try JSONSerialization.data(withJSONObject: raw[0])
        let probe = try JSONDecoder().decode(BearyDraft.self, from: goodData)
        XCTAssertEqual(probe.draftId, "d_good")
        return data
    }

    func testPartialRecoveryAbortsWhenBackupFails() throws {
        let previousAccount = BearyDraftStore.currentAccountId
        defer { cleanupDraftTestFiles(); _ = BearyDraftStore.setAccount(previousAccount) }
        cleanupDraftTestFiles()
        _ = BearyDraftStore.setAccount(draftTestUid)
        let original = try writeCorruptDraftStore()
        // 备份写不进目录：备份失败（读权限还在，读库本身不受影响）。
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: baseURL.path)
        let result = BearyDraftStore.loadAllResult()
        guard case .failure(let error) = result else {
            XCTFail("expected failure when backup fails, got \(result)")
            return
        }
        // #1079（r19-A1）：备份失败不再落回 corruptStore，改走 partialSaveFailed，
        // 好草稿随失败带回（backupURL 为 nil，备份没建成）。
        guard case .partialSaveFailed(let drafts, let kept, let skipped, let backupURL) = error else {
            XCTFail("expected partialSaveFailed, got \(error)")
            return
        }
        XCTAssertNil(backupURL)
        XCTAssertEqual(kept, 1)
        XCTAssertEqual(skipped, 1)
        XCTAssertEqual(drafts.count, 1)
        XCTAssertEqual(drafts.first?.draftId, "d_good")
        XCTAssertNotNil(BearyDraftStore.lastLoadError)
        // 原文件不动：好草稿没被回写丢掉，坏条目仍在原文件里等下次恢复。
        XCTAssertEqual(try Data(contentsOf: storeURL), original)
        XCTAssertTrue(backupURLs.isEmpty)
        // 兼容口径：失败时 loadAll() 返回 []，但 lastLoadError 置标记。
        XCTAssertTrue(BearyDraftStore.loadAll().isEmpty)
        XCTAssertNotNil(BearyDraftStore.lastLoadError)
    }

    func testPartialRecoverySucceedsWhenBackupWorks() throws {
        let previousAccount = BearyDraftStore.currentAccountId
        defer { cleanupDraftTestFiles(); _ = BearyDraftStore.setAccount(previousAccount) }
        cleanupDraftTestFiles()
        _ = BearyDraftStore.setAccount(draftTestUid)
        let original = try writeCorruptDraftStore()
        let result = BearyDraftStore.loadAllResult()
        guard case .success(let drafts) = result else {
            XCTFail("expected success when backup works, got \(result)")
            return
        }
        XCTAssertEqual(drafts.count, 1)
        XCTAssertEqual(drafts.first?.draftId, "d_good")
        XCTAssertEqual(drafts.first?.content, "good draft body")
        XCTAssertNil(BearyDraftStore.lastLoadError)
        // 好数据已回写（坏条目出库），原损坏内容只留在备份里。
        guard let backup = backupURLs.first else {
            XCTFail("expected one backup file after recovery")
            return
        }
        XCTAssertEqual(backupURLs.count, 1)
        XCTAssertEqual(try Data(contentsOf: backup), original)
        let rewritten = try XCTUnwrap(BearyStoreSchema.decodeArrayStrict(BearyDraft.self, from: Data(contentsOf: storeURL), decoder: JSONDecoder()))
        XCTAssertEqual(rewritten.count, 1)
        XCTAssertEqual(rewritten.first?.draftId, "d_good")
    }

    // 151 反馈：游客首启身份未确认（accountId nil）时草稿保存恒失败。
    // 单桶口径下 nil 归一本地桶，保存与回读都必须成功。
    func testSaveDraftWithNilAccountUsesLocalBucket() {
        let previousAccount = BearyDraftStore.currentAccountId
        defer { cleanupDraftTestFiles(); _ = BearyDraftStore.setAccount(previousAccount) }
        cleanupDraftTestFiles()
        BearyDraftStore.currentAccountId = nil
        let draft = BearyDraft(draftId: "d_guest", content: "", images: [], clientReq: "req-guest", updatedAt: 1762000000, locationName: "竹根", quoteImages: [], quoteDeleted: false)
        XCTAssertTrue(BearyDraftStore.save(draft, forAccount: nil))
        XCTAssertEqual(BearyDraftStore.loadAll(forAccount: nil).first?.draftId, "d_guest")
        XCTAssertNotNil(BearyDraftImageStore.directory(forAccount: nil))
    }
}

// MARK: - 第 18 项用例 2：回收站编解码往返（#1034）

final class BearyTrashRoundtripTests: XCTestCase {
    private func trashRoundtrip(_ item: TrashItem) throws -> TrashItem {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(TrashItem.self, from: encoder.encode(item))
    }

    func testTrashItemRoundtripKeepsTitleAndImageKeys() throws {
        let item = TrashItem(id: "b_t1", content: "正文", createdAt: 1761000000000, publishAt: nil, deletedAt: 1762000000000, daysLeft: 30, published: nil, visibility: "public", title: "标题", imageKeys: ["k1", "k2"])
        let back = try trashRoundtrip(item)
        XCTAssertEqual(back.id, "b_t1")
        XCTAssertEqual(back.content, "正文")
        XCTAssertEqual(back.visibility, "public")
        XCTAssertEqual(back.title, "标题")
        XCTAssertEqual(back.imageKeys, ["k1", "k2"])
        XCTAssertEqual(back.daysLeft, 30)
    }

    func testTrashItemDecodesServerShape() throws {
        // 服务端 trash 行：图片 keys 在 "images" 键下（CodingKeys 配对）。
        let json = """
        {"id":"b_t2","content":"正文","created_at":1761000000000,"deleted_at":1762000000000,
        "days_left":30,"visibility":"friends","title":"标题","images":["k1","k2","k3"]}
        """
        let item = try bearyDecoder().decode(TrashItem.self, from: Data(json.utf8))
        XCTAssertEqual(item.title, "标题")
        XCTAssertEqual(item.imageKeys, ["k1", "k2", "k3"])
        XCTAssertEqual(item.visibility, "friends")
    }

    func testTrashItemNilFieldsStayNil() throws {
        // 旧缓存行无标题/图片：编解码不凭空补值。
        let item = TrashItem(id: "b_t3", content: nil, createdAt: nil, publishAt: nil, deletedAt: 1, daysLeft: 30)
        let back = try trashRoundtrip(item)
        XCTAssertNil(back.title)
        XCTAssertNil(back.imageKeys)
        XCTAssertNil(back.visibility)
    }

    func testPrependDeletedCarriesTitleImageKeysVisibility() throws {
        // #1034 全链路：删帖进桶 → 落盘 → 重读，标题/图片 keys/可见性都在。
        let uid = 987003
        let dir = try XCTUnwrap(BearyTrashSyncStore.accountDir(accountId: uid))
        defer { try? FileManager.default.removeItem(at: dir) }
        try? FileManager.default.removeItem(at: dir)
        let oldItem = TrashItem(id: "b_old", content: "旧篇", createdAt: 1761000000000, publishAt: nil, deletedAt: 1761000001000, daysLeft: 29, published: nil, visibility: "private", title: "旧标题", imageKeys: ["k0"])
        XCTAssertTrue(BearyTrashSyncStore.saveAll(accountId: uid, items: [oldItem]), "seed bucket")
        let entry = try bearyTestEntry(id: "b_pre1", createdAt: 1761000000000, title: "待删标题", images: ["k1", "k2"], visibility: "friends")
        BearyTrashSyncStore.prependDeleted(accountId: uid, entry: entry, retentionDays: 30)
        let items = try XCTUnwrap(BearyTrashSyncStore.loadAll(accountId: uid))
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items.first?.id, "b_pre1")
        XCTAssertEqual(items.first?.title, "待删标题")
        XCTAssertEqual(items.first?.imageKeys, ["k1", "k2"])
        XCTAssertEqual(items.first?.visibility, "friends")
        XCTAssertEqual(items.first?.daysLeft, 30)
        XCTAssertNotNil(items.first?.deletedAt)
        XCTAssertEqual(items.last?.id, "b_old")
    }

    func testPurgeExpiredLocalItems() throws {
        // 本地过期清理：超保留期清、未超留、deletedAt 缺失留；
        // deviceOnlyOnly 时服务端条目不动（登录桶口径）。
        let uid = 987013
        let dir = try XCTUnwrap(BearyTrashSyncStore.accountDir(accountId: uid))
        defer { try? FileManager.default.removeItem(at: dir) }
        try? FileManager.default.removeItem(at: dir)
        let nowMs = 1762000000000
        let dayMs = 24 * 3600 * 1000
        let expiredGuest = TrashItem(id: "b_exp", content: "expired", createdAt: nil, publishAt: nil, deletedAt: nowMs - 31 * dayMs, daysLeft: 0)
        let fresh = TrashItem(id: "b_fresh", content: "fresh", createdAt: nil, publishAt: nil, deletedAt: nowMs - 29 * dayMs, daysLeft: 1)
        let noDeletedAt = TrashItem(id: "b_nodate", content: "nodate", createdAt: nil, publishAt: nil, deletedAt: nil, daysLeft: nil)
        let expiredServer = TrashItem(id: "b_srv", content: "server", createdAt: nil, publishAt: nil, deletedAt: nowMs - 31 * dayMs, daysLeft: 0)
        let expiredDeviceOnly = TrashItem(id: "b_dev", content: "device", createdAt: nil, publishAt: nil, deletedAt: nowMs - 31 * dayMs, daysLeft: 0, isDeviceOnly: true)
        XCTAssertTrue(BearyTrashSyncStore.saveAll(accountId: uid, items: [expiredGuest, fresh, noDeletedAt, expiredServer, expiredDeviceOnly]), "seed bucket")
        // 登录桶口径：只清只留本机过期条目，服务端过期条目留待服务端真删。
        let keptLogin = try XCTUnwrap(BearyTrashSyncStore.purgeExpiredLocalItems(accountId: uid, retentionDays: 30, deviceOnlyOnly: true, nowMs: nowMs))
        XCTAssertEqual(Set(keptLogin.map { $0.id }), ["b_exp", "b_fresh", "b_nodate", "b_srv"])
        // 游客桶口径：整桶按 30 天清；90 天保留期下 31 天前的条目不清。
        let keptPlus = try XCTUnwrap(BearyTrashSyncStore.purgeExpiredLocalItems(accountId: uid, retentionDays: 90, deviceOnlyOnly: false, nowMs: nowMs))
        XCTAssertEqual(Set(keptPlus.map { $0.id }), ["b_exp", "b_fresh", "b_nodate", "b_srv"])
        let keptGuest = try XCTUnwrap(BearyTrashSyncStore.purgeExpiredLocalItems(accountId: uid, retentionDays: 30, deviceOnlyOnly: false, nowMs: nowMs))
        XCTAssertEqual(Set(keptGuest.map { $0.id }), ["b_fresh", "b_nodate"])
        // 落盘已清（重读一致），无桶回 nil。
        XCTAssertEqual(Set((BearyTrashSyncStore.loadAll(accountId: uid) ?? []).map { $0.id }), ["b_fresh", "b_nodate"])
        try? FileManager.default.removeItem(at: dir)
        XCTAssertNil(BearyTrashSyncStore.purgeExpiredLocalItems(accountId: 987014, retentionDays: 30, deviceOnlyOnly: false, nowMs: nowMs))
    }
}

// MARK: - 第 18 项用例 3：离线同步写盘失败（#1039）

final class BearySyncWriteResultTests: XCTestCase {
    func testSaveDaySuccessRoundtrip() throws {
        let uid = 987002
        let dir = try XCTUnwrap(BearyEntrySyncStore.accountDir(accountId: uid))
        defer { try? FileManager.default.removeItem(at: dir) }
        try? FileManager.default.removeItem(at: dir)
        let entry = try bearyTestEntry(id: "b_day1", createdAt: 1761000000000)
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: uid, dayKey: "2026-10-21", entries: [entry]), "saveDay")
        XCTAssertEqual(BearyEntrySyncStore.loadDay(accountId: uid, dayKey: "2026-10-21")?.map { $0.id }, ["b_day1"])
    }

    func testSaveDayFailureWhenDirectoryBlocked() throws {
        let uid = 987012
        let dir = try XCTUnwrap(BearyEntrySyncStore.accountDir(accountId: uid))
        defer { try? FileManager.default.removeItem(at: dir) }
        try? FileManager.default.removeItem(at: dir)
        // 用普通文件占住目录位：建目录失败 → saveDay 回 failure，不写盘。
        _ = FileManager.default.createFile(atPath: dir.path, contents: Data("block".utf8))
        let entry = try bearyTestEntry(id: "b_day2", createdAt: 1761000000000)
        XCTAssertFalse(BearyEntrySyncStore.saveDay(accountId: uid, dayKey: "2026-10-21", entries: [entry]), "directory blocked by file")
        XCTAssertNil(BearyEntrySyncStore.loadDay(accountId: uid, dayKey: "2026-10-21"))
    }

    func testSaveDayFailureKeepsOldSnapshot() throws {
        let uid = 987042
        let dir = try XCTUnwrap(BearyEntrySyncStore.accountDir(accountId: uid))
        let dayURL = try XCTUnwrap(BearyEntrySyncStore.dayFileURL(accountId: uid, dayKey: "2026-10-21"))
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path); try? FileManager.default.removeItem(at: dir) }
        try? FileManager.default.removeItem(at: dir)
        let oldEntry = try bearyTestEntry(id: "b_old", createdAt: 1761000000000)
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: uid, dayKey: "2026-10-21", entries: [oldEntry]), "seed old day file")
        let oldData = try Data(contentsOf: dayURL)
        // 目录只读：原子写建不出临时文件 → failure，旧日文件原样保留。
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        let newEntry = try bearyTestEntry(id: "b_new", createdAt: 1761000000000)
        XCTAssertFalse(BearyEntrySyncStore.saveDay(accountId: uid, dayKey: "2026-10-21", entries: [newEntry]), "read-only directory")
        XCTAssertEqual(try Data(contentsOf: dayURL), oldData)
        XCTAssertEqual(BearyEntrySyncStore.loadDay(accountId: uid, dayKey: "2026-10-21")?.map { $0.id }, ["b_old"])
    }

    func testCommitFullSyncSuccessEmptiesStaleDays() throws {
        let uid = 987022
        let dir = try XCTUnwrap(BearyEntrySyncStore.accountDir(accountId: uid))
        defer { try? FileManager.default.removeItem(at: dir) }
        try? FileManager.default.removeItem(at: dir)
        let staleURL = dir.appendingPathComponent("2026-10-20.json")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("[]".utf8).write(to: staleURL)
        let entry = try bearyTestEntry(id: "b_c1", createdAt: 1761000000000)
        XCTAssertTrue(BearyEntrySyncStore.commitFullSync(accountId: uid, grouped: ["2026-10-21": [entry]]), "commit")
        // #1069 staging 换盘：旧日文件不删除，留空数组占位（loadDay 读到 []）。
        XCTAssertTrue(FileManager.default.fileExists(atPath: staleURL.path))
        XCTAssertEqual(BearyEntrySyncStore.loadDay(accountId: uid, dayKey: "2026-10-20")?.count, 0)
        XCTAssertEqual(BearyEntrySyncStore.loadDay(accountId: uid, dayKey: "2026-10-21")?.map { $0.id }, ["b_c1"])
    }

    func testCommitFullSyncRecoversWhenLiveDirBlockedByFile() throws {
        let uid = 987032
        let dir = try XCTUnwrap(BearyEntrySyncStore.accountDir(accountId: uid))
        let backup = try XCTUnwrap(BearyEntrySyncStore.backupDir(accountId: uid))
        let staging = try XCTUnwrap(BearyEntrySyncStore.stagingDir(accountId: uid))
        defer {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.removeItem(at: backup)
            try? FileManager.default.removeItem(at: staging)
        }
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.removeItem(at: backup)
        try? FileManager.default.removeItem(at: staging)
        _ = FileManager.default.createFile(atPath: dir.path, contents: Data("block".utf8))
        let entry = try bearyTestEntry(id: "b_c2", createdAt: 1761000000000)
        // #1069 staging 换盘：活盘路径被文件占住也不失败——换盘时旧文件搬进 .bak，新日照常落盘。
        XCTAssertTrue(BearyEntrySyncStore.commitFullSync(accountId: uid, grouped: ["2026-10-21": [entry]]), "live dir blocked by file recovers via swap")
        XCTAssertEqual(BearyEntrySyncStore.loadDay(accountId: uid, dayKey: "2026-10-21")?.map { $0.id }, ["b_c2"])
        XCTAssertEqual(try? Data(contentsOf: backup), Data("block".utf8))
    }

    func testTrashSaveAllFailureKeepsOldSnapshotAndBumpsGeneration() throws {
        let uid = 987013
        let dir = try XCTUnwrap(BearyTrashSyncStore.accountDir(accountId: uid))
        let fileURL = try XCTUnwrap(BearyTrashSyncStore.fileURL(accountId: uid))
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path); try? FileManager.default.removeItem(at: dir) }
        try? FileManager.default.removeItem(at: dir)
        let oldItem = TrashItem(id: "b_old", content: "旧快照", createdAt: 1761000000000, publishAt: nil, deletedAt: 1762000000000, daysLeft: 30, published: nil, visibility: "public", title: "旧标题", imageKeys: ["k9"])
        XCTAssertTrue(BearyTrashSyncStore.saveAll(accountId: uid, items: [oldItem]), "seed old snapshot")
        let oldData = try Data(contentsOf: fileURL)
        let generationBefore = BearyTrashSyncStore.currentWriteSequence()
        // 目录只读：写失败、旧 trash.json 原样保留；写盘代际先记后写（#941），失败也 +1。
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        XCTAssertFalse(BearyTrashSyncStore.saveAll(accountId: uid, items: []), "read-only directory")
        XCTAssertEqual(try Data(contentsOf: fileURL), oldData)
        XCTAssertEqual(BearyTrashSyncStore.currentWriteSequence(), generationBefore + 1)
        XCTAssertEqual(BearyTrashSyncStore.loadAll(accountId: uid)?.map { $0.id }, ["b_old"])
    }

    func testTrashSaveAllSuccessBumpsGeneration() throws {
        let uid = 987023
        let dir = try XCTUnwrap(BearyTrashSyncStore.accountDir(accountId: uid))
        defer { try? FileManager.default.removeItem(at: dir) }
        try? FileManager.default.removeItem(at: dir)
        let generationBefore = BearyTrashSyncStore.currentWriteSequence()
        XCTAssertTrue(BearyTrashSyncStore.saveAll(accountId: uid, items: []), "save empty bucket")
        XCTAssertEqual(BearyTrashSyncStore.currentWriteSequence(), generationBefore + 1)
        XCTAssertEqual(BearyTrashSyncStore.loadAll(accountId: uid)?.count, 0)
    }
}

// MARK: - 第 18 项用例 4：导出缺失游标（#1043，模型契约层）

final class BearyExportCursorTests: XCTestCase {
    func testEntryListWithoutEntriesKeyDecodesToNilNotEmpty() throws {
        // #1043 第一道 guard 认的是“键缺失”：缺 entries 键必须解成 nil，
        // 不能默认成 []——否则“空页”与“回包结构异常”无法区分，guard 恒不触发。
        let list = try bearyDecoder().decode(EntryList.self, from: Data("{\"mailbox_count\":0,\"trash_count\":0}".utf8))
        XCTAssertNil(list.entries)
    }

    func testEntryListWithEmptyEntriesIsEmptyPage() throws {
        // 对照：entries 键在、数组为空，是合法空页（与缺失不同）。
        let list = try bearyDecoder().decode(EntryList.self, from: Data("{\"entries\":[]}".utf8))
        XCTAssertEqual(list.entries?.count, 0)
    }

    func testEntryWithoutCreatedAtDecodesToNil() throws {
        let entry = try bearyTestEntry(id: "b_nocursor", createdAt: nil)
        XCTAssertNil(entry.createdAt)
    }

    func testFullPageWithLastEntryMissingCreatedAt() throws {
        // 满 50 条且末条缺 createdAt：正是 #1043 第二道 guard 匹配的形状——
        // 末条无游标，无法续翻，不得按完整页收尾。
        var dicts: [[String: Any]] = []
        for i in 0..<50 {
            var d: [String: Any] = ["id": "b_p\(i)", "content": "第\(i)篇", "created_at": 1761000000000 + i * 1000, "is_public": true]
            if i == 49 { d.removeValue(forKey: "created_at") }
            dicts.append(d)
        }
        let entries = try bearyDecoder().decode([Entry].self, from: JSONSerialization.data(withJSONObject: dicts))
        XCTAssertEqual(entries.count, 50)
        XCTAssertNotNil(entries.first?.createdAt)
        XCTAssertNil(entries.last?.createdAt)
    }
}

// MARK: - 第 18 项用例 5：切号后置顶状态（#1045）

final class BearyDiaryPinAccountTests: XCTestCase {
    private func setUser(_ id: Int?) throws {
        SessionManager.shared.currentUser = try id.map { try bearyTestUser(id: $0) }
    }

    private func clearPin(for userId: Int) throws {
        try setUser(userId)
        BearyDiaryPin.currentPinnedEntryIds = []
    }

    func testPinnedMemorySharedAcrossAccounts() throws {
        // 单桶：置顶记忆不认账号，切号/游客同一份。
        defer { try? clearPin(for: 1); SessionManager.shared.currentUser = nil }
        try setUser(1)
        BearyDiaryPin.currentPinnedEntryIds = ["b_pinA"]
        try setUser(27)
        XCTAssertEqual(BearyDiaryPin.currentPinnedEntryIds, ["b_pinA"])
        SessionManager.shared.currentUser = nil
        XCTAssertEqual(BearyDiaryPin.currentPinnedEntryIds, ["b_pinA"])
        BearyDiaryPin.noteEntries([try bearyTestEntry(id: "b_pinB", createdAt: 1761000000000, pinned: 1)])
        XCTAssertEqual(Set(BearyDiaryPin.currentPinnedEntryIds), ["b_pinA", "b_pinB"])
        BearyDiaryPin.notePinResult(entryId: "b_pinB", pinned: false)
        XCTAssertEqual(BearyDiaryPin.currentPinnedEntryIds, ["b_pinA"])
    }

    func testPinOwnershipSingleBucketIgnoresLoginState() throws {
        // 单桶：本地桶篇（authorId == -1）登录后仍是本人，
        // 不因登录反被判非本人；旧正号 + isMine 归一同样本人；
        // 他人正号无 isMine 仍非本人。
        defer { SessionManager.shared.currentUser = nil }
        try setUser(27)
        var local = try bearyTestEntry(id: "b_local", createdAt: 1761000000000)
        local.authorId = -1
        XCTAssertTrue(BearyDiaryPin.isOwn(local))
        var legacy = try bearyTestEntry(id: "b_legacy", createdAt: 1761000000000)
        legacy.authorId = 424242
        legacy.isMine = true
        XCTAssertTrue(BearyDiaryPin.isOwn(legacy))
        var other = try bearyTestEntry(id: "b_other", createdAt: 1761000000000)
        other.authorId = 424242
        other.isMine = false
        XCTAssertFalse(BearyDiaryPin.isOwn(other))
    }

    func testPinLimitCountsListAndMemoryTogether() throws {
        defer { try? clearPin(for: 1); SessionManager.shared.currentUser = nil }
        try setUser(1)
        // 列表里 2 篇置顶＋记忆里 1 篇（当前列表未含）＝ 3 篇，已满。
        BearyDiaryPin.currentPinnedEntryIds = ["b_mem"]
        let entries = [
            try bearyTestEntry(id: "b_a", createdAt: 1761000000000, pinned: 1),
            try bearyTestEntry(id: "b_b", createdAt: 1761000000000, pinned: 1),
            try bearyTestEntry(id: "b_c", createdAt: 1761000000000),
        ]
        XCTAssertEqual(BearyDiaryPin.pinnedCount(excluding: "b_c", in: entries), 3)
        XCTAssertTrue(BearyDiaryPin.isAtPinLimit(excluding: "b_c", in: entries))
        // 目标篇本身已置顶不计入：对已置顶篇取消置顶不限。
        XCTAssertFalse(BearyDiaryPin.isAtPinLimit(excluding: "b_a", in: entries))
        // 记忆清掉后只剩列表里 2 篇，未满。
        BearyDiaryPin.currentPinnedEntryIds = []
        XCTAssertEqual(BearyDiaryPin.pinnedCount(excluding: "b_c", in: entries), 2)
        XCTAssertFalse(BearyDiaryPin.isAtPinLimit(excluding: "b_c", in: entries))
        // 列表里出现的不置顶篇会把记忆里的同 id 清掉（另一台设备取消后不占名额）。
        BearyDiaryPin.currentPinnedEntryIds = ["b_a"]
        BearyDiaryPin.noteEntries([try bearyTestEntry(id: "b_a", createdAt: 1761000000000)])
        XCTAssertTrue(BearyDiaryPin.currentPinnedEntryIds.isEmpty)
    }
}

// MARK: - T3：搜索摘要优先命中词附近的句子
final class BearySearchSnippetTests: XCTestCase {

    func testStripTrailingPartialCoversEveryCutPosition() {
        // 记号 12 字里任一截断口都不留半截；完整记号与非记号前缀不动。
        XCTAssertEqual(BearyInlineToken.stripTrailingPartial("啊[moo"), "啊")
        XCTAssertEqual(BearyInlineToken.stripTrailingPartial("啊[m"), "啊")
        XCTAssertEqual(BearyInlineToken.stripTrailingPartial("啊[mood:"), "啊")
        XCTAssertEqual(BearyInlineToken.stripTrailingPartial("啊[mood:happy"), "啊")
        XCTAssertEqual(BearyInlineToken.stripTrailingPartial("啊[gif:"), "啊")
        XCTAssertEqual(BearyInlineToken.stripTrailingPartial("啊[gif:ab"), "啊")
        XCTAssertEqual(BearyInlineToken.stripTrailingPartial("啊["), "啊")
        XCTAssertEqual(BearyInlineToken.stripTrailingPartial("啊[mood:happy]"), "啊[mood:happy]")
        XCTAssertEqual(BearyInlineToken.stripTrailingPartial("啊[go"), "啊[go")
        XCTAssertEqual(BearyInlineToken.stripTrailingPartial("今天很开心"), "今天很开心")
    }

    func testHitInLaterSentenceStartsAtThatSentence() {
        let text = "今天天气很好。我去公园散步，看到一只小猫在晒太阳。晚上回家写日记。"
        let snippet = BearySearchSnippet.snippet(for: text, query: "小猫")
        XCTAssertTrue(snippet.contains("小猫"))
        XCTAssertFalse(snippet.contains("今天天气很好"))
        XCTAssertTrue(snippet.hasPrefix("…"))
        XCTAssertTrue(snippet.hasSuffix("…"))
    }

    func testHitInFirstSentenceHasNoLeadingEllipsis() {
        let text = "小猫在晒太阳。今天天气很好。"
        let snippet = BearySearchSnippet.snippet(for: text, query: "小猫")
        XCTAssertTrue(snippet.hasPrefix("小猫"))
        XCTAssertTrue(snippet.contains("小猫"))
    }

    func testHitInLastSentenceHasNoTrailingEllipsis() {
        let text = "第一句。第二句提到关键词结束"
        let snippet = BearySearchSnippet.snippet(for: text, query: "关键词")
        XCTAssertEqual(snippet, "…第二句提到关键词结束")
    }

    func testNoHitFallsBackToPrefix() {
        let text = String(repeating: "啊", count: 150)
        let snippet = BearySearchSnippet.snippet(for: text, query: "不存在")
        XCTAssertEqual(snippet.count, 121)
        XCTAssertTrue(snippet.hasSuffix("…"))
    }

    func testShortTextWithoutHitIsUnchanged() {
        XCTAssertEqual(BearySearchSnippet.snippet(for: "今天很开心", query: "难过"), "今天很开心")
    }

    func testEmptyQueryFallsBackToPrefix() {
        let text = String(repeating: "啊", count: 150)
        XCTAssertEqual(BearySearchSnippet.snippet(for: text, query: "  ").count, 121)
    }

    func testTokenCountsAsOneVisibleChar() {
        // [mood:happy] 占 12 字 raw、只算 1 可见字：窗口 120 可见字预算内应整段保留。
        let text = String(repeating: "啊", count: 119) + "[mood:happy]" + "关键词" + String(repeating: "啊", count: 50)
        let snippet = BearySearchSnippet.snippet(for: text, query: "关键词")
        XCTAssertTrue(snippet.contains("[mood:happy]"))
        XCTAssertTrue(snippet.contains("关键词"))
    }

    func testTokenIsNeverSplitByPrefixCut() {
        // 旧口径按 raw 120 字切会在 "[mood:happy]" 中间断开、露出半截原文；
        // 记号只算 1 可见字，整段保留。
        let text = String(repeating: "啊", count: 115) + "[mood:happy]" + String(repeating: "啊", count: 30)
        let snippet = BearySearchSnippet.snippet(for: text, query: "不存在")
        XCTAssertEqual(snippet, String(repeating: "啊", count: 115) + "[mood:happy]" + String(repeating: "啊", count: 4) + "…")
    }

    func testCutAtTokenBoundaryDropsWholeToken() {
        // 120 字处正好是记号起点：整段记号不取，不留半截。
        let text = String(repeating: "啊", count: 120) + "[mood:happy]" + String(repeating: "啊", count: 20)
        let snippet = BearySearchSnippet.snippet(for: text, query: "不存在")
        XCTAssertEqual(snippet, String(repeating: "啊", count: 120) + "…")
        XCTAssertFalse(snippet.contains("mood"))
    }

    func testMultiWordQueryFallsBackToFirstHitToken() {
        let text = "今天天气很好，适合出门。"
        let snippet = BearySearchSnippet.snippet(for: text, query: "北京 天气")
        XCTAssertTrue(snippet.contains("天气"))
    }

    func testHitDeepInLongTextUsesWindowOnly() {
        // 命中在长文深处：摘要只取命中附近窗口，两端省略号、长度有界。
        let text = String(repeating: "啊", count: 5000) + "。这里有关键词出现。" + String(repeating: "哦", count: 5000)
        let snippet = BearySearchSnippet.snippet(for: text, query: "关键词")
        XCTAssertTrue(snippet.contains("关键词"))
        XCTAssertTrue(snippet.hasPrefix("…"))
        XCTAssertTrue(snippet.hasSuffix("…"))
        XCTAssertLessThanOrEqual(snippet.count, 122)
        XCTAssertFalse(snippet.contains(String(repeating: "啊", count: 100)))
    }

    func testWindowCollapsesWhitespaceAroundHit() {
        let text = String(repeating: "啊", count: 300) + "\n\n  关键词\n\t在这里  \n" + String(repeating: "哦", count: 300)
        let snippet = BearySearchSnippet.snippet(for: text, query: "关键词")
        XCTAssertTrue(snippet.contains("关键词 在这里"))
        XCTAssertFalse(snippet.contains("\n"))
    }

    func testLongTextWithoutHitPrefixIsBounded() {
        let text = String(repeating: "啊", count: 5000)
        let snippet = BearySearchSnippet.snippet(for: text, query: "不存在")
        XCTAssertEqual(snippet.count, 121)
        XCTAssertTrue(snippet.hasSuffix("…"))
    }

    func testEntryDecodesServerSnippet() throws {
        let json = "{\"id\":\"b_snip1\",\"content\":\"今天天气很好。我去公园散步。\",\"snippet\":\"…公园散步…\",\"created_at\":1761000000000}"
        let entry = try bearyDecoder().decode(Entry.self, from: Data(json.utf8))
        XCTAssertEqual(entry.snippet, "…公园散步…")
    }
}

// ===== Password login (demo accounts): contract response decoding =====
// POST /api/account/login-password returns the same VerifyResponse shape as
// /api/account/verify: {ok, is_new} on success, and a generic
// message on failure. The server never returns a password hash, and the
// client never invents a demo email: the fixture below uses a placeholder.
final class BearyLoginPasswordResponseTests: XCTestCase {
    func testSuccessBodyDecodes() throws {
        let json = #"{"ok":true,"is_new":false,"user":{"id":27,"email":"user@example.com","display_name":"User"}}"#
        let resp = try bearyDecoder().decode(VerifyResponse.self, from: Data(json.utf8))
        XCTAssertEqual(resp.ok, true)
        XCTAssertEqual(resp.isNew, false)
    }

    func testGenericFailureBodyDecodes() throws {
        let json = #"{"ok":false,"message":"Incorrect email or password"}"#
        let resp = try bearyDecoder().decode(VerifyResponse.self, from: Data(json.utf8))
        XCTAssertEqual(resp.ok, false)
        XCTAssertEqual(resp.message, "Incorrect email or password")
    }
}

// ===== A-P0-2：全局 GET 去重 + 短 TTL 缓存 =====
// 桩协议数真实网络请求数：连续两次进同一列表，第二次须 0 新增请求
// （命中 TTL）；并发同 key 只发 1 个请求；forceRefresh 强制穿透；
// 开关关时恢复每次都发请求。BearyAPI 注入桩会话，不碰真网。
private final class BearyGetDedupStubProtocol: URLProtocol {
    static var requestCount = 0
    static var responseJSON = "{\"friends\":[]}"
    static var countLock = NSLock()

    override class func canInit(with request: URLRequest) -> Bool { return true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { return request }

    override func startLoading() {
        BearyGetDedupStubProtocol.countLock.lock()
        BearyGetDedupStubProtocol.requestCount += 1
        BearyGetDedupStubProtocol.countLock.unlock()
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(BearyGetDedupStubProtocol.responseJSON.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class BearyGetDedupCacheTests: XCTestCase {
    private func stubAPI() -> BearyAPI {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [BearyGetDedupStubProtocol.self]
        return BearyAPI(session: URLSession(configuration: config))
    }

    private func resetStubCount() {
        BearyGetDedupStubProtocol.countLock.lock()
        BearyGetDedupStubProtocol.requestCount = 0
        BearyGetDedupStubProtocol.countLock.unlock()
    }

    private func stubCount() -> Int {
        BearyGetDedupStubProtocol.countLock.lock()
        defer { BearyGetDedupStubProtocol.countLock.unlock() }
        return BearyGetDedupStubProtocol.requestCount
    }

    override func setUp() {
        super.setUp()
        resetStubCount()
        BearyAPI.getDedupCacheEnabled = true
    }

    override func tearDown() {
        BearyAPI.getDedupCacheEnabled = true
        super.tearDown()
    }

    func testDedupKeyDistinguishesAccountEpochQueryAndType() {
        let base = BearyAPI.getDedupKey(path: "/beary/api/friends/list", query: [:], accountId: 1, epoch: 5, responseTypeName: "FriendListResponse")
        XCTAssertEqual(base, BearyAPI.getDedupKey(path: "/beary/api/friends/list", query: [:], accountId: 1, epoch: 5, responseTypeName: "FriendListResponse"))
        XCTAssertNotEqual(base, BearyAPI.getDedupKey(path: "/beary/api/friends/list", query: [:], accountId: 2, epoch: 5, responseTypeName: "FriendListResponse"))
        XCTAssertNotEqual(base, BearyAPI.getDedupKey(path: "/beary/api/friends/list", query: [:], accountId: 1, epoch: 6, responseTypeName: "FriendListResponse"))
        XCTAssertNotEqual(base, BearyAPI.getDedupKey(path: "/beary/api/friends/list", query: ["user_id": "7"], accountId: 1, epoch: 5, responseTypeName: "FriendListResponse"))
        XCTAssertNotEqual(base, BearyAPI.getDedupKey(path: "/beary/api/friends/list", query: [:], accountId: 1, epoch: 5, responseTypeName: "OtherResponse"))
        XCTAssertNotEqual(base, BearyAPI.getDedupKey(path: "/beary/api/friends/following", query: [:], accountId: 1, epoch: 5, responseTypeName: "FriendListResponse"))
    }

    func testDedupKeyIgnoresQueryOrder() {
        let first = BearyAPI.getDedupKey(path: "/p", query: ["a": "1", "b": "2"], accountId: 1, epoch: 5, responseTypeName: "T")
        let second = BearyAPI.getDedupKey(path: "/p", query: ["b": "2", "a": "1"], accountId: 1, epoch: 5, responseTypeName: "T")
        XCTAssertEqual(first, second)
    }

    func testTTLIsWithinDocumentedRange() {
        XCTAssertTrue(BearyAPI.getCacheTTL >= 30 && BearyAPI.getCacheTTL <= 60)
    }

    func testSecondSequentialRequestHitsTTLCache() {
        let api = stubAPI()
        let firstDone = expectation(description: "first")
        let secondDone = expectation(description: "second")
        api.request("/beary/api/entries", cacheTTL: BearyAPI.getCacheTTL) { (result: Result<EntryList, APIError>) in
            if case .success = result { firstDone.fulfill() }
        }
        wait(for: [firstDone], timeout: 5)
        XCTAssertEqual(stubCount(), 1)
        api.request("/beary/api/entries", cacheTTL: BearyAPI.getCacheTTL) { (result: Result<EntryList, APIError>) in
            if case .success = result { secondDone.fulfill() }
        }
        wait(for: [secondDone], timeout: 5)
        XCTAssertEqual(stubCount(), 1)
    }

    func testConcurrentSameKeySendsOneRequest() {
        let api = stubAPI()
        let firstDone = expectation(description: "first")
        let secondDone = expectation(description: "second")
        api.request("/beary/api/entries", cacheTTL: BearyAPI.getCacheTTL) { (result: Result<EntryList, APIError>) in
            if case .success = result { firstDone.fulfill() }
        }
        api.request("/beary/api/entries", cacheTTL: BearyAPI.getCacheTTL) { (result: Result<EntryList, APIError>) in
            if case .success = result { secondDone.fulfill() }
        }
        wait(for: [firstDone, secondDone], timeout: 5)
        XCTAssertEqual(stubCount(), 1)
    }

    func testForceRefreshBypassesCache() {
        let api = stubAPI()
        let firstDone = expectation(description: "first")
        let refreshDone = expectation(description: "refresh")
        api.request("/beary/api/entries", cacheTTL: BearyAPI.getCacheTTL) { (result: Result<EntryList, APIError>) in
            if case .success = result { firstDone.fulfill() }
        }
        wait(for: [firstDone], timeout: 5)
        XCTAssertEqual(stubCount(), 1)
        api.request("/beary/api/entries", cacheTTL: BearyAPI.getCacheTTL, forceRefresh: true) { (result: Result<EntryList, APIError>) in
            if case .success = result { refreshDone.fulfill() }
        }
        wait(for: [refreshDone], timeout: 5)
        XCTAssertEqual(stubCount(), 2)
    }

    func testFlagOffDisablesDedupAndCache() {
        BearyAPI.getDedupCacheEnabled = false
        let api = stubAPI()
        let firstDone = expectation(description: "first")
        let secondDone = expectation(description: "second")
        api.request("/beary/api/entries", cacheTTL: BearyAPI.getCacheTTL) { (result: Result<EntryList, APIError>) in
            if case .success = result { firstDone.fulfill() }
        }
        wait(for: [firstDone], timeout: 5)
        api.request("/beary/api/entries", cacheTTL: BearyAPI.getCacheTTL) { (result: Result<EntryList, APIError>) in
            if case .success = result { secondDone.fulfill() }
        }
        wait(for: [secondDone], timeout: 5)
        XCTAssertEqual(stubCount(), 2)
    }
}

/// 片1 游客发布去登录门：策略层单测（快照归一／编辑器门／
/// 本地分流／条目字段／server key 删除与取字节／预上传门／
/// 写盘失败不假成功）。发布中心与
/// 编辑器不在测试 target 内，判定全收在纯策略类型里测。
final class BearyGuestPublishPolicyTests: XCTestCase {

    func testGuestSnapshotIdentityNormalizesToLocalBucket() {
        let identity = BearyGuestPublishPolicy.snapshotIdentity(isLoggedIn: false, currentAccountId: -1)
        XCTAssertTrue(identity.localBucket)
        XCTAssertNil(identity.originAccountId)
        XCTAssertEqual(identity.accountId, -1)
        // 冷启动草稿分桶未定（currentAccountId 为 nil）也显式 -1。
        let cold = BearyGuestPublishPolicy.snapshotIdentity(isLoggedIn: false, currentAccountId: nil)
        XCTAssertEqual(cold.accountId, -1)
        XCTAssertNil(cold.originAccountId)
    }

    func testLoggedInSnapshotIdentityKeepsAccount() {
        let identity = BearyGuestPublishPolicy.snapshotIdentity(isLoggedIn: true, currentAccountId: 27)
        XCTAssertFalse(identity.localBucket)
        XCTAssertEqual(identity.originAccountId, 27)
        XCTAssertEqual(identity.accountId, 27)
    }

    func testEditorGateGuestNewEntryProceedsLocally() {
        XCTAssertEqual(
            BearyGuestPublishPolicy.editorGate(isLoggedIn: false, authUnknown: false, isEditMode: false, deviceOnly: false, isGuestLocalEdit: false),
            .proceed)
    }

    func testEditorGateAuthUnknownProceedsLocally() {
        // 纯本地定版：身份未确认也先本地落盘，不挡写（批1）。
        // 编辑模式同口径：可能是已登录用户离线改自己的篇，不挡。
        XCTAssertEqual(
            BearyGuestPublishPolicy.editorGate(isLoggedIn: false, authUnknown: true, isEditMode: false, deviceOnly: false, isGuestLocalEdit: false),
            .proceed)
        XCTAssertEqual(
            BearyGuestPublishPolicy.editorGate(isLoggedIn: false, authUnknown: true, isEditMode: true, deviceOnly: false, isGuestLocalEdit: false),
            .proceed)
    }

    func testEditorGateGuestEditOfAccountEntryRequiresLogin() {
        XCTAssertEqual(
            BearyGuestPublishPolicy.editorGate(isLoggedIn: false, authUnknown: false, isEditMode: true, deviceOnly: false, isGuestLocalEdit: false),
            .blockRequireLogin)
        // 游客本地篇编辑与只留本机照旧放行。
        XCTAssertEqual(
            BearyGuestPublishPolicy.editorGate(isLoggedIn: false, authUnknown: false, isEditMode: true, deviceOnly: false, isGuestLocalEdit: true),
            .proceed)
        XCTAssertEqual(
            BearyGuestPublishPolicy.editorGate(isLoggedIn: false, authUnknown: true, isEditMode: false, deviceOnly: true, isGuestLocalEdit: false),
            .proceed)
        XCTAssertEqual(
            BearyGuestPublishPolicy.editorGate(isLoggedIn: true, authUnknown: false, isEditMode: false, deviceOnly: false, isGuestLocalEdit: false),
            .proceed)
    }

    func testLocalPublishRoutingIsDeviceOnlyOrLocalBucket() {
        XCTAssertTrue(BearyGuestPublishPolicy.usesLocalPublish(deviceOnly: true, localBucket: false))
        XCTAssertTrue(BearyGuestPublishPolicy.usesLocalPublish(deviceOnly: false, localBucket: true))
        XCTAssertTrue(BearyGuestPublishPolicy.usesLocalPublish(deviceOnly: true, localBucket: true))
        XCTAssertFalse(BearyGuestPublishPolicy.usesLocalPublish(deviceOnly: false, localBucket: false))
        // 待同步（片3）：只有登录态非只留本机且无同步路才成立；
        // 只留本机／游客桶／有路任一成立都不算待同步。
        XCTAssertTrue(BearyGuestPublishPolicy.usesPendingSyncPublish(deviceOnly: false, localBucket: false, hasTransport: false))
        XCTAssertFalse(BearyGuestPublishPolicy.usesPendingSyncPublish(deviceOnly: false, localBucket: false, hasTransport: true))
        XCTAssertFalse(BearyGuestPublishPolicy.usesPendingSyncPublish(deviceOnly: true, localBucket: false, hasTransport: false))
        XCTAssertFalse(BearyGuestPublishPolicy.usesPendingSyncPublish(deviceOnly: false, localBucket: true, hasTransport: false))
    }

    func testEntryFieldsGuestNotMarkedDeviceOnly() {
        XCTAssertNil(BearyGuestPublishPolicy.entryDeviceOnly(deviceOnly: false))
        XCTAssertEqual(BearyGuestPublishPolicy.entryDeviceOnly(deviceOnly: true), true)
        XCTAssertEqual(BearyGuestPublishPolicy.entryAuthorId(accountId: -1), -1)
        XCTAssertEqual(BearyGuestPublishPolicy.entryAuthorId(accountId: nil), -1)
        XCTAssertEqual(BearyGuestPublishPolicy.entryAuthorId(accountId: 27), 27)
    }

    func testLocalPublishNeverDeletesServerKeys() {
        // 本地化批3 E：本地发布不触服务器，任何桶/会话都不删旧 key。
        XCTAssertFalse(BearyGuestPublishPolicy.shouldDeleteServerKeys(localBucket: true, hasSession: false))
        XCTAssertFalse(BearyGuestPublishPolicy.shouldDeleteServerKeys(localBucket: true, hasSession: true))
        XCTAssertFalse(BearyGuestPublishPolicy.shouldDeleteServerKeys(localBucket: false, hasSession: true))
        XCTAssertFalse(BearyGuestPublishPolicy.shouldDeleteServerKeys(localBucket: false, hasSession: false))
        XCTAssertFalse(BearyGuestPublishPolicy.shouldFetchKeyOnlyMedia(localBucket: true))
        XCTAssertTrue(BearyGuestPublishPolicy.shouldFetchKeyOnlyMedia(localBucket: false))
    }

    func testGuestDoesNotPreuploadMedia() {
        // 媒体迁移片4：新建／编辑一律不预上传。
        XCTAssertFalse(BearyGuestPublishPolicy.shouldPreuploadMedia(isLoggedIn: false, deviceOnly: false))
        XCTAssertFalse(BearyGuestPublishPolicy.shouldPreuploadMedia(isLoggedIn: true, deviceOnly: true))
        XCTAssertFalse(BearyGuestPublishPolicy.shouldPreuploadMedia(isLoggedIn: true, deviceOnly: false))
    }

    func testUpsertFailureDoesNotReportSuccess() {
        XCTAssertFalse(BearyGuestPublishPolicy.shouldSucceedLocalPublish(upsertSucceeded: false))
        XCTAssertTrue(BearyGuestPublishPolicy.shouldSucceedLocalPublish(upsertSucceeded: true))
    }

    // 媒体迁移片4：编辑保存 transport 上传与待同步标记判定。
    func testEditSaveMediaPolicy() {
        // 有路且非只留本机／非游客：先传新媒体再本地落盘。
        XCTAssertTrue(BearyGuestPublishPolicy.shouldUploadEditMedia(deviceOnly: false, guestLocalEdit: false, hasTransport: true))
        // 无路：不传，本地落盘待同步。
        XCTAssertFalse(BearyGuestPublishPolicy.shouldUploadEditMedia(deviceOnly: false, guestLocalEdit: false, hasTransport: false))
        // 只留本机／游客本地篇永不上传。
        XCTAssertFalse(BearyGuestPublishPolicy.shouldUploadEditMedia(deviceOnly: true, guestLocalEdit: false, hasTransport: true))
        XCTAssertFalse(BearyGuestPublishPolicy.shouldUploadEditMedia(deviceOnly: false, guestLocalEdit: true, hasTransport: true))
        // 待同步标记：非只留本机／非游客的编辑置位，防同步
        // 收尾误删；只留本机／游客不置位。
        XCTAssertTrue(BearyGuestPublishPolicy.shouldMarkEditPendingSync(deviceOnly: false, guestLocalEdit: false))
        XCTAssertFalse(BearyGuestPublishPolicy.shouldMarkEditPendingSync(deviceOnly: true, guestLocalEdit: false))
        XCTAssertFalse(BearyGuestPublishPolicy.shouldMarkEditPendingSync(deviceOnly: false, guestLocalEdit: true))
    }

}


final class BearyDiaryImportDesensitizeTests: XCTestCase {
    func testMaskedLinesKeepOnlyStructure() {
        let result = BearyDiaryImportDesensitize.desensitize(lines: [
            "2026/12/9",
            "时间：21:33",
            "心情：开心",
            "地点：宁波",
            "#旅行",
            "### 看海",
            "> 引用原文",
            "今天去了海边",
            "",
        ])
        XCTAssertEqual(result.desensitizedLines, [
            "2026/12/9",
            "时间：21:33",
            "心情：[正文]",
            "地点：[正文]",
            "#[正文]",
            "### [正文]",
            "> [正文]",
            "[正文]",
            "",
        ])
        XCTAssertEqual(result.lineCount, 9)
        let joined = result.sentLines.joined(separator: "\n")
        for leaked in ["开心", "宁波", "旅行", "看海", "引用原文", "海边"] {
            XCTAssertFalse(joined.contains(leaked), "脱敏后不应含原文：\(leaked)")
        }
    }

    /// 序列化完整出网载荷后断言不含原文：秘密用 ASCII 标记，
    /// 防 JSON 转义把中文秘密藏成 \\uXXXX 造成假绿。
    private func serializedPayload(_ payload: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        return try XCTUnwrap(String(data: data, encoding: .utf8))
    }

    func testTextPayloadDoesNotLeakSecrets() throws {
        let desensitized = BearyDiaryImportDesensitize.desensitize(lines: [
            "### 2026/12/9 SECRET_TITLE",
            "时间：21:33",
            "心情：SECRET_MOOD",
            "地点：SECRET_PLACE",
            "#SECRET_TAG",
            "> SECRET_QUOTE",
            "SECRET_BODY 13800138000",
            "deviceOnly: SECRET_LOCAL_ONLY",
            "",
        ])
        let payload = BearyDiaryImportDesensitize.requestPayload(
            fileKind: "md", mode: "segment",
            structure: desensitized.structure, samples: desensitized.samples)
        let serialized = try serializedPayload(payload)
        for leaked in ["SECRET_TITLE", "SECRET_MOOD", "SECRET_PLACE", "SECRET_TAG",
                       "SECRET_QUOTE", "SECRET_BODY", "SECRET_LOCAL_ONLY", "13800138000"] {
            XCTAssertFalse(serialized.contains(leaked), "出网载荷不应含原文：\(leaked)")
        }
        // 日期／时间是切篇必需的结构值，按现行口径原样留。
        XCTAssertTrue(serialized.contains("21:33"))
        XCTAssertEqual(payload["mode"] as? String, "segment")
        let samples = payload["samples"] as? [String] ?? []
        XCTAssertLessThanOrEqual(samples.count, 3)
        XCTAssertTrue(samples.allSatisfy { $0.count <= 200 })
    }

    func testCSVPayloadDoesNotLeakSecrets() throws {
        let columns = ["date", "title", "content", "score", "deviceOnly"]
        let rows = [columns] + (0..<5).map { index in
            ["2026-12-09", "SECRET_TITLE_\(index)", "SECRET_BODY_\(index)", "42", "true"]
        }
        let payload = BearyDiaryImportDesensitize.requestPayload(
            fileKind: "csv", mode: nil,
            structure: BearyDiaryImportDesensitize.fieldStructure(key: "columns", names: columns),
            samples: BearyDiaryImportDesensitize.csvSamples(columns: columns, rows: rows))
        let serialized = try serializedPayload(payload)
        XCTAssertFalse(serialized.contains("SECRET_TITLE"))
        XCTAssertFalse(serialized.contains("SECRET_BODY"))
        // 日期与数字是结构特征，按现行口径原样留；文本只报字数。
        XCTAssertTrue(serialized.contains("date=2026-12-09"))
        XCTAssertTrue(serialized.contains("score=42"))
        XCTAssertTrue(serialized.contains("[text "))
        XCTAssertNil(payload["mode"])
        XCTAssertEqual((payload["samples"] as? [String])?.count, 3)
    }

    func testJSONPayloadDoesNotLeakSecrets() throws {
        let fixture = """
        [{"date":"2026-12-09","title":"SECRET_TITLE","content":"SECRET_BODY",
          "count":42,"deviceOnly":true,"tags":["SECRET_TAG"],
          "meta":{"note":"SECRET_NOTE"}}]
        """
        let items = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(fixture.utf8)) as? [[String: Any]])
        let payload = BearyDiaryImportDesensitize.requestPayload(
            fileKind: "json", mode: nil,
            structure: BearyDiaryImportDesensitize.fieldStructure(
                key: "keys", names: Array(items[0].keys)),
            samples: BearyDiaryImportDesensitize.jsonSamples(items: items))
        let serialized = try serializedPayload(payload)
        for leaked in ["SECRET_TITLE", "SECRET_BODY", "SECRET_TAG", "SECRET_NOTE"] {
            XCTAssertFalse(serialized.contains(leaked), "出网载荷不应含原文：\(leaked)")
        }
        // 数字／布尔／数组与对象规模是结构特征，按现行口径原样留；
        // 对象只报键名、不报值，只留本机标记只报布尔值。
        XCTAssertTrue(serialized.contains("count=42"))
        XCTAssertTrue(serialized.contains("deviceOnly=true"))
        XCTAssertTrue(serialized.contains("tags=[list 1]"))
        XCTAssertTrue(serialized.contains("meta=[object note]"))
    }

    func testSampleValueCaliber() throws {
        XCTAssertEqual(BearyDiaryImportDesensitize.sampleValue("2026-12-09"), "2026-12-09")
        XCTAssertEqual(BearyDiaryImportDesensitize.sampleValue("42"), "42")
        XCTAssertEqual(BearyDiaryImportDesensitize.sampleValue("SECRET"), "[text 6 chars]")
        XCTAssertEqual(BearyDiaryImportDesensitize.sampleValue("  "), "[empty]")
        XCTAssertEqual(BearyDiaryImportDesensitize.sampleValue(nil), "[empty]")
        XCTAssertEqual(BearyDiaryImportDesensitize.sampleValue(["SECRET"]), "[list 1]")
        let parsed = try XCTUnwrap(JSONSerialization.jsonObject(
            with: Data(#"{"flag":true,"n":7}"#.utf8)) as? [String: Any])
        XCTAssertEqual(BearyDiaryImportDesensitize.sampleValue(parsed["flag"]), "true")
        XCTAssertEqual(BearyDiaryImportDesensitize.sampleValue(parsed["n"]), "7")
    }

    func testPayloadClippingCaps() {
        let payload = BearyDiaryImportDesensitize.requestPayload(
            fileKind: String(repeating: "k", count: 100), mode: nil,
            structure: BearyDiaryImportDesensitize.fieldStructure(
                key: "columns", names: (0..<150).map { "col\($0)" }),
            samples: (0..<5).map { _ in String(repeating: "s", count: 300) })
        XCTAssertEqual((payload["fileKind"] as? String)?.count, 64)
        XCTAssertEqual(((payload["structure"] as? [String: Any])?["columns"] as? [String])?.count, 100)
        let samples = payload["samples"] as? [String] ?? []
        XCTAssertEqual(samples.count, 3)
        XCTAssertTrue(samples.allSatisfy { $0.count == 200 })
    }

    func testDateAndTimeLinesDoNotLeakTrailingBody() {
        // 日期／时间行只留结构 token：行尾正文与无 token 的
        // 前缀行都不得原样发给服务端（专家审计 15 主要 4 变体）。
        let result = BearyDiaryImportDesensitize.desensitize(lines: [
            "2026/12/9 看海的秘密",
            "date: 2026-12-09 秘密标题",
            "时间：21:33 秘密备注",
            "time: 秘密内容",
            "2026年12月9日 秘密正文",
            "正文里提到 2026/12/9 也不算结构行",
            "time: SECRET_BEFORE_TIME 9:30",
            "\u{65F6}\u{95F4}\u{FF1A}SECRET_BEFORE_TIME 9:30",
            "time: 9:30 SECRET_AFTER_TIME",
            "9:30 SECRET_AFTER_TIME",
            "date: SECRET_BEFORE_DATE 2026-12-09",
        ])
        XCTAssertEqual(result.desensitizedLines, [
            "2026/12/9",
            "date: 2026-12-09",
            "时间：21:33",
            "[正文]",
            "2026年12月9日",
            "[正文]",
            "[正文]",
            "[正文]",
            "time:9:30",
            "9:30",
            "[正文]",
        ])
        XCTAssertFalse(result.samples.joined().contains("SECRET"))
        let joined = result.sentLines.joined(separator: "\n")
        XCTAssertFalse(joined.contains("秘密"))
    }

    func testLongBodyTruncatesStructureAndSamplesStayMasked() {
        let lines = (0..<1000).map { "第\($0)行秘密正文内容填充填充填充" }
        let result = BearyDiaryImportDesensitize.desensitize(lines: lines)
        XCTAssertEqual(result.lineCount, 1000)
        XCTAssertEqual(result.desensitizedLines.count, 1000)
        XCTAssertTrue(result.wasTruncated)
        XCTAssertFalse(result.sentLines.joined().contains("秘密"))
        XCTAssertFalse(result.samples.joined().contains("秘密"))
    }
}


final class BearyInvalidValueHelperTests: XCTestCase {
    func testNonBlank() {
        XCTAssertNil("  \n ".nonBlank)
        XCTAssertEqual("  a  ".nonBlank, "a")
        let missing: String? = nil
        XCTAssertNil(missing.nonBlank)
        XCTAssertEqual(Optional(" x ").nonBlank, "x")
    }

    func testNormalizedTags() {
        XCTAssertEqual([" #Life ", "life", "", "#", "  "].normalizedTags, ["Life"])
        XCTAssertNil(String(repeating: "a", count: 21).normalizedTag)
        XCTAssertEqual(("#" + String(repeating: "a", count: 20)).normalizedTag, String(repeating: "a", count: 20))
    }

    func testSaturatingArithmetic() {
        XCTAssertEqual(Int.max.saturatingAdd(1), Int.max)
        XCTAssertEqual(Int.min.saturatingSubtract(1), Int.min)
        XCTAssertEqual(3.saturatingAdd(2), 5)
    }

    func testSafeTimeConversion() {
        XCTAssertEqual(Double.nan.clampedMsFromSeconds, 0)
        XCTAssertEqual((-5.0).clampedMsFromSeconds, 0)
        XCTAssertEqual(1e30.clampedMsFromSeconds, 4_102_444_800_000)
        XCTAssertNil(Double.infinity.safeInt64)
        XCTAssertNil(Int64(-1).normalizedMsFromSecondsIfNeeded)
        XCTAssertEqual(Int64(1_700_000_000).normalizedMsFromSecondsIfNeeded, 1_700_000_000_000)
    }
}

/// 第18项语言解析：默认跟系统、中文取中文、其余兜底英文；
/// 强制档优先于系统。
final class BearyLanguageResolverTests: XCTestCase {
    func testSystemChineseAndEnglish() {
        XCTAssertEqual(BearyLanguageResolver.languageIdentifier(
            modeRawValue: nil, preferredLanguages: ["zh-Hans-CN"]), "zh-Hans")
        XCTAssertEqual(BearyLanguageResolver.languageIdentifier(
            modeRawValue: "system", preferredLanguages: ["zh-Hant-TW"]), "zh-Hant")
        XCTAssertEqual(BearyLanguageResolver.languageIdentifier(
            modeRawValue: nil, preferredLanguages: ["en-US"]), "en")
    }

    func testSystemOtherLanguageFallsBackToEnglish() {
        XCTAssertEqual(BearyLanguageResolver.languageIdentifier(
            modeRawValue: nil, preferredLanguages: ["fr-FR"]), "en")
        XCTAssertEqual(BearyLanguageResolver.languageIdentifier(
            modeRawValue: nil, preferredLanguages: []), "en")
    }

    func testForcedModeWins() {
        XCTAssertEqual(BearyLanguageResolver.languageIdentifier(
            modeRawValue: "zh-Hans", preferredLanguages: ["en-US"]), "zh-Hans")
        XCTAssertEqual(BearyLanguageResolver.languageIdentifier(
            modeRawValue: "en", preferredLanguages: ["zh-Hans-CN"]), "en")
    }
}

final class BearyAppLogSanitizeTests: XCTestCase {
    func testApiPathIdsBecomePlaceholder() {
        XCTAssertEqual(
            BearyAppLog.sanitizedLine("2026-12-21 23:00:00 api GET /beary/api/entries/abc123def -> 200"),
            "2026-12-21 23:00:00 api GET /beary/api/entries/{id} -> 200")
        XCTAssertEqual(
            BearyAppLog.sanitizedLine("2026-12-21 23:00:00 api POST /beary/api/entries/42/pin -> 404"),
            "2026-12-21 23:00:00 api POST /beary/api/entries/{id}/pin -> 404")
        XCTAssertEqual(
            BearyAppLog.sanitizedLine("2026-12-21 23:00:00 api GET /api/account/me -> 401"),
            "2026-12-21 23:00:00 api GET /api/account/me -> 401")
    }

    func testHandleAndQueryDoNotLeak() {
        let line = BearyAppLog.sanitizedLine(
            "2026-12-21 23:00:00 api GET /beary/api/search?q=秘密 -> 200")
        XCTAssertEqual(line, "2026-12-21 23:00:00 api GET /beary/api/search -> 200")
        XCTAssertFalse(line.contains("秘密"))
    }

    func testEventTokens() {
        XCTAssertEqual(
            BearyAppLog.sanitizedLine("2026-12-21 23:00:00 app launch"),
            "2026-12-21 23:00:00 app launch")
        XCTAssertEqual(
            BearyAppLog.sanitizedLine("2026-12-21 23:00:00 snapshot skip token mismatch userId=12345"),
            "2026-12-21 23:00:00 snapshot skip token mismatch userId={value}")
        XCTAssertEqual(
            BearyAppLog.sanitizedLine("2026-12-21 23:00:00 weird /Users/x/file.log a@b.com"),
            "2026-12-21 23:00:00 weird {x} {x}")
    }

    func testMalformedLineAndTailCap() {
        XCTAssertEqual(BearyAppLog.sanitizedLine("garbage with secret"), "{line}")
        let many = (0..<600).map { _ in "2026-12-21 23:00:00 app launch" }
            .joined(separator: "\n")
        XCTAssertEqual(BearyAppLog.sanitizedLines(from: many).count,
                       BearyAppLog.sanitizedTailMaxLines)
    }
}

// ===== 全仓等宽数字（2026-12-22 Li 定）=====
// 判据用实际量宽不用 descriptor：字体不支持特性时 descriptor 里
// 照样有设置、数字仍比例宽，查 descriptor 会假绿。

final class BearyTabularDigitsTests: XCTestCase {
    private func digitWidths(_ font: UIFont) -> [CGFloat] {
        "0123456789".map {
            (String($0) as NSString).size(withAttributes: [.font: font]).width
        }
    }

    private func assertTabular(_ font: UIFont, _ label: String) {
        let widths = digitWidths(font)
        XCTAssertEqual(widths.max()! - widths.min()!, 0, accuracy: 0.01,
                       "\(label) digits not tabular: \(widths)")
    }

    func testTabularDirect() {
        assertTabular(BearyDynamicType.tabular(UIFont.systemFont(ofSize: 17)), "tabular") // beary-lint: allow
        assertTabular(BearyDynamicType.tabular(UIFont.boldSystemFont(ofSize: 17)), "tabular bold") // beary-lint: allow
    }

    func testScaledAndCappedExits() {
        assertTabular(BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 17)), "scaledFont") // beary-lint: allow
        assertTabular(BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 17), textStyle: .body), // beary-lint: allow
                      "scaledFont textStyle")
        assertTabular(BearyDynamicType.cappedFont(for: UIFont.systemFont(ofSize: 17)), "cappedFont") // beary-lint: allow
        // 触顶路径：上限压到 10，必走 withSize 截断返回。
        assertTabular(BearyDynamicType.cappedFont(for: UIFont.systemFont(ofSize: 34), // beary-lint: allow
                                                  maximumPointSize: 10),
                      "cappedFont capped")
        assertTabular(BearyDynamicType.annualScaledFont(for: UIFont.systemFont(ofSize: 28)), // beary-lint: allow
                      "annualScaledFont")
    }

    func testSemanticEntries() {
        assertTabular(BearyDynamicType.diaryBodyFont(), "diaryBodyFont")
        assertTabular(BearyDynamicType.captionFont(), "captionFont")
        assertTabular(BearyDynamicType.numberFont(), "numberFont")
        assertTabular(BearyDynamicType.plusPlanPriceFont(), "plusPlanPriceFont")
        assertTabular(BearyDynamicType.statValueFont(), "statValueFont")
    }

    func testSerifAndBoldedExits() {
        assertTabular(BearyDynamicType.serifDesign(for: UIFont.systemFont(ofSize: 24, weight: .heavy)), // beary-lint: allow
                      "serifDesign")
        assertTabular(BearyDynamicType.boldedFont(for: UIFont.systemFont(ofSize: 17)), "boldedFont") // beary-lint: allow
    }
}
