#!/usr/bin/env python3
"""Static regression contracts for review UI. UIKit/device timing must be tested natively."""
from pathlib import Path
import unittest
import random

ROOT = Path(__file__).resolve().parents[1] / "ios/App/App"
def read(name):
    return (ROOT / name).read_text()
def section(source, start, end):
    return source.split(start, 1)[1].split(end, 1)[0]

class ReviewContracts(unittest.TestCase):
    def test_scope_single_update(self):
        source = read("BearyHeatmapView.swift")
        configure = section(source, "func configure(dayCounts:", "private func beginConfigure()")
        self.assertIn("heatmapModelQueue.async", configure)
        self.assertIn("BearyHeatmapGridModel.prepare", configure)
        self.assertNotIn("applyScopeState()", configure)
        self.assertIn("applyScopeState()", section(source, "private func applyPreparedModel", "private static func displayMonths"))
        for begin, end in (("private func scopeChanged()", "func setScope("),
                           ("private func scopeChangedFromFullscreen()", "private func applyScopeState()")):
            self.assertIn("applyScopeState()", section(source, begin, end))
        shared = section(source, "private func applyScopeState()", "@objc private func canvasTapped")
        for field in ("singleMonthRows", "summaryLabel.text", "rebuildCanvasAccessibility()", "canvasHeightConstraint"):
            self.assertIn(field, shared)
        self.assertIn("timeZone: configuredTimeZone", source)

    def test_year_metadata_eligibility_and_content_privacy(self):
        route = section(read("BearyProfileViewControllerThisDay.swift"), "func openYearReview()", "// MARK: 批 D")
        self.assertIn("countableEntries", route)
        self.assertIn("allEntries: countable", route)
        report = read("BearyYearReviewFancyViewController.swift")
        self.assertIn("$0.isContentExposable", report)
        self.assertIn("for entry in yearEntries where !entry.isFaceLocked", report)
        request = section(report, "private func requestWordprint()", "// MARK: - 小部件")
        self.assertNotIn("FancyYearData(", request)
        self.assertIn("yearEntries(entries:", request)

    def test_stats_worker_and_stale_rejection(self):
        source = read("BearyProfilePersonalModules.swift")
        task = section(source, "static func writingStatsAsync(", "/// 月柱点选容器")
        self.assertLess(task.index("writingStatsQueue.async"), task.index("writingStatsFingerprint"))
        self.assertIn("DispatchQueue.main.async { completion(cached) }", task)
        render = section(read("BearyProfileViewControllerStats.swift"), "func renderStats(", "func clearStatsForSourceChange()")
        for guard in ("self.statsRequest == request", "self.modulesGeneration == generation",
                      "self.modulesProfileId == profileId", "currentSessionGeneration == sessionGeneration", "authEpoch == authEpoch"):
            self.assertIn(guard, render)
        self.assertIn("statsRequest += 1", section(read("BearyProfileViewControllerModules.swift"), "func renderModules()", "mapEntryHasLocatedEntries"))

    def test_map_presence_and_draw_reuse(self):
        location = read("BearyLocation.swift")
        self.assertIn("entries.contains { groupDescriptor", location)
        self.assertIn("guard let group = groupDescriptor", location)
        modules = read("BearyProfileViewControllerModules.swift")
        self.assertIn("BearyLocationMap.hasGroups", modules)
        self.assertIn("renderedMapThumbnailCoordinates.elementsEqual", modules)
        heatSource = read("BearyHeatmapView.swift")
        self.assertIn("BearyHeatmapBitmapCacheKey.shouldReuse", heatSource)
        heat = section(heatSource, "private func drawGrid(", "// MARK: - 点按与读屏")
        self.assertIn("var drawImages: [String: CGImage]", heat)
        self.assertIn("var failedImages = Set<String>()", heat)
        self.assertIn("gridDays[index][day - 1].emote", heat)

    def test_synthetic_segment_equivalence(self):
        # Compare the legacy formula and the new pre-resolved day indexing over
        # different calendar lengths, row widths, future-day cutoffs and counts.
        # This is an algorithm fixture, not execution of UIKit drawing.
        rng = random.Random(20261224)
        for length in (28, 29, 30, 31):
            for width in (8, 16, 31):
                for _ in range(30):
                    counts = [rng.randrange(4) for _ in range(length)]
                    today = rng.randrange(1, length + 1)
                    legacy = [day for day in range(1, length) if (day - 1) % width != width - 1 and day + 1 <= today and counts[day - 1] > 0 and counts[day] > 0]
                    grid = [(n, index + 1 > today) for index, n in enumerate(counts)]
                    revised = [day for day in range(1, length) if (day - 1) % width != width - 1 and not grid[day][1] and grid[day - 1][0] > 0 and grid[day][0] > 0]
                    self.assertEqual(legacy, revised)

if __name__ == "__main__":
    unittest.main()
