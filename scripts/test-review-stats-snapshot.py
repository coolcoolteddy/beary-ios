#!/usr/bin/env python3
'''Run source contracts. On macOS add --native for a temporary, synthetic SwiftPM XCTest.'''
import argparse
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
APP = Path("ios/App/App")
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--ref", help="read sources from a Git revision for a red check")
parser.add_argument("--native", action="store_true")
parser.add_argument("--emit", type=Path, help="keep a new Swift package for inspection")
args = parser.parse_args()


def read(name):
    path = APP / ("Beary" + name + ".swift")
    if args.ref:
        return subprocess.check_output(["git", "show", args.ref + ":" + path.as_posix()], cwd=ROOT).decode()
    return (ROOT / path).read_text(encoding="utf8")


def part(text, start, end):
    i = text.index(start)
    return text[i:text.index(end, i)]


def member(text, signature):
    return part(text, signature, "\n    }") + "\n    }\n"


vc = read("ProfileViewController")
modules = read("ProfileViewControllerModules")
snap = read("ProfileViewControllerSnapshot")
cache = read("ProfileStatsCache")
store = read("SnapshotCacheStore")
permissions = read("ProfilePhotosViewControllerPermissions")
save = part(snap, "func saveStatsSnapshotIfNeeded", "/// 跨日复核")
assert "writingStats(" not in save, "synchronous full snapshot scan on the profile controller"
assert modules.count("saveStatsSnapshotIfNeeded(entries: strongSelf.modulesCorpus)") == 3
assert "oldSource.hasSameCurrentRead(as: photoTicketWithProof)" in modules
assert "let generation = modulesGeneration, revision = reviewPhotoRevision" in save
assert "self.completeStatsSource === source" in save
assert "statsSnapshotWrite?.cancel()" in member(vc, "func retireReviewProjection")
assert "statsSnapshotWrite?.cancel()" in part(modules, "func scheduleModulesRefresh()", "modulesGeneration += 1")
gate = part(snap, "private var completeStatsSource", "/// 跨日复核")
for check in ("!isGuestProfile", "modulesCorpusComplete", "!modulesCorpusPartial", "!modulesLoadFailed",
              "photoSourceIsCurrent", "reviewBookmarkCorpusOwner", "yearReviewServerOwner == source.owner",
              "serverPhotoSource?.isCurrent == true", "self.modulesGeneration == generation",
              "self.reviewPhotoRevision == revision"):
    assert check in gate, check
worker = member(cache, "final class Write")
for forbidden in ("SessionManager", "currentOwner()", "BearyProfilePhotoSource()", "renderModules", "UIView"):
    assert forbidden not in worker + gate
assert worker.count("Self.queue.async") == 1
assert worker.index("Self.queue.async") < worker.index("let result = build") < worker.index("DispatchQueue.main.async")
assert worker.index("guard stillAccepted()") < worker.index("store.perform") < worker.index("source.withCurrentRead")
assert "generation == store.generation(for: bucket) && source.isCurrent" in worker
assert "source.owner.accountId" in worker and "source.owner.sessionGeneration" in worker
assert "guard stillAccepted(), isCurrent, result.valid(at: Date())" in worker
assert "isCurrent && result.valid(at: Date())" in worker
assert "Self.latest === self" in worker and "source.ticketOnly" in worker
assert "withLocalMutation(clear)" in member(permissions, "func withCurrentRead")
assert store.index("encoder.encode(value)") < store.index("guard ifCurrent()") < store.index("data.writeAtomically")
for scan in ("visibleEntries(", "countableEntries(", "reviewCalendar(", "writingStats(",
             "thisDayHistoryByYear(", "BearyHeatmapProjection.make", "for entry in countable"):
    assert scan not in gate and worker.count(scan) == 1 and worker.index(scan) > worker.index("assert(!Thread.isMainThread)")
print("PASS snapshot contracts (source only)")


def package(directory):
    # The app target imports UIKit. Compile its actual save, merge, aggregation,
    # ticket checks, serialization and load code with fake platform boundaries.
    day = read("BeijingDay")
    text = read("NativeText")
    source = "\n".join([
        "import XCTest\nimport Foundation",
        "enum BearyBookmarkProjection {", member(read("SyncTransport").split("struct BearyBookmarkProjection:")[1],
                                                 "struct Owner: Equatable"), "}",
        part(day, "enum BearyBeijingDay {", "    enum LunarNewYearHoliday"),
        *(member(day, "static func " + key) for key in
          ("components(ofMs ms: Int, tzName", "dayKey(ofMs ms: Int, tzName", "pad2(", "dayKey(year:")),
        "}", day[day.index("extension Date {"):],
        part(read("APIModels"), "struct Entry: Codable {", "    /// WatchConnectivity leaves"),
        "var placeholder: Bool?\n}",
        "enum BearyText {", part(text, "static let bearMoodKeys:", "\n    ]") + "\n    ]",
        part(text, "static let baseMoodKeys:", "    static let sentenceRegex"),
        member(text, "static func firstMoodKey("), member(text, "static func plainTextWithoutInlineTokens("), "}",
        part(read("EntryVisibilityLogic"), "enum BearyReviewCutoff {", "/// All structural import paths"),
        part(read("ProfilePersonalModules"), "enum BearyProfilePersonalLogic {", "    // MARK: - 记忆回访"), "}",
        store, cache.replace("assert(!Thread.isMainThread)", "assert(!Thread.isMainThread)\n            Probe.enter()"),
        "extension BearyProfilePhotoSource {", member(permissions, "func withCurrentRead"), "}",
        "extension Profile {", member(vc, "var photoSourceIsCurrent:"),
        member(read("ProfileViewControllerRandom"), "func yearReviewCurrentSourceOwner("),
        member(modules, "static func beijingDateString"), member(modules, "static func deviceDateString"),
        member(modules, "func mergeModulesCorpus"), gate, "}",
        (ROOT / "scripts/fixtures/ReviewStatsSnapshotTests.swift").read_text(encoding="utf8"),
    ])
    tests = directory / "Tests/P14Tests"
    tests.mkdir(parents=True)
    (directory / "Package.swift").write_text('''// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "P14", platforms: [.macOS(.v13)], targets: [.testTarget(name: "P14Tests")])
''', encoding="utf8")
    (tests / "P14Tests.swift").write_text(source, encoding="utf8")
    if args.native:
        subprocess.run(["swift", "test", "--package-path", str(directory)], check=True)
    else:
        print("Generated XCTest fixture only. Native execution requires --native.")


if args.emit:
    args.emit.mkdir()
    package(args.emit.resolve())
else:
    with tempfile.TemporaryDirectory(prefix="review-stats-") as temp:
        package(Path(temp))
