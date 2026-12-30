import XCTest
import UIKit

// Deliberately fixed Chinese-language fixture scalars, independent of the host locale.
// These are test input/expectation data, not localized interface copy.
final class BearyTimelineDateRowTests: XCTestCase {
    func testChromeReleaseUsesLiveDistanceAndReversesWithoutJump() {
        for distance: CGFloat in [0, 1, 29, 30, 36, 59, 59.99, 60, 90] {
            for progress: CGFloat in [0, 0.49, 0.5, 0.6, 1] {
                let target = BearyChromeScrollTracker.settle(progress: progress, distance: distance)
                XCTAssertEqual(target, distance >= 60 && progress >= 0.5 ? 1 : 0)
            }
        }
        var tracker = BearyChromeScrollTracker()
        tracker.rebase(offsetY: -8)
        XCTAssertEqual(BearyChromeScrollTracker.settle(progress: 0.6, distance: 36), 0)
        // Grab the return animation at 40% hidden, before it reaches zero.
        let reverse = tracker.update(offsetY: -9, topInset: 44, userScrolling: true, currentProgress: 0.4)
        XCTAssertEqual(reverse ?? -1, 0.4 - 1.0 / 60, accuracy: 0.00001)
        XCTAssertEqual(BearyChromeScrollTracker.cap(distance: 36), 0.6, accuracy: 0.00001)
    }

    @MainActor
    func testNonanimatedSyncAnchorRestoresVisibleChromeWithoutEndCallback() {
        let scroll = UIScrollView(frame: CGRect(x: 0, y: 0, width: 390, height: 800))
        scroll.contentInsetAdjustmentBehavior = .never
        let rowTop: CGFloat = 92
        let viewportOffset: CGFloat = 100
        let target = rowTop - viewportOffset
        let distance: CGFloat = 36
        scroll.contentInset.top = distance - target
        scroll.contentSize = CGSize(width: 390, height: 2000)
        scroll.setContentOffset(CGPoint(x: 0, y: 160), animated: false)
        var tracker = BearyChromeScrollTracker()
        tracker.rebase(offsetY: scroll.contentOffset.y)
        scroll.setContentOffset(CGPoint(x: 0, y: target), animated: false)
        let inset = scroll.adjustedContentInset.top
        XCTAssertEqual(scroll.contentOffset.y + inset, 36)
        let restored = tracker.update(offsetY: scroll.contentOffset.y, topInset: inset,
                                      userScrolling: scroll.isDragging || scroll.isDecelerating, currentProgress: 1)
        XCTAssertEqual(restored, 0)
        XCTAssertNil(tracker.update(offsetY: -8, topInset: inset, userScrolling: false, currentProgress: 0))
        XCTAssertEqual(tracker.update(offsetY: -8, topInset: inset, userScrolling: true, currentProgress: 1), 0.6)
        XCTAssertNil(tracker.update(offsetY: 16, topInset: inset, userScrolling: false, currentProgress: 1))
    }

