// Compiled by test-review-stats-snapshot.py in the same file as production code.
// No app container, account, network, permissions or real diary storage.
typealias Cache = BearyProfileStatsCache
typealias Owner = BearyBookmarkProjection.Owner
struct Quote: Codable {}
enum BearyPaths {
    static let appSupport = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
}
extension FileManager {
    static func ensureDirectory(at url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        Probe.afterEncode?()
    }
    static func excludeFromBackup(_ url: URL) {}
}
extension Data {
    func writeAtomically(to url: URL) throws { try write(to: url, options: .atomic) }
}
enum Probe {
    static let initial = Owner(accountId: 77, sessionGeneration: 4, authEpoch: 2)
    static var owner = initial
    static var rows = 1, clear = 1, builds = 0
    static var locked = Set<String>()
    static var duringBuild: (@MainActor () -> Void)?
    static var afterEncode: (() -> Void)?

    static func enter() {
        XCTAssertFalse(Thread.isMainThread)
        builds += 1
        // Test instrumentation only. The main actor must service a heartbeat
        // while build is in flight. No latency threshold is used as a benchmark.
        let ping = DispatchSemaphore(value: 0)
        let start = DispatchTime.now().uptimeNanoseconds
        DispatchQueue.main.async {
            XCTAssertTrue(Thread.isMainThread)
            print("main heartbeat during build (ns)", DispatchTime.now().uptimeNanoseconds - start)
            duringBuild?()
            duringBuild = nil
            ping.signal()
        }
        XCTAssertEqual(ping.wait(timeout: .now() + 10), .success)
    }
}
enum BearyBookmarkStore { static func currentOwner() -> Owner { Probe.owner } }
enum SessionManager { static let shared = SessionManagerStub() }
struct SessionManagerStub { let isConfirmedLocalGuest = false }
enum BearyLocalClearDurableState {
    static func withLocalMutation<T>(_ ticket: Int, _ work: () -> T) -> T? {
        ticket == Probe.clear ? work() : nil
    }
}
final class BearyProfilePhotoSource {
    let owner = Probe.owner, clear = Probe.clear, rows = Probe.rows
    var proof: Bool? = true
    var ticketOnly: BearyProfilePhotoSource { self }
    var isCurrent: Bool { owner == Probe.owner && clear == Probe.clear && rows == Probe.rows }
}
enum BearyDiaryLock {
    static func overlayLocalPrivacyState(_ rows: [Entry], accountId: Int) -> [Entry] {
        rows.map { original in
            var row = original
            if Probe.locked.contains(row.id ?? "") { row.faceLocked = 1 }
            return row
        }
    }
}
@MainActor final class Profile {
    var modulesGeneration = 1
    weak var statsSnapshotWrite: Cache.Write?
    var reviewPhotoRevision = 1
    var photoSource: BearyProfilePhotoSource? = BearyProfilePhotoSource()
    var serverPhotoSource: BearyProfilePhotoSource?
    var isOwnProfile = true, isGuestProfile = false
    var modulesCorpusComplete = true, modulesCorpusPartial = false, modulesLoadFailed = false
    var modulesLocalCorpus = [Entry](), modulesServerCorpus = [Entry](), modulesCorpus = [Entry]()
    var reviewBookmarkCorpusOwner: Owner? = Probe.owner
    var yearReviewLocalOwner: Owner? = Probe.owner
    var yearReviewServerOwner: Owner?
    var viewerUserIdValue: Int? = 77, modulesProfileId: Int? = 77
    static var beijingCalendar: Calendar { BearyBeijingDay.calendar(tzName: nil) }
    func profileCacheBucket() -> String? { String(Probe.owner.accountId) }
    func save() {
        mergeModulesCorpus()
        saveStatsSnapshotIfNeeded(entries: modulesCorpus)
    }
}
extension BearyProfileStatsCache.Write {
    // FIFO barrier through build, main acceptance and the actual cache IO queue.
    static func read(session: Int = 4) async -> Cache.Snapshot? {
        await withCheckedContinuation { done in
            queue.async {
                DispatchQueue.main.async {
                    Cache.load(bucket: "77", accountId: 77, sessionGeneration: session) { snap in
                        XCTAssertTrue(Thread.isMainThread)
                        done.resume(returning: snap)
                    }
                }
            }
        }
    }

