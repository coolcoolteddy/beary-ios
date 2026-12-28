import XCTest

/// 系统搜索（Spotlight）索引隐私过滤回归测（2026-12-20 D11）：
/// 暗格、上锁、只留本机（deviceOnly）、占位、示例永不进索引；
/// 普通篇与 localOrigin 本地新篇可进（专家 F16-2：localOrigin
/// 是同步收尾标记、不是传播限制；进的也只写标题与日期，
/// 见 BearySpotlightIndex）。
/// 谓词在 Entry 上（BearyAPIModels，测试 target 已编），与小组件
/// 隐私测同口径，不碰 CoreSpotlight 写盘。
final class BearySpotlightPrivacyTests: XCTestCase {

    private func entry(id: String, faceLocked: Int? = nil, archived: Int? = nil,
                       deviceOnly: Bool? = nil, localOrigin: Bool? = nil,
                       placeholder: Bool? = nil) throws -> Entry {
        var fields = ["\"id\":\"\(id)\""]
        if let faceLocked = faceLocked { fields.append("\"face_locked\":\(faceLocked)") }
        if let archived = archived { fields.append("\"archived\":\(archived)") }
        if let deviceOnly = deviceOnly { fields.append("\"device_only\":\(deviceOnly)") }
        if let localOrigin = localOrigin { fields.append("\"local_origin\":\(localOrigin)") }
        if let placeholder = placeholder { fields.append("\"placeholder\":\(placeholder)") }
        let json = "{" + fields.joined(separator: ",") + "}"
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(Entry.self, from: Data(json.utf8))
    }

    func testNormalEntryIndexable() throws {
        XCTAssertTrue(try entry(id: "normal-1").isSpotlightIndexable)
    }

    func testVaultLockedAndDeviceOnlyNeverIndexable() throws {
        XCTAssertFalse(try entry(id: "vault-1", archived: 1).isSpotlightIndexable,
                       "vault entry must never reach Spotlight")
        XCTAssertFalse(try entry(id: "locked-1", faceLocked: 1).isSpotlightIndexable,
                       "locked entry must never reach Spotlight")
        XCTAssertFalse(try entry(id: "device-1", deviceOnly: true).isSpotlightIndexable,
                       "device-only entry must never reach Spotlight")
        XCTAssertFalse(try entry(id: "device-local-1", deviceOnly: true,
                                 localOrigin: true).isSpotlightIndexable,
                       "device-only promise wins even when also local-origin")
    }

    func testLocalOriginEntryIndexable() throws {
        // 游客/未同步用户本地发布一律 localOrigin：开关开了就该
        // 能搜到自己的标题（F16-2），暗格/上锁档仍由
        // isContentExposable 挡住，不因放行 localOrigin 而漏。
        XCTAssertTrue(try entry(id: "local-1", localOrigin: true).isSpotlightIndexable,
                      "local-origin entry must reach Spotlight when opted in")
        XCTAssertFalse(try entry(id: "local-vault-1", archived: 1,
                                 localOrigin: true).isSpotlightIndexable)
        XCTAssertFalse(try entry(id: "local-locked-1", faceLocked: 1,
                                 localOrigin: true).isSpotlightIndexable)
    }

    func testSamplePlaceholderAndMissingIdExcluded() throws {
        for sampleId in ["sample-1", "sample-2", "sample-3"] {
            XCTAssertFalse(try entry(id: sampleId).isSpotlightIndexable)
        }
        XCTAssertFalse(try entry(id: "placeholder-1", placeholder: true).isSpotlightIndexable)
        XCTAssertFalse(try entry(id: "").isSpotlightIndexable)
    }

    func testZeroFlagsAreIndexable() throws {
        let e = try entry(id: "zero-1", faceLocked: 0, archived: 0,
                          deviceOnly: false, localOrigin: false)
        XCTAssertTrue(e.isSpotlightIndexable)
    }
}
