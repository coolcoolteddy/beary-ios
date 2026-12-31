import UIKit
import XCTest

final class BearyReviewTransitTests: XCTestCase {
    func testPDFImageRequiresOriginalTicketAndMatchingLoader() {
        let guest = BearyGuestLANIdentity.accountId
        let admits = BearyProfilePhotoProof.admitsPDFImage
        for loader in [nil, Optional(guest)] {
            XCTAssertTrue(admits(guest, loader, true))
            XCTAssertFalse(admits(guest, loader, false)) // unconfirmed guest or retired ticket
            XCTAssertFalse(admits(42, loader, true))
        }
        XCTAssertFalse(admits(guest, 42, true))
        XCTAssertTrue(admits(42, 42, true))
        XCTAssertFalse(admits(42, 42, false)) // same ID after session change
        XCTAssertFalse(admits(42, 43, true))
        XCTAssertFalse(admits(0, 0, true))
    }

    func testStableRefreshRequiresCompleteOrderedEncodedCorpus() throws {
        var first = Entry()
        first.id = "synthetic-a"
        first.createdAt = 1_767_225_600_000
        first.tzName = "Pacific/Auckland"
        first.images = ["fixture", "fixture"]
        first.liveVideos = ["fixture": "movie"]
        var second = first
        second.id = "synthetic-b"
        second.content = "new"
        let original = [first, second]
        XCTAssertTrue(BearyReviewLocalCorpusComparison.matches(original, original))
        XCTAssertFalse(BearyReviewLocalCorpusComparison.matches(original, [second, first]))
        XCTAssertFalse(BearyReviewLocalCorpusComparison.matches(original, [first]))
        var changed = first
        changed.faceLocked = 1
        XCTAssertFalse(BearyReviewLocalCorpusComparison.matches(original, [changed, second]))
        changed = first
        changed.archived = 1
        XCTAssertFalse(BearyReviewLocalCorpusComparison.matches(original, [changed, second]))
        changed = first
        changed.content = "different"
        XCTAssertFalse(BearyReviewLocalCorpusComparison.matches(original, [changed, second]))
        changed = first
        changed.tzName = "America/Los_Angeles"
        XCTAssertFalse(BearyReviewLocalCorpusComparison.matches(original, [changed, second]))
        changed = first
        changed.images = ["fixture"]
        XCTAssertFalse(BearyReviewLocalCorpusComparison.matches(original, [changed, second]))
        changed = first
        changed.locationLatitude = .nan
        XCTAssertFalse(BearyReviewLocalCorpusComparison.matches([changed], [changed]))
        XCTAssertTrue(BearyReviewLocalCorpusComparison.matches([Entry](), [Entry]()))
    }

    @MainActor
    func testReviewOnlyUnderlayAcrossSwitchesAndRotation() {
        let host = UIView()
        host.backgroundColor = .systemBackground
        let other = UIView()
        host.addSubview(other)
        let layer = BearyReviewGutter()
        for (width, visible) in [(821, true), (834, false), (834, true), (1011, true),
                                  (1012, true), (1366, false), (1366, true), (800, true), (834, true)] {
            let split: CGFloat = width >= 1012 ? 380 : 0
            host.frame = CGRect(x: 0, y: 0, width: CGFloat(width), height: 900)
            let shows = visible && width >= 821
            layer.update(in: host, active: shows, leftWidth: split, paper: .label)
            XCTAssertTrue(host.subviews.last === other)
            XCTAssertEqual(host.backgroundColor, .systemBackground)
            XCTAssertEqual(host.subviews.count, shows ? 2 : 1)
            guard shows, let side = host.subviews.first else { continue }
            XCTAssertEqual(side.frame.minX, split)
            XCTAssertEqual(side.frame.maxX, host.bounds.width)
            XCTAssertFalse(side.isUserInteractionEnabled)
            for style in [UIUserInterfaceStyle.dark, .light] {
                let t = UITraitCollection(userInterfaceStyle: style)
                XCTAssertEqual(side.backgroundColor?.resolvedColor(with: t), UIColor.label.resolvedColor(with: t))
            }
        }
    }
}

