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
                          redacted: Bool = false, summarySharingEnabled: Bool? = true) -> BearyWatchSnapshot {
        BearyWatchSnapshot(
            version: version, updatedAtMs: 1000,
            redacted: redacted, appLockPrivacy: privacy,
            wroteToday: true, weekCount: 3,
            items: [BearyWatchItem(id: "local", dayLabel: "day", timeLabel: "time", summary: "synthetic")],
            historySummary: "history", historyDayLabel: "history-day",
            lastAckDraftId: "ack", lastDeletedDraftId: "deleted",
            summarySharingEnabled: summarySharingEnabled)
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

    func testWatchSnapshotWithoutExplicitConsentCannotRevealEvenWhenUnlocked() throws {
        for consent in [nil, false] as [Bool?] {
            let sent = snapshot(privacy: .noScheduledRedaction, summarySharingEnabled: consent)
            let decoded = try JSONDecoder().decode(BearyWatchSnapshot.self, from: JSONEncoder().encode(sent))
            XCTAssertNil(decoded.visible(at: Date(timeIntervalSince1970: 1)))
            XCTAssertEqual(decoded.lastAckDraftId, "ack")
            XCTAssertEqual(decoded.lastDeletedDraftId, "deleted")
        }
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
    func testWeekChoiceTracksSystemOnlyWithoutOverride() {
        for system in 1...7 {
            for choice in 1...7 {
                XCTAssertEqual(BearyBeijingDay.resolvedFirstWeekday(choice: choice, system: system), choice)
            }
            for choice in [-1, 0, 8] {
                XCTAssertEqual(BearyBeijingDay.resolvedFirstWeekday(choice: choice, system: system), system)
            }
        }
        XCTAssertEqual(BearyBeijingDay.resolvedFirstWeekday(choice: 0, system: 8), 2)
    }

    func testWeekColumnsPreserveAnchorAcrossBoundaries() throws {
        for (year, month, day, weekday) in [(2023, 1, 1, 1), (2024, 2, 29, 5), (2025, 1, 1, 4)] {
            for first in 1...7 {
                let start = try XCTUnwrap(BearyBeijingDay.weekStartOf(year: year, month: month, day: day, firstWeekday: first))
                let anchor = try XCTUnwrap(BearyBeijingDay.shifted(year: start.year, month: start.month, day: start.day,
                                                                   byDays: (weekday - first + 7) % 7))
                XCTAssertEqual([anchor.year, anchor.month, anchor.day], [year, month, day])
            }
        }
    }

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

final class BearyWatchDraftSubmissionTests: XCTestCase {
    func testLateSaveCannotConfirmNewTextOrOperation() {
        var old = BearyWatchDraftSubmission(recordId: "record", draftId: "old", text: "old text",
            sessionToken: "session", operationId: "old", status: .pending, undoToken: nil)
        XCTAssertFalse(old.matches(recordId: "record", text: "new text"))
        let oldAck = BearyWatchDraftReceipt(operationId: "old", draftId: "old", outcome: .saved, undoToken: "undo")
        old.apply(oldAck, sessionToken: "session")
        XCTAssertEqual(old.status, .saved)
        var next = BearyWatchDraftSubmission(recordId: "record", draftId: "new", text: "new text",
            sessionToken: "session", operationId: "new", status: .pending, undoToken: nil)
        next.apply(oldAck, sessionToken: "session")
        XCTAssertEqual(next.status, .pending)
        XCTAssertTrue(next.matches(recordId: "record", text: "new text"))
        XCTAssertFalse(next.matches(recordId: "another", text: "new text"))
    }

    func testFrozenWatchEditorRoundTripAndLateExactReceiptAfterTimeout() throws {
        let sent = BearyWatchDraftSubmission(recordId: "record", draftId: "op", text: "frozen",
            sessionToken: "session", operationId: "op", status: .pending, undoToken: nil,
            deadline: Date(timeIntervalSince1970: 3))
        let state = BearyWatchDraftEditorState(recordId: "record", text: "edited", submission: sent)
        var restored = try JSONDecoder().decode(BearyWatchDraftEditorState.self,
            from: JSONEncoder().encode(state))
        XCTAssertEqual(restored, state)
        restored.submission?.markUnconfirmed()
        XCTAssertEqual(restored.submission?.operationId, "op")
        XCTAssertEqual(restored.submission?.status, .saveFailed)
        restored.submission?.apply(BearyWatchDraftReceipt(operationId: "op", draftId: "op",
            outcome: .saved, undoToken: "undo"), sessionToken: "session")
        XCTAssertEqual(restored.submission?.status, .saved)
        XCTAssertEqual(restored.text, "edited")
        XCTAssertFalse(restored.submission?.matches(recordId: restored.recordId, text: restored.text) ?? true)
    }

    func testUnresolvedSlotSurvivesEditProcessRestartAndScopeChange() throws {
        let old = BearyWatchDraftSubmission(recordId: "r", draftId: "first", text: "old frozen line",
            sessionToken: "scope", operationId: "first", status: .pending, undoToken: nil)
        let new = BearyWatchDraftSubmission(recordId: "r", draftId: "second", text: "current line",
            sessionToken: "scope", operationId: "second", status: .pending, undoToken: nil)
        let initial = BearyWatchDraftEditorState(recordId: "r", text: "current line", submission: old)
        var restored = try JSONDecoder().decode(BearyWatchDraftEditorState.self,
            from: JSONEncoder().encode(initial))
        XCTAssertFalse(restored.permitsEnqueue(new))
        restored.submission?.markUnconfirmed()
        XCTAssertTrue(restored.permitsEnqueue(old))
        XCTAssertFalse(restored.permitsEnqueue(new))
        // An old exact receipt confirms only the old text and frees the slot.
        restored.submission?.apply(BearyWatchDraftReceipt(operationId: "first", draftId: "first",
            outcome: .saved, undoToken: "undo"), sessionToken: "scope")
        XCTAssertTrue(restored.permitsEnqueue(new))
        XCTAssertEqual(restored.text, "current line")
        // A different scope cannot retry a still-unconfirmed operation.
        restored = initial
        restored.submission?.sessionChanged()
        XCTAssertFalse(restored.permitsEnqueue(old))
        XCTAssertFalse(restored.permitsEnqueue(new))
        restored.submission?.apply(BearyWatchDraftReceipt(operationId: "first", draftId: "first",
            outcome: .saved, undoToken: "late"), sessionToken: "scope")
        XCTAssertTrue(restored.submission?.requiresResolution == true)
        // The user's separate confirmed abandonment is the only release
        // in this case; it does not replace the mutable editor body.
        restored.submission = nil
        XCTAssertTrue(restored.permitsEnqueue(new))
        XCTAssertEqual(restored.text, "current line")
    }

    func testDeleteAndOwnerChangeNeverConfirmNewDraft() {
        var next = BearyWatchDraftSubmission(recordId: "record", draftId: "new", text: "new text",
            sessionToken: "session-two", operationId: "new", status: .pending, undoToken: nil)
        next.apply(BearyWatchDraftReceipt(operationId: "undo-old", draftId: "old", outcome: .deleted, undoToken: nil),
                   sessionToken: "session-two")
        next.apply(BearyWatchDraftReceipt(operationId: "new", draftId: "new", outcome: .saved, undoToken: "fake"),
                   sessionToken: "session-one")
        XCTAssertEqual(next.status, .pending)
        next.sessionChanged()
        XCTAssertEqual(next.status, .saveFailed)
        XCTAssertEqual(next.text, "new text")
        next.apply(BearyWatchDraftReceipt(operationId: "new", draftId: "new", outcome: .saved, undoToken: "late"),
                   sessionToken: "session-two")
        XCTAssertEqual(next.status, .saveFailed)
    }
}

/// The real gate and codec, with a fresh synthetic directory and reload spy.
/// No live app group, user defaults, journal, network, or WidgetCenter.
final class BearyWidgetPublicationTests: XCTestCase {
    private typealias Access = BearyWidgetPublication.Access
    private typealias Ticket = BearyWidgetPublication.Ticket

    private final class Fixture {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let now = Date(timeIntervalSince1970: 1_000)
        let image = "widget-thumb-test.jpg"
        var reloads = 0
        var fail: String?
        var beforeWrite: ((URL) -> Void)?
        lazy var files = BearyWidgetShared(directory: dir) { [unowned self] data, url in
            self.beforeWrite?(url)
            if url.lastPathComponent == self.fail { throw CocoaError(.fileWriteUnknown) }
            try data.writeAtomically(to: url)
        }
        lazy var gate = BearyWidgetPublication(storage: { [unowned self] in self.files },
                                              reload: { [unowned self] in self.reloads += 1 })
        var snapshot: URL { dir.appendingPathComponent(BearyWidgetShared.snapshotFileName) }
        var permit: URL { dir.appendingPathComponent(BearyWidgetShared.permitFileName) }
        var thumbnail: URL { dir.appendingPathComponent(image) }

        init() throws { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false) }
        deinit { try? FileManager.default.removeItem(at: dir) }

        func access(_ owner: Int? = 12, session: Int = 1, locked: Bool = false,
                    deadline: Int? = nil, excerpts: Bool = true, plus: Bool = true) -> Access? {
            Access(accountId: owner, session: session, isPlus: plus, showExcerpts: excerpts,
                   locked: locked, redactAfterMs: deadline, now: now)
        }

        func payload(_ ticket: Ticket) -> BearyWidgetSnapshot {
            let a = ticket.access
            return BearyWidgetSnapshot(
                version: BearyWidgetShared.snapshotVersion, updatedAtMs: 1_000_000, dayKey: "1970-01-01",
                accountId: a.accountId, isPlus: a.isPlus, showExcerpts: a.showExcerpts,
                heatmap: String(repeating: "1", count: 35), rhythm: "1", monthCount: 5,
                currentStreak: 2, longestStreak: 3, yearCount: 6, weekCount: 4, wroteToday: true,
                memory: BearyWidgetMemoryEntry(dayKey: "1970-01-01", entryId: "fixture", title: "synthetic",
                                              excerpt: "example", hasImages: true, thumbnailFileName: image),
                history: nil, appLockRedactAfterMs: a.redactAfterMs)
        }

        func finish(_ ticket: Ticket, current: Access?) -> Bool {
            gate.commit(payload(ticket), thumbnails: [image: Data([1, 2])],
                        ticket: ticket, current: current, now: now)
        }

        func seed(_ owner: Int = 12, session: Int = 1) throws -> BearyWidgetSnapshot {
            let ticket = try XCTUnwrap(gate.begin(access(owner, session: session), now: now))
            XCTAssertTrue(finish(ticket, current: ticket.access))
            XCTAssertTrue(gate.acceptsCallback(ticket.id))
            return try XCTUnwrap(files.readSnapshot(now: now))
        }
    }

    @MainActor
    func testMaskFailureRevokesBeforeWriteCleansAndReloads() async throws {
        let f = try Fixture()
        let entry = try f.seed()
        let other = f.dir.appendingPathComponent("other.jpg")
        try Data([3]).writeAtomically(to: other)
        let reloads = f.reloads
        f.fail = f.snapshot.lastPathComponent
        var attempted = false
        f.beforeWrite = { [unowned f] url in
            if url == f.snapshot {
                attempted = true
                XCTAssertFalse(FileManager.default.fileExists(atPath: f.permit.path))
                XCTAssertFalse(f.files.isCurrent(entry, now: f.now))
            }
        }
        XCTAssertNil(f.gate.begin(f.access(locked: true), now: f.now))
        XCTAssertTrue(attempted)
        XCTAssertEqual(f.reloads, reloads + 1)
        for url in [f.snapshot, f.thumbnail, f.permit] { XCTAssertFalse(FileManager.default.fileExists(atPath: url.path)) }
        XCTAssertEqual(try Data(contentsOf: other), Data([3]))
    }

    @MainActor
    func testPositiveWriteFailuresNeverLeaveReadableContent() async throws {
        for target in [BearyWidgetShared.permitFileName, BearyWidgetShared.snapshotFileName, "widget-thumb-test.jpg"] {
            let f = try Fixture()
            let old = try f.seed()
            let ticket = try XCTUnwrap(f.gate.begin(f.access(), now: f.now))
            let reloads = f.reloads
            f.fail = target
            XCTAssertFalse(f.finish(ticket, current: ticket.access))
            XCTAssertFalse(f.gate.acceptsCallback(ticket.id))
            XCTAssertFalse(f.files.isCurrent(old, now: f.now))
            XCTAssertNil(f.files.readSnapshot(now: f.now))
            XCTAssertEqual(f.reloads, reloads + 1)
            for url in [f.snapshot, f.thumbnail, f.permit] { XCTAssertFalse(FileManager.default.fileExists(atPath: url.path)) }
        }
    }

    @MainActor
    func testGraceUsesOriginalDeadlineAndOldNilDeadlineEntryStaysHidden() async throws {
        let f = try Fixture()
        let old = try f.seed()
        let stale = try XCTUnwrap(f.gate.begin(f.access(), now: f.now))
        let grace = try XCTUnwrap(f.gate.begin(f.access(deadline: 1_900_000), now: f.now))
        let before = Date(timeIntervalSince1970: 1_899.999)
        let boundary = Date(timeIntervalSince1970: 1_900)
        let timed = try XCTUnwrap(f.files.readSnapshot(now: before))
        XCTAssertEqual(timed.appLockRedactAfterMs, 1_900_000)
        XCTAssertNotEqual(timed.publicationID, old.publicationID)
        XCTAssertFalse(f.files.isCurrent(old, now: f.now))
        XCTAssertFalse(f.finish(stale, current: stale.access))
        XCTAssertTrue(f.files.isCurrent(timed, now: before))
        XCTAssertNil(f.files.readSnapshot(now: boundary))
        XCTAssertNil(f.files.readSnapshot(now: boundary.addingTimeInterval(1)))
        XCTAssertFalse(f.gate.commit(f.payload(grace), thumbnails: [:], ticket: grace, current: grace.access, now: boundary))
        XCTAssertNil(f.files.readSnapshot(now: f.now))
        let unlocked = try f.seed()
        XCTAssertNil(unlocked.appLockRedactAfterMs)
        XCTAssertFalse(f.files.isCurrent(old, now: f.now))
        XCTAssertFalse(f.files.isCurrent(timed, now: f.now))
        XCTAssertTrue(f.files.isCurrent(unlocked, now: f.now))
    }

    @MainActor
    func testSynchronousGraceChangeAndCloudOnlyRecheckNeedNoNewBuild() async throws {
        let f = try Fixture()
        let old = try f.seed()
        let reloads = f.reloads
        XCTAssertNil(f.gate.begin(f.access(), privacyChangeOnly: true, now: f.now))
        XCTAssertTrue(f.files.isCurrent(old, now: f.now))
        XCTAssertEqual(f.reloads, reloads)
        XCTAssertNil(f.gate.begin(f.access(deadline: 1_900_000), privacyChangeOnly: true, now: f.now))
        let timed = try XCTUnwrap(f.files.readSnapshot(now: f.now))
        XCTAssertEqual(timed.appLockRedactAfterMs, 1_900_000)
        XCTAssertFalse(f.files.isCurrent(old, now: f.now))
        XCTAssertNil(f.gate.begin(f.access(), privacyChangeOnly: true, now: f.now))
        let returned = try XCTUnwrap(f.files.readSnapshot(now: f.now))
        XCTAssertNil(returned.appLockRedactAfterMs)
        XCTAssertFalse(f.files.isCurrent(old, now: f.now))
        XCTAssertFalse(f.files.isCurrent(timed, now: f.now))
        let replacement = try XCTUnwrap(f.gate.begin(f.access(session: 2), privacyChangeOnly: true, now: f.now))
        XCTAssertNil(replacement.previous)
        XCTAssertNil(f.files.readSnapshot(now: f.now))
    }

    @MainActor
    func testImmediateLockAndLateBuildCannotRestoreAfterUnlock() async throws {
        let f = try Fixture()
        let old = try f.seed()
        let stale = try XCTUnwrap(f.gate.begin(f.access(), now: f.now))
        XCTAssertNil(f.gate.begin(f.access(deadline: 1_000_000), now: f.now))
        let masked = try JSONDecoder().decode(BearyWidgetSnapshot.self, from: Data(contentsOf: f.snapshot))
        XCTAssertEqual(masked, old.redactedForAppLock())
        XCTAssertNil(masked.publicationID)
        XCTAssertNil(masked.memory)
        XCTAssertEqual(masked.heatmap, "")
        XCTAssertEqual(masked.weekCount, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.thumbnail.path))
        XCTAssertFalse(f.gate.acceptsCallback(stale.id))
        XCTAssertFalse(f.finish(stale, current: nil))
        XCTAssertNil(f.files.readSnapshot(now: f.now))
        let fresh = try f.seed()
        XCTAssertFalse(f.finish(stale, current: stale.access))
        XCTAssertFalse(f.files.isCurrent(old, now: f.now))
        XCTAssertTrue(f.files.isCurrent(fresh, now: f.now))
    }

    @MainActor
    func testSwitchReturnGuestAndScopedDeletion() async throws {
        let f = try Fixture()
        let a = try f.seed()
        let pendingA = try XCTUnwrap(f.gate.begin(f.access(), now: f.now))
        let b = try XCTUnwrap(f.gate.begin(f.access(13, session: 2), now: f.now))
        XCTAssertNil(b.previous)
        XCTAssertNil(f.files.readSnapshot(now: f.now))
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.thumbnail.path))
        XCTAssertTrue(f.finish(b, current: b.access))
        f.gate.purge(accountId: 12)
        XCTAssertEqual(f.files.readSnapshot(now: f.now)?.accountId, 13)
        let newA = try f.seed(12, session: 3)
        XCTAssertFalse(f.finish(pendingA, current: f.access(12, session: 3)))
        XCTAssertFalse(f.files.isCurrent(a, now: f.now))
        XCTAssertTrue(f.files.isCurrent(newA, now: f.now))
        let pending = try XCTUnwrap(f.gate.begin(f.access(12, session: 3), now: f.now))
        f.gate.purge(accountId: 12)
        XCTAssertFalse(f.finish(pending, current: pending.access))
        XCTAssertNil(f.gate.begin(f.access(nil), now: f.now))
        XCTAssertNil(f.access(0))
        XCTAssertNil(f.files.readSnapshot(now: f.now))
        let guest = try f.seed(-1, session: 4)
        f.gate.purge(accountId: 12)
        XCTAssertTrue(f.files.isCurrent(guest, now: f.now))
        f.gate.clear()
        XCTAssertNil(f.files.readSnapshot(now: f.now))
    }

    @MainActor
    func testFinalAccessMismatchWithoutNotificationAndSingleUse() async throws {
        let f = try Fixture()
        for invalid in [f.access(session: 2), f.access(22), f.access(locked: true), f.access(excerpts: false),
                        f.access(plus: false), f.access(deadline: 1_900_000)] {
            _ = try f.seed()
            let pending = try XCTUnwrap(f.gate.begin(f.access(), now: f.now))
            XCTAssertFalse(f.finish(pending, current: invalid))
            XCTAssertFalse(f.finish(pending, current: pending.access))
            XCTAssertNil(f.files.readSnapshot(now: f.now))
        }
        let old = try f.seed()
        let same = try XCTUnwrap(f.gate.begin(f.access(), now: f.now))
        var copy = f.payload(same)
        copy.updatedAtMs += 1
        let reloads = f.reloads
        XCTAssertTrue(f.gate.commit(copy, thumbnails: [:], ticket: same, current: same.access, now: f.now))
        XCTAssertEqual(f.reloads, reloads)
        XCTAssertFalse(f.finish(same, current: same.access))
        XCTAssertTrue(f.files.isCurrent(old, now: f.now))
    }

    @MainActor
    func testMissingUnknownDamagedAndReplayedReceiptOrSnapshot() async throws {
        let f = try Fixture()
        let old = try f.seed()
        let proof = try Data(contentsOf: f.permit)
        try FileManager.default.removeItem(at: f.permit)
        XCTAssertNil(f.files.readSnapshot(now: f.now))
        var corrupt = proof
        corrupt[corrupt.count - 1] ^= 1
        for bad in [Data(), Data("visible-v2\n".utf8) + Data(proof.suffix(32)), corrupt] {
            try bad.writeAtomically(to: f.permit)
            XCTAssertFalse(f.files.isCurrent(old, now: f.now))
        }
        try proof.writeAtomically(to: f.permit)
        XCTAssertTrue(f.files.isCurrent(old, now: f.now))
        var mutated = old
        mutated.weekCount += 1
        try JSONEncoder().encode(mutated).writeAtomically(to: f.snapshot)
        XCTAssertNil(f.files.readSnapshot(now: f.now))
        mutated.version = 6
        mutated.publicationID = nil
        try JSONEncoder().encode(mutated).writeAtomically(to: f.snapshot)
        XCTAssertNil(f.files.readSnapshot(now: f.now))
        try Data([1, 2, 3]).writeAtomically(to: f.snapshot)
        XCTAssertNil(f.files.readSnapshot(now: f.now))
        let new = try f.seed()
        try proof.writeAtomically(to: f.permit)
        XCTAssertFalse(f.files.isCurrent(new, now: f.now))
        XCTAssertFalse(f.files.isCurrent(old, now: f.now))
        XCTAssertNil(BearyWidgetShared(directory: nil).readSnapshot(now: f.now))
    }
}

