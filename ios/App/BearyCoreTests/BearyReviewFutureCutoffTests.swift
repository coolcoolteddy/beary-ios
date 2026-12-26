import XCTest

/// 专家 D 组回顾包（11-N1／11-N3）契约测试：未来篇不进回顾聚合的
/// 唯一判据 BearyReviewCutoff，与热力心情竞选先滤可露再取最新。
/// availableYears／writingStats／入口计数／FancyYearData 均走此判据
/// （所在文件不在单测 target，此处钉判据本身与投影）。
final class BearyReviewFutureCutoffTests: XCTestCase {
    private func entry(id: String, createdAt: Int?, faceLocked: Int? = nil,
                       response: String? = nil) -> Entry {
        var e = Entry()
        e.id = id
        e.content = "synthetic"
        e.createdAt = createdAt
        e.faceLocked = faceLocked
        e.tzName = "UTC"
        e.emotes = response.map { [EmoteCount(emote: $0, count: 1, mine: true)] }
        return e
    }

    func testCutoffExcludesFutureKeepsPastAndUndated() {
        let now = Date(millisecondsSince1970: 1_700_000_000_000)
        let past = entry(id: "past", createdAt: 1_700_000_000_000 - 1)
        let exact = entry(id: "exact", createdAt: 1_700_000_000_000)
        let future = entry(id: "future", createdAt: 1_700_000_000_000 + 1)
        let nextYear = entry(id: "next-year", createdAt: 1_700_000_000_000 + 31_536_000_000)
        let undated = entry(id: "undated", createdAt: nil)
        XCTAssertTrue(BearyReviewCutoff.includes(past, now: now))
        XCTAssertTrue(BearyReviewCutoff.includes(exact, now: now))
        XCTAssertFalse(BearyReviewCutoff.includes(future, now: now))
        XCTAssertFalse(BearyReviewCutoff.includes(nextYear, now: now))
        // 无日期不冒充未来，由各聚合原口径处理。
        XCTAssertTrue(BearyReviewCutoff.includes(undated, now: now))
        XCTAssertEqual(
            BearyReviewCutoff.entries([past, future, nextYear, exact], now: now)
                .map { $0.id ?? "" },
            ["past", "exact"])
    }

    func testCutoffOnlyFutureCorpusAggregatesToEmpty() {
        // 只有未来篇时聚合输入为空：年份切换不出现未来年、
        // 入口计数为 0、统计总篇数为 0 的共同前提。
        let now = Date(millisecondsSince1970: 1_700_000_000_000)
        let corpus = [entry(id: "a", createdAt: 1_700_000_000_001),
                      entry(id: "b", createdAt: 1_800_000_000_000)]
        XCTAssertTrue(BearyReviewCutoff.entries(corpus, now: now).isEmpty)
    }

    func testHeatmapLockedLatestKeepsEarlierMoodAndCount() throws {
        let day = try XCTUnwrap(BearyBeijingDay.dayKey(ofMs: 1_700_000_000_000, tzName: "UTC"))
        let earlier = entry(id: "earlier", createdAt: 1_700_000_000_000, response: "happy")
        let lockedLatest = entry(id: "locked", createdAt: 1_700_000_000_001,
                                 faceLocked: 1, response: "cry")
        let projection = BearyHeatmapProjection.make(from: [earlier, lockedLatest]) {
            $0.emotes?.first(where: { $0.mine == true })?.emote
        }
        // 计数含上锁篇（口径不变），心情回退到最新可露篇。
        XCTAssertEqual(projection.dayCounts, [day: 2])
        XCTAssertEqual(projection.dayEmoteKeys, [day: "happy"])
    }

    func testHeatmapAllLockedDayHasCountButNoMood() throws {
        let day = try XCTUnwrap(BearyBeijingDay.dayKey(ofMs: 1_700_000_000_000, tzName: "UTC"))
        let locked = entry(id: "locked", createdAt: 1_700_000_000_000,
                           faceLocked: 1, response: "cry")
        let projection = BearyHeatmapProjection.make(from: [locked]) {
            $0.emotes?.first(where: { $0.mine == true })?.emote
        }
        XCTAssertEqual(projection.dayCounts, [day: 1])
        XCTAssertTrue(projection.dayEmoteKeys.isEmpty)
    }
}
