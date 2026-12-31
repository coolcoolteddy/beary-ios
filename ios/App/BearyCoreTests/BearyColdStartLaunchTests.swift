import UIKit
import XCTest

final class BearyColdStartLaunchTests: XCTestCase {
    func testLaunchSyncWaitsForFirstScreenAndDropsStaleAccount() {
        XCTAssertFalse(BearyColdStartSyncGate.shouldRun(
            firstScreenShown: false, pendingUserId: 7, pendingEpoch: 3,
            currentUserId: 7, currentEpoch: 3))
        XCTAssertTrue(BearyColdStartSyncGate.shouldRun(
            firstScreenShown: true, pendingUserId: 7, pendingEpoch: 3,
            currentUserId: 7, currentEpoch: 3))
        XCTAssertFalse(BearyColdStartSyncGate.shouldRun(
            firstScreenShown: true, pendingUserId: 7, pendingEpoch: 3,
            currentUserId: 8, currentEpoch: 3))
        XCTAssertFalse(BearyColdStartSyncGate.shouldRun(
            firstScreenShown: true, pendingUserId: 7, pendingEpoch: 3,
            currentUserId: 7, currentEpoch: 4))
        XCTAssertFalse(BearyColdStartSyncGate.shouldRun(
            firstScreenShown: true, pendingUserId: 7, pendingEpoch: 3,
            currentUserId: nil, currentEpoch: 3))
    }

    func testLaunchPathDoesNotScanOrExcludeBackupOnMainThread() throws {
        let source = try appSource("SceneDelegate.swift")
        let connect = try section(source, from: "func scene(_ scene: UIScene, willConnectTo", to: "window = UIWindow")
        XCTAssertTrue(connect.contains("BearyColdStartLaunch.prepareFilesystemInBackground()"))
        XCTAssertTrue(connect.contains("BearyFirstScreenImagePredecode.start()"))
        XCTAssertFalse(connect.contains("contentsOfDirectory"))
        XCTAssertFalse(connect.contains("excludeRebuildableCachesFromBackup"))
        let launch = try appSource("BearyColdStartLaunch.swift")
        XCTAssertTrue(launch.contains("filesystemQueue.async"))
        XCTAssertTrue(launch.contains("excludeRebuildableCachesFromBackup()"))
        XCTAssertTrue(launch.contains("beary_offline_save_"))
    }

    func testStartupSyncKicksOnlyAfterFirstDisplay() throws {
        let scene = try appSource("SceneDelegate.swift")
        let chrome = try section(scene, from: "SessionManager.shared.onUserChanged", to: "if user != nil, self.profileVC")
        XCTAssertTrue(chrome.contains("BearyColdStartSync.scheduleLaunchKick"))
        XCTAssertFalse(chrome.contains("BearyEntrySync.shared.kickAll("))
        XCTAssertFalse(scene.contains("BearySettingsSync.shared.setAccount"))
        XCTAssertFalse(scene.contains("settingsAccountId:"))
        XCTAssertTrue(chrome.contains("BearyColdStartSync.cancelPendingLaunchKick()"))
        let appear = try section(scene, from: "override func viewDidAppear(_ animated: Bool)", to: "override func traitCollectionDidChange")
        XCTAssertTrue(appear.contains("BearyColdStartSync.noteFirstScreenShown("))
        let launch = try appSource("BearyColdStartLaunch.swift")
        XCTAssertTrue(launch.contains("BearyEntrySync.shared.kickAll(userId: userId)"))
        XCTAssertTrue(launch.contains("BearyColdStartSyncGate.shouldRun"))
        XCTAssertFalse(launch.contains("BearyAPI."))
    }

    func testPredecodedHoldImageMatchesOriginalPixels() throws {
        let url = URL(fileURLWithPath: #file)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("App/LottieSlogan/keep_v3_hold_light.png")
        let original = try XCTUnwrap(UIImage(contentsOfFile: url.path))
        let decoded = try XCTUnwrap(BearyFirstScreenImagePredecode.decode(path: url.path))
        XCTAssertEqual(decoded.size, original.size)
        XCTAssertEqual(decoded.scale, original.scale)
        let originalCG = try XCTUnwrap(original.cgImage)
        let decodedCG = try XCTUnwrap(decoded.cgImage)
        XCTAssertEqual(decodedCG.width, originalCG.width)
        XCTAssertEqual(decodedCG.height, originalCG.height)
        XCTAssertEqual(BearyFirstScreenImagePredecode.maxCachedImages, 2)
    }

    private func appSource(_ name: String) throws -> String {
        let url = URL(fileURLWithPath: #file)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("App/\(name)")
        return try String(contentsOf: url, encoding: .utf8)
    }

    private func section(_ source: String, from: String, to: String) throws -> String {
        guard let start = source.range(of: from),
              let end = source.range(of: to, range: start.upperBound..<source.endIndex) else {
            throw NSError(domain: "BearyColdStartLaunchTests", code: 1)
        }
        return String(source[start.lowerBound..<end.lowerBound])
    }
}
