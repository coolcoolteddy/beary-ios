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

    func testEqualTimestampConflictLexicographicWins() {
        // 同戳值字典序大者胜（四路统一 tie-break）：zh-Hans > en，
        // 本地是 zh-Hans 时推上去、互换视角远端 zh-Hans 时拉下来，
        // 两台设备收敛同一值，不再远端恒胜互换翻转。
        let localWins = BearySettingsSyncMerge.plan(
            local: [entry(languageKey, "zh-Hans", 100)],
            remote: [entry(languageKey, "en", 100)])
        XCTAssertEqual(localWins.toUpload, [entry(languageKey, "zh-Hans", 100)])
        XCTAssertTrue(localWins.toApply.isEmpty)
        let remoteWins = BearySettingsSyncMerge.plan(
            local: [entry(languageKey, "en", 100)],
            remote: [entry(languageKey, "zh-Hans", 100)])
        XCTAssertEqual(remoteWins.toApply, [entry(languageKey, "zh-Hans", 100)])
        XCTAssertTrue(remoteWins.toUpload.isEmpty)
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
    // 已部署补两键，两键正常参与合并（上传／应用）。
    func testThemeAndTrashExpiryKeysSyncable() {
        for key in [BearySettingsSyncKeys.themeKey, BearySettingsSyncKeys.trashExpiryKey] {
            XCTAssertTrue(BearySettingsSyncKeys.isBucketed(key), key)
            XCTAssertTrue(BearySettingsSyncKeys.isSyncable(key), key)
            let plan = BearySettingsSyncMerge.plan(
                local: [entry(key, "dark", 500)],
                remote: [entry(key, "light", 900)])
            XCTAssertEqual(plan.toApply, [entry(key, "light", 900)], key)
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

    func testMergedSetLocalNewerWinsUnstampedExcluded() {
        let merged = BearySettingsSyncMerge.mergedSet(
            local: [entry(qualityKey, "original", 300), entry(autoplayKey, "false", 0)],
            remote: [entry(qualityKey, "compressed", 200)])
        XCTAssertEqual(merged, [entry(qualityKey, "original", 300)])
    }

    func testMergedSetEqualLexicographicWinsAndUnknownFiltered() {
        // 同戳 zh > en：zh 在远端时胜、在本地时也胜（不看位置）。
        let remoteLarger = BearySettingsSyncMerge.mergedSet(
            local: [entry(languageKey, "en", 100), entry("beary_biometric_lock_enabled", "true", 999)],
            remote: [entry(languageKey, "zh", 100)])
        XCTAssertEqual(remoteLarger, [entry(languageKey, "zh", 100)])
        let localLarger = BearySettingsSyncMerge.mergedSet(
            local: [entry(languageKey, "zh", 100)],
            remote: [entry(languageKey, "en", 100)])
        XCTAssertEqual(localLarger, [entry(languageKey, "zh", 100)])
    }
}

// ===== 游客备份提示判定单测（专家48第三批第4条）=====
// 只覆盖纯判定 BearyGuestBackupPrompt.shouldShow，不碰 UserDefaults。

final class BearyGuestBackupPromptTests: XCTestCase {
    private func show(count: Int, dismissals: Int = 0, firstDismissedAt: Int = 0,
                      loggedIn: Bool = false, backedUp: Bool = false) -> Bool {
        BearyGuestBackupPrompt.shouldShow(
            entryCount: count, dismissalCount: dismissals,
            firstDismissedAtCount: firstDismissedAt,
            isLoggedIn: loggedIn, iCloudBackedUp: backedUp)
    }

    func testFirstShowAtTen() {
        XCTAssertFalse(show(count: 9))
        XCTAssertTrue(show(count: 10))
        XCTAssertTrue(show(count: 29))
    }

    func testSecondShowAtThirtyAfterDismissal() {
        XCTAssertFalse(show(count: 29, dismissals: 1, firstDismissedAt: 10))
        XCTAssertTrue(show(count: 30, dismissals: 1, firstDismissedAt: 10))
        // 15 篇时关掉，仍是第 30 篇再现。
        XCTAssertFalse(show(count: 29, dismissals: 1, firstDismissedAt: 15))
        XCTAssertTrue(show(count: 30, dismissals: 1, firstDismissedAt: 15))
    }

    func testLateFirstDismissalWaitsTwentyMore() {
        XCTAssertFalse(show(count: 69, dismissals: 1, firstDismissedAt: 50))
        XCTAssertTrue(show(count: 70, dismissals: 1, firstDismissedAt: 50))
    }

    func testNeverAfterSecondDismissal() {
        XCTAssertFalse(show(count: 100, dismissals: 2, firstDismissedAt: 10))
    }

    func testLoggedInOrBackedUpNeverShows() {
        XCTAssertFalse(show(count: 10, loggedIn: true))
        XCTAssertFalse(show(count: 10, backedUp: true))
        XCTAssertFalse(show(count: 30, dismissals: 1, firstDismissedAt: 10, backedUp: true))
    }
}

/// 真备份恢复设置段逐键 LWW（专家 F 组 19-3）：旧包不回滚
/// 本机较新的设置，旧包无时间戳以 exportedAt 为上界。
final class BearySettingsBackupMergeTests: XCTestCase {
    func testNewestUniqueValueWinsRegardlessOfOrder() {
        let rows: [(String, String, Int64?)] = [
            ("theme", "dark", 300), ("theme", "light", 200),
            ("theme", "dark", 300), ("theme", "system", 200),
        ]
        for ordered in [rows, Array(rows.reversed())] {
            XCTAssertEqual(BearySettingsBackupMerge.winners(ordered, exportedAtMs: 500),
                           [BearySettingsSyncEntry(key: "theme", value: "dark", updatedAtMs: 300)])
        }
    }

    func testAmbiguousTopVersionDoesNotFallBackOrBlockOtherKeys() {
        let rows: [(String, String, Int64?)] = [
            ("a", "x", nil), ("a", "y", 300), ("a", "x", 300), ("a", "x", 200),
            ("b", "x", nil), ("b", "x", 300),
        ]
        XCTAssertEqual(BearySettingsBackupMerge.winners(rows, exportedAtMs: 300),
                       [BearySettingsSyncEntry(key: "b", value: "x", updatedAtMs: 300)])
    }

    func testUnknownOrUnrepresentableVersionsKeepLocal() {
        let rows: [(String, String, Int64?)] = [
            ("a", "x", nil), ("a", "y", 300), ("b", "y", 0), ("c", "x", -1),
            ("d", "x", Int64.max), ("e", "x", 1 << 53),
        ]
        XCTAssertTrue(BearySettingsBackupMerge.winners(rows, exportedAtMs: nil).isEmpty)
    }

    func testNewerEntryAppliesWithItsOwnStamp() {
        XCTAssertEqual(BearySettingsBackupMerge.stampToApply(
            localUpdatedAtMs: 100, entryUpdatedAtMs: 200, exportedAtMs: 300), 200)
    }

    func testOlderEntryDoesNotRollBackLocal() {
        XCTAssertNil(BearySettingsBackupMerge.stampToApply(
            localUpdatedAtMs: 300, entryUpdatedAtMs: 200, exportedAtMs: 400))
    }

    func testTieKeepsLocal() {
        XCTAssertNil(BearySettingsBackupMerge.stampToApply(
            localUpdatedAtMs: 200, entryUpdatedAtMs: 200, exportedAtMs: 400))
    }

    func testLegacyPackageUsesExportedAtAsUpperBound() {
        // 旧包无逐键戳：本机在导出之后改过的键不盖，
        // 导出之前就没动过的键照常带过去、按 exportedAt 记账。
        XCTAssertNil(BearySettingsBackupMerge.stampToApply(
            localUpdatedAtMs: 500, entryUpdatedAtMs: nil, exportedAtMs: 400))
        XCTAssertEqual(BearySettingsBackupMerge.stampToApply(
            localUpdatedAtMs: 100, entryUpdatedAtMs: nil, exportedAtMs: 400), 400)
        XCTAssertEqual(BearySettingsBackupMerge.stampToApply(
            localUpdatedAtMs: 0, entryUpdatedAtMs: nil, exportedAtMs: 400), 400)
    }

    func testUnstampedBothSidesStillFillsFreshDevice() {
        XCTAssertEqual(BearySettingsBackupMerge.stampToApply(
            localUpdatedAtMs: 0, entryUpdatedAtMs: nil, exportedAtMs: nil), 0)
        XCTAssertNil(BearySettingsBackupMerge.stampToApply(
            localUpdatedAtMs: 100, entryUpdatedAtMs: nil, exportedAtMs: nil))
    }

    func testInvalidOrFutureLegacyDateDoesNotAuthorizeRestore() {
        for raw in ["2026-12-20T00:00:00Zjunk", "2026-02-30T00:00:00Z"] {
            XCTAssertNil(BearySettingsBackupMerge.exportedAtMs(fromISO8601: raw))
        }
        XCTAssertEqual(BearySettingsBackupMerge.exportedAtMs(fromISO8601: "2026-12-20T08:00:00.123+08:00"),
                       1_797_724_800_123)
        XCTAssertTrue(BearySettingsBackupMerge.winners([("a", "x", nil)], exportedAtMs: 400,
                                                        latestAllowedMs: 300).isEmpty)
    }

    func testExportedAtParsing() {
        XCTAssertEqual(
            BearySettingsBackupMerge.exportedAtMs(fromISO8601: "2026-12-20T00:00:00Z"),
            1_797_724_800_000)
        XCTAssertNil(BearySettingsBackupMerge.exportedAtMs(fromISO8601: "not-a-date"))
    }
}
