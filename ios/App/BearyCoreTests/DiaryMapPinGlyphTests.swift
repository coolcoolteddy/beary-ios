import XCTest

/// 地图针体字形封顶回归测：99 原样、100 与 1000 显 99+，
/// 簇针/单针/就地刷新三处同走 DiaryMapPinGlyph 出口。
final class DiaryMapPinGlyphTests: XCTestCase {

    func testGlyphTextCapsAbove99() {
        XCTAssertEqual(DiaryMapPinGlyph.text(count: 1), "1")
        XCTAssertEqual(DiaryMapPinGlyph.text(count: 99), "99")
        XCTAssertEqual(DiaryMapPinGlyph.text(count: 100), "99+")
        XCTAssertEqual(DiaryMapPinGlyph.text(count: 1000), "99+")
    }

    func testRegionPinsUseAlreadyAggregatedCountBeforeSingleGroupFallback() {
        var fallbackReads = 0
        let members = [DiaryMapPinGlyph.representedCount(aggregateCount: 120) {
            fallbackReads += 1
            return 1
        }, DiaryMapPinGlyph.representedCount(aggregateCount: 17) {
            fallbackReads += 1
            return nil
        }, DiaryMapPinGlyph.representedCount(aggregateCount: nil) {
            fallbackReads += 1
            return 3
        }]
        XCTAssertEqual(members.reduce(0, +), 140)
        XCTAssertEqual(fallbackReads, 1)
        XCTAssertEqual(DiaryMapPinGlyph.text(count: members.reduce(0, +)), "99+")
        XCTAssertEqual(DiaryMapPinGlyph.representedCount(aggregateCount: nil) { nil }, 1)
    }

    func testInPlaceAccessibilityUsesFullCurrentCountAndPlace() {
        let format = "%@: %d"
        XCTAssertEqual(DiaryMapPinGlyph.accessibilityText(placeName: "Old", count: 99, format: format), "Old: 99")
        XCTAssertEqual(DiaryMapPinGlyph.accessibilityText(placeName: "New", count: 140, format: format), "New: 140")
        XCTAssertEqual(DiaryMapPinGlyph.text(count: 140), "99+")
    }
}