    // Native constraint probe for required-width fitting on an installed
    // header: geometry is measured without zeroing the live table header.
    @MainActor
    func testRepeatedHeaderFittingKeepsInstalledFrameAndTableHeaderIdentity() {
        let table = UITableView(frame: CGRect(x: 0, y: 0, width: 390, height: 800))
        let header = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 120))
        let content = UIView()
        content.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: header.topAnchor),
            content.bottomAnchor.constraint(equalTo: header.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            content.heightAnchor.constraint(equalToConstant: 120)
        ])
        table.tableHeaderView = header
        let initial = header.frame
        let offset = table.contentOffset
        for _ in 0..<12 {
            let fitting = header.systemLayoutSizeFitting(
                CGSize(width: table.bounds.width, height: UIView.layoutFittingCompressedSize.height),
                withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
            XCTAssertEqual(fitting.height, 120, accuracy: 0.5)
            XCTAssertEqual(header.frame, initial)
            XCTAssertTrue(table.tableHeaderView === header)
            XCTAssertEqual(table.contentOffset, offset)
        }
    }

    @MainActor
    func testExactFitAndHalfPointOverflow() {
        // 288 - (28 + 8 + 13 + 4 + 13 + 6) = 216.
        func frames(_ weatherWidth: CGFloat) -> BearyTimelineDateRow.Layout {
            .init(width: 288, stampSize: CGSize(width: 160, height: 20),
                  weatherSize: CGSize(width: weatherWidth, height: 18), locked: true, marked: true)
        }
        let exact = frames(48)
        let wrapped = frames(48.5)
        XCTAssertEqual(exact.height, 28)
        XCTAssertEqual(exact.weather.minX, exact.stamp.maxX + 8)
        XCTAssertEqual(exact.weather.maxX, exact.lock.minX - 6)
        XCTAssertEqual(exact.lock.maxX + 4, exact.bookmark.minX)
        XCTAssertEqual(wrapped.weather.minX, 0)
        XCTAssertEqual(wrapped.weather.minY, exact.height)
        XCTAssertEqual(wrapped.height, 52)
        XCTAssertEqual(wrapped.menu, exact.menu)
        XCTAssertEqual(wrapped.lock.minX, wrapped.stamp.maxX + 6)
        XCTAssertEqual(wrapped.lock.midY, wrapped.stamp.midY)
        XCTAssertLessThan(wrapped.lock.maxX, wrapped.bookmark.minX)
        XCTAssertEqual(wrapped.bookmark, exact.bookmark)
        let hit = wrapped.menu.insetBy(dx: -8, dy: -8)
        XCTAssertEqual(hit.size, CGSize(width: 44, height: 44))
        XCTAssertEqual(hit.minX, wrapped.bookmark.maxX)
        XCTAssertGreaterThanOrEqual(hit.minY + 8, 0)
        XCTAssertLessThanOrEqual(hit.maxX + 16, 320)
    }

    @MainActor
    func testLargeTypeDoesNotForceAnEmptyWeatherLine() {
        for width: CGFloat in [288, 343, 361, 568] {
            let layout = BearyTimelineDateRow.Layout(
                width: width, stampSize: CGSize(width: 600, height: 52),
                weatherSize: .zero, locked: true, marked: true)
            XCTAssertEqual(layout.height, 52)
            XCTAssertEqual(layout.stamp.midY, layout.menu.midY)
            XCTAssertEqual(layout.stamp.maxX + 6, layout.lock.minX)
            XCTAssertEqual(layout.menu.maxX, width)
        }
    }

    @MainActor
    func testMeasuredWeatherReflowsOnBookmarkAndWidthChanges() {
        let stamp = UILabel(), temperature = UILabel(), bookmark = UIView()
        let weather = UIStackView(arrangedSubviews: [temperature])
        let menu = UIButton(type: .system)
        let row = BearyTimelineDateRow(stamp: stamp, weather: weather, weatherText: temperature,
                                       lock: UIView(), bookmark: bookmark, menu: menu)
        temperature.text = "18°"
        row.configure(date: "12\u{6708}26\u{65E5}", weekday: "\u{5468}\u{516D}", time: "09:08", locked: true, marked: false)
        // Derive the threshold from UIKit's actual fonts at the simulator's current text size.
        let width = stamp.intrinsicContentSize.width + 8 + temperature.intrinsicContentSize.width + 60
        // Drive the real parent layout rather than assigning the frame of
        // an unattached row. This is the self-sizing layout entry used by
        // a timeline cell; measure weather in row coordinates.
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: max(390, width + 82), height: 360))
        let root = UIViewController()
        window.rootViewController = root
        window.isHidden = false
        defer { window.isHidden = true }
        let host = root.view!
        host.addSubview(row)
        let widthConstraint = row.widthAnchor.constraint(equalToConstant: width)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 16),
            row.topAnchor.constraint(equalTo: host.topAnchor, constant: BearySpace.sm),
            widthConstraint,
        ])
        func layout(_ width: CGFloat) {
            row.prepareForWidth(width)
            widthConstraint.constant = width
            host.setNeedsLayout()
            host.layoutIfNeeded()
            row.layoutIfNeeded()
            XCTAssertEqual(row.bounds.width, width, accuracy: 0.5)
            XCTAssertEqual(row.bounds.height, row.intrinsicContentSize.height, accuracy: 0.5)
            XCTAssertGreaterThan(weather.bounds.width, 0)
            XCTAssertGreaterThan(weather.bounds.height, 0)
        }
        func weatherFrame() -> CGRect { weather.convert(weather.bounds, to: row) }
        layout(width)
        let firstHeight = row.bounds.height
        XCTAssertEqual(weatherFrame().midY, stamp.frame.midY, accuracy: 0.5)
        XCTAssertTrue(bookmark.isHidden)
        row.setMarked(true)
        layout(width)
        XCTAssertFalse(bookmark.isHidden)
        XCTAssertGreaterThan(row.bounds.height, firstHeight)
        XCTAssertEqual(weatherFrame().minX, 0)
        XCTAssertGreaterThanOrEqual(weatherFrame().minY, stamp.frame.maxY)
        XCTAssertEqual(menu.frame.midY, stamp.frame.midY, accuracy: 0.5)
        layout(width + 50)
        XCTAssertEqual(row.bounds.height, firstHeight)
        XCTAssertGreaterThan(weatherFrame().minX, 0)
    }

    @MainActor
    func testFirstEntryTypographyAndSameDayReuse() throws {
        let stamp = UILabel(), temperature = UILabel()
        let weather = UIStackView(arrangedSubviews: [temperature])
        let row = BearyTimelineDateRow(stamp: stamp, weather: weather, weatherText: temperature,
                                       lock: UIView(), bookmark: UIView(), menu: UIButton())
        let rainFixture = "\u{5C0F}\u{96E8}"
        temperature.text = rainFixture
        row.configure(date: "12\u{6708}26\u{65E5}", weekday: "\u{5468}\u{516D}", time: "09:08", locked: false, marked: false)
        let day = try XCTUnwrap(row.dateHeader.attributedText)
        let attributed = try XCTUnwrap(stamp.attributedText)
        XCTAssertEqual(day.string, "12\u{6708}26\u{65E5} \u{5468}\u{516D}")
        XCTAssertEqual(attributed.string, "09:08")
        XCTAssertFalse(row.dateHeader.isHidden)
        XCTAssertFalse(row.dateHeader.isAccessibilityElement)
        XCTAssertTrue(row.dateHeader.accessibilityElementsHidden)
        func font(_ token: String, in attributed: NSAttributedString) -> UIFont? {
            let index = (attributed.string as NSString).range(of: token).location
            guard index != NSNotFound else { return nil }
            return attributed.attribute(.font, at: index, effectiveRange: nil) as? UIFont
        }
        XCTAssertEqual(font("12\u{6708}", in: day), BearyDynamicType.secondarySemiboldFont())
        XCTAssertEqual(font("\u{5468}\u{516D}", in: day), BearyDynamicType.secondaryFont())
        XCTAssertEqual(font("09:08", in: attributed), BearyDynamicType.scaledFont(for: .monospacedDigitSystemFont(ofSize: 15, weight: .regular)))
        XCTAssertEqual(temperature.font, BearyDynamicType.secondaryFont())
        row.configure(date: nil, weekday: nil, time: "08:01", locked: false, marked: false)
        XCTAssertEqual(stamp.text, "08:01")
        XCTAssertTrue(row.dateHeader.isHidden)
        XCTAssertEqual(row.dateHeader.text ?? "", "")
        XCTAssertEqual(row.activationText(protection: nil, sealed: false), "08:01，\u{5C0F}\u{96E8}")
        weather.isHidden = true
        row.configure(date: nil, weekday: nil, time: "07:05", locked: false, marked: false)
        XCTAssertEqual(row.activationText(protection: nil, sealed: false), "07:05")
    }

    @MainActor
    func testDayHeaderAndLeftMetadataRemainIndependentOfRightActions() {
        for width: CGFloat in [288, 343, 361, 568] {
            let first = BearyTimelineDateRow.Layout(
                width: width, dateSize: CGSize(width: 130, height: 22),
                stampSize: CGSize(width: 50, height: 19), weatherSize: CGSize(width: 44, height: 18),
                locked: true, marked: true)
            let next = BearyTimelineDateRow.Layout(
                width: width, stampSize: CGSize(width: 50, height: 19),
                weatherSize: CGSize(width: 44, height: 18), locked: true, marked: true)
            XCTAssertEqual(first.dateHeader.minX, first.stamp.minX)
            XCTAssertEqual(first.dateHeader.maxY + BearySpace.sm + 28, first.height)
            XCTAssertEqual(first.height - next.height, 22 + BearySpace.sm)
            XCTAssertEqual(next.dateHeader, .zero)
            XCTAssertEqual(first.weather.minX, first.stamp.maxX + BearySpace.sm)
            XCTAssertEqual(first.lock.minX, first.weather.maxX + BearySpace.tightGap)
            XCTAssertEqual(first.lock.midY, first.stamp.midY)
            XCTAssertEqual(first.bookmark.midY, first.menu.midY)
            XCTAssertEqual(first.menu.maxX, width)
            XCTAssertLessThan(first.lock.maxX, first.bookmark.minX)
            XCTAssertEqual(first.bookmark.maxX, first.menu.insetBy(dx: -8, dy: -8).minX)
            XCTAssertEqual(first.menu.insetBy(dx: -8, dy: -8).minY, first.dateHeader.maxY)
        }
    }

    @MainActor
    func testHiddenWeatherDoesNotCreateGapAndLockFollowsTime() {
        for width: CGFloat in [288, 343, 361, 568] {
            for marked in [false, true] {
                let sealed = BearyTimelineDateRow.Layout(
                    width: width, stampSize: CGSize(width: 50, height: 19),
                    weatherSize: .zero, locked: true, marked: marked)
                XCTAssertEqual(sealed.weather, .zero)
                XCTAssertEqual(sealed.height, 28)
                XCTAssertEqual(sealed.lock.minX, 50 + BearySpace.tightGap)
                XCTAssertLessThanOrEqual(sealed.lock.maxX, sealed.menu.insetBy(dx: -8, dy: -8).minX)
                XCTAssertEqual(sealed.menu.maxX, width)
            }
        }
    }

    @MainActor
    func testDayWithoutTimestampKeepsActivationFrameWithoutInventingTime() {
        let stamp = UILabel(), temperature = UILabel(), weather = UIStackView()
        weather.isHidden = true
        let row = BearyTimelineDateRow(stamp: stamp, weather: weather, weatherText: temperature,
                                       lock: UIView(), bookmark: UIView(), menu: UIButton())
        row.configure(date: "12\u{6708}26\u{65E5}", weekday: "\u{5468}\u{516D}", time: "", locked: false, marked: false)
        row.prepareForWidth(288)
        row.frame.size = CGSize(width: 288, height: row.intrinsicContentSize.height)
        row.layoutSubviews()
        XCTAssertEqual(stamp.text ?? "", "")
        XCTAssertEqual(stamp.frame, row.dateHeader.frame)
        XCTAssertGreaterThan(stamp.frame.width, 0)
        XCTAssertEqual(row.activationText(protection: nil, sealed: false), "12\u{6708}26\u{65E5} \u{5468}\u{516D}")
    }

    @MainActor
    // 18-1: merged VoiceOver labels must never read [mood:]/[gif:] tokens
    // verbatim; mood tokens become the mood name, gif tokens are dropped,
    // and a trailing half token left by truncation is stripped.
    func testAccessibilityTextReplacesMoodAndDropsGifTokens() {
        let spoken = BearyInlineToken.accessibilityText(
            "title [mood:happy] body [gif:a1b2c3] end [mood:unknownkey] tail [moo"
        ) { $0 == "happy" ? "Happy" : nil }
        XCTAssertFalse(spoken.contains("[mood:"))
        XCTAssertFalse(spoken.contains("[gif:"))
        XCTAssertTrue(spoken.contains("Happy"))
        XCTAssertTrue(spoken.contains("body"))
        XCTAssertFalse(spoken.contains("[moo"))
    }

    func testAccessibilitySealedCardIgnoresStaleTextAndPreservesProtection() {
        let stamp = UILabel(), temperature = UILabel(), lock = UIView(), bookmark = UIView()
        let weather = UIStackView(arrangedSubviews: [temperature])
        let menu = UIButton(type: .system)
        let moreFixture = "\u{66F4}\u{591A}"
        menu.accessibilityLabel = moreFixture
        let row = BearyTimelineDateRow(stamp: stamp, weather: weather, weatherText: temperature,
                                       lock: lock, bookmark: bookmark, menu: menu)
        temperature.text = "18°"
        row.configure(date: "12\u{6708}26\u{65E5}", weekday: "\u{5468}\u{516D}", time: "09:08", locked: true, marked: true)
        XCTAssertFalse(lock.isHidden)
        XCTAssertFalse(lock.isAccessibilityElement)
        XCTAssertTrue(weather.accessibilityElementsHidden)
        XCTAssertFalse(menu.accessibilityElementsHidden)
        XCTAssertEqual(menu.accessibilityLabel, "\u{66F4}\u{591A}")
        XCTAssertEqual(row.activationText(protection: "\u{5DF2}\u{4E0A}\u{9501}", sealed: false, title: "\u{793A}\u{4F8B}", body: "\u{7EB8}\u{8239}"),
                       "12\u{6708}26\u{65E5} \u{5468}\u{516D} 09:08，\u{5DF2}\u{4E0A}\u{9501}，18°，\u{793A}\u{4F8B}，\u{7EB8}\u{8239}")
        row.configure(date: nil, weekday: nil, time: "08:01", locked: true, marked: false)
        XCTAssertTrue(bookmark.isHidden)
        let oldTitleFixture = "\u{65E7}\u{6807}\u{9898}"
        stamp.accessibilityLabel = oldTitleFixture
        let oldHintFixture = "\u{65E7}\u{63D0}\u{793A}"
        stamp.accessibilityHint = oldHintFixture
        stamp.accessibilityElementsHidden = true
        row.applySealedAccessibility(protection: "\u{5DF2}\u{4E0A}\u{9501}")
        XCTAssertTrue(stamp.isAccessibilityElement)
        XCTAssertFalse(stamp.accessibilityElementsHidden)
        XCTAssertEqual(stamp.accessibilityLabel, "08:01，\u{5DF2}\u{4E0A}\u{9501}")
        XCTAssertTrue(stamp.accessibilityTraits.contains(.button))
        XCTAssertNil(stamp.accessibilityHint)
        XCTAssertFalse(lock.isHidden)
        XCTAssertEqual(row.activationText(protection: "\u{5DF2}\u{4E0A}\u{9501}", sealed: true, title: "\u{793A}\u{4F8B}", body: "\u{7EB8}\u{8239}"),
                       "08:01，\u{5DF2}\u{4E0A}\u{9501}")
    }
}
