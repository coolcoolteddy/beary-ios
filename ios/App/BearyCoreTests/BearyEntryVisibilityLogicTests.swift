import XCTest

/// MCP 出口／引用搜索过滤单测（专家审计 15
/// 主要 4／6）：载荷不得含暗格／上锁／只留本机原文。
final class BearyEntryVisibilityLogicTests: XCTestCase {
    private func entry(id: String, content: String, createdAt: Int,
                       archived: Int? = nil, faceLocked: Int? = nil,
                       deviceOnly: Bool? = nil, title: String? = nil,
                       tags: [String]? = nil) -> Entry {
        var e = Entry()
        e.id = id
        e.content = content
        e.title = title
        e.tags = tags
        e.createdAt = createdAt
        e.archived = archived
        e.faceLocked = faceLocked
        e.deviceOnly = deviceOnly
        return e
    }

    func testPeopleMergeEligibilityUsesWholeGroupsNotClippedDisplay() {
        let a = BearyFacePhotoRef(entryId: "a", imageKey: "a-image")
        let b = BearyFacePhotoRef(entryId: "b", imageKey: "b-image")
        let hidden = BearyFacePhotoRef(entryId: "hidden", imageKey: "hidden-image")
        func group(_ id: String, _ photos: [BearyFacePhotoRef], person: String = "p", ignored: Bool = false) -> BearyFaceGroup {
            BearyFaceGroup(id: id, personId: person, photos: photos, featureData: nil, ignored: ignored)
        }
        let raw = [group("one", [a]), group("partial", [b, hidden]), group("other", [b], person: "q"),
                   group("ignored", [b], ignored: true), group("empty", [])]
        let allowed: Set<BearyFacePhotoRef> = [a, b]
        let displayed = BearyPeopleExposurePolicy.visibleGroups(raw, allowed: allowed)
            .filter { $0.personId == "p" && !$0.ignored }
        XCTAssertEqual(displayed.map(\.id), ["one", "partial"])
        XCTAssertEqual(BearyPeopleExposurePolicy.mergeableGroups(raw, personId: "p", allowed: allowed).map(\.id), ["one"])
        XCTAssertTrue(BearyPeopleExposurePolicy.mergeableGroups(raw, personId: "p", allowed: []).isEmpty)
        XCTAssertEqual(BearyPeopleExposurePolicy.mergeableGroups([raw[0]], personId: "p", allowed: allowed).count, 1)
        XCTAssertEqual(BearyPeopleExposurePolicy.mergeableGroups(raw + [group("two", [b])], personId: "p", allowed: allowed).map(\.id), ["one", "two"])
        XCTAssertEqual(BearyPeopleExposurePolicy.mergeableGroups(raw, personId: "p", allowed: [a, b, hidden]).map(\.id), ["one", "partial"])
    }

    func testMCPVisibleEntriesFilterSecretsAndSort() {
        let entries = [
            entry(id: "open-old", content: "open old", createdAt: 100),
            entry(id: "vault", content: "vault secret", createdAt: 500, archived: 1),
            entry(id: "locked", content: "locked secret", createdAt: 400, faceLocked: 1),
            entry(id: "device", content: "device secret", createdAt: 300, deviceOnly: true),
            entry(id: "sample-1", content: "sample text", createdAt: 200),
            entry(id: "open-new", content: "open new", createdAt: 600),
        ]
        let visible = BearyMCPEntryVisibility.visibleEntries(
            from: entries, sampleEntryIds: ["sample-1", "sample-2", "sample-3"])
        XCTAssertEqual(visible.map { $0.id ?? "" }, ["open-new", "open-old"])
        let payload = visible.map { $0.content ?? "" }.joined(separator: "\n")
        for leaked in ["vault secret", "locked secret", "device secret", "sample text"] {
            XCTAssertFalse(payload.contains(leaked), "MCP payload leaked: \(leaked)")
        }
    }

