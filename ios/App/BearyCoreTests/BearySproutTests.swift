import XCTest

final class BearySproutTests: XCTestCase {
    func testOpenPanelAcrossMidnightAndFutureEntryMaturity() throws {
        let days = Array(1...14)
        let before = SproutPresentation(SproutGrowth(days + [17], today: 15))
        let refresh = before.replacing(with: SproutGrowth(Array(days.reversed()) + [17], today: 15))
        XCTAssertTrue(before === refresh)
        let midnight = refresh.replacing(with: SproutGrowth(days + [17], today: 16))
        XCTAssertFalse(before === midnight)
        XCTAssertEqual(midnight.growth.heightDay, 14)
        XCTAssertEqual(midnight.growth.energy, 0.95, accuracy: 0.001)
        let now = Date(timeIntervalSince1970: 1000)
        let next = now.addingTimeInterval(1)
        XCTAssertNil(midnight.bendDay(for: midnight, now: now, deadline: now))
        let earlierToday = midnight.replacing(with: SproutGrowth(days, today: 17))
        let grown = earlierToday.replacing(with: SproutGrowth(days + [17], today: 17))
        XCTAssertNil(grown.bendDay(for: earlierToday, now: now, deadline: next))
        XCTAssertNil(grown.bendDay(for: midnight, now: now, deadline: next))
        XCTAssertNil(grown.replacing(with: before.growth).bendDay(for: before, now: now, deadline: next))
        var memory = SproutMemory()
        let day = try XCTUnwrap(grown.bendDay(for: grown, now: now, deadline: next))
        XCTAssertEqual(day, 15)
        let old = memory.offset(day)
        let future = memory.offset(day + 1)
        memory.bend(after: day, direction: -1)
        XCTAssertEqual(memory.offset(day), old)
        XCTAssertNotEqual(memory.offset(day + 1), future)
        let mature = grown.replacing(with: SproutGrowth(Array(1...100), today: 100))
        XCTAssertNil(mature.bendDay(for: mature, now: now, deadline: next))
    }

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

    private let owner = SproutAuthority(owner: 8, generation: 41, epoch: 3, session: 7)

    func testRapidSameDayBatchAndStaleProjection() {
        var queue = SproutCommits<Int>()
        for id in ["a", "b", "b"] {
            queue.add(id, event: .init(authority: owner, ticket: 9, revision: id == "a" ? 11 : 12, timestamp: 50))
        }
        let both = ["a": 50, "b": 50]
        XCTAssertFalse(queue.take(today: [:], authority: owner, ticket: 9, revision: 10, now: 51))
        XCTAssertFalse(queue.take(today: both, authority: owner, ticket: 8, revision: 12, now: 51))
        let changed = SproutAuthority(owner: 8, generation: 42, epoch: 3, session: 7)
        XCTAssertFalse(queue.take(today: both, authority: changed, ticket: 9, revision: 12, now: 51))
        XCTAssertTrue(queue.take(today: both, authority: owner, ticket: 9, revision: 12, now: 51))
        XCTAssertFalse(queue.take(today: both, authority: owner, ticket: 9, revision: 12, now: 51))
    }

    func testExistingDayAndHiddenReceipt() {
        var queue = SproutCommits<Int>()
        queue.add("new", event: .init(authority: owner, ticket: 9, revision: 10, timestamp: 51))
        XCTAssertFalse(queue.take(today: ["old": 50, "new": 51], authority: owner, ticket: 9, revision: 10, now: 51))
        queue.add("blocked", event: .init(authority: owner, ticket: 9, revision: 11, timestamp: 52))
        XCTAssertFalse(queue.take(today: [:], authority: owner, ticket: 9, revision: 12, now: 53))
        XCTAssertFalse(queue.take(today: ["blocked": 52], authority: owner, ticket: 9, revision: 13, now: 54))
    }

    func testUnrelatedSnapshotAndABA() {
        var queue = SproutCommits<Int>()
        queue.add("entry", event: .init(authority: owner, ticket: 9, revision: 12, timestamp: 51))
        for changed in [SproutAuthority(owner: 9, generation: 41, epoch: 3, session: 7),
                        SproutAuthority(owner: 8, generation: 41, epoch: 4, session: 7),
                        SproutAuthority(owner: 8, generation: 41, epoch: 3, session: 8)] {
            XCTAssertFalse(queue.take(today: ["entry": 51], authority: changed, ticket: 9, revision: 12, now: 55))
        }
        XCTAssertFalse(queue.take(today: [:], authority: owner, ticket: 9, revision: 13, now: 50))
        XCTAssertFalse(queue.take(today: ["other": 51], authority: owner, ticket: 9, revision: 12, now: 55))
        XCTAssertTrue(queue.take(today: ["entry": 51], authority: owner, ticket: 9, revision: 12, now: 55))
    }

    func testEqualCountReplacement() {
        var state = SproutMemory()
        state.observe(14, published: true, proof: Data([1]))
        state.observe(15, published: false, proof: Data([1]))
        XCTAssertEqual(state.pending, 14)
        state.observe(15, published: false, proof: Data([2]))
        XCTAssertNil(state.pending)
        state.observe(14, published: true, proof: Data([1]))
        XCTAssertNil(state.pending)
    }

    func testDayAndTimeZoneBoundaries() throws {
        var pacific = Calendar(identifier: .gregorian)
        pacific.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        var tokyo = pacific
        tokyo.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        for (month, day, hours) in [(3, 10, 23), (11, 3, 25)] {
            let date = try XCTUnwrap(pacific.date(from: DateComponents(year: 2024, month: month, day: day)))
            let next = try XCTUnwrap(pacific.date(byAdding: .day, value: 1, to: date))
            let first = try XCTUnwrap(SproutDay.ordinal(date, in: pacific))
            let last = try XCTUnwrap(SproutDay.ordinal(next, in: pacific))
            XCTAssertEqual(next.timeIntervalSince(date), Double(hours * 3600))
            XCTAssertEqual(last - first, 1)
            XCTAssertEqual(SproutGrowth([first, last], today: first).heightDay, 1)
            let pm = date.addingTimeInterval(13 * 3600)
            XCTAssertEqual(SproutDay.ordinal(pm, in: pacific), first)
            XCTAssertEqual(SproutDay.ordinal(pm, in: tokyo), last)
            let midnight = tokyo.startOfDay(for: pm)
            XCTAssertEqual(tokyo.component(.day, from: pm), day + 1)
            XCTAssertEqual(SproutDay.ordinal(midnight.addingTimeInterval(-1), in: tokyo), first)
            XCTAssertEqual(SproutDay.ordinal(midnight, in: tokyo), last)
            XCTAssertEqual(SproutDay.ordinal(midnight, in: pacific), first)
        }
    }

    func testCancelledOrReducedFeedback() {
        for current in [false, true] {
            for attached in [false, true] {
                for active in [false, true] {
                    for reduced in [false, true] {
                        let result = SproutDay.feedback(current: current, attached: attached, active: active, reduced: reduced)
                        XCTAssertEqual(result.show, current && attached && active)
                        XCTAssertEqual(result.animate, result.show && !reduced)
                    }
                }
            }
        }
    }

    func testWeekOffRestoresInThreeWritingDays() {
        let history = Array(1...14)
        for i in 0...3 {
            let days = history + Array(22..<(22 + i))
            let value = SproutGrowth(days, today: max(22, 21 + i))
            XCTAssertEqual(value.energy, 0.4 + 0.2 * Double(i), accuracy: 0.0001)
            XCTAssertEqual(value.heightDay, 14 + i)
        }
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
