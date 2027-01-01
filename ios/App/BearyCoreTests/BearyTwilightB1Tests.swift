import SwiftUI
import UIKit
import XCTest

/// Uses the production renderer, layout, opening and hosting controller without the store SDK.
final class BearyTwilightB1Tests: XCTestCase {
    private typealias Wall = BearyTwilightSurface<Int>
    private typealias Run = BearyInkNumerals.Run

    @MainActor func testApprovedGlyphsAndUnmodifiedVoiceOverPrice() async throws {
        let digits = "¥0123456789"
        let run = try XCTUnwrap(Run(digits, height: 26, emphasized: true, direction: .leftToRight, size: .large))
        XCTAssertEqual(Set(BearyInkNumeralPaths.paths.keys), Set(digits.unicodeScalars))
        XCTAssertEqual(run.glyphs.count, 11)
        XCTAssertEqual(run.width, 185.68, accuracy: 0.001)
        XCTAssertEqual(run.glyphs.first?.stroke, 11.5)
        for glyph in run.glyphs.dropFirst() {
            XCTAssertFalse(glyph.path.isEmpty)
            XCTAssertEqual(glyph.stroke, 12.6)
        }
        let plain = Run("001", height: 22, emphasized: false, direction: .leftToRight, size: .xLarge)
        XCTAssertEqual(plain?.glyphs.count, 3)
        XCTAssertEqual(plain?.glyphs.last?.stroke, 10.8)
        let rejected = ["", "¥", "¥¥1", "1¥", "1¥2", "￥88", "１２", "١٢", "¥8.00", "1,000", "¥1 2",
                        "$9", "USD 1", "€3,50", "99\u{00a0}€", "¥\u{202f}88", "1\u{200f}", "8\u{fe0f}",
                        "1\u{20e3}", "¥99\n", "💵8", "—", "-0", "∞"]
        for price in rejected + [digits] {
            if price != digits {
                XCTAssertNil(Run(price, height: 26, emphasized: false, direction: .leftToRight, size: .large), price)
            }
            let quote = Wall.Quote(id: 0, title: "Year", price: price)
            XCTAssertEqual(Array(quote.label(missing: "…").utf8), Array(("Year, " + price).utf8))
        }
        XCTAssertNil(Run("¥8", height: 26, emphasized: false, direction: .rightToLeft, size: .large))
        XCTAssertNil(Run("¥8", height: 26, emphasized: false, direction: .leftToRight, size: .accessibility1))
        XCTAssertNil(Run("¥8", height: 0, emphasized: false, direction: .leftToRight, size: .large))
    }

    @MainActor func testNarrowProposalUsesWholeWrappingTextInsteadOfClippingInk() async {
        let value = "¥123456789012345"
        let proposal = CGSize(width: 84, height: 600)
        let actual = UIHostingController(rootView: BearyInkNumerals(value, height: 26).font(.title))
        let expected = UIHostingController(rootView: Text(verbatim: value).font(.title)
            .fixedSize(horizontal: false, vertical: true))
        let measured = actual.sizeThatFits(in: proposal)
        XCTAssertEqual(measured.height, expected.sizeThatFits(in: proposal).height, accuracy: 1)
        XCTAssertGreaterThan(measured.height, 26)
        XCTAssertLessThanOrEqual(measured.width, proposal.width + 1)
    }

