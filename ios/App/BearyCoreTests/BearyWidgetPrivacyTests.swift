import XCTest

/// 小组件快照隐私过滤回归测（2026-12-19 专家第 2 轮立案，Li 定补测）：
/// 上锁／暗格内容不进小组件（回访、那年今日、摘录、缩略图走 visible），
/// 统计口径上锁计入、暗格不计（2026-12-19 Li 定，与写盘方 countable 一致）。
/// 谓词在 Entry 上（BearyAPIModels，测试 target 已编），写盘方只调用谓词，
/// 本测覆盖映射与过滤逻辑本身，不碰快照写盘与 WidgetKit。
final class BearyWidgetPrivacyTests: XCTestCase {

    private func entry(id: String, faceLocked: Int? = nil, archived: Int? = nil,
                       placeholder: Bool? = nil) throws -> Entry {
        var fields = ["\"id\":\"\(id)\""]
        if let faceLocked = faceLocked { fields.append("\"face_locked\":\(faceLocked)") }
        if let archived = archived { fields.append("\"archived\":\(archived)") }
        if let placeholder = placeholder { fields.append("\"placeholder\":\(placeholder)") }
        let json = "{" + fields.joined(separator: ",") + "}"
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(Entry.self, from: Data(json.utf8))
    }

    func testNormalEntryVisibleAndCountable() throws {
        let e = try entry(id: "normal-1")
        XCTAssertTrue(e.isContentExposable)
        XCTAssertTrue(e.isCountable)
    }

    func testFaceLockedExcludedFromContentButCounted() throws {
        let e = try entry(id: "locked-1", faceLocked: 1)
        XCTAssertFalse(e.isContentExposable, "locked entry content must not reach the widget")
        XCTAssertTrue(e.isCountable, "locked entry still counts toward stats (count and dates only)")
    }

    func testArchivedExcludedFromContentAndCounts() throws {
        let e = try entry(id: "vault-1", archived: 1)
        XCTAssertFalse(e.isContentExposable, "vault entry content must not reach the widget")
        XCTAssertFalse(e.isCountable, "vault entry must not count toward stats")
    }

    func testFaceLockedAndArchivedExcludedEverywhere() throws {
        let e = try entry(id: "both-1", faceLocked: 1, archived: 1)
        XCTAssertFalse(e.isContentExposable)
        XCTAssertFalse(e.isCountable)
    }

    func testSampleAndPlaceholderExcluded() throws {
        for sampleId in ["sample-1", "sample-2", "sample-3"] {
            let e = try entry(id: sampleId)
            XCTAssertFalse(e.isContentExposable)
            XCTAssertFalse(e.isCountable)
        }
        let p = try entry(id: "placeholder-1", placeholder: true)
        XCTAssertFalse(p.isCountable, "placeholder entry must not count toward stats")
        XCTAssertFalse(p.isContentExposable, "placeholder entry content must not be exposed")
        // 本人浏览面档与可露档的差别只在示例／占位：示例照旧可见。
        let sample = try entry(id: "sample-1")
        XCTAssertTrue(sample.isSample)
        XCTAssertTrue(sample.isContentVisible)
        XCTAssertTrue(p.isPlaceholder)
    }

    func testZeroFlagsAreNotLockedOrArchived() throws {
        let e = try entry(id: "zero-1", faceLocked: 0, archived: 0)
        XCTAssertTrue(e.isContentExposable)
        XCTAssertTrue(e.isCountable)
    }
}

/// P16-01：两端共编的手表快照隐私契约，使用纯合成数据。
final class BearyWatchSnapshotPrivacyTests: XCTestCase {
    private func snapshot(privacy: BearyWatchSnapshotPrivacy?, version: Int = BearyWatchShared.snapshotVersion,
                          redacted: Bool = false) -> BearyWatchSnapshot {
        BearyWatchSnapshot(
            version: version, updatedAtMs: 1000,
            redacted: redacted, appLockPrivacy: privacy,
            wroteToday: true, weekCount: 3,
            items: [BearyWatchItem(id: "local", dayLabel: "day", timeLabel: "time", summary: "synthetic")],
            historySummary: "history", historyDayLabel: "history-day",
            lastAckDraftId: "ack", lastDeletedDraftId: "deleted")
    }

