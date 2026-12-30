#!/usr/bin/env python3
"""Run production Review reload and snapshot callbacks with synthetic I/O and controls.
python3 scripts/test-review-snapshot-arrival.py [--ref REV]    (requires swiftc)
"""
import argparse, pathlib, subprocess, tempfile
root = pathlib.Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser()
parser.add_argument("--ref")
rev = parser.parse_args().ref
def source(suffix):
    path = "ios/App/App/BearyProfileViewController" + suffix + ".swift"
    if rev:
        return subprocess.check_output(["git", "show", rev + ":" + path], cwd=root, text=True)
    return (root / path).read_text()
def method(text, name):
    i = text.index("func " + name + "(")
    return text[i:text.index("\n    }", i)+6]
snap = source("Snapshot")
modules = source("Modules")
assert "loadStatsSnapshot()" in method(source(""), "viewDidLoad")
assert "strongSelf.modulesCorpusPartial = true" in modules
assert "strongSelf.modulesLoadFailed = true" in modules
assert "BearyMotion.setHidden(false, on: modulesRetryRow)" in modules
# No UIKit or storage implementation. Deferred completion and main-thread state
# can be ordered explicitly. Capture applied content, retry access and layout.
src = """
import Foundation
import XCTest
struct SessionManager {
    struct User { let id = 42 }
    static let shared = SessionManager()
    let currentUser: User? = User()
    let currentSessionGeneration = 1
}
final class BearyProfilePhotoSource {
    static var valid = true
    var isCurrent: Bool { Self.valid }
    let owner = (accountId: 42, generation: 1)
}
enum BearyProfileStatsCache {
    struct Snapshot { let beijingDate = "test"; let deviceDate: String? = "test" }
    static var pending: [(Snapshot?) -> Void] = []
    static func load(bucket: String, accountId: Int, sessionGeneration: Int, completion: @escaping (Snapshot?) -> Void) {
        pending.append(completion)
    }
    static func deliver() { pending.removeFirst()(Snapshot()) }
}
enum BearyProfilePersonalLogic {
    static func countableEntries(_ rows: [Int], isOwn: Bool, isMutualFriend: Bool) -> [Int] { rows }
}
enum BearyRepeatedCopy { static let loading = "loading" }
final class Control {
    var isHidden = true, isActive = false, isEnabled = false
    var text: String?
    var reviewRead: BearyProfilePhotoSource?
    func bindReviewRead(_ source: BearyProfilePhotoSource?) { reviewRead = source }
}
final class Profile {
    var isOwnProfile = true, isMutualFriend = false, modulesCorpusComplete = false
    var modulesLoadFailed = false, modulesCorpusPartial = false, modulesRetrying = false
    var modulesCorpus: [Int] = []
    var statsRequest = 0, showingCachedStats = false, layouts = 0, scheduled = 0
    var cachedStatsSnapshot: BearyProfileStatsCache.Snapshot?
    var lastBeijingDateRendered: String?, lastDeviceDateRendered: String?, thisDayMainEntry: Int?
    let heatmapView = Control(), statsCard = Control(), thisDayCard = Control(), yearCard = Control()
    let randomCard = Control(), modulesRetryRow = Control(), modulesContainer = Control()
    let modulesHeightConstraint = Control(), modulesRetryLabel = Control(), modulesRetryButton = Control()
    func scheduleModulesRefresh() { scheduled += 1; modulesRetrying = true }
    func refreshFooter() { layouts += 1 }
    func fadeInViewIfAppearing(_ view: Control, wasHidden: Bool) {}
    func renderStatsFromSnapshot(_ s: BearyProfileStatsCache.Snapshot) { statsCard.isHidden = false }
    func renderThisDayFromSnapshot(_ s: BearyProfileStatsCache.Snapshot) {}
    func renderHeatmapFromSnapshot(_ s: BearyProfileStatsCache.Snapshot) {}
    func renderYear(visible: [Int], animated: Bool) {}
    func renderYearFromSnapshot() {}
    static func deviceDateString(from d: Date) -> String { "test" }
    static func beijingDateString(from d: Date) -> String { "test" }
    func showResult(empty: Bool, failed: Bool) {
        modulesRetrying = false
        modulesCorpusPartial = !failed
        modulesLoadFailed = failed
        modulesCorpus = empty ? [] : [1]
        randomCard.isHidden = empty
        modulesContainer.isHidden = false
        modulesRetryRow.isHidden = false
        updateModulesRetryRow()
        statsRequest = 9
    }
""" + "\n".join([method(source("Helpers"), "reloadProfile"), method(modules, "updateModulesRetryRow"),
    method(snap, "profileCacheBucket"), method(snap, "loadStatsSnapshot"), method(snap, "applyStatsSnapshot")]) + """
}
final class SnapshotTests: XCTestCase {
    override func setUp() { BearyProfileStatsCache.pending = []; BearyProfilePhotoSource.valid = true }
    func testLiveResultWins() {
        for failed in [false,true] {
            let p = Profile()
            p.reloadProfile()
            XCTAssertEqual(BearyProfileStatsCache.pending.count, 1)
            p.showResult(empty:false,failed:failed)
            BearyProfileStatsCache.deliver()
            print("failure:", failed, "random hidden:",p.randomCard.isHidden,"retry hidden:",p.modulesRetryRow.isHidden,"extra layouts:",p.layouts)
            XCTAssertEqual(p.statsRequest,9)
            XCTAssertFalse(p.randomCard.isHidden)
            XCTAssertFalse(p.modulesRetryRow.isHidden)
            XCTAssertTrue(p.modulesRetryButton.isEnabled)
            XCTAssertNil(p.heatmapView.reviewRead)
            XCTAssertFalse(p.showingCachedStats)
            XCTAssertEqual(p.layouts,0)
        }
    }
    func testEmptyFallbackKeepsRetry() {
        for failed in [false,true] {
            let p = Profile()
            p.reloadProfile()
            p.showResult(empty:true,failed:failed)
            BearyProfileStatsCache.deliver()
            XCTAssertTrue(p.showingCachedStats)
            XCTAssertFalse(p.modulesRetryRow.isHidden)
            XCTAssertFalse(p.modulesContainer.isHidden)
            XCTAssertTrue(p.modulesRetryButton.isEnabled)
            XCTAssertEqual(p.modulesRetryLabel.text, NSLocalizedString("common.showing_previous_content", comment:""))
            XCTAssertTrue(p.randomCard.isHidden)
            XCTAssertEqual(p.layouts,1)
        }
    }
    func testWarmReloadDoesNotReadDiskSnapshot() {
        for complete in [false,true] {
            let p = Profile()
            p.modulesCorpusComplete = complete
            p.modulesCorpus = complete ? [] : [1]
            p.modulesCorpusPartial = !complete
            for _ in 0..<8 { p.reloadProfile() }
            print("complete:", complete, "snapshot reads:",BearyProfileStatsCache.pending.count, "refresh requests:",p.scheduled)
            XCTAssertEqual(p.scheduled,8)
            XCTAssertTrue(BearyProfileStatsCache.pending.isEmpty)
            BearyProfileStatsCache.pending = []
        }
    }
    func testRetryInFlightStaysDisabled() {
        let p = Profile()
        p.reloadProfile()
        p.showResult(empty:true, failed:true)
        p.modulesRetrying = true
        p.updateModulesRetryRow()
        BearyProfileStatsCache.deliver()
        XCTAssertTrue(p.showingCachedStats)
        XCTAssertFalse(p.modulesRetryRow.isHidden)
        XCTAssertEqual(p.modulesRetryLabel.text, BearyRepeatedCopy.loading)
        XCTAssertFalse(p.modulesRetryButton.isEnabled)
    }
    func testColdSkipAndOwnerRetirement() {
        for mode in 0...2 {
            let p = Profile()
            p.reloadProfile()
            if mode == 1 { p.modulesCorpusComplete = true }
            if mode == 2 { BearyProfilePhotoSource.valid = false }
            BearyProfileStatsCache.deliver()
            XCTAssertEqual(p.showingCachedStats,mode == 0)
            XCTAssertEqual(p.layouts,mode == 0 ? 1 : 0)
            XCTAssertEqual(p.heatmapView.reviewRead != nil,mode == 0)
        }
    }
    func testReleasedController() {
        var p: Profile? = Profile()
        weak var held = p
        p?.reloadProfile()
        p = nil
        XCTAssertNil(held)
        BearyProfileStatsCache.deliver()
    }
}
XCTMain([testCase([
 ("testLiveResultWins",SnapshotTests.testLiveResultWins),
 ("testEmptyFallbackKeepsRetry",SnapshotTests.testEmptyFallbackKeepsRetry),
 ("testWarmReloadDoesNotReadDiskSnapshot",SnapshotTests.testWarmReloadDoesNotReadDiskSnapshot),
 ("testRetryInFlightStaysDisabled",SnapshotTests.testRetryInFlightStaysDisabled),
 ("testColdSkipAndOwnerRetirement",SnapshotTests.testColdSkipAndOwnerRetirement),
 ("testReleasedController",SnapshotTests.testReleasedController)])])
"""
with tempfile.TemporaryDirectory() as tmp:
    path = pathlib.Path(tmp)/"main.swift"
    path.write_text(src)
    subprocess.run(["swiftc", "-O", str(path), "-o", str(path.parent/"tests")], check=True)
    raise SystemExit(subprocess.run([str(path.parent/"tests")]).returncode)
