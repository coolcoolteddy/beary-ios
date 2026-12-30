import XCTest

final class BearyToolbarOrderTests: XCTestCase {
    func testResetUndoAndDraftIsolation() throws {
        var saved = BearyToolbarOrder()
        saved.ids.insert("unknown", at: 2)
        saved.hidden = ["unknown", "quote"]
        var draft = saved
        draft.move("template", hidden: false, index: 6, camera: true)
        XCTAssertEqual(saved.ids.first, "template")
        XCTAssertEqual(draft.list(false, true).last, "template")
        let undo = draft
        draft.restoreDefaults()
        XCTAssertEqual(draft.list(false, true), BearyToolbarOrder.tools)
        XCTAssertTrue(draft.hidden.contains("unknown"))
        XCTAssertEqual(draft.ids[2], "unknown")
        draft = undo
        let data = try JSONEncoder().encode(draft)
        XCTAssertEqual(try JSONDecoder().decode(BearyToolbarOrder.self, from: data), undo)
    }

    func testProjectionAndRestore() {
        var state = BearyToolbarOrder()
        state.ids.insert("future", at: 1)
        state.ids.append("song")
        state.normalize()
        state.move("mention", hidden: false, index: 0, camera: false)
        XCTAssertEqual(state.list(false, false).first, "mention")
        XCTAssertEqual(state.ids[1], "future")
        XCTAssertEqual(state.ids[3], "camera")
        XCTAssertEqual(state.list(false, true).count, 8)
        let before = state
        state.move("mention", hidden: true, index: 0, camera: false)
        XCTAssertEqual(state.list(true, false), ["mention"])
        state.move("mention", hidden: false, index: 0, camera: false)
        XCTAssertEqual(state.list(false, false), before.list(false, false))
    }

    func testLastUsableAndMissingIDs() {
        var state = BearyToolbarOrder()
        state.ids = ["voice"]
        state.normalize()
        XCTAssertEqual(state.ids.first, "voice")
        for id in state.list(false, false) {
            state.move(id, hidden: true, index: 0, camera: false)
        }
        XCTAssertEqual(state.list(false, false).count, 1)
        XCTAssertEqual(state.list(false, true).count, 2)
        state.hidden = Set(state.ids)
        state.normalize()
        XCTAssertFalse(state.list(false, false).isEmpty)
    }

    func testGridBoundaries() {
        for (width, count, columns, margin) in [(320,7,7,6), (352,8,8,0), (320,8,4,16), (390,8,8,16)] {
            let grid = ToolbarGrid(width: CGFloat(width), count: count, minimum: 44, inset: 16)
            XCTAssertEqual(grid.columns, columns)
            XCTAssertEqual(grid.margin, CGFloat(margin))
        }
    }

    func testPostLiftFrames() {
        // Lift B from A B C D. Remaining frames keep the gap until drop.
        let frames = [0,2,3].map { CGRect(x: $0 * 50, y: 0, width: 50, height: 44) }
        for rtl in [false,true] {
            let boxes = rtl ? frames.map { CGRect(x: 200 - $0.maxX, y: 0, width: 50, height: 44) } : frames
            for (x, expected) in [(5,0),(110,1),(135,2),(185,3)] {
                let p = CGPoint(x: rtl ? 200 - x : x, y: 22)
                XCTAssertEqual(ToolbarDrop.index(p, frames: boxes, grid: true, rtl: rtl), expected)
            }
        }
        let rows = [CGRect(x: 0, y: 0, width: 50, height: 44),
                    CGRect(x: 0, y: 44, width: 50, height: 44)]
        XCTAssertEqual(ToolbarDrop.index(CGPoint(x: 45, y: 70), frames: rows, grid: true, rtl: false), 2)
        XCTAssertEqual(ToolbarDrop.index(CGPoint(x: 5, y: 5), frames: rows, grid: true, rtl: false), 0)
        let tall = [CGRect(x: 0, y: 0, width: 280, height: 104)]
        XCTAssertEqual(ToolbarDrop.index(CGPoint(x: 265, y: 42), frames: tall, grid: false, rtl: false), 0)
        XCTAssertEqual(ToolbarDrop.index(CGPoint(x: 265, y: 85), frames: tall, grid: false, rtl: false), 1)
        XCTAssertEqual(ToolbarDrop.index(.zero, frames: [], grid: false, rtl: false), 0)
    }

    func testStationaryEdgeBoundsAndExit() {
        let viewport = CGRect(x: 0, y: 100, width: 320, height: 180)
        func step(_ y: CGFloat, _ offset: CGFloat) -> CGFloat {
            ToolbarDrop.step(CGPoint(x: 80, y: y), viewport: viewport, offset: offset, height: 397, band: 24)
        }
        var offset: CGFloat = 0
        for _ in 0..<100 { offset += step(278, offset) }
        XCTAssertEqual(offset, 217)
        XCTAssertEqual(step(279, offset), 0)
        XCTAssertEqual(step(281, 50), 0)
        XCTAssertEqual(step(190, 50), 0)
        for _ in 0..<100 { offset += step(101, offset) }
        XCTAssertEqual(offset, 0)
    }

    func testAccountAndCAS() {
        let original = ToolbarSession(key: "a", generation: 1, epoch: 1)
        let initial = BearyToolbarOrder()
        var changed = initial
        changed.move("image", hidden: true, index: 0, camera: true)
        XCTAssertTrue(original.accepts(original, initial: initial, stored: initial))
        XCTAssertFalse(original.accepts(original, initial: initial, stored: changed))
        XCTAssertFalse(original.accepts(nil, initial: initial, stored: initial))
        for other in [ToolbarSession(key: "guest", generation: 1, epoch: 1),
                      ToolbarSession(key: "a", generation: 3, epoch: 1),
                      ToolbarSession(key: "a", generation: 1, epoch: 2)] {
            XCTAssertFalse(original.accepts(other, initial: initial, stored: initial))
        }
    }
}