    func testWatchOwnerDistinguishesUnresolvedGuestFromOfflineLocalProfile() throws {
        func owner(_ userId: Int?, confirmedGuest: Bool = false, generation: Int = 8, epoch: Int = 9)
            -> BearyWatchSnapshotOwner? {
            BearyWatchSnapshotOwner.resolve(userId: userId, isConfirmedLocalGuest: confirmedGuest,
                localAccountId: -1, sessionGeneration: generation, authEpoch: epoch)
        }
        let offline = try XCTUnwrap(owner(123456))
        XCTAssertEqual(offline.accountId, 123456)
        XCTAssertNil(owner(nil), "unknown identity must not authorize exposure")
        XCTAssertNil(owner(-5), "unknown logical ID cannot act as a guest")
        XCTAssertEqual(owner(nil, confirmedGuest: true)?.accountId, -1)
        XCTAssertNotEqual(owner(654321), offline)
        XCTAssertNotEqual(owner(123456, generation: 10), offline)
        XCTAssertNotEqual(owner(123456, epoch: 10), offline)
        XCTAssertEqual(owner(123456), offline, "same local owner and epoch remain valid without network")
    }

    func testWatchCompletionMarkerUsesPhysicalBucketAndRejectsUnsupportedSchema() throws {
        let logicalOwner = 123456
        let physicalBucket = BearyEntrySyncStore.localBucketAccountId
        XCTAssertEqual(BearyEntrySyncStore.completionMarkerURL(accountId: logicalOwner),
                       BearyEntrySyncStore.completionMarkerURL(accountId: physicalBucket))
        let marker = BearyEntrySyncStore.EntrySyncCompletion(accountId: physicalBucket,
            entryCount: 3, syncedAtMs: 1000)
        let bytes = try XCTUnwrap(BearyStoreSchema.encodeObject(marker, encoder: JSONEncoder()))
        XCTAssertEqual(BearyEntrySyncStore.strictLocalCompletionMarker(from: bytes)?.accountId, physicalBucket)
        XCTAssertEqual(BearyEntrySyncStore.strictLocalCompletionMarker(from: bytes)?.entryCount, 3)
        XCTAssertNotEqual(logicalOwner, physicalBucket)
        var future = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        future["schemaVersion"] = BearyStoreSchema.currentVersion + 1
        XCTAssertNil(BearyEntrySyncStore.strictLocalCompletionMarker(
            from: try JSONSerialization.data(withJSONObject: future)))
        future["schemaVersion"] = BearyStoreSchema.currentVersion
        future["accountId"] = logicalOwner
        XCTAssertNil(BearyEntrySyncStore.strictLocalCompletionMarker(
            from: try JSONSerialization.data(withJSONObject: future)))
    }

    func testWatchProjectionUntilDeadlineAndOnLaterResume() throws {
        let sent = snapshot(privacy: .redactAtMs(2000))
        let decoded = try JSONDecoder().decode(BearyWatchSnapshot.self, from: JSONEncoder().encode(sent))
        XCTAssertEqual(decoded.visible(at: Date(timeIntervalSince1970: 1.999)), sent)
        XCTAssertNil(decoded.visible(at: Date(timeIntervalSince1970: 2)))
        XCTAssertNil(decoded.visible(at: Date(timeIntervalSince1970: 30)))
        // 手机重新解锁并发送新契约才恢复无截止快照。
        let unlocked = snapshot(privacy: .noScheduledRedaction)
        XCTAssertEqual(unlocked.visible(at: Date(timeIntervalSince1970: 30)), unlocked)
    }