    func testMCPVisibilityFlagValuesFailClosed() {
        // 只认显式 1／true：0 与缺失按未暗格／未上锁／非只留本机计。
        let e = entry(id: "a", content: "x", createdAt: 1,
                      archived: 0, faceLocked: 0, deviceOnly: false)
        XCTAssertTrue(BearyMCPEntryVisibility.isVisible(e, sampleEntryIds: []))
    }

    func testLocalQuoteFillFromEntry() {
        var source = entry(id: "src", content: "quoted body", createdAt: 42)
        source.images = ["img1"]
        source.isPublic = false
        let quote = Quote(localEntry: source)
        XCTAssertEqual(quote?.id, "src")
        XCTAssertEqual(quote?.content, "quoted body")
        XCTAssertEqual(quote?.images, ["img1"])
        XCTAssertEqual(quote?.createdAt, 42)
        // 本地桶自引：isMine 缺失按本人计，私密篇引用门才显全文。
        XCTAssertEqual(quote?.isMine, true)
        // 暗格／上锁篇不回填，不借引用露原文。
        XCTAssertNil(Quote(localEntry: entry(id: "v", content: "vault", createdAt: 1, archived: 1)))
        XCTAssertNil(Quote(localEntry: entry(id: "l", content: "locked", createdAt: 1, faceLocked: 1)))
        // 显式非本人尊重原值。
        var other = entry(id: "o", content: "other", createdAt: 1)
        other.isMine = false
        XCTAssertEqual(Quote(localEntry: other)?.isMine, false)
    }

    func testQuoteSourceProjectionTracksCurrentLockAndAllowsLocalOnly() {
        var source = entry(id: "source", content: "private body", createdAt: 1, deviceOnly: true)
        source.images = ["private-image"]
        XCTAssertTrue(BearyQuoteSearchLogic.canPreview(source))
        XCTAssertEqual(Quote(localEntry: source)?.content, "private body")
        source.faceLocked = 1
        XCTAssertFalse(BearyQuoteSearchLogic.canPreview(source))
        XCTAssertNil(Quote(localEntry: source))
        source.faceLocked = 0
        source.archived = 1
        XCTAssertNil(Quote(localEntry: source))
        source.archived = 0
        source.placeholder = true
        XCTAssertNil(Quote(localEntry: source))
        source.placeholder = false
        XCTAssertEqual(Quote(localEntry: source)?.images, ["private-image"])
    }

    func testQuoteSearchFiltersVaultLockedAndSelf() {
        let entries = [
            entry(id: "self", content: "needle self", createdAt: 5),
            entry(id: "vault", content: "needle vault", createdAt: 4, archived: 1),
            entry(id: "locked", content: "needle locked", createdAt: 3, faceLocked: 1),
            entry(id: "hit-body", content: "a Needle here", createdAt: 2),
            entry(id: "hit-title", content: "other", createdAt: 1, title: "needle title"),
            entry(id: "hit-tag", content: "other", createdAt: 0, tags: ["needle-tag"]),
            entry(id: "miss", content: "nothing", createdAt: 0),
        ]
        let candidates = BearyQuoteSearchLogic.candidates(from: entries, excludingId: "self")
        let hits = BearyQuoteSearchLogic.hits(in: candidates, query: "needle")
        // 标题命中排前（D8），其余同档新到旧：hit-title 虽旧于
        // hit-body 仍排首位。
        XCTAssertEqual(hits.map { $0.id ?? "" }, ["hit-title", "hit-body", "hit-tag"])
        // 去音符＋显式新到旧：入参旧在前，命中仍新在前。
        let accented = [
            entry(id: "old", content: "cafe\u{301} old", createdAt: 10),
            entry(id: "new", content: "CAFE\u{301} new", createdAt: 20),
        ]
        XCTAssertEqual(
            BearyQuoteSearchLogic.hits(in: accented, query: "cafe").map { $0.id ?? "" },
            ["new", "old"])
    }

    // P11-01：测试热力绘制实际消费的投影，而不是另造一份 UI 判定。
    private func heatmapEntry(_ id: String, ms: Int = 1_700_000_000_000,
                              response: String? = nil, locked: Bool = false,
                              tz: String = "UTC") -> Entry {
        var e = entry(id: id, content: "synthetic", createdAt: ms, faceLocked: locked ? 1 : nil)
        e.tzName = tz
        e.emotes = response.map { [EmoteCount(emote: $0, count: 1, mine: true)] }
        return e
    }

