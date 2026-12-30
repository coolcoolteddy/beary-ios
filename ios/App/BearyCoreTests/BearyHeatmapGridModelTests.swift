import XCTest

/// Heatmap model equivalence, stale generation drops, and bitmap cache key hits.
final class BearyHeatmapGridModelTests: XCTestCase {
    func testSupersededQueuedModelsSkipAndInstancesDoNotCancelEachOther() {
        let first = BearyHeatmapWorkGate()
        let other = BearyHeatmapWorkGate()
        let serial = DispatchQueue(label: "fixture.heatmap.queue")
        let start = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        serial.async {
            start.signal()
            release.wait()
        }
        XCTAssertEqual(start.wait(timeout: .now() + 5), .success)
        defer { release.signal() }
        let finished = expectation(description: "latest model only")
        let skipped = expectation(description: "superseded models skipped")
        skipped.expectedFulfillmentCount = 2
        for generation in 1...3 {
            first.replace(with: generation)
            serial.async {
                if first.isLatest(generation) {
                    XCTAssertEqual(generation, 3)
                    let counts = ["2026-12-01": 2]
                    let actual = BearyHeatmapGridModel.prepare(dayCounts: counts, dayEmoteKeys: [:],
                        todayYear: 2026, todayMonth: 12, todayDay: 2)
                    XCTAssertEqual(actual.monthRangeTotal, 2)
                    finished.fulfill()
                } else {
                    skipped.fulfill()
                }
            }
        }
        other.replace(with: 1)
        XCTAssertTrue(other.isLatest(1))
        release.signal()
        wait(for: [finished, skipped], timeout: 5)
        first.cancel()
        XCTAssertFalse(first.isLatest(3))
        XCTAssertTrue(other.isLatest(1))
        first.replace(with: 4)
        XCTAssertTrue(first.isLatest(4))
        XCTAssertFalse(first.isLatest(3))
        other.cancel()
        XCTAssertTrue(first.isLatest(4))
        XCTAssertFalse(other.isLatest(1))
    }

    func testDisplayMonthsAndGridMatchLegacyDayWalk() {
        let counts = [
            "2025-01-03": 1,
            "2025-01-15": 2,
            "2025-02-01": 1,
            "2025-03-09": 4,
            "2025-03-10": 1,
            "2025-04-01": 0,
        ]
        let emotes = ["2025-03-09": "bear_happy"]
        let model = BearyHeatmapGridModel.prepare(
            dayCounts: counts, dayEmoteKeys: emotes,
            todayYear: 2025, todayMonth: 3, todayDay: 9)

        XCTAssertEqual(model.allMonths, [
            BearyHeatmapMonth(year: 2025, month: 1),
            BearyHeatmapMonth(year: 2025, month: 2),
            BearyHeatmapMonth(year: 2025, month: 3),
        ])
        XCTAssertEqual(model.yearGrid.count, 3)
        XCTAssertEqual(model.yearGrid[0].count, 31)
        XCTAssertEqual(model.yearGrid[0][2].count, 1)
        XCTAssertEqual(model.yearGrid[0][14].count, 2)
        XCTAssertFalse(model.yearGrid[0][2].future)
        XCTAssertEqual(model.yearGrid[2][8].count, 4)
        XCTAssertEqual(model.yearGrid[2][8].emote, "bear_happy")
        XCTAssertTrue(model.yearGrid[2][9].future)
        XCTAssertEqual(model.yearGrid[2][9].count, 1)
        XCTAssertEqual(model.monthGrid.count, 1)
        XCTAssertEqual(model.monthGrid[0][8].emote, "bear_happy")
        XCTAssertEqual(model.monthRangeTotal, 4)
        XCTAssertEqual(model.yearRangeTotal, 1 + 2 + 1 + 4)
        XCTAssertEqual(model.longestStreak, 1)
    }