    func testLegacyAndMissingPrivacyMetadataCannotRevealButAckDecodes() throws {
        for version in [1, BearyWatchShared.snapshotVersion] {
            let missing = snapshot(privacy: nil, version: version)
            let decoded = try JSONDecoder().decode(BearyWatchSnapshot.self, from: JSONEncoder().encode(missing))
            XCTAssertNil(decoded.visible(at: Date(timeIntervalSince1970: 1)))
            XCTAssertEqual(decoded.lastAckDraftId, "ack")
            XCTAssertEqual(decoded.lastDeletedDraftId, "deleted")
        }
        XCTAssertNil(snapshot(privacy: .noScheduledRedaction, version: 1)
            .visible(at: Date(timeIntervalSince1970: 1)))
    }

    func testPhonePrivacyPolicyAndRedactionKeepsOnlyAcknowledgements() {
        XCTAssertEqual(BearyWatchSnapshotPrivacy.current(locked: false, redactAfterMs: nil, nowMs: 1000),
                       .noScheduledRedaction)
        XCTAssertEqual(BearyWatchSnapshotPrivacy.current(locked: false, redactAfterMs: 2000, nowMs: 1000),
                       .redactAtMs(2000))
        XCTAssertEqual(BearyWatchSnapshotPrivacy.current(locked: false, redactAfterMs: 2000, nowMs: 2000),
                       .redacted)
        XCTAssertEqual(BearyWatchSnapshotPrivacy.current(locked: true, redactAfterMs: nil, nowMs: 1000),
                       .redacted)
        let result = snapshot(privacy: .noScheduledRedaction).applyingPrivacy(.redacted)
        XCTAssertTrue(result.redacted)
        XCTAssertFalse(result.wroteToday)
        XCTAssertEqual(result.weekCount, 0)
        XCTAssertTrue(result.items.isEmpty)
        XCTAssertNil(result.historySummary)
        XCTAssertNil(result.historyDayLabel)
        XCTAssertEqual(result.lastAckDraftId, "ack")
        XCTAssertEqual(result.lastDeletedDraftId, "deleted")
        XCTAssertNil(result.visible(at: Date(timeIntervalSince1970: 1)))
        XCTAssertNil(result.applyingPrivacy(.noScheduledRedaction).visible(at: Date(timeIntervalSince1970: 1)))
    }
}