extension BearyWidgetPublicationTests {
    @MainActor
    func testNewInstallUnknownAndStaleReceiptsAreNeutralIncludingInlineCapture() async throws {
        let f = try Fixture()
        func assertNeutral(_ entry: BearyWidgetSnapshot?) {
            let state = f.files.presentation(for: entry, at: f.now, now: f.now)
            XCTAssertEqual(state, .unavailable)
            XCTAssertEqual(state.inlineCaptureText, NSLocalizedString("capture.widget.name", comment: ""))
        }
        assertNeutral(nil)
        let old = try f.seed()
        assertNeutral(nil)
        let current = try f.seed(13, session: 2)
        assertNeutral(old)
        let proof = try Data(contentsOf: f.permit)
        try FileManager.default.removeItem(at: f.permit)
        assertNeutral(current)
        for bytes in [Data(), Data("visible-v9\n".utf8), Data(proof.dropLast()), Data("locked-v1\n".utf8)] {
            try bytes.writeAtomically(to: f.permit)
            assertNeutral(current)
            XCTAssertNil(f.files.readSnapshot(now: f.now))
        }
        try proof.writeAtomically(to: f.permit)
        var legacy = current
        legacy.version = 6
        legacy.publicationID = nil
        legacy.appLockRedactAfterMs = 0
        try JSONEncoder().encode(legacy).writeAtomically(to: f.snapshot)
        assertNeutral(legacy)
        _ = try f.seed()
        XCTAssertNil(f.gate.begin(nil, now: f.now))
        assertNeutral(nil)
    }