    func testTraceableMoodUsesDisplayedWritingDaysAndExcludesFutureOrEmptyCells() {
        let counts = ["2025-02-02": 1, "2025-03-05": 1,
                      "2025-03-10": 1, "2025-03-03": 0]
        let pastOnly = ["2025-02-02": "bear_happy", "2025-03-10": "bear_happy",
                        "2025-03-03": "bear_happy"]
        let model = BearyHeatmapGridModel.prepare(dayCounts: counts, dayEmoteKeys: pastOnly,
            todayYear: 2025, todayMonth: 3, todayDay: 9)
        XCTAssertFalse(model.hasTraceableMood(inYear: false))
        XCTAssertTrue(model.hasTraceableMood(inYear: true))
        var current = pastOnly
        current["2025-03-05"] = "bear_happy"
        let withCurrent = BearyHeatmapGridModel.prepare(dayCounts: counts, dayEmoteKeys: current,
            todayYear: 2025, todayMonth: 3, todayDay: 9)
        XCTAssertTrue(withCurrent.hasTraceableMood(inYear: false))
        let empty = BearyHeatmapGridModel.prepare(dayCounts: [:], dayEmoteKeys: current,
            todayYear: 2025, todayMonth: 3, todayDay: 9)
        XCTAssertFalse(empty.hasTraceableMood(inYear: true))
    }

    func testLongestStreakCrossesMonthAndIgnoresFutureDays() {
        let counts = [
            "2025-01-30": 1,
            "2025-01-31": 1,
            "2025-02-01": 1,
            "2025-02-02": 1,
            "2025-03-20": 1,
        ]
        let streak = BearyHeatmapGridModel.longestStreak(
            dayCounts: counts, todayYear: 2025, todayMonth: 2, todayDay: 2)
        XCTAssertEqual(streak, 4)
    }

    func testEmptyCountsStayRippleWindow() {
        let model = BearyHeatmapGridModel.prepare(
            dayCounts: [:], dayEmoteKeys: [:],
            todayYear: 2026, todayMonth: 12, todayDay: 24)
        XCTAssertTrue(model.allMonths.isEmpty)
        XCTAssertTrue(model.monthGrid.isEmpty)
        XCTAssertTrue(model.yearGrid.isEmpty)
        XCTAssertEqual(model.yearRangeTotal, 0)
        XCTAssertEqual(model.longestStreak, 0)
    }

    func testFutureFirstMonthCollapsesToTodayMonth() {
        let months = BearyHeatmapGridModel.displayMonths(
            dayCounts: ["2026-08-01": 1], todayYear: 2026, todayMonth: 3)
        XCTAssertEqual(months, [BearyHeatmapMonth(year: 2026, month: 3)])
    }

    func testWindowKeepsLatestTwelveMonths() {
        var counts: [String: Int] = [:]
        for month in 1...12 {
            counts[String(format: "2025-%02d-01", month)] = 1
        }
        counts["2024-12-01"] = 1
        let months = BearyHeatmapGridModel.displayMonths(
            dayCounts: counts, todayYear: 2025, todayMonth: 12)
        XCTAssertEqual(months.count, 12)
        XCTAssertEqual(months.first, BearyHeatmapMonth(year: 2025, month: 1))
        XCTAssertEqual(months.last, BearyHeatmapMonth(year: 2025, month: 12))
    }

    func testStaleGenerationDoesNotReplaceCurrentModel() {
        XCTAssertTrue(BearyHeatmapGridModel.accepts(resultGeneration: 4, currentGeneration: 4))
        XCTAssertFalse(BearyHeatmapGridModel.accepts(resultGeneration: 3, currentGeneration: 4))
        XCTAssertFalse(BearyHeatmapGridModel.accepts(resultGeneration: 5, currentGeneration: 4))
    }