extension BearyReviewTransitTests {
    // Like the loader proxy, each task owns one subscriber, never the shared transfer.
    private final class PrintTask: URLSessionDataTask, @unchecked Sendable {
        private let unsubscribe: () -> Void

        init(_ unsubscribe: @escaping () -> Void) {
            self.unsubscribe = unsubscribe
            super.init()
        }

        override func cancel() { unsubscribe() }
    }

    @MainActor
    func testPrintRebindClearAndLateDeliveryKeepSameURLPeer() async {
        var state = BearyReviewPrintState<String>()
        let prints = BearyReviewPrintSubscriptions()
        let peer = BearyReviewPrintSubscriptions()
        let url = "https://example.invalid/print"
        var active: [String: Set<String>] = [:]
        var cancellations: [String] = []
        func subscribe(_ name: String) -> PrintTask {
            active[url, default: []].insert(name)
            return PrintTask {
                cancellations.append(name)
                active[url]?.remove(name)
            }
        }
        func clear() {
            state.reset()
            prints.cancelAll()
        }
        func deliver(_ request: Int, current: Bool, loaded: Bool) -> Bool {
            guard request == state.generation else { return false }
            prints.finish(slot: 0)
            return state.accept(url, request: request, current: current, loaded: loaded)
        }

        let old = state.generation
        prints.track(subscribe("old"), slot: 0)
        peer.track(subscribe("peer"), slot: 0)
        // Queue a delivery before rebinding. The main actor cannot run it until we await.
        let late = Task { @MainActor in deliver(old, current: true, loaded: true) }
        clear()
        let fresh = state.generation
        prints.track(subscribe("new"), slot: 0)
        let accepted = await late.value
        XCTAssertFalse(accepted)
        XCTAssertEqual(active[url], ["peer", "new"])
        clear()
        clear()
        XCTAssertFalse(deliver(fresh, current: true, loaded: true))
        XCTAssertEqual(cancellations, ["old", "new"])
        XCTAssertEqual(active[url], ["peer"])
        var peerState = BearyReviewPrintState<String>()
        let peerRequest = peerState.generation
        peer.finish(slot: 0)
        XCTAssertNotNil(active[url]?.remove("peer"))
        XCTAssertTrue(peerState.accept(url, request: peerRequest, current: true, loaded: true))
        peer.cancelAll()
        XCTAssertEqual(cancellations, ["old", "new"])
        XCTAssertTrue(state.shown.isEmpty)
    }

    @MainActor
    func testPrintOwnerChangeFailureCacheHitAndTeardown() async {
        var state = BearyReviewPrintState<String>()
        var cancellations = 0
        var prints: BearyReviewPrintSubscriptions? = BearyReviewPrintSubscriptions()
        weak var released = prints
        let request = state.generation
        for slot in 0..<3 {
            prints?.track(PrintTask { cancellations += 1 }, slot: slot)
        }
        await Task.yield()
        prints?.finish(slot: 0)
        XCTAssertFalse(state.accept("owner", request: request, current: false, loaded: true))
        prints?.finish(slot: 1)
        XCTAssertFalse(state.accept("failed", request: request, current: true, loaded: false))
        prints?.track(nil, slot: 1)
        XCTAssertTrue(state.accept("cached", request: request, current: true, loaded: true))
        XCTAssertEqual(state.shown, ["cached"])
        XCTAssertEqual(cancellations, 0)
        prints = nil
        XCTAssertNil(released)
        XCTAssertEqual(cancellations, 1)
    }