    private func heatmapResponse(_ entry: Entry) -> String? {
        XCTAssertTrue(entry.isContentExposable, "Locked or excluded source must not be inspected")
        return entry.emotes?.first(where: { $0.mine == true })?.emote
    }

    func testHeatmapLockedLatestFallsBackToEarlierExposableMood() throws {
        let first = heatmapEntry("a", response: "happy")
        let day = try XCTUnwrap(BearyBeijingDay.dayKey(ofMs: 1_700_000_000_000, tzName: first.tzName))
        let locked = heatmapEntry("b", ms: 1_700_000_000_000 + 1, response: "cry", locked: true)
        let empty = heatmapEntry("c", ms: 1_700_000_000_000 + 2)
        let visible = BearyHeatmapProjection.make(from: [first], responseKey: heatmapResponse)
        XCTAssertEqual(visible.dayCounts, [day: 1])
        XCTAssertEqual(visible.dayEmoteKeys, [day: "happy"])
        // 11-N3：最新篇上锁不抹同日较早未锁篇心情，计数仍含上锁篇。
        let lockedLatest = BearyHeatmapProjection.make(from: [first, locked], responseKey: heatmapResponse)
        XCTAssertEqual(lockedLatest.dayCounts, [day: 2])
        XCTAssertEqual(lockedLatest.dayEmoteKeys, [day: "happy"])
        for (entries, count) in [([locked], 1), ([first, empty], 2)] {
            let projection = BearyHeatmapProjection.make(from: entries, responseKey: heatmapResponse)
            XCTAssertEqual(projection.dayCounts, [day: count])
            XCTAssertTrue(projection.dayEmoteKeys.isEmpty)
        }
    }

    func testHeatmapEqualTimestampAndCountOnlyProjection() throws {
        let first = heatmapEntry("a", response: "happy")
        let later = heatmapEntry("z")
        let day = try XCTUnwrap(BearyBeijingDay.dayKey(ofMs: 1_700_000_000_000, tzName: first.tzName))
        for entries in [[first, later], [later, first]] {
            let dots = BearyHeatmapProjection.make(from: entries, responseKey: heatmapResponse)
            XCTAssertEqual(dots.dayCounts, [day: 2])
            XCTAssertTrue(dots.dayEmoteKeys.isEmpty)
        }
        let countOnly = BearyHeatmapProjection.make(from: [first])
        XCTAssertEqual(countOnly.dayCounts, [day: 1])
        XCTAssertTrue(countOnly.dayEmoteKeys.isEmpty)
    }

    func testHeatmapDiaryTimeZoneAndEligibility() throws {
        var local = heatmapEntry("local", response: "happy", tz: "Pacific/Kiritimati")
        local.deviceOnly = true
        let west = heatmapEntry("west", response: "love", tz: "Pacific/Honolulu")
        var archived = heatmapEntry("vault", response: "cry")
        archived.archived = 1
        var placeholder = heatmapEntry("hidden", response: "cry")
        placeholder.placeholder = true
        let sample = heatmapEntry("sample-1", response: "cry")
        let missingID = heatmapEntry("", response: "cry")
        let all = [local, west, archived, placeholder, sample, missingID]
        let dayLocal = try XCTUnwrap(BearyBeijingDay.dayKey(ofMs: 1_700_000_000_000, tzName: local.tzName))
        let dayWest = try XCTUnwrap(BearyBeijingDay.dayKey(ofMs: 1_700_000_000_000, tzName: west.tzName))
        XCTAssertNotEqual(dayLocal, dayWest)
        let projection = BearyHeatmapProjection.make(from: all, responseKey: heatmapResponse)
        XCTAssertEqual(projection.dayCounts, [dayLocal: 1, dayWest: 1])
        XCTAssertEqual(projection.dayEmoteKeys, [dayLocal: "happy", dayWest: "love"])
    }

}