    @MainActor
    func testExplicitLockNeedsBothPartsAndCannotGrantContent() async throws {
        let f = try Fixture()
        XCTAssertNil(f.gate.begin(nil, confirmedLocked: true, now: f.now))
        XCTAssertEqual(f.files.presentation(for: nil, at: f.now, now: f.now), .locked)
        let old = try f.seed()
        let positive = try Data(contentsOf: f.permit)
        let pending = try XCTUnwrap(f.gate.begin(f.access(), now: f.now))
        XCTAssertFalse(f.gate.commit(f.payload(pending), thumbnails: [:], ticket: pending,
                                     current: nil, confirmedLocked: true, now: f.now))
        let state = f.files.presentation(for: old, at: f.now, now: f.now)
        XCTAssertEqual(state, .locked)
        XCTAssertEqual(state.inlineCaptureText, NSLocalizedString("app_lock.locked", comment: ""))
        XCTAssertNil(f.files.readSnapshot(now: f.now))
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.thumbnail.path))
        XCTAssertEqual(try Data(contentsOf: f.snapshot), Data(#"{"state":"locked-v1"}"#.utf8))
        try FileManager.default.removeItem(at: f.permit)
        XCTAssertEqual(f.files.presentation(for: old, at: f.now, now: f.now), .unavailable)
        try positive.writeAtomically(to: f.permit)
        XCTAssertEqual(f.files.presentation(for: old, at: f.now, now: f.now), .unavailable)
        let fresh = try f.seed()
        XCTAssertEqual(f.files.presentation(for: old, at: f.now, now: f.now), .unavailable)
        XCTAssertEqual(f.files.presentation(for: fresh, at: f.now, now: f.now), .current)
        for name in [f.snapshot.lastPathComponent, f.permit.lastPathComponent] {
            let entry = try f.seed()
            f.fail = name
            let reloads = f.reloads
            XCTAssertNil(f.gate.begin(nil, confirmedLocked: true, now: f.now))
            XCTAssertEqual(f.reloads, reloads + 1)
            XCTAssertEqual(f.files.presentation(for: entry, at: f.now, now: f.now), .unavailable)
            XCTAssertNil(f.files.readSnapshot(now: f.now))
            XCTAssertFalse(FileManager.default.fileExists(atPath: f.thumbnail.path))
            f.fail = nil
        }
    }

    @MainActor
    func testOnlyVerifiedGraceDeadlineCanProduceScheduledLock() async throws {
        let f = try Fixture()
        let old = try f.seed()
        let deadline = Date(timeIntervalSince1970: 1_900)
        let before = deadline.addingTimeInterval(-0.001)
        XCTAssertNil(f.gate.begin(f.access(deadline: 1_900_000), privacyChangeOnly: true, now: f.now))
        let timed = try XCTUnwrap(f.files.readSnapshot(now: before))
        XCTAssertEqual(f.files.presentation(for: timed, at: before, now: before), .current)
        XCTAssertEqual(f.files.presentation(for: old, at: before, now: before), .unavailable)
        XCTAssertEqual(f.files.presentation(for: nil, at: deadline, now: before), .locked)
        XCTAssertEqual(f.files.presentation(for: timed, at: before, now: deadline), .locked)
        try FileManager.default.removeItem(at: f.permit)
        XCTAssertEqual(f.files.presentation(for: timed, at: deadline, now: deadline), .unavailable)
        let fresh = try f.seed()
        XCTAssertEqual(f.files.presentation(for: timed, at: deadline, now: deadline), .unavailable)
        XCTAssertEqual(f.files.presentation(for: fresh, at: deadline, now: deadline), .current)
    }

    // Use only the existing inflight key in the hostless XCTest bundle,
    // following the local mutation tests. Never start a real deletion.
    @MainActor
    func testClearBeginRetiresSameOwnerBuildThroughFailureAndSuccessfulRetry() async throws {
        typealias Clear = BearyLocalClearDurableState
        let previous = UserDefaults.standard.object(forKey: Clear.inflightKey)
        defer {
            Clear.markCompleted()
            if let previous { UserDefaults.standard.set(previous, forKey: Clear.inflightKey) }
        }
        Clear.markCompleted()
        let f = try Fixture()
        let old = try f.seed()
        let proof = try XCTUnwrap(Clear.captureLocalMutation())
        let late = try XCTUnwrap(f.gate.begin(f.access(), now: f.now))
        let reloads = f.reloads
        Clear.markUnresolved()
        f.gate.clear()
        XCTAssertEqual(f.reloads, reloads + 1)
        XCTAssertFalse(f.gate.acceptsCallback(late.id))
        XCTAssertFalse(f.files.isCurrent(old, now: f.now))
        for url in [f.snapshot, f.permit, f.thumbnail] { XCTAssertFalse(FileManager.default.fileExists(atPath: url.path)) }
        XCTAssertNil(Clear.captureLocalMutation())
        XCTAssertNil(Clear.withLocalMutation(proof) { f.finish(late, current: late.access) })
        XCTAssertFalse(f.finish(late, current: late.access))
        Clear.markFailed()
        XCTAssertTrue(Clear.hasUnresolved)
        let localOnly = try XCTUnwrap(Clear.captureLocalMutation())
        XCTAssertTrue(Clear.acceptsLocalMutation(localOnly))
        XCTAssertFalse(Clear.acceptsLocalMutation(proof))
        XCTAssertNil(f.files.readSnapshot(now: f.now))
        Clear.markUnresolved()
        f.gate.clear()
        Clear.markCompleted()
        XCTAssertFalse(Clear.hasUnresolved)
        XCTAssertFalse(Clear.acceptsLocalMutation(localOnly))
        let fresh = try XCTUnwrap(Clear.captureLocalMutation())
        let replacement = try XCTUnwrap(f.gate.begin(f.access(), now: f.now))
        XCTAssertEqual(Clear.withLocalMutation(fresh) { f.finish(replacement, current: replacement.access) }, true)
        XCTAssertNil(Clear.withLocalMutation(proof) { f.finish(late, current: late.access) })
        XCTAssertFalse(f.finish(late, current: late.access))
        let live = try XCTUnwrap(f.files.readSnapshot(now: f.now))
        XCTAssertNotEqual(live.publicationID, old.publicationID)
        XCTAssertEqual(live.accountId, old.accountId)
    }
}
