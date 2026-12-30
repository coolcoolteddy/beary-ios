import XCTest

final class BearySproutTests: XCTestCase {
    func testReturn() {
        let days = Array(1...14)
        for (now, extra, expected) in [(15, [Int](), 1.0), (18, [], 0.7), (18, [18], 0.85), (19, [18,19], 1.0), (40, [], 0.0)] {
            let plant = SproutGrowth(days + extra, today: now)
            XCTAssertEqual(plant.energy, expected, accuracy: 0.001)
            XCTAssertEqual(plant.heightDay, 14 + extra.count)
        }
    }

    func testVisibilityAndDuplicateDays() {
        XCTAssertEqual(SproutGrowth([1,1,2,4], today: 2), SproutGrowth([2,1], today: 2))
        XCTAssertEqual(SproutGrowth([], today: 3).stage, 0)
        XCTAssertEqual(SproutGrowth(Array(0...180), today: 180).heightDay, 100)
        for n in 1...200 {
            let energy = SproutGrowth((1...n).map { $0 * 3 }, today: n * 3).energy
            XCTAssertTrue((0...1).contains(energy))
        }
    }

    func testFutureOnly() {
        var state = SproutMemory()
        state.bend(after: 7, direction: -1)
        let old = state.offset(14)
        state.bend(after: 14, direction: 1)
        XCTAssertEqual(state.offset(14), old)
        XCTAssertGreaterThan(state.offset(21), old)
        for n in 1...100 { XCTAssertLessThanOrEqual(abs(state.offset(n)), 64) }
        state.bend(after: 100, direction: -1)
        XCTAssertNil(state.turns[100])
    }

    func testMilestone() {
        var state = SproutMemory()
        state.observe(7, published: false)
        XCTAssertNil(state.pending)
        state.observe(14, published: true)
        XCTAssertEqual(state.pending, 14)
        state.read()
        state.observe(7, published: false)
        state.observe(14, published: true)
        XCTAssertNil(state.pending)
        state.observe(30, published: true)
        state.observe(14, published: false)
        XCTAssertNil(state.pending)
        XCTAssertTrue(state.turns.isEmpty)
    }

    func testPublicationABAAndRevocation() {
        func accepts(_ eligible: String?, _ epoch: Int, _ session: Int, _ write: Bool) -> Bool {
            SproutGate.accepts("synthetic", eligible: eligible, epoch: epoch, currentEpoch: 3,
                               session: session, currentSession: 8, currentWrite: write)
        }
        XCTAssertTrue(accepts("synthetic", 3, 8, true))
        XCTAssertFalse(accepts(nil, 3, 8, true))
        XCTAssertFalse(accepts("synthetic", 2, 8, true))
        XCTAssertFalse(accepts("synthetic", 3, 7, true))
        XCTAssertFalse(accepts("synthetic", 3, 8, false))
    }

    func testRestartAndSilentRestore() throws {
        var state = SproutMemory()
        state.observe(30, published: true)
        state.bend(after: 30, direction: 1)
        let saved = try JSONEncoder().encode(state)
        var restored = try JSONDecoder().decode(SproutMemory.self, from: saved)
        XCTAssertEqual(state, restored)
        restored.observe(0, published: false)
        XCTAssertNil(restored.pending)
        XCTAssertTrue(restored.turns.isEmpty)
        restored.observe(30, published: false)
        XCTAssertNil(restored.pending)
    }
}
