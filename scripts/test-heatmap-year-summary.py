"""Run with python3 and swiftc. Check the actual view's year counters without UIKit."""
from pathlib import Path
from subprocess import run
from tempfile import TemporaryDirectory

src = Path(__file__).resolve().parents[1] / "ios/App/App"
view = (src / "BearyHeatmapView.swift").read_text()


def member(prefix):
    start = view.index("    private " + prefix)
    return view[start:view.index("\n    }", start) + 6]


fixture = """
import Foundation
struct Snapshot {
    enum Scope { case month, year }
    let scope: Scope
    let preparedModel: BearyHeatmapPreparedModel?
    let dayCounts: [String: Int]
    let todayYear: Int, todayMonth: Int, todayDay: Int
    private let monthsList: [MonthRef]
""" + "\n".join(member(name) for name in (
    "struct MonthRef:", "var preparedYearSummary:", "func rangeTotal()", "func longestStreak()"
)) + """
    func check(hit: Bool) {
        precondition((preparedYearSummary != nil) == hit)
        let months = monthsList.map { BearyHeatmapMonth(year: $0.year, month: $0.month) }
        precondition(rangeTotal() == BearyHeatmapGridModel.rangeTotal(
            months: months, dayCounts: dayCounts, todayYear: todayYear, todayMonth: todayMonth, todayDay: todayDay))
        precondition(longestStreak() == BearyHeatmapGridModel.longestStreak(
            dayCounts: dayCounts, todayYear: todayYear, todayMonth: todayMonth, todayDay: todayDay))
    }

    static func verify(_ counts: [String: Int], date: (Int, Int, Int)) {
        let (y,m,d) = date
        let model = BearyHeatmapGridModel.prepare(dayCounts: counts, dayEmoteKeys: [:],
            todayYear: y, todayMonth: m, todayDay: d)
        let months = model.allMonths.map { MonthRef(year: $0.year, month: $0.month) }
        for scope in [Scope.year, .month, .year] {
            let window = scope == .year ? months : Array(months.suffix(1))
            func check(_ cache: BearyHeatmapPreparedModel?, _ rows: [String:Int],
                       _ now: (Int,Int,Int), _ list: [MonthRef], hit: Bool = false) {
                Snapshot(scope: scope, preparedModel: cache, dayCounts: rows,
                         todayYear: now.0, todayMonth: now.1, todayDay: now.2, monthsList: list).check(hit: hit)
            }
            check(model, counts, date, window, hit: scope == .year)
            check(nil, counts, date, window)
            check(model, counts, (y+1,m,d), window)
            check(model, counts, (y,m,d == 1 ? 2 : 1), window)
            if !window.isEmpty { check(model, counts, date, Array(window.dropLast())) }
            var changed = counts
            changed[BearyBeijingDay.dayKey(year: y, month: m, day: d), default: 0] += 1
            check(model, changed, date, window)
        }
    }
}
Snapshot.verify([:], date: (2026,1,1))
Snapshot.verify(["2024-02-29":2], date: (2024,2,29))
for zone in ["Asia/Shanghai", "America/Los_Angeles"] {
    // At the same instant the local year differs.
    let date = BearyBeijingDay.components(ofMs: 1735687800000, tzName: zone)!
    Snapshot.verify(["2023-12-31":8, "2024-12-30":1, "2024-12-31":2,
                     "2025-01-01":3, "2025-01-02":4], date: date)
}
print("Heatmap year summary: OK")
"""

with TemporaryDirectory() as folder:
    tmp = Path(folder)
    (tmp / "main.swift").write_text(fixture)
    grid = (src / "BearyHeatmapGridModel.swift").read_text()
    (tmp / "Grid.swift").write_text(grid.replace("import CoreGraphics\n", ""))
    run(["swiftc", src / "BearyBeijingDay.swift", src / "BearyDevPreviewState.swift",
         tmp / "Grid.swift", tmp / "main.swift", "-o", tmp / "check"], check=True)
    run([tmp / "check"], check=True)
