import XCTest

/// 小组件快照隐私过滤回归测（2026-12-19 专家第 2 轮立案，Li 定补测）：
/// 上锁／暗格内容不进小组件（回访、那年今日、摘录、缩略图走 visible），
/// 统计口径上锁计入、暗格不计（2026-12-19 Li 定，与写盘方 countable 一致）。
/// 谓词在 Entry 上（BearyAPIModels，测试 target 已编），写盘方只调用谓词，
/// 本测覆盖映射与过滤逻辑本身，不碰快照写盘与 WidgetKit。
final class BearyWidgetPrivacyTests: XCTestCase {

    private func entry(id: String, faceLocked: Int? = nil, archived: Int? = nil,
                       placeholder: Bool? = nil) throws -> Entry {
        var fields = ["\"id\":\"\(id)\""]
        if let faceLocked = faceLocked { fields.append("\"face_locked\":\(faceLocked)") }
        if let archived = archived { fields.append("\"archived\":\(archived)") }
        if let placeholder = placeholder { fields.append("\"placeholder\":\(placeholder)") }
        let json = "{" + fields.joined(separator: ",") + "}"
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(Entry.self, from: Data(json.utf8))
    }

    func testNormalEntryVisibleAndCountable() throws {
        let e = try entry(id: "normal-1")
        XCTAssertTrue(e.isContentExposable)
        XCTAssertTrue(e.isCountable)
    }

    func testFaceLockedExcludedFromContentButCounted() throws {
        let e = try entry(id: "locked-1", faceLocked: 1)
        XCTAssertFalse(e.isContentExposable, "locked entry content must not reach the widget")
        XCTAssertTrue(e.isCountable, "locked entry still counts toward stats (count and dates only)")
    }

    func testArchivedExcludedFromContentAndCounts() throws {
        let e = try entry(id: "vault-1", archived: 1)
        XCTAssertFalse(e.isContentExposable, "vault entry content must not reach the widget")
        XCTAssertFalse(e.isCountable, "vault entry must not count toward stats")
    }

    func testFaceLockedAndArchivedExcludedEverywhere() throws {
        let e = try entry(id: "both-1", faceLocked: 1, archived: 1)
        XCTAssertFalse(e.isContentExposable)
        XCTAssertFalse(e.isCountable)
    }

    func testSampleAndPlaceholderExcluded() throws {
        for sampleId in ["sample-1", "sample-2", "sample-3"] {
            let e = try entry(id: sampleId)
            XCTAssertFalse(e.isContentExposable)
            XCTAssertFalse(e.isCountable)
        }
        let p = try entry(id: "placeholder-1", placeholder: true)
        XCTAssertFalse(p.isCountable, "placeholder entry must not count toward stats")
        XCTAssertFalse(p.isContentExposable, "placeholder entry content must not be exposed")
        // 本人浏览面档与可露档的差别只在示例／占位：示例照旧可见。
        let sample = try entry(id: "sample-1")
        XCTAssertTrue(sample.isSample)
        XCTAssertTrue(sample.isContentVisible)
        XCTAssertTrue(p.isPlaceholder)
    }

    func testZeroFlagsAreNotLockedOrArchived() throws {
        let e = try entry(id: "zero-1", faceLocked: 0, archived: 0)
        XCTAssertTrue(e.isContentExposable)
        XCTAssertTrue(e.isCountable)
    }
}
