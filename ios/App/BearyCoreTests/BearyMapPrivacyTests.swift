import XCTest

/// 地图隐私投影回归测（2026-12-20 专家 S1 核实）：上锁篇计入地图
/// 只计篇数/日期/地点，标题/正文/媒体在进地图前剥掉；暗格不进。
/// 谓词与投影在 Entry 上（BearyAPIModels，测试 target 已编）。
final class BearyMapPrivacyTests: XCTestCase {

    private func entry(faceLocked: Int? = nil, archived: Int? = nil) throws -> Entry {
        var fields = [
            "\"id\":\"e1\"",
            "\"title\":\"secret-title\"",
            "\"content\":\"secret-body\"",
            "\"images\":[\"img-key\"]",
            "\"tags\":[\"secret-tag\"]",
            "\"location_name\":\"place\"",
            "\"created_at\":1700000000000",
        ]
        if let faceLocked = faceLocked { fields.append("\"face_locked\":\(faceLocked)") }
        if let archived = archived { fields.append("\"archived\":\(archived)") }
        let json = "{" + fields.joined(separator: ",") + "}"
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(Entry.self, from: Data(json.utf8))
    }

    func testLockedProjectionStripsContentKeepsPlaceAndDate() throws {
        let projected = try entry(faceLocked: 1).mapSafeProjection
        XCTAssertTrue(projected.isFaceLocked)
        XCTAssertTrue(projected.isMapCountable, "locked entry counts on the map (count/date/place only)")
        XCTAssertNil(projected.title)
        XCTAssertNil(projected.content)
        XCTAssertNil(projected.images)
        XCTAssertNil(projected.tags)
        XCTAssertEqual(projected.locationName, "place")
        XCTAssertEqual(projected.createdAt, 1700000000000)
        XCTAssertEqual(projected.id, "e1")
    }

    func testUnlockedProjectionIsIdentity() throws {
        let projected = try entry().mapSafeProjection
        XCTAssertEqual(projected.title, "secret-title")
        XCTAssertEqual(projected.content, "secret-body")
        XCTAssertTrue(projected.isMapCountable)
    }

    func testArchivedNotMapCountable() throws {
        let e = try entry(archived: 1)
        XCTAssertFalse(e.isMapCountable, "vault entry must not enter the map")
        let both = try entry(faceLocked: 1, archived: 1)
        XCTAssertFalse(both.isMapCountable)
    }
}