extension BearyEntryVisibilityLogicTests {
    func testStructuralImportProtectionPreservesFlagsAcrossFormats() {
        let expected = BearyImportProtection(faceLocked: true, archived: true, deviceOnly: true)
        XCTAssertEqual(BearyImportProtection.csv(
            columns: ["date", "text", "face_locked", "isArchived", "device-only"],
            row: ["2026-01-01", "synthetic", "1", "true", "yes"]), expected)
        XCTAssertEqual(BearyImportProtection.json([
            "faceLocked": true, "archived": 1, "device_only": "true",
            "face_locked_at": "2026-01-01T00:00:00Z",
            "visibility": "private",
        ]), expected)
        XCTAssertEqual(BearyImportProtection.csv(columns: ["date", "text"],
                                                 row: ["2026-01-01", "synthetic"]),
                       BearyImportProtection())
        XCTAssertEqual(BearyImportProtection.json(["face_locked": 0, "deviceOnly": false,
                                                    "archived": "no"]), BearyImportProtection())
        var protected = Entry()
        protected.id = "synthetic"
        protected.content = "fixture"
        protected.faceLocked = expected.faceLocked ? 1 : 0
        protected.archived = expected.archived ? 1 : 0
        protected.deviceOnly = expected.deviceOnly
        XCTAssertFalse(BearyMCPEntryVisibility.isVisible(protected, sampleEntryIds: []))
        XCTAssertFalse(BearyQuoteSearchLogic.canPreview(protected))
        XCTAssertTrue(expected.permitsMerge(into: protected))
        protected.archived = 0
        XCTAssertFalse(expected.permitsMerge(into: protected))
        protected.archived = 1
        protected.deviceOnly = false
        XCTAssertFalse(expected.permitsMerge(into: protected))
        protected.deviceOnly = true
        protected.faceLocked = 0
        XCTAssertFalse(expected.permitsMerge(into: protected))
        XCTAssertTrue(BearyImportProtection().permitsMerge(into: protected))
    }

    func testContainerProtectionCannotBeLostWhenUnwrappingRows() {
        let rows = [["date": "2026-01-01", "text": "fixture"]]
        for key in BearyImportProtection.rowKeys {
            XCTAssertTrue(BearyImportProtection.wrapperAllowsRows([key: rows, "metadata": ["schema": "v1"]]))
            XCTAssertFalse(BearyImportProtection.wrapperAllowsRows([key: rows, "faceLocked": true]))
            XCTAssertFalse(BearyImportProtection.wrapperAllowsRows([key: rows, "archived": false]))
            XCTAssertFalse(BearyImportProtection.wrapperAllowsRows([key: rows, "metadata": ["passwordProtected": true]]))
        }
        XCTAssertFalse(BearyImportProtection.wrapperAllowsRows(["entries": rows, "items": rows]))
        XCTAssertTrue(BearyImportProtection.wrapperAllowsRows(["entries": [["face_locked": true]]]))
    }