    @MainActor func testOpeningKeyframesAndCancellation() async {
        typealias Frame = BearyTwilightOpening.Frame
        func frame(_ t: Double) -> Frame { Frame(t, width: 390, compact: false, viewport: 852) }
        let opening = BearyTwilightOpening()
        XCTAssertEqual(opening.phase, .waiting)
        opening.allowsIdle = true
        opening.appear(reduceMotion: false, now: 10)
        XCTAssertFalse(opening.floats(reduceMotion: false, active: true))
        XCTAssertEqual(opening.progress(now: 10.775), 0.5, accuracy: 0.0001)
        XCTAssertEqual(opening.progress(now: 11.55), 1, accuracy: 0.0001)
        XCTAssertEqual(frame(0).sky, 4.3, accuracy: 0.001)
        XCTAssertEqual(frame(0.37).x, -32, accuracy: 0.001)
        XCTAssertEqual(frame(0.37).y, 238, accuracy: 0.001)
        XCTAssertEqual(frame(0.37).rotation, -17, accuracy: 0.001)
        XCTAssertEqual(frame(0.51).rise, 920, accuracy: 0.001)
        XCTAssertEqual(frame(0.58).sky, 3.6, accuracy: 0.001)
        XCTAssertEqual(frame(0.65).mark, 0, accuracy: 0.001)
        XCTAssertEqual(frame(0.72).y, -17, accuracy: 0.001)
        // .4575 is 25% through the approved .37-.72 crown segment.
        XCTAssertEqual(frame(0.4575).y, 205.064, accuracy: 0.02)
        XCTAssertEqual(frame(0.4575).x, -26.704, accuracy: 0.02)
        XCTAssertEqual(frame(0.51).overflow, 900, accuracy: 0.001)
        XCTAssertEqual(frame(0.76).overflow, 450, accuracy: 0.001)
        XCTAssertEqual(frame(0.94).overflow, 0, accuracy: 0.001)
        XCTAssertEqual(frame(0.9).rise, -6, accuracy: 0.001)
        XCTAssertEqual(frame(1).rise, 0, accuracy: 0.001)
        XCTAssertEqual(frame(1).sky, 1, accuracy: 0.001)
        XCTAssertEqual(frame(1).mark, 1, accuracy: 0.001)
        opening.disappear()
        opening.appear(reduceMotion: false, now: 12)
        XCTAssertEqual(opening.phase, .settled)
        XCTAssertTrue(opening.floats(reduceMotion: false, active: true))
        XCTAssertFalse(opening.floats(reduceMotion: true, active: true))
        XCTAssertFalse(opening.floats(reduceMotion: false, active: false))
        opening.allowsIdle = false
        XCTAssertFalse(opening.floats(reduceMotion: false, active: true))
        let cancelled = BearyTwilightOpening()
        cancelled.disappear()
        cancelled.appear(reduceMotion: false)
        XCTAssertFalse(cancelled.playing)
        let fresh = BearyTwilightOpening()
        fresh.appear(reduceMotion: true)
        XCTAssertEqual(fresh.phase, .settled)
        XCTAssertFalse(fresh.floats(reduceMotion: true, active: true))
    }

    @MainActor private func wall(_ opening: BearyTwilightOpening, price: String? = "¥88", trial: Bool = false,
                                 loading: Bool = false, busy: Bool = false, confirming: Bool = false,
                                 restored: Date? = nil, member: Bool = false, selection: Int = 1,
                                 anchor: @escaping @MainActor (UIView) -> Void = { _ in }) -> Wall {
        let rows = (0..<6).map { i in
            Wall.Entry(id: String(i), row: .init(title: "Benefit \(i)", free: "1", plus: "All", usesTick: i == 5))
        }
        let quotes = [Wall.Quote(id: 0, title: "Monthly", price: "¥9"),
                      Wall.Quote(id: 1, title: "Yearly", price: price),
                      Wall.Quote(id: 2, title: "Lifetime", price: "¥188")]
        let lines = trial ? ["Free trial then ¥88", "Save ¥20"] : ["Save ¥20"]
        let snapshot = Wall.Snapshot(visible: rows, benefitCount: 10, quotes: quotes, selection: selection,
            loading: loading, busy: busy, confirming: confirming, guest: !member,
            comparisonLines: (price == nil ? [] : lines, trial), restoreEmptyAt: restored,
            member: member, lifetimeEntry: member ? "Upgrade" : nil, title: member ? "Manage" : "Subscribe",
            enabled: !busy && !confirming, disclosure: ("Terms", false, trial ? "Retention" : nil))
        return Wall(s: snapshot, opening: opening, makeCloseButton: { UIButton(type: .system) },
                    columnLimit: { $0 >= 821 ? 600 : .infinity }) { intent in
            if case .anchor(let image) = intent { anchor(image) }
        }
    }