    func testPrintFailureRetryAndOutOfOrderCallbacks() {
        var state = BearyReviewPrintState<String>()
        let all = ["a:k:0","a:k:1","b:k:0"]
        func wall() -> [String] { all.filter { !state.shown.contains($0) } }
        let first = state.generation
        XCTAssertFalse(state.accept(all[0], request: first, current: true, loaded: false))
        XCTAssertEqual(wall(), all)
        state.reset()
        XCTAssertFalse(state.accept(all[0], request: first, current: true, loaded: true))
        XCTAssertFalse(state.accept(all[0], request: first+1, current: false, loaded: true))
        XCTAssertTrue(state.accept(all[0], request: first+1, current: true, loaded: true))
        XCTAssertEqual(wall(), Array(all.dropFirst()))
        XCTAssertFalse(state.accept(all[0], request: first+1, current: true, loaded: true))
    }
    func testReviewDayBoundaryIndependentOfDeviceAndBeijing() throws {
        let start = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-03-08T04:59:59Z"))
        var c = Calendar(identifier: .gregorian)
        for name in ["Asia/Shanghai","Europe/London","America/New_York"] {
            c.timeZone = try XCTUnwrap(TimeZone(identifier: name))
            XCTAssertEqual(BearyReviewMidnight.changed(from: start, to: start.addingTimeInterval(1),
                                                        calendar: c), name == "America/New_York")
        }
        let next = try XCTUnwrap(BearyReviewMidnight.next(after: start, in: c))
        XCTAssertEqual(next.timeIntervalSince(start), 1)
        let afterDST = try XCTUnwrap(BearyReviewMidnight.next(after: next, in: c))
        XCTAssertEqual(afterDST.timeIntervalSince(next), 23 * 3600)
    }
}

extension BearyReviewTransitTests {
    func testForegroundRehydratesFromCurrentRowsOnly() {
        var cursor = BearyReviewLeafCursor<Int>()
        cursor.move(to: 20, day: "2026-01-01")
        cursor.entryID = "second"
        cursor.year = 2023
        for _ in 0..<2 {
            XCTAssertFalse(cursor.move(to: 20, day: "2026-01-01"))
            let fresh = cursor.resolve(in: [("first",1),("second",2)]) { $0.0 }
            XCTAssertEqual(fresh?.1, 2)
            XCTAssertEqual([2025,2023].first(where: { $0 == cursor.year }), 2023)
        }
        XCTAssertNil(cursor.resolve(in: ["first"]) { $0 })
        XCTAssertTrue(cursor.move(to: 21, day: "2026-01-01"))
        XCTAssertNil(cursor.entryID)
        XCTAssertNil(cursor.year)
        cursor.entryID = "x"
        XCTAssertTrue(cursor.move(to: 21, day: "2026-01-02"))
        XCTAssertNil(cursor.entryID)
    }
}

extension BearyReviewTransitTests {
    @MainActor
    func testRevokeAfterRenderingBeforeHandoffAndUnpublish() {
        var valid = true
        var handed: [Int] = []
        let root = UIView()
        let label = UILabel()
        label.text = "42"
        root.addSubview(label)
        let image = UIImageView(image: UIImage())
        root.addSubview(image)
        var cancelled = 0
        BearyReviewHandoff.deliver(1, allowed: { valid }) { handed.append($0) }
        valid = false
        BearyReviewHandoff.neutralize(root) { view in if view === image { cancelled += 1 } }
        BearyReviewHandoff.deliver(2, allowed: { valid }) { handed.append($0) }
        XCTAssertEqual(handed, [1])
        XCTAssertTrue(root.accessibilityElementsHidden)
        XCTAssertNil(label.text)
        XCTAssertNil(image.image)
        XCTAssertEqual(cancelled, 1)
    }
}

extension BearyReviewTransitTests {
    func testAnnualStoryAndPhotosUseOnlyStrictVisibleRows() throws {
        var one = Entry()
        one.id = "annual-a"
        one.createdAt = 100
        one.content = "synthetic"
        one.title = "2026"
        one.images = ["synthetic-key"]
        one.locationName = "synthetic place"
        one.tzName = "Pacific/Auckland"
        var locked = one
        locked.id = "annual-b"
        locked.createdAt = 200
        locked.faceLocked = 1
        var gone = one
        gone.id = "annual-c"
        var hidden = one
        hidden.id = "annual-d"
        hidden.archived = 1
        let rows = try XCTUnwrap(BearyProfilePhotoProof.annualProjection(
            primary: [one, locked, gone, hidden], excluded: ["annual-c"]))
        XCTAssertEqual(rows.compactMap(\.id), ["annual-b", "annual-a"])
        let first = try XCTUnwrap(rows.first)
        XCTAssertTrue(first.isCountable && first.isFaceLocked && !first.isContentExposable)
        XCTAssertEqual(first.tzName, locked.tzName)
        XCTAssertEqual(first.createdAt, locked.createdAt)
        XCTAssertNil(first.content)
        XCTAssertNil(first.title)
        XCTAssertNil(first.images)
        XCTAssertNil(first.locationName)
        XCTAssertEqual(rows.last?.images, one.images)
        XCTAssertEqual(rows.last?.content, one.content)
        XCTAssertNil(BearyProfilePhotoProof.annualProjection(primary: [one, one], excluded: []))
    }
}

