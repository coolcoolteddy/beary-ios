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
        configure = section(source, "func configure(dayCounts:", "private func beginConfigure(visible: Bool)")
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

    def test_superseded_heatmap_workers_skip_without_replacing_publication_guard(self):
        source = read("BearyHeatmapView.swift")
        entries = section(source, "func configure(entries:", "func configure(dayCounts:")
        counts = section(source, "func configure(dayCounts:", "private func beginConfigure(visible: Bool)")
        for worker in (entries, counts):
            self.assertLess(worker.index("guard work.isLatest(generation)"), worker.index("BearyHeatmapGridModel.prepare"))
            self.assertLess(worker.index("BearyHeatmapGridModel.prepare"), worker.rindex("guard work.isLatest(generation)"))
            self.assertLess(worker.rindex("guard work.isLatest(generation)"), worker.index("DispatchQueue.main.async"))
        self.assertLess(entries.index("guard work.isLatest(generation)"), entries.index("BearyHeatmapProjection.make"))
        begin = section(source, "private func beginConfigure(visible: Bool)", "private func applyPreparedModel")
        self.assertIn("modelWork.replace(with: configureGeneration)", begin)
        retire = section(source, "func retirePaperHeatmap()", "@objc private func hideExpiredRead")
        self.assertIn("modelWork.cancel()", retire)
        self.assertIn("deinit {\n        modelWork.cancel()", source)
        apply = section(source, "private func applyPreparedModel", "private static func displayMonths")
        for token in ("currentGeneration: configureGeneration", "pendingRead.isCurrent",
                      "admission.mayShow", "reviewRead === pendingRead"):
            self.assertIn(token, apply)
        gate = section(read("BearyHeatmapGridModel.swift"), "final class BearyHeatmapWorkGate", "enum BearyHeatmapGridModel")
        self.assertEqual(gate.count("lock.withLock"), 3)
        self.assertNotIn("static var", gate)

    def test_year_metadata_eligibility_and_content_privacy(self):
        route = read("BearyProfileViewControllerThisDay.swift")
        self.assertNotIn("func openYearReview(", route)
        self.assertNotIn("readingAnnual(", route)
        self.assertNotIn("allEntries: modulesCorpus", route)
        self.assertIn("row.isCountable", read("BearyProfilePhotoItem.swift"))
        self.assertIn("liveReviewEntry(thisDayMainEntry?.id)", route)
        self.assertNotIn("renderYear(", read("BearyProfileViewControllerModules.swift"))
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
        self.assertNotIn("BearyEmote", heat)
        self.assertNotIn("dayEmoteKeys", heat)
        trace = section(heatSource, "private func traceMood(", "private func clearMoodTrail()")
        self.assertIn("guard key != activeMoodDay", trace)
        self.assertIn("moodTrail.count >= 12", trace)
        self.assertIn("BearyEmoteImages.image(", trace)
        self.assertNotIn("setNeedsDisplay", trace)
        self.assertNotIn("drawGrid(", trace)

    def test_synthetic_swipe_visits_cells_in_both_directions(self):
        from math import ceil, floor
        for columns, rows, months in ((8, 4, 1), (12, 3, 1), (16, 2, 3), (31, 1, 12)):
            for width in (320, 390, 600):
                pitch = width / columns if months == 1 else (width - 54) / (columns - 1)
                origin = pitch / 2 if months == 1 else 50
                top = 24 if columns == 8 else 0
                for index in range(months):
                    for row in range(rows):
                        y = top + (index * rows + row + 0.5) * 20
                        cell_row = floor((y - top) / 20)
                        self.assertEqual(cell_row // rows, index)
                        for first, last in ((0, columns - 1), (columns - 1, 0)):
                            dx = (last - first) * pitch
                            steps = min(80, ceil(2 * abs(dx) / pitch))
                            days = []
                            for step in range(steps + 1):
                                x = origin + first * pitch + dx * step / steps
                                col = floor((x - origin) / pitch + 0.5)
                                day = cell_row % rows * columns + col + 1
                                if day <= 31 and (not days or day != days[-1]):
                                    days.append(day)
                            expected = list(range(row * columns + 1, min(31, (row + 1) * columns) + 1))
                            self.assertEqual(days, expected if first == 0 else expected[::-1])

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