    func testBitmapCacheHitsOnlyWhenDrawInputsMatch() {
        let base = sampleKey()
        XCTAssertTrue(BearyHeatmapBitmapCacheKey.shouldReuse(cached: base, incoming: base, lineProgress: 1))
        XCTAssertFalse(BearyHeatmapBitmapCacheKey.shouldReuse(cached: nil, incoming: base, lineProgress: 1))
        XCTAssertFalse(BearyHeatmapBitmapCacheKey.shouldReuse(cached: base, incoming: base, lineProgress: 0.4))
        XCTAssertFalse(BearyHeatmapBitmapCacheKey.canStore(lineProgress: 0.99))

        var size = base
        size.width = 320
        XCTAssertFalse(BearyHeatmapBitmapCacheKey.shouldReuse(cached: base, incoming: size, lineProgress: 1))

        var scale = base
        scale.scale = 2
        XCTAssertFalse(BearyHeatmapBitmapCacheKey.shouldReuse(cached: base, incoming: scale, lineProgress: 1))

        var theme = base
        theme.userInterfaceStyle = 2
        XCTAssertFalse(BearyHeatmapBitmapCacheKey.shouldReuse(cached: base, incoming: theme, lineProgress: 1))

        var contrast = base
        contrast.accessibilityContrast = 1
        XCTAssertFalse(BearyHeatmapBitmapCacheKey.shouldReuse(cached: base, incoming: contrast, lineProgress: 1))

        var typeSize = base
        typeSize.contentSizeCategory = "UICTContentSizeCategoryAccessibilityL"
        XCTAssertFalse(BearyHeatmapBitmapCacheKey.shouldReuse(cached: base, incoming: typeSize, lineProgress: 1))

        var data = base
        data.dayCounts["2025-03-09"] = 2
        XCTAssertFalse(BearyHeatmapBitmapCacheKey.shouldReuse(cached: base, incoming: data, lineProgress: 1))

        var emote = base
        emote.dayEmoteKeys["2025-03-09"] = "bear_sad"
        XCTAssertFalse(BearyHeatmapBitmapCacheKey.shouldReuse(cached: base, incoming: emote, lineProgress: 1))

        var today = base
        today.todayDay = 10
        XCTAssertFalse(BearyHeatmapBitmapCacheKey.shouldReuse(cached: base, incoming: today, lineProgress: 1))

        var scope = base
        scope.scopeIsMonth = false
        XCTAssertFalse(BearyHeatmapBitmapCacheKey.shouldReuse(cached: base, incoming: scope, lineProgress: 1))
    }

    func testConfigureAppliesModelOffMainAndDropsStaleResult() throws {
        let source = try heatmapSource()
        let configure = try section(source, from: "func configure(dayCounts:", to: "private func beginConfigure(visible:")
        // Both entry points prepare on the model queue and publish only on main.
        XCTAssertTrue(configure.contains("heatmapModelQueue.async"))
        XCTAssertTrue(configure.contains("BearyHeatmapGridModel.prepare"))
        XCTAssertTrue(configure.contains("DispatchQueue.main.async"))
        XCTAssertFalse(configure.contains("applyScopeState()"))
        let entries = try section(source, from: "func configure(entries:", to: "func configure(dayCounts:")
        XCTAssertTrue(entries.contains("heatmapModelQueue.async"))
        XCTAssertTrue(entries.contains("BearyHeatmapProjection.make"))
        XCTAssertTrue(entries.contains("BearyHeatmapGridModel.prepare"))
        XCTAssertTrue(entries.contains("DispatchQueue.main.async"))
        XCTAssertFalse(entries.contains("applyScopeState()"))

        let begin = try section(source, from: "private func beginConfigure(visible:", to: "private func applyPreparedModel")
        XCTAssertTrue(begin.contains("configureGeneration += 1"))
        XCTAssertTrue(begin.contains("pendingRead = reviewRead"))
        XCTAssertTrue(begin.contains("admission.begin"))
        XCTAssertTrue(begin.contains("modelRead?.isCurrent != true"))
        XCTAssertTrue(begin.contains("concealExpiredModel()"))
        XCTAssertTrue(begin.contains("isHidden = true"))

        let apply = try section(source, from: "private func applyPreparedModel", to: "private static func displayMonths")
        XCTAssertTrue(apply.contains("BearyHeatmapGridModel.accepts"))
        XCTAssertTrue(apply.contains("pendingRead.isCurrent"))
        XCTAssertTrue(apply.contains("admission.mayShow"))
        XCTAssertTrue(apply.contains("current: reviewRead === pendingRead"))
        XCTAssertTrue(apply.contains("retirePaperHeatmap()"))
        XCTAssertTrue(apply.contains("applyScopeState()"))
        XCTAssertTrue(apply.contains("onPreparedModelApplied"))
        let admitted = try XCTUnwrap(apply.range(of: "admission.mayShow"))
        let published = try XCTUnwrap(apply.range(of: "preparedModel = model"))
        XCTAssertLessThan(admitted.lowerBound, published.lowerBound)
        let current = try XCTUnwrap(apply.range(of: "modelRead?.isCurrent == true"))
        let visible = try XCTUnwrap(apply.range(of: "isHidden = false"))
        XCTAssertLessThan(current.lowerBound, visible.lowerBound)
    }