extension BearyReviewTransitTests {
    func testOldDateActionCannotMoveWithTheCellOrSession() {
        var row = Entry()
        row.id = "entry-a"
        row.createdAt = 1_800_000_000_000
        row.tzName = "Asia/Tokyo"
        let id = BearyProfilePhotoID(entryId: "entry-a", imageKey: "same", occurrence: 1)
        let action = BearyReviewDateIntent(generation: 8, id: id, day: BearyReviewDateIntent.civil(row))
        XCTAssertTrue(action.accepts(sameSource: true, current: 8, occurrence: id, row: row))
        XCTAssertFalse(action.accepts(sameSource: false, current: 8, occurrence: id, row: row))
        XCTAssertFalse(action.accepts(sameSource: true, current: 9, occurrence: id, row: row))
        let other = BearyProfilePhotoID(entryId: "entry-a", imageKey: "same", occurrence: 0)
        XCTAssertFalse(action.accepts(sameSource: true, current: 8, occurrence: other, row: row))
        let original = Date(timeIntervalSince1970: 1_800_000_000)
        guard let tomorrow = row.diaryCalendar.date(byAdding: .day, value: 1, to: original) else { return XCTFail() }
        row.createdAt = Int(tomorrow.timeIntervalSince1970 * 1000)
        XCTAssertFalse(action.accepts(sameSource: true, current: 8, occurrence: id, row: row))
    }
}

extension BearyReviewTransitTests {
    @MainActor
    func testPrintOverlayNeverCropsPortraitAndPaginationDoesNotAnnounceAWrap() {
        let sheet = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 756))
        let print = UIImageView(frame: sheet.bounds)
        sheet.addSubview(print)
        for y in [0, 630] {
            let layer = UIView(frame: CGRect(x: 0, y: CGFloat(y), width: 320, height: 126))
            sheet.addSubview(layer)
            BearyReviewViewerPolicy.clearOverlay(layer)
            XCTAssertFalse(layer.isOpaque || layer.isUserInteractionEnabled)
            XCTAssertEqual(layer.backgroundColor?.cgColor.alpha, 0)
        }
        XCTAssertEqual(print.bounds, sheet.bounds)
        typealias Policy = BearyReviewViewerPolicy
        XCTAssertEqual(Policy.turn(index: 1, count: 2, forward: true, more: true), .more)
        XCTAssertEqual(Policy.turn(index: 0, count: 1, forward: true, more: true), .more)
        XCTAssertEqual(Policy.turn(index: 0, count: 1, forward: false, more: true), .none)
        XCTAssertEqual(Policy.turn(index: 1, count: 2, forward: true, more: false), .page(0))
        XCTAssertFalse(Policy.bright(paper: true, fallback: true))
        XCTAssertTrue(Policy.bright(paper: false, fallback: true))
    }
}

extension BearyReviewTransitTests {
    func testPendingCurrentHeatmapRestoresOuterOnlyForDesiredGeneration() {
        var admission = BearyReviewHeatAdmission()
        admission.begin(generation: 12, visible: true)
        XCTAssertFalse(admission.mayShow(generation: 11, current: false, nonempty: true))
        XCTAssertTrue(admission.mayShow(generation: 12, current: true, nonempty: true))
        XCTAssertFalse(admission.mayShow(generation: 12, current: true, nonempty: false))
        admission.begin(generation: 13, visible: false)
        XCTAssertFalse(admission.mayShow(generation: 12, current: true, nonempty: true))
        XCTAssertFalse(admission.mayShow(generation: 13, current: true, nonempty: true))
        admission.retire()
        XCTAssertFalse(admission.mayShow(generation: 13, current: true, nonempty: true))
        let screen = CGRect(x: 0, y: 0, width: 390, height: 820)
        let small = CGRect(x: 25, y: 40, width: 340, height: 160)
        for current in [false, true] {
            for motion in [false, true] {
                let transform = BearyReviewHeatAdmission.reverse(from: screen, to: small, viewport: screen,
                                                                  current: current, motion: motion)
                XCTAssertEqual(transform != nil, current && motion)
            }
        }
    }
}

