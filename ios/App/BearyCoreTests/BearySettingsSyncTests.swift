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

    // 本地化批4支18：主题与回收站到期提醒入分桶记账，服务端白名单
    // 未同批前不参与合并（不上传不应用，不先行被服务端过滤）。
    func testAwaitingServerWhitelistKeysBucketedButNotSyncable() {
        for key in [BearySettingsSyncKeys.themeKey, BearySettingsSyncKeys.trashExpiryKey] {
            XCTAssertTrue(BearySettingsSyncKeys.isBucketed(key), key)
            XCTAssertFalse(BearySettingsSyncKeys.isSyncable(key), key)
            let plan = BearySettingsSyncMerge.plan(
                local: [entry(key, "dark", 500)],
                remote: [entry(key, "light", 900)])
            XCTAssertTrue(plan.toApply.isEmpty, key)
            XCTAssertTrue(plan.toUpload.isEmpty, key)
        }
    }

    func testBucketPlanAlreadyLoaded() {
        XCTAssertEqual(
            BearySettingsBucketPlan.decide(owner: 7, target: 7, targetBucketExists: false, guestId: -1),
            .alreadyLoaded)
        XCTAssertEqual(
            BearySettingsBucketPlan.decide(owner: -1, target: -1, targetBucketExists: true, guestId: -1),
            .alreadyLoaded)
    }

    func testBucketPlanLegacyAdoption() {
        // 升级前遗留全局值：首个真账号认领，游客不认领不重置。
        XCTAssertEqual(
            BearySettingsBucketPlan.decide(owner: nil, target: 7, targetBucketExists: false, guestId: -1),
            .adoptLegacy)
        XCTAssertEqual(
            BearySettingsBucketPlan.decide(owner: nil, target: -1, targetBucketExists: false, guestId: -1),
            .stayLegacyGuest)
    }

    func testBucketPlanSwitchLoadsOrResets() {
        XCTAssertEqual(
            BearySettingsBucketPlan.decide(owner: 7, target: 8, targetBucketExists: true, guestId: -1),
            .loadBucket)
        // 新账号本机无桶：重置默认值，不带上一账号的值。
        XCTAssertEqual(
            BearySettingsBucketPlan.decide(owner: 7, target: 8, targetBucketExists: false, guestId: -1),
            .resetToDefaults)
        // 退出登录切游客桶同口径。
        XCTAssertEqual(
            BearySettingsBucketPlan.decide(owner: 7, target: -1, targetBucketExists: true, guestId: -1),
            .loadBucket)
        XCTAssertEqual(
            BearySettingsBucketPlan.decide(owner: 7, target: -1, targetBucketExists: false, guestId: -1),
            .resetToDefaults)
    }
}