    func testCachedGridKeepsDotsAndOnlyLongPressRevealsMoods() throws {
        let source = try heatmapSource()
        XCTAssertTrue(source.contains("BearyHeatmapBitmapCacheKey.shouldReuse"))
        XCTAssertTrue(source.contains("cachedBitmap"))
        let draw = try section(source, from: "private func drawGrid(", to: "private func drawRipples(")
        XCTAssertTrue(draw.contains("handDotPath("))
        XCTAssertFalse(draw.contains("BearyEmote"))
        XCTAssertFalse(draw.contains("dayEmoteKeys"))
        XCTAssertTrue(source.contains("canvas.addGestureRecognizer(moodLongPress)"))
        let trace = try section(source, from: "private func traceMood(", to: "private func leaveMood(")
        XCTAssertTrue(trace.contains("writingDayKey(monthsList[index], day: day)"))
        XCTAssertTrue(trace.contains("dayEmoteKeys[key]"))
        XCTAssertTrue(trace.contains("if press.state == .ended"))
        XCTAssertFalse(trace.contains("setNeedsDisplay"))
        XCTAssertFalse(trace.contains("openWritingDay("))
        let fade = try section(source, from: "private func leaveMood(", to: "private func clearMoodTrail()")
        XCTAssertTrue(fade.contains("BearyMotion.animated(true)"))
        XCTAssertTrue(fade.contains("icon.alpha = 0"))
        XCTAssertTrue(fade.contains("$0.view === icon"))
    }

    private func sampleKey() -> BearyHeatmapBitmapCacheKey {
        BearyHeatmapBitmapCacheKey(
            width: 358, height: 220, scale: 3,
            userInterfaceStyle: 1, accessibilityContrast: 0,
            contentSizeCategory: "UICTContentSizeCategoryL",
            localeIdentifier: "zh-Hans",
            scopeIsMonth: true, isFullscreen: false, isPaperEmbedded: true,
            singleMonthRows: 3,
            todayYear: 2025, todayMonth: 3, todayDay: 9,
            months: [BearyHeatmapMonth(year: 2025, month: 3)],
            dayCounts: ["2025-03-09": 1],
            dayEmoteKeys: ["2025-03-09": "bear_happy"])
    }

    private func heatmapSource() throws -> String {
        let url = URL(fileURLWithPath: #file)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("App/BearyHeatmapView.swift")
        return try String(contentsOf: url, encoding: .utf8)
    }

    private func section(_ source: String, from: String, to: String) throws -> String {
        guard let start = source.range(of: from),
              let end = source.range(of: to, range: start.upperBound..<source.endIndex) else {
            throw NSError(domain: "BearyHeatmapGridModelTests", code: 1)
        }
        return String(source[start.lowerBound..<end.lowerBound])
    }
}