final class BearyWatchDateProjectionTests: XCTestCase {
    private func calendar(_ zone: String) throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: zone))
        return calendar
    }

    func testDiaryLocalLabelsUseSharedLocaleAndTimeZone() throws {
        let la = try calendar("America/Los_Angeles")
        let sh = try calendar("Asia/Shanghai")
        let date = try XCTUnwrap(sh.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 7, minute: 30)))
        let zh = Locale(identifier: "zh_CN")
        let zhLA = BearyBeijingDay.localizedFormatter(locale: zh, template: "MMMMd", zhFormat: "M月d日", timeZone: la.timeZone)
        let zhSH = BearyBeijingDay.localizedFormatter(locale: zh, template: "MMMMd", zhFormat: "M月d日", timeZone: sh.timeZone)
        XCTAssertEqual(zhLA.string(from: date), "12\u{6708}23\u{65E5}")
        XCTAssertEqual(zhSH.string(from: date), "12\u{6708}24\u{65E5}")
        let time = BearyBeijingDay.localizedFormatter(locale: zh, template: "jmm", zhFormat: "HH:mm", timeZone: la.timeZone)
        XCTAssertEqual(time.string(from: date), "15:30")
        let englishUS = BearyBeijingDay.localizedFormatter(locale: Locale(identifier: "en_US"), template: "MMMMd", zhFormat: "M月d日", timeZone: sh.timeZone)
        let englishGB = BearyBeijingDay.localizedFormatter(locale: Locale(identifier: "en_GB"), template: "MMMMd", zhFormat: "M月d日", timeZone: sh.timeZone)
        XCTAssertEqual(englishUS.string(from: date), "December 24")
        XCTAssertEqual(englishGB.string(from: date), "24 December")
    }

    func testViewingWeekRespectsFirstWeekdayAndDayKeyBoundary() throws {
        let viewer = try calendar("America/New_York")
        let sunday = try XCTUnwrap(viewer.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 12)))
        let us = BearyBeijingDay.weekDayKeys(containing: sunday, calendar: viewer, firstWeekday: 1)
        let monday = BearyBeijingDay.weekDayKeys(containing: sunday, calendar: viewer, firstWeekday: 2)
        XCTAssertEqual(us, Set(["2026-03-08", "2026-03-09", "2026-03-10", "2026-03-11", "2026-03-12", "2026-03-13", "2026-03-14"]))
        XCTAssertEqual(monday, Set(["2026-03-02", "2026-03-03", "2026-03-04", "2026-03-05", "2026-03-06", "2026-03-07", "2026-03-08"]))
        XCTAssertFalse(us.contains("2026-03-15"))
        let sh = try calendar("Asia/Shanghai")
        let beforeViewerSunday = try XCTUnwrap(sh.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 1)))
        let ms = Int(beforeViewerSunday.timeIntervalSince1970 * 1000)
        let entryKey = try XCTUnwrap(BearyBeijingDay.dayKey(ofMs: ms, tzName: sh.timeZone.identifier))
        XCTAssertTrue(us.contains(entryKey))
        XCTAssertEqual(BearyBeijingDay.dayKey(for: beforeViewerSunday, calendar: viewer), "2026-03-07")
    }

    func testWeekAcrossYearAndFallBackDST() throws {
        let viewer = try calendar("America/New_York")
        let fallback = try XCTUnwrap(viewer.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 12)))
        let days = BearyBeijingDay.weekDayKeys(containing: fallback, calendar: viewer, firstWeekday: 1)
        XCTAssertEqual(days.count, 7)
        XCTAssertTrue(days.contains("2026-11-01"))
        XCTAssertTrue(days.contains("2026-11-07"))
        XCTAssertFalse(days.contains("2026-11-08"))
        let newYear = try XCTUnwrap(viewer.date(from: DateComponents(year: 2027, month: 1, day: 1, hour: 12)))
        let week = BearyBeijingDay.weekDayKeys(containing: newYear, calendar: viewer, firstWeekday: 2)
        XCTAssertEqual(week.count, 7)
        XCTAssertTrue(week.contains("2026-12-28"))
        XCTAssertTrue(week.contains("2027-01-03"))
        XCTAssertFalse(week.contains("2027-01-04"))
    }
}

