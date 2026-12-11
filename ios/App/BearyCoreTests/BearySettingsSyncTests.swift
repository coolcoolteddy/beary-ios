import XCTest

// ===== 设置同步合并逻辑单测（2026-12-07）=====
// 只覆盖纯合并（BearySettingsSyncMerge.plan）：不碰网络、UserDefaults 与偏好 setter。

final class BearySettingsSyncTests: XCTestCase {
    private func entry(_ key: String, _ value: String, _ at: Int64) -> BearySettingsSyncEntry {
        BearySettingsSyncEntry(key: key, value: value, updatedAtMs: at)
    }

    private let autoplayKey = "beary_live_photo_autoplay_enabled"
    private let qualityKey = "beary_upload_quality"
    private let languageKey = "beary_app_language"
    private let searchArchivedKey = "beary_search_archived_enabled"

    func testSearchArchivedKeyIsSyncable() {
        // 搜索归档开关（2026-12-07）：新键须进白名单，否则远端新值不会被应用、
        // 本地改动也不会上传。
        XCTAssertTrue(BearySettingsSyncKeys.isSyncable(searchArchivedKey))
        let plan = BearySettingsSyncMerge.plan(
            local: [entry(searchArchivedKey, "true", 100)],
            remote: [entry(searchArchivedKey, "false", 200)])
        XCTAssertEqual(plan.toApply, [entry(searchArchivedKey, "false", 200)])
        XCTAssertTrue(plan.toUpload.isEmpty)
    }

    func testRemoteNewerApplies() {
        let plan = BearySettingsSyncMerge.plan(
            local: [entry(autoplayKey, "false", 100)],
            remote: [entry(autoplayKey, "true", 200)])
        XCTAssertEqual(plan.toApply, [entry(autoplayKey, "true", 200)])
        XCTAssertTrue(plan.toUpload.isEmpty)
    }

    func testLocalNewerUploads() {
        let plan = BearySettingsSyncMerge.plan(
            local: [entry(qualityKey, "original", 300)],
            remote: [entry(qualityKey, "compressed", 200)])
        XCTAssertEqual(plan.toUpload, [entry(qualityKey, "original", 300)])
        XCTAssertTrue(plan.toApply.isEmpty)
    }

    func testEqualTimestampConflictRemoteWins() {
        let plan = BearySettingsSyncMerge.plan(
            local: [entry(languageKey, "zh-Hans", 100)],
            remote: [entry(languageKey, "en", 100)])
        XCTAssertEqual(plan.toApply, [entry(languageKey, "en", 100)])
        XCTAssertTrue(plan.toUpload.isEmpty)
    }

    func testEqualTimestampSameValueNoop() {
        let plan = BearySettingsSyncMerge.plan(
            local: [entry(autoplayKey, "true", 100)],
            remote: [entry(autoplayKey, "true", 100)])
        XCTAssertTrue(plan.toApply.isEmpty)
        XCTAssertTrue(plan.toUpload.isEmpty)
    }

    func testLocalOnlyUploads() {
        let plan = BearySettingsSyncMerge.plan(
            local: [entry(autoplayKey, "true", 100)],
            remote: [])
        XCTAssertEqual(plan.toUpload, [entry(autoplayKey, "true", 100)])
        XCTAssertTrue(plan.toApply.isEmpty)
    }

    func testRemoteOnlyApplies() {
        let plan = BearySettingsSyncMerge.plan(
            local: [],
            remote: [entry(qualityKey, "original", 100)])
        XCTAssertEqual(plan.toApply, [entry(qualityKey, "original", 100)])
        XCTAssertTrue(plan.toUpload.isEmpty)
    }

    func testUnstampedLocalLosesToRemote() {
        // 本地从未同步过（updatedAtMs == 0）：远端有值即采用远端，
        // 不拿本地默认值去盖别的设备上特意改过的值。
        let plan = BearySettingsSyncMerge.plan(
            local: [entry(autoplayKey, "false", 0)],
            remote: [entry(autoplayKey, "true", 100)])
        XCTAssertEqual(plan.toApply, [entry(autoplayKey, "true", 100)])
        XCTAssertTrue(plan.toUpload.isEmpty)
    }

    func testUnstampedLocalWithoutRemoteUploads() {
        let plan = BearySettingsSyncMerge.plan(
            local: [entry(autoplayKey, "false", 0)],
            remote: [])
        XCTAssertEqual(plan.toUpload, [entry(autoplayKey, "false", 0)])
        XCTAssertTrue(plan.toApply.isEmpty)
    }

    func testUnknownKeysIgnoredBothWays() {
        let plan = BearySettingsSyncMerge.plan(
            local: [entry("beary_evil_key", "x", 500)],
            remote: [entry("beary_other_key", "y", 500)])
        XCTAssertTrue(plan.toApply.isEmpty)
        XCTAssertTrue(plan.toUpload.isEmpty)
    }

    func testMixedPlanSplitsPerKey() {
        let plan = BearySettingsSyncMerge.plan(
            local: [
                entry(autoplayKey, "true", 300),
                entry(qualityKey, "compressed", 100),
                entry(languageKey, "system", 100),
            ],
            remote: [
                entry(autoplayKey, "false", 100),
                entry(qualityKey, "original", 200),
                entry(languageKey, "system", 100),
            ])
        XCTAssertEqual(plan.toUpload, [entry(autoplayKey, "true", 300)])
        XCTAssertEqual(plan.toApply, [entry(qualityKey, "original", 200)])
    }

    func testEmptyPlan() {
        let plan = BearySettingsSyncMerge.plan(local: [], remote: [])
        XCTAssertTrue(plan.toApply.isEmpty)
        XCTAssertTrue(plan.toUpload.isEmpty)
    }
}
