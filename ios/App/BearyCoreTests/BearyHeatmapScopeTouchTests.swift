import XCTest

/// Heatmap year/month switch: the card-level 0s press gesture competed with the scope control.
final class BearyHeatmapScopeTouchTests: XCTestCase {
    func testHeatmapCardDropsPressFeedbackAndKeepsScopeAndCanvasTap() throws {
        let modules = try source("App/BearyProfileViewControllerModules.swift")
        let build = try section(modules, from: "func buildPersonalModuleCards()", to: "func playModulesEntranceIfNeeded()")
        XCTAssertFalse(build.contains("heatmapView.bearyAddCardPressFeedback()"))
        XCTAssertTrue(build.contains("card.bearyAddCardPressFeedback()"))
        XCTAssertTrue(build.contains("mapEntryRow.bearyAddCardPressFeedback()"))

        let heatmap = try source("App/BearyHeatmapView.swift")
        XCTAssertTrue(heatmap.contains("scopeControl.addTarget(self, action: #selector(scopeChanged), for: .valueChanged)"))
        XCTAssertTrue(heatmap.contains("let tap = UITapGestureRecognizer(target: self, action: #selector(canvasTapped(_:)))"))
        XCTAssertTrue(heatmap.contains("canvas.addGestureRecognizer(tap)"))
        XCTAssertTrue(heatmap.contains("scope = scopeControl.selectedSegmentIndex == 0 ? .month : .year"))
        let canvasTap = try section(heatmap, from: "@objc private func canvasTapped", to: "private func writingDayKey")
        XCTAssertTrue(canvasTap.contains("presentFullscreen()"))
        XCTAssertFalse(heatmap.contains("bearyAddCardPressFeedback()"))
    }

    private func source(_ relative: String) throws -> String {
        let url = URL(fileURLWithPath: #file)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(relative)
        return try String(contentsOf: url, encoding: .utf8)
    }

    private func section(_ source: String, from: String, to: String) throws -> String {
        guard let start = source.range(of: from),
              let end = source.range(of: to, range: start.upperBound..<source.endIndex) else {
            throw NSError(domain: "BearyHeatmapScopeTouchTests", code: 1)
        }
        return String(source[start.lowerBound..<end.lowerBound])
    }
}