extension BearyReviewTransitTests {
    @MainActor
    func testScanAndProfileRetireIndependentlyWithSharedBitmap() {
        let read = BearyReviewScanRevision(generation: 3, revision: 4)
        XCTAssertTrue(read.accepts(3, 4))
        XCTAssertFalse(read.accepts(4, 4))
        XCTAssertFalse(read.accepts(3, 5))
        var first = Entry()
        first.id = "shared-a"
        first.images = ["same", "same"]
        var second = first
        second.id = "shared-b"
        let rows = BearyProfilePhotoItem.items(in: [first, second])
        let pages = BearyReviewPeoplePages(revision: 9, items: rows,
            permitted: [BearyFacePhotoRef(entryId: "shared-b", imageKey: "same")]).pages
        XCTAssertEqual(pages.ids.map(\.entryId), ["shared-b", "shared-b"])
        XCTAssertEqual(pages.ids.map(\.occurrence), [0, 1])
        guard pages.ids.count == 2, !rows.isEmpty else { return XCTFail() }
        XCTAssertEqual(pages.index(of: pages.ids[1]), 1)
        XCTAssertNil(BearyProfilePhotoPages(rows + rows).index(of: rows[0].id))
        var ordinals = BearyReviewPeoplePages.Ordinals()
        let both = BearyProfilePhotoPages(rows)
        for (i, item) in rows.enumerated() {
            let ref = BearyFacePhotoRef(entryId: item.id.entryId, imageKey: item.imageKey)
            XCTAssertEqual(both.index(of: ordinals.next(ref)), i)
        }
        let registration = BearyReviewMediaRetirement()
        let image = UIImageView(image: UIImage())
        var callbacks = 0
        registration.register {
            callbacks += 1
            BearyReviewHandoff.neutralize(image) { _ in }
        }
        registration.withdraw()
        registration.withdraw()
        XCTAssertEqual(callbacks, 1)
        XCTAssertNil(image.image)
        XCTAssertTrue(image.accessibilityElementsHidden)
    }
}

extension BearyReviewTransitTests {
    @MainActor
    func testMapVetoCostAndRetirementBetweenAdmissionAndDelivery() {
        var scans = 0
        var veto = BearyReviewMapVeto()
        for generation in [1, 2] {
            for counter in 0..<2_000 {
                if veto.value(for: generation) == nil {
                    scans += 1
                    veto = BearyReviewMapVeto(revision: generation, denied: ["blocked"])
                }
                XCTAssertTrue(veto.value(for: generation)?.contains("blocked") == true)
                XCTAssertFalse(veto.value(for: generation)?.contains(String(counter)) == true)
            }
        }
        XCTAssertEqual(scans, 2)
        var delivered = 0
        let image = UIImage()
        let admit = { (epoch: Int) in
            BearyReviewHandoff.deliver(image, allowed: { veto.value(for: epoch) != nil }) { _ in delivered += 1 }
        }
        admit(1)
        admit(2)
        veto = BearyReviewMapVeto()
        admit(2)
        XCTAssertEqual(delivered, 1)
    }
}