    @MainActor func testLifetimeOwnershipIsNotPlanSelection() {
        let opening = BearyTwilightOpening()
        let choice = wall(opening, selection: 2).s
        XCTAssertFalse(choice.lifetimeActive)
        XCTAssertNotNil(choice.summary)
        var member = wall(opening, member: true, selection: 1).s
        XCTAssertFalse(member.lifetimeActive)
        XCTAssertNotNil(member.summary)
        member.lifetimeActive = true
        XCTAssertNil(member.summary)
        XCTAssertNil(member.priceStatus)
    }

    /// Observe the parent independently of the hosting controller. Only UIKit drives both.
    @MainActor private final class TestPage: UIViewController {
        private(set) var appeared = false

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            appeared = true
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            appeared = false
        }
    }

    @MainActor private final class MountedHost {
        let root = TestPage()
        let window: UIWindow
        let navigation: UINavigationController?
        private let previousKey: UIWindow?
        private let host: UIViewController

        init(_ host: UIViewController, size: CGSize, fullWindow: Bool = false) {
            self.host = host
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            let scene = scenes.first { $0.activationState == .foregroundActive } ??
                scenes.first { $0.activationState == .foregroundInactive }
            if let scene {
                previousKey = scene.keyWindow
                window = UIWindow(windowScene: scene)
            } else {
                // The standalone XCTest runner can use UIKit's scene-less lifecycle.
                previousKey = UIApplication.shared.windows.first(where: \.isKeyWindow)
                window = UIWindow(frame: CGRect(origin: .zero, size: size))
            }
            // Navigation is independent of the app-hosted full-screen presentation test.
            if fullWindow {
                let stack = UINavigationController(rootViewController: root)
                stack.setNavigationBarHidden(true, animated: false)
                navigation = stack
                window.rootViewController = stack
            } else {
                navigation = nil
                window.rootViewController = root
            }
            root.loadViewIfNeeded()
            root.addChild(host)
            host.view.translatesAutoresizingMaskIntoConstraints = false
            root.view.addSubview(host.view)
            NSLayoutConstraint.activate([
                host.view.topAnchor.constraint(equalTo: root.view.topAnchor),
                host.view.leadingAnchor.constraint(equalTo: root.view.leadingAnchor),
                fullWindow ? host.view.trailingAnchor.constraint(equalTo: root.view.trailingAnchor)
                    : host.view.widthAnchor.constraint(equalToConstant: size.width),
                fullWindow ? host.view.bottomAnchor.constraint(equalTo: root.view.bottomAnchor)
                    : host.view.heightAnchor.constraint(equalToConstant: size.height)
            ])
            host.didMove(toParent: root)
            window.makeKeyAndVisible()
        }

        func containsCrown(_ view: UIView?) -> Bool {
            guard let image = view as? UIImageView else { return false }
            return !window.isHidden && image.window === window && image.isDescendant(of: host.view)
                && image.bounds.width > 0 && image.bounds.height > 0
        }

        func commit(file: StaticString = #filePath, line: UInt = #line, until ready: () -> Bool) async throws {
            // Return the main thread to UIKit for a frame before inspecting the committed hierarchy.
            for _ in 0..<6 {
                try await Task.sleep(for: .milliseconds(16))
                window.layoutIfNeeded()
                if ready() { return }
            }
            XCTFail("Twilight scene=\(window.windowScene != nil) pageAppeared=\(root.appeared) " +
                    "hostInWindow=\(host.viewIfLoaded?.window === window)", file: file, line: line)
        }

        func tearDown() {
            window.isHidden = true
            window.rootViewController = nil
            host.willMove(toParent: nil)
            host.view.removeFromSuperview()
            host.removeFromParent()
            previousKey?.makeKey()
        }
    }

    @MainActor func testRealHostRefreshDoesNotReplayOrLoseCrown() async throws {
        let opening = BearyTwilightOpening()
        var anchors: [UIView] = []
        let record: @MainActor (UIView) -> Void = { anchors.append($0) }
        let host = BearyTwilightHost(rootView: wall(opening, price: nil, loading: true, anchor: record))
        let mounted = MountedHost(host, size: CGSize(width: 393, height: 852), fullWindow: true)
        defer { mounted.tearDown() }
        try await mounted.commit { mounted.root.appeared && opening.visible && mounted.containsCrown(anchors.first) }
        XCTAssertTrue(opening.visible)
        XCTAssertTrue(mounted.containsCrown(anchors.first))
        let crown = try XCTUnwrap(anchors.first)
        let initial = opening.phase
        XCTAssertNotEqual(initial, .waiting)
        XCTAssertEqual(host.rootView.s.priceStatus, "loading")
        func replace(_ next: Wall) {
            host.apply(next)
            XCTAssertTrue(host.rootView.opening === opening)
        }
        replace(wall(opening, price: nil, anchor: record))
        try await mounted.commit { mounted.containsCrown(anchors.first) }
        XCTAssertEqual(host.rootView.s.priceStatus, "plus.purchase.products_unavailable")
        replace(wall(opening, trial: true, anchor: record))
        try await mounted.commit { mounted.containsCrown(anchors.first) }
        XCTAssertNil(host.rootView.s.priceStatus)
        XCTAssertEqual(host.rootView.s.summary?.lead, "Free trial then ¥88")
        XCTAssertEqual(host.rootView.s.summary?.rest, " · Save ¥20")
        XCTAssertEqual(host.rootView.s.summary?.emphasized, true)
        XCTAssertEqual(host.rootView.s.disclosure.note, "Retention")
        replace(wall(opening, price: "€9,99", selection: 0, anchor: record))
        try await mounted.commit { mounted.containsCrown(anchors.first) }
        XCTAssertEqual(host.rootView.s.summary?.emphasized, false)
        XCTAssertNil(host.rootView.s.disclosure.note)
        XCTAssertEqual(opening.phase, initial)
        replace(wall(opening, busy: true, anchor: record))
        XCTAssertTrue(host.rootView.s.locksSelection)
        XCTAssertEqual(opening.phase, .settled)
        XCTAssertFalse(host.rootView.s.enabled)
        replace(wall(opening, confirming: true, anchor: record))
        XCTAssertTrue(host.rootView.s.locksSelection)
        try await mounted.commit { mounted.containsCrown(anchors.first) }
        let now = Date(timeIntervalSince1970: 10)
        replace(wall(opening, restored: now, anchor: record))
        XCTAssertFalse(host.rootView.s.locksSelection)
        try await mounted.commit { mounted.containsCrown(anchors.first) }
        replace(wall(opening, restored: now.addingTimeInterval(1), anchor: record))
        XCTAssertNotEqual(host.rootView.s.restoreEmptyAt, now)
        try await mounted.commit { mounted.containsCrown(anchors.first) }
        replace(wall(opening, price: nil, member: true, anchor: record))
        try await mounted.commit { mounted.containsCrown(anchors.first) }
        XCTAssertNil(host.rootView.s.priceStatus)
        XCTAssertNil(host.rootView.s.restoreEmptyAt)
        XCTAssertEqual(host.rootView.s.title, "Manage")
        XCTAssertEqual(anchors.count, 1)
        XCTAssertTrue(anchors.first?.isDescendant(of: host.view) == true)
        XCTAssertTrue(mounted.containsCrown(anchors.first))
        // Only push/pop here. BearyScreenshotTests.testTwilightFullScreenModalLifecycle
        // requires a real UIWindowScene and verifies the modal relationship separately.
        let stack = try XCTUnwrap(mounted.navigation)
        let cover = UIViewController()
        cover.view.backgroundColor = .systemBackground
        stack.pushViewController(cover, animated: false)
        let presented = stack.topViewController === cover
        try await mounted.commit {
            presented && cover.viewIfLoaded?.window === mounted.window && !mounted.root.appeared && !opening.visible
        }
        XCTAssertTrue(presented)
        XCTAssertTrue(cover.viewIfLoaded?.window === mounted.window)
        XCTAssertEqual(cover.view.bounds.size, mounted.window.bounds.size)
        XCTAssertFalse(mounted.root.appeared)
        XCTAssertNil(host.viewIfLoaded?.window)
        XCTAssertNil(crown.window)
        XCTAssertFalse(opening.visible)
        XCTAssertEqual(opening.phase, .settled)
        let removed = stack.popViewController(animated: false)
        let dismissed = removed === cover && stack.topViewController === mounted.root
        try await mounted.commit {
            dismissed && mounted.root.appeared && opening.visible && mounted.containsCrown(anchors.first)
        }
        XCTAssertTrue(dismissed)
        XCTAssertNil(cover.viewIfLoaded?.window)
        XCTAssertTrue(mounted.root.appeared)
        XCTAssertTrue(host.rootView.opening === opening)
        XCTAssertTrue(anchors.first === crown && mounted.containsCrown(crown))
        XCTAssertTrue(opening.visible)
        XCTAssertEqual(anchors.count, 1)
        XCTAssertEqual(opening.phase, .settled)
    }

    @MainActor func testAdaptiveLayoutAndMountedSurface() async throws {
        let opening = BearyTwilightOpening()
        opening.appear(reduceMotion: true)
        let cases: [(CGFloat, CGFloat, DynamicTypeSize, String, LayoutDirection, Bool, Bool)] = [
            (320, 568, .large, "¥88", .leftToRight, true, false),
            (393, 852, .large, "¥88", .leftToRight, false, false),
            (393, 852, .xxLarge, "$9.99", .leftToRight, true, false),
            (320, 568, .accessibility5, "1\u{00a0}234,50 €", .leftToRight, true, true),
            (844, 390, .large, "¥88", .leftToRight, false, true),
            (1024, 1366, .large, "١٢٣٫٤٥ ر.س", .rightToLeft, true, false),
            (1024, 1366, .xLarge, "¥188", .leftToRight, false, false)
        ]
        for (w, h, size, price, direction, rows, scrollCTA) in cases {
            for scheme in [ColorScheme.light, .dark] {
                var crown: UIView?
                let view = wall(opening, price: price) { crown = $0 }
                let layout = Wall.Layout(width: min(w, view.columnLimit(w)), height: h, size: size, quotes: view.s.quotes)
                XCTAssertEqual(layout.rows, rows)
                XCTAssertEqual(layout.scrollCTA, scrollCTA)
                XCTAssertEqual(min(w, view.columnLimit(w)), w >= 821 ? 600 : w)
                let host = UIHostingController(rootView: view.environment(\.colorScheme, scheme)
                    .environment(\.layoutDirection, direction).dynamicTypeSize(size))
                let viewport = CGSize(width: w, height: h)
                let fixture = MountedHost(host, size: viewport)
                defer { fixture.tearDown() }
                try await fixture.commit { fixture.containsCrown(crown) }
                let mounted = fixture.containsCrown(crown)
                XCTAssertTrue(mounted)
                XCTAssertEqual(host.view.bounds.size, viewport)
                let fit = host.sizeThatFits(in: CGSize(width: w, height: h))
                XCTAssertGreaterThan(fit.height, 0)
                XCTAssertEqual(fit.width, w, accuracy: 1)
            }
        }
    }
}