    func compute(_ rows: [Entry]) async -> Result {
        await withCheckedContinuation { done in
            Self.queue.async { done.resume(returning: self.build(entries: rows)) }
        }
    }
}

final class ReviewStatsSnapshotTests: XCTestCase {
    override func setUp() {
        Probe.owner = Probe.initial
        Probe.rows = 1
        Probe.clear = 1
        Probe.builds = 0
        Probe.locked = []
        Probe.duringBuild = nil
        Probe.afterEncode = nil
        Cache.purge(bucket: "77")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: BearyPaths.appSupport)
    }

    private func row(_ id: String, _ time: String, _ zone: String = "UTC") -> Entry {
        var e = Entry()
        e.id = id
        e.content = "熊[mood:happy]🐻"
        e.weather = "sun"
        e.createdAt = Int(ISO8601DateFormatter().date(from: time)!.timeIntervalSince1970 * 1000)
        e.tzName = zone
        return e
    }

    func testReviewMonthRolloverWhileBeijingAndViewerStayOnSameDay() throws {
        let parse = ISO8601DateFormatter()
        let before = try XCTUnwrap(parse.date(from: "2026-12-31T09:59:59Z"))
        let after = try XCTUnwrap(parse.date(from: "2026-12-31T10:00:00Z"))
        let rows = [row("older", "2026-12-31T08:00:00Z", "UTC"),
                    row("latest", "2026-12-31T09:00:00Z", "Pacific/Kiritimati")]
        let review = BearyProfilePersonalLogic.reviewCalendar(entries: rows)
        let viewer = BearyBeijingDay.calendar(tzName: "America/Los_Angeles")
        XCTAssertTrue(viewer.isDate(before, inSameDayAs: after))
        XCTAssertTrue(BearyBeijingDay.calendar.isDate(before, inSameDayAs: after))
        let clock = Cache.ReviewClock(date: before, calendar: review)
        XCTAssertTrue(clock.isCurrent(at: before))
        XCTAssertFalse(clock.isCurrent(at: after))
        XCTAssertEqual(clock.nextMidnight(after: before), after)
        XCTAssertEqual(BearyProfilePersonalLogic.writingStats(entries: rows, now: before,
                                                                calendar: review).thisMonthCount, 2)
        XCTAssertEqual(BearyProfilePersonalLogic.writingStats(entries: rows, now: after,
                                                                calendar: review).thisMonthCount, 0)
    }

    @MainActor func testLargeMergeColdWarmAndEqualRefresh() async throws {
        XCTAssertTrue(Thread.isMainThread)
        let p = Profile()
        let cold = await Cache.Write.read()
        XCTAssertNil(cold)
        let seed = row("0", "2020-01-01T00:00:00Z")
        p.modulesLocalCorpus = (0..<10_000).map { i in
            var entry = seed
            entry.id = String(i)
            entry.createdAt = seed.createdAt! + i * 3_600_000
            return entry
        }
        var duplicate = seed
        duplicate.content = "server should lose a tie"
        p.modulesServerCorpus = [duplicate]
        p.reviewBookmarkCorpusOwner = nil
        p.serverPhotoSource = p.photoSource?.ticketOnly
        p.yearReviewServerOwner = Probe.owner
        p.mergeModulesCorpus()
        let start = DispatchTime.now().uptimeNanoseconds
        p.saveStatsSnapshotIfNeeded(entries: p.modulesCorpus)
        print("10k snapshot scheduling only (ns)", DispatchTime.now().uptimeNanoseconds - start)
        let warm = await Cache.Write.read()
        let snap = try XCTUnwrap(warm)
        let saved = Date(timeIntervalSince1970: snap.savedAt)
        XCTAssertEqual(snap.deviceDate, Profile.deviceDateString(from: saved))
        XCTAssertEqual(snap.beijingDate, Profile.beijingDateString(from: saved))
        XCTAssertEqual(snap.total, 10_000)
        XCTAssertEqual(snap.totalChars, 20_000)
        XCTAssertEqual(snap.yearCounts, ["2020": 8784, "2021": 1216])
        XCTAssertEqual(snap.longestStreakDays, 417)
        XCTAssertEqual(snap.dayCounts.values.reduce(0, +), 10_000)
        XCTAssertEqual(snap.earliestMs, seed.createdAt)
        XCTAssertEqual(snap.accountId, 77)
        XCTAssertEqual(snap.sessionGeneration, 4)
        XCTAssertEqual(snap.topMoodKey, "happy")
        XCTAssertEqual(snap.topWeatherKey, "sun")
        XCTAssertEqual(Probe.builds, 1)
        let wrong = await Cache.Write.read(session: 5)
        XCTAssertNil(wrong)
        p.modulesServerCorpus = []
        p.reviewBookmarkCorpusOwner = Probe.owner
        p.modulesGeneration += 1
        p.save()
        let repeatRead = await Cache.Write.read()
        XCTAssertEqual(repeatRead?.dayCounts, snap.dayCounts)
        XCTAssertEqual(Probe.builds, 2)
    }

    @MainActor func testLockHistoryCutoffLeapDayAndPerRowYear() async throws {
        let now = BearyBeijingDay.deviceCalendar.date(from: DateComponents(year: 2026, month: 2, day: 28, hour: 12))!
        let a = row("a", "2024-02-29T01:00:00Z")
        var b = row("b", "2024-02-29T02:00:00Z")
        b.faceLocked = 1
        b.content = "private[mood:cry]"
        b.weather = "rain"
        var c = b, d = b, empty = b, missing = a
        c.archived = 1
        d.placeholder = true
        empty.id = ""
        missing.id = "noDate"
        missing.createdAt = nil
        let past = row("old", "2023-02-28T12:00:00Z")
        let boundary = row("west", "2026-01-01T00:30:00Z", "America/Los_Angeles")
        let future = row("future", "2027-01-01T00:00:00Z", "Pacific/Kiritimati")
        let write = Cache.Write(source: BearyProfilePhotoSource(), now: now, beijingDate: "B", deviceDate: "D")
        let result = await write.compute([a, b, c, d, empty, missing, past, boundary, future, row("sample-1", "2024-02-29T01:00:00Z")])
        let s = result.snapshot
        XCTAssertEqual(s.total, 5)
        XCTAssertEqual(s.totalChars, 8)
        XCTAssertEqual(s.yearCounts, ["2023": 1, "2024": 2, "2025": 1])
        XCTAssertEqual(s.thisDayYear, 2024)
        XCTAssertEqual(s.thisDayEntries.compactMap(\.id), ["a"])
        XCTAssertEqual(s.thisDayHistoryEntries?.compactMap(\.id), ["a", "old"])
        XCTAssertEqual(s.reviewTimeZoneId, "Pacific/Kiritimati")
        XCTAssertEqual(s.dayCounts["2024-02-29"], 2)
        XCTAssertEqual(s.dayCounts["2027-01-01"], 1)
        XCTAssertEqual(s.earliestMs, past.createdAt)
        XCTAssertEqual(s.topWeatherKey, "sun")
        XCTAssertEqual(s.topMoodKey, "happy")
        XCTAssertNil(s.bestSlotStartHour)
        XCTAssertEqual(s.thisMonthCount, 0)
        XCTAssertEqual(s.currentStreakDays, 0)
        XCTAssertEqual(s.rhythmDaysPerWeek, 0)
        let emptyResult = await write.compute([])
        XCTAssertEqual(emptyResult.snapshot.total, 0)
        XCTAssertNil(emptyResult.snapshot.earliestMs)
        XCTAssertEqual(emptyResult.snapshot.reviewTimeZoneId, BearyBeijingDay.deviceCalendar.timeZone.identifier)
    }

    @MainActor func testWithdrawDuringBuildAndBeforeAtomicWrite() async {
        let p = Profile()
        p.modulesLocalCorpus = [row("same", "2020-01-01T00:00:00Z")]
        let changes: [@MainActor () -> Void] = [
            { Probe.owner = Owner(accountId: 78, sessionGeneration: 4, authEpoch: 2) },
            { Probe.owner = Owner(accountId: 77, sessionGeneration: 5, authEpoch: 2) },
            { Probe.owner = Owner(accountId: 77, sessionGeneration: 4, authEpoch: 3) },
            { Probe.rows += 1 }, { Probe.clear += 1 }, { Cache.purge(bucket: "77") },
            { p.reviewPhotoRevision += 1 }, { p.modulesGeneration += 1 },
            { p.photoSource = BearyProfilePhotoSource() }, { p.modulesCorpusPartial = true }
        ]
        for (i, change) in changes.enumerated() {
            Probe.owner = Probe.initial
            p.photoSource = BearyProfilePhotoSource()
            Probe.duringBuild = change
            p.save()
            let loaded = await Cache.Write.read()
            XCTAssertNil(loaded, "change \(i)")
            XCTAssertEqual(Probe.builds, i + 1)
        }
        p.modulesCorpusPartial = false
        Probe.afterEncode = { Probe.rows += 1 }
        p.save()
        let late = await Cache.Write.read()
        XCTAssertNil(late)
        XCTAssertEqual(Probe.builds, changes.count + 1)
        XCTAssertEqual(Probe.rows, 3) // row change during build and another during encoding
        p.save() // The retired source must not be re-wrapped in a new ticket.
        let retired = await Cache.Write.read()
        XCTAssertNil(retired)
        XCTAssertEqual(Probe.builds, changes.count + 1)
    }

    @MainActor func testNewerWinsAndPrivacyOverlayOnWarmLoad() async throws {
        let p = Profile()
        let parts = BearyBeijingDay.deviceCalendar.dateComponents([.month, .day], from: Date())
        let stamp = String(format: "2020-%02d-%02dT12:00:00Z", parts.month!, parts.day!)
        p.modulesLocalCorpus = [row("same", stamp)]
        Probe.duringBuild = {
            p.photoSource = BearyProfilePhotoSource()
            p.modulesLocalCorpus[0].content = "new"
            p.save()
        }
        p.save()
        // The replacement may have been submitted behind the first barrier.
        _ = await Cache.Write.read()
        let latest = await Cache.Write.read()
        XCTAssertEqual(latest?.thisDayEntries.first?.content, "new")
        XCTAssertEqual(latest?.totalChars, 3)
        XCTAssertEqual(Probe.builds, 2)
        p.modulesLocalCorpus[0].content = "late stale replacement"
        Probe.afterEncode = { Probe.clear += 1 }
        p.save()
        let unchanged = await Cache.Write.read()
        XCTAssertEqual(unchanged?.savedAt, latest?.savedAt)
        XCTAssertEqual(unchanged?.thisDayEntries.first?.content, "new")
        XCTAssertEqual(Probe.clear, 2)
        Probe.locked = ["same"]
        let protected = await Cache.Write.read()
        XCTAssertEqual(protected?.thisDayEntries.count, 0)
        XCTAssertEqual(protected?.thisDayHistoryEntries?.count, 0)
        XCTAssertEqual(protected?.total, 1)
    }

    @MainActor func testAdmissionAndClockBoundaries() async throws {
        let p = Profile()
        p.isGuestProfile = true
        p.save()
        p.isGuestProfile = false
        p.modulesLoadFailed = true
        p.save()
        p.modulesLoadFailed = false
        p.reviewBookmarkCorpusOwner = nil
        p.serverPhotoSource = p.photoSource
        p.save() // Even an empty final page needs an owner.
        let denied = await Cache.Write.read()
        XCTAssertNil(denied)
        XCTAssertEqual(Probe.builds, 0)
        p.yearReviewServerOwner = Probe.owner
        p.save()
        let loaded = await Cache.Write.read()
        let s = try XCTUnwrap(loaded)
        XCTAssertEqual(s.total, 0)
        let utc = BearyBeijingDay.calendar(tzName: "UTC")
        let east = BearyBeijingDay.calendar(tzName: "Pacific/Kiritimati")
        for hour in [9, 15, 23] { // Review, Beijing, device new year independently.
            let now = utc.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: hour, minute: 59))!
            let window = Cache.Write.Result(snapshot: s, now: now, device: utc, display: utc,
                                            review: east, nextEntry: nil)
            XCTAssertTrue(window.valid(at: now.addingTimeInterval(1), current: utc))
            XCTAssertFalse(window.valid(at: now.addingTimeInterval(60), current: utc))
            XCTAssertFalse(window.valid(at: now, current: east))
            XCTAssertFalse(window.valid(at: now.addingTimeInterval(-1), current: utc))
            let cutoff = Cache.Write.Result(snapshot: s, now: now, device: utc, display: utc,
                                            review: east, nextEntry: now.addingTimeInterval(1))
            XCTAssertFalse(cutoff.valid(at: now.addingTimeInterval(1), current: utc))
        }
    }
}