    func testRawJSONDuplicateKeysRejectBeforeFoundationDropsOne() {
        let rejected = [
            #"{"entries":[{"face_locked":true,"face_locked":false}]}"#,
            #"{"entries":[{"face_locked":true,"face\u005flocked":false}]}"#,
            #"{"entries":[],"entries":[]}"#,
            #"{"entries":[{"meta":{"archived":true,"archived":false}}]}"#,
        ]
        for source in rejected {
            XCTAssertFalse(BearyImportProtection.uniqueJSONKeys(Data(source.utf8)))
        }
        let accepted = #"{"entries":[{"face_locked":true,"text":"a \" quoted , } key"},{"face_locked":false}],"meta":{"nested":["a",{"key":"value"}]}}"#
        XCTAssertTrue(BearyImportProtection.uniqueJSONKeys(Data(accepted.utf8)))
        XCTAssertTrue(BearyImportProtection.uniqueJSONKeys(Data([0xEF, 0xBB, 0xBF]) + Data(accepted.utf8)))
        XCTAssertTrue(BearyImportProtection.uniqueJSONKeys(accepted.data(using: .utf16)!))
        XCTAssertFalse(BearyImportProtection.jsonLineAllowsTextFallback(#"{"date":"2026-01-01","face_locked":true}"#))
        XCTAssertFalse(BearyImportProtection.jsonLineAllowsTextFallback(#"{"entries":[{"archived":true}]}"#))
        XCTAssertFalse(BearyImportProtection.jsonLineAllowsTextFallback(rejected[0]))
        XCTAssertTrue(BearyImportProtection.jsonLineAllowsTextFallback(#"{"date":"2026-01-01","text":"fixture"}"#))
        let protectedLine = #"{"date":"2026-01-01","deviceOnly":true}"#
        let ordinary = #"{"date":"2026-01-01","text":"fixture"}"#
        let zipText = ordinary + "\n \u{FEFF} " + protectedLine + "\n" + ordinary
        XCTAssertEqual(BearyImportProtection.rejectedJSONLineCount(zipText), 1)
        XCTAssertEqual(BearyImportProtection.rejectedJSONLineCount(ordinary), 0)
    }

    func testLegacyDarkMarkersCannotBecomeOrdinaryJSONRows() throws {
        let plain: [String: Any] = ["date": "2026-01-01", "content": "dark", "darkMode": true]
        XCTAssertEqual(BearyImportProtection.json(plain), BearyImportProtection())
        let values: [Any] = [true, false, 0, 1, 2, "true", "unknown", NSNull(), [true], ["flag": false]]
        for key in ["dark", "isDark", "IS_dark"] {
            for value in values {
                var row = plain
                row[key] = value
                let data = try JSONSerialization.data(withJSONObject: row)
                let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                XCTAssertNil(BearyImportProtection.json(decoded), key)
                XCTAssertFalse(BearyImportProtection.allowsCloudAnalysis(items: [plain, decoded]))
            }
        }
        XCTAssertNil(BearyImportProtection.json(["archived": false, "dark": true, "isDark": false]))
        XCTAssertNil(BearyImportProtection.json(["vaulted": true, "isArchived": true, "dark": false]))
        XCTAssertNil(BearyImportProtection.json(["metadata": ["isDark": true]]))
        XCTAssertFalse(BearyImportProtection.wrapperAllowsRows(["entries": [plain], "dark": true]))
        XCTAssertFalse(BearyImportProtection.jsonLineAllowsTextFallback(#"{"content":"fixture","dark":1}"#))
        XCTAssertEqual(BearyImportProtection.json(["archived": false]), BearyImportProtection())
        XCTAssertEqual(BearyImportProtection.json(["vaulted": true])?.archived, true)
    }

    func testUnknownProtectionFamiliesAreNotOrdinaryRows() {
        let ambiguous = ["lock", "isEncrypted", "isPasswordProtected", "isVaultLocked",
                         "isDeviceOnlyMode", "lockMode", "privateMode", "syncPolicy",
                         "faceIdRequired", "\u{662f}\u{5426}\u{4e0a}\u{9501}", "\u{5bc6}\u{7801}\u{4fdd}\u{62a4}", "\u{4ec5}\u{672c}\u{5730}", "\u{9690}\u{79c1}"]
        for marker in ambiguous {
            XCTAssertNil(BearyImportProtection.csv(columns: ["date", marker],
                                                     row: ["2026-01-01", "1"]), marker)
            XCTAssertNil(BearyImportProtection.json([marker: true]), marker)
            XCTAssertNil(BearyImportProtection.json(["metadata": [marker: false]]), marker)
            XCTAssertFalse(BearyImportProtection.wrapperAllowsRows([
                "entries": [["date": "2026-01-01", "text": "fixture"]], marker: false]), marker)
        }
        XCTAssertFalse(BearyImportProtection.jsonLineAllowsTextFallback(#"{"isEncrypted":false,"text":"fixture"}"#))
        XCTAssertEqual(BearyImportProtection.json(["island": "fixture", "notes": "ordinary", "color": "blue"]),
                       BearyImportProtection())
        XCTAssertEqual(BearyImportProtection.json(["isFaceLocked": true, "isArchived": false]),
                       BearyImportProtection(faceLocked: true))
    }

    func testUnknownSecurityPrefixesAndNestedSharingStayClosed() {
        for marker in ["lock_enabled", "isLockedEntry", "requiresFaceID", "security_settings",
                       "authentication_required", "requiresPasscode"] {
            XCTAssertNil(BearyImportProtection.csv(columns: ["unmapped-date", marker], row: ["2026-01-01", "true"]))
            XCTAssertNil(BearyImportProtection.json([marker: true]))
        }
        XCTAssertNil(BearyImportProtection.json(["metadata": ["visibility": "private"]]))
        XCTAssertNil(BearyImportProtection.json(["metadata": ["quote": ["visibility": "private"]]]))
        XCTAssertFalse(BearyImportProtection.wrapperAllowsRows(["entries": [["text": "fixture"]], "quote": ["visibility": "private"]]))
        XCTAssertEqual(BearyImportProtection.json(["quote": ["visibility": "private"], "location": "fixture", "island": "fixture"]), BearyImportProtection())
        XCTAssertEqual(BearyImportProtection.json(["visibility": "private"]), BearyImportProtection())
        XCTAssertFalse(BearyImportProtection.jsonLineAllowsTextFallback("2026-01-01: malformed"))
        XCTAssertFalse(BearyImportProtection.jsonLineAllowsTextFallback("faceLocked: true"))
        XCTAssertEqual(BearyImportProtection.rejectedJSONLineCount("2026-01-01: malformed\n{\"text\":\"fixture\"}\n"), 1)
    }

    func testUnknownFieldMappingDoesNotSendProtectedStructuralSamples() {
        let columns = ["unmapped-date", "unmapped-body", "faceLocked"]
        let ordinary = ["2026-01-01", "1234", "false"]
        let protected = ["2026-01-02", "9876", "true"]
        XCTAssertTrue(BearyImportProtection.allowsCloudAnalysis(columns: columns, rows: [ordinary]))
        XCTAssertFalse(BearyImportProtection.allowsCloudAnalysis(columns: columns, rows: [ordinary, protected]))
        XCTAssertFalse(BearyImportProtection.allowsCloudAnalysis(columns: ["unmapped-date", "security_settings"], rows: [["2026-01-01", "unknown"]]))
        XCTAssertFalse(BearyImportProtection.allowsCloudAnalysis(items: [["unmapped-date": "2026-01-01", "unmapped-body": 9876, "archived": true]]))
        XCTAssertFalse(BearyImportProtection.allowsCloudAnalysis(items: [["unmapped-body": "fixture", "metadata": ["visibility": "private"]]]))
        XCTAssertEqual(BearyImportProtection.csv(columns: columns, row: protected), BearyImportProtection(faceLocked: true))
    }

    func testUnknownOrContradictoryProtectionCannotBecomeOrdinaryEntry() {
        let cases: [[String: Any]] = [
            ["face_locked": true, "faceLocked": false],
            ["device_only": 2],
            ["archived": NSNull()],
            ["archived_at": "2026-01-01"],
            ["archived": false, "archived_at": "2026-01-01"],
            ["lockStatus": "unknown"],
            ["localOnly": true],
            ["visibility": "encrypted"],
            ["metadata": ["privacy": "unknown"]],
            ["attachments": [["passwordProtected": true]]],
        ]
        for item in cases {
            XCTAssertNil(BearyImportProtection.json(item))
        }
        XCTAssertNil(BearyImportProtection.csv(columns: ["face_locked", "faceLocked"],
                                               row: ["true", "false"]))
        XCTAssertNil(BearyImportProtection.csv(columns: ["date", "device_only"],
                                               row: ["2026-01-01"]))
        XCTAssertNil(BearyImportProtection.csv(columns: ["archived"], row: ["maybe"]))
        XCTAssertEqual(BearyImportProtection.json(["quote": ["visibility": "private"]]),
                       BearyImportProtection())
    }
}