final class BearyWatchWeekPrivacyTests: XCTestCase {
    private func fixture(_ id: String, ms: Int?, locked: Int? = nil,
                         archived: Int? = nil, placeholder: Bool? = nil,
                         deviceOnly: Bool? = nil, localOrigin: Bool? = nil) throws -> Entry {
        var fields: [String: Any] = ["id": id, "tz_name": "Asia/Shanghai"]
        if let ms { fields["created_at"] = ms }
        if let locked { fields["face_locked"] = locked }
        if let archived { fields["archived"] = archived }
        if let placeholder { fields["placeholder"] = placeholder }
        if let deviceOnly { fields["device_only"] = deviceOnly }
        if let localOrigin { fields["local_origin"] = localOrigin }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(Entry.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    func testWatchCountExcludesLockedArchivedSampleAndPlaceholderButPhoneCountsUnchanged() throws {
        var viewer = Calendar(identifier: .gregorian)
        viewer.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        var diary = Calendar(identifier: .gregorian)
        diary.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let now = try XCTUnwrap(viewer.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 12)))
        let nearMidnight = try XCTUnwrap(diary.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 1)))
        let outside = try XCTUnwrap(diary.date(from: DateComponents(year: 2026, month: 3, day: 15, hour: 1)))
        let ms = Int(nearMidnight.timeIntervalSince1970 * 1000)
        let sampleID = try XCTUnwrap(Entry.sampleEntryIds.first)
        let ordinary = try fixture("watch-normal", ms: ms)
        let locked = try fixture("watch-locked", ms: ms, locked: 1)
        let vaulted = try fixture("watch-vault", ms: ms, archived: 1)
        let sample = try fixture(sampleID, ms: ms)
        let placeholder = try fixture("watch-placeholder", ms: ms, placeholder: true)
        let otherWeek = try fixture("watch-next", ms: Int(outside.timeIntervalSince1970 * 1000))
        let missingDate = try fixture("watch-no-date", ms: nil)
        let keys = BearyBeijingDay.weekDayKeys(containing: now, calendar: viewer, firstWeekday: 1)
        let entries = [ordinary, locked, vaulted, sample, placeholder, otherWeek, missingDate]
        XCTAssertTrue(locked.isCountable, "phone aggregate policy remains unchanged")
        XCTAssertTrue(ordinary.isContentExposable)
        XCTAssertFalse(locked.isContentExposable)
        XCTAssertFalse(vaulted.isContentExposable)
        XCTAssertFalse(sample.isContentExposable)
        XCTAssertFalse(placeholder.isContentExposable)
        // The ordinary diary's written local Sunday counts even though its
        // instant was still Saturday in the watch viewer's time zone.
        XCTAssertEqual(Entry.watchWeekCount(in: entries, dayKeys: keys), 1)
        XCTAssertEqual(Entry.watchWeekCount(in: entries.filter(\.isContentExposable), dayKeys: keys), 1)
        XCTAssertEqual(Entry.watchWeekCount(in: [locked, vaulted, sample, placeholder], dayKeys: keys), 0)
    }

    func testWatchDeviceOnlyAllDerivedViewsAndDuplicateDeniedWithoutChangingPhone() throws {
        let ms = 1_798_067_600_000
        let normal = try fixture("normal", ms: ms)
        let explicitlyAllowed = try fixture("allowed", ms: ms, deviceOnly: false)
        let localOrigin = try fixture("local-origin", ms: ms, localOrigin: true)
        let deviceOnly = try fixture("device-only", ms: ms, deviceOnly: true)
        let both = try fixture("both", ms: ms, deviceOnly: true, localOrigin: true)
        let locked = try fixture("locked", ms: ms, locked: 1)
        let vault = try fixture("vault", ms: ms, archived: 1, deviceOnly: true)
        let placeholder = try fixture("placeholder", ms: ms, placeholder: true)
        let sampleID = try XCTUnwrap(Entry.sampleEntryIds.first)
        let sample = try fixture(sampleID, ms: ms)
        let deleted = try fixture("deleted", ms: ms)
        let duplicatePublic = try fixture("duplicate", ms: ms)
        let duplicatePrivate = try fixture("duplicate", ms: ms, deviceOnly: true)
        let raw = [normal, explicitlyAllowed, localOrigin, deviceOnly, both, locked, vault, placeholder, sample,
                   deleted, duplicatePublic, duplicatePrivate]

        let visible = Entry.watchSummaryEntries(in: raw, blockedIds: ["deleted"])
        XCTAssertEqual(visible.compactMap(\.id), ["normal", "local-origin", "allowed"])
        let key = try XCTUnwrap(BearyBeijingDay.dayKey(ofMs: ms, tzName: "Asia/Shanghai"))
        XCTAssertEqual(Entry.watchWeekCount(in: visible, dayKeys: [key]), 3)
        XCTAssertEqual(Entry.watchWeekCount(in: [deviceOnly, both, locked, vault, placeholder, sample], dayKeys: [key]), 0)
        XCTAssertTrue(deviceOnly.isContentExposable, "on-device ordinary content remains visible")
        XCTAssertTrue(deviceOnly.isCountable, "phone aggregate policy remains unchanged")
        XCTAssertTrue(localOrigin.isWatchSummaryEligible, "sync confirmation is not a privacy label")

        // A changed privacy label withdraws a previously eligible row.
        let before = Entry.watchSummaryEntries(in: [duplicatePublic], blockedIds: [])
        let after = Entry.watchSummaryEntries(in: [duplicatePrivate], blockedIds: [])
        XCTAssertEqual(before.count, 1)
        XCTAssertTrue(after.isEmpty)
        XCTAssertEqual(Entry.watchWeekCount(in: after, dayKeys: [key]), 0)
    }
}