extension BearyReviewTransitTests {
    @MainActor
    func testReportItemChecksEveryDestinationAndCannotRehydrate() {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 6, height: 8)).image { canvas in
            UIColor.orange.setFill()
            canvas.fill(CGRect(x: 0, y: 0, width: 6, height: 8))
        }
        let target = UIActivity.ActivityType(rawValue: "test.report.destination")
        let wrong = UIActivityViewController(activityItems: ["synthetic"], applicationActivities: nil)
        for isImage in [true, false] {
            for change in ["owner", "session", "auth", "clear", "lock", "publication", "trash",
                           "tombstone", "report", "withdraw", "complete"] {
                // A synthetic authority is injected at the same boundary used by the real report.
                let original = [change: 1]
                var observed = original
                var checks = 0
                let item = BearyReviewReportItem(isImage ? .image(image) : .text("synthetic")) { _ in
                    checks += 1
                    return observed == original
                }
                let sheet = UIActivityViewController(activityItems: [item], applicationActivities: nil)
                item.bind(sheet)
                let placeholder = item.activityViewControllerPlaceholderItem(sheet)
                if isImage {
                    XCTAssertEqual((placeholder as? UIImage)?.size, .zero)
                    XCTAssertFalse((placeholder as? UIImage) === image)
                } else {
                    XCTAssertEqual(placeholder as? String, "")
                }
                XCTAssertNil(item.activityViewControllerLinkMetadata(sheet))
                XCTAssertNil(item.activityViewController(sheet, itemForActivityType: nil))
                XCTAssertNil(item.activityViewController(wrong, itemForActivityType: target))
                XCTAssertEqual(checks, 0)
                for _ in 0..<2 {
                    let value = item.activityViewController(sheet, itemForActivityType: target)
                    if isImage { XCTAssertTrue((value as? UIImage) === image) }
                    else { XCTAssertEqual(value as? String, "synthetic") }
                }
                XCTAssertEqual(checks, 2)
                switch change {
                case "withdraw": item.retire()
                case "complete": item.finish()
                default: observed[change] = 2
                }
                XCTAssertNil(item.activityViewController(sheet, itemForActivityType: target), change)
                let count = checks
                observed = original
                item.bind(sheet)
                XCTAssertNil(item.activityViewController(sheet, itemForActivityType: target), change)
                XCTAssertEqual(checks, count)
                XCTAssertNil(item.activityViewControllerLinkMetadata(sheet))
            }
        }
    }

    @MainActor
    func testOffMainReportRequestDoesNotReadAuthorityOrBlockMain() async {
        var checks = 0
        let item = BearyReviewReportItem(.text("synthetic")) { _ in checks += 1; return true }
        // This test invokes the real item-source callback directly. Keep UIKit
        // from independently querying the tested item while main awaits the
        // background callback; integration with [item] is tested separately.
        let sheet = UIActivityViewController(activityItems: ["synthetic placeholder"], applicationActivities: nil)
        item.bind(sheet)
        let target = UIActivity.ActivityType(rawValue: "test.report.background")
        let denied: Bool = await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                let value = item.activityViewController(sheet, itemForActivityType: target)
                continuation.resume(returning: !Thread.isMainThread && value == nil)
            }
        }
        XCTAssertTrue(denied)
        XCTAssertEqual(checks, 0)
        XCTAssertEqual(item.activityViewController(sheet, itemForActivityType: target) as? String, "synthetic")
        XCTAssertEqual(checks, 1)
        item.finish()
    }
}

extension BearyReviewTransitTests {
    func testParentHidesPendingHeatmapBeforeTheLastDeletionReachesDisk() {
        let old = 14
        var admission = BearyReviewHeatAdmission()
        admission.begin(generation: old, visible: true)
        // The row ticket has not rotated. A prepared result would still be accepted.
        XCTAssertTrue(admission.mayShow(generation: old, current: true, nonempty: true))
        var generation = old
        generation += 1
        admission.retire()
        XCTAssertNil(admission.requested)
        XCTAssertFalse(BearyHeatmapGridModel.accepts(resultGeneration: old, currentGeneration: generation))
        XCTAssertFalse(admission.mayShow(generation: old, current: true, nonempty: true))
        // A failed deletion can restore the row on that same ticket.
        generation += 1
        admission.begin(generation: generation, visible: true)
        XCTAssertTrue(BearyHeatmapGridModel.accepts(resultGeneration: generation, currentGeneration: generation))
        XCTAssertTrue(admission.mayShow(generation: generation, current: true, nonempty: true))
        XCTAssertFalse(admission.mayShow(generation: old, current: true, nonempty: true))
        XCTAssertFalse(admission.mayShow(generation: generation, current: true, nonempty: false))
        admission.retire()
        XCTAssertFalse(admission.mayShow(generation: generation, current: true, nonempty: true))
    }
}
