import XCTest

final class BearyDelayedAnnotationTests: XCTestCase {

    private func entry(id: String, daysAgo: Int, now: Date,
                       archived: Int? = nil, faceLocked: Int? = nil) -> Entry {
        var entry = Entry()
        entry.id = id
        entry.content = "body"
        entry.createdAt = Int(now.timeIntervalSince1970 * 1000)
            - daysAgo * 24 * 3600 * 1000
        entry.archived = archived
        entry.faceLocked = faceLocked
        entry.tzName = "Asia/Shanghai"
        return entry
    }

    func testSevenAndThirtyMilestones() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertNil(BearyDelayedAnnotation.candidate(
            entries: [entry(id: "a", daysAgo: 6, now: now)], now: now,
            annotatedAtMsByEntryId: [:], dismissed: []))
        XCTAssertEqual(BearyDelayedAnnotation.candidate(
            entries: [entry(id: "a", daysAgo: 7, now: now)], now: now,
            annotatedAtMsByEntryId: [:], dismissed: [])?.milestoneDays, 7)
        XCTAssertEqual(BearyDelayedAnnotation.candidate(
            entries: [entry(id: "a", daysAgo: 45, now: now)], now: now,
            annotatedAtMsByEntryId: [:], dismissed: [])?.milestoneDays, 30)
    }

    func testAnnotatedAndDismissedDedupPerMilestone() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let old = entry(id: "a", daysAgo: 30, now: now)
        let annotatedAt7 = Int64(old.createdAt!) + 8 * 24 * 3600 * 1000
        XCTAssertEqual(BearyDelayedAnnotation.candidate(
            entries: [old], now: now,
            annotatedAtMsByEntryId: ["a": [annotatedAt7]],
            dismissed: [])?.milestoneDays, 30)
        let annotatedAt30 = Int64(old.createdAt!) + 30 * 24 * 3600 * 1000
        XCTAssertNil(BearyDelayedAnnotation.candidate(
            entries: [old], now: now,
            annotatedAtMsByEntryId: ["a": [annotatedAt30]], dismissed: []))
        XCTAssertNil(BearyDelayedAnnotation.candidate(
            entries: [old], now: now, annotatedAtMsByEntryId: [:],
            dismissed: ["a|30"]))
        XCTAssertNotNil(BearyDelayedAnnotation.candidate(
            entries: [old], now: now, annotatedAtMsByEntryId: [:],
            dismissed: ["a|7"]))
    }

    func testVaultLockedSampleExcludedAndNewestWins() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertNil(BearyDelayedAnnotation.candidate(
            entries: [entry(id: "v", daysAgo: 10, now: now, archived: 1),
                      entry(id: "l", daysAgo: 10, now: now, faceLocked: 1),
                      entry(id: "sample-1", daysAgo: 10, now: now)],
            now: now, annotatedAtMsByEntryId: [:], dismissed: []))
        let picked = BearyDelayedAnnotation.candidate(
            entries: [entry(id: "old", daysAgo: 40, now: now),
                      entry(id: "new", daysAgo: 8, now: now)],
            now: now, annotatedAtMsByEntryId: [:], dismissed: [])
        XCTAssertEqual(picked?.entryId, "new")
    }
}
