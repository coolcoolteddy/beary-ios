import SwiftUI
import UIKit

/// One per presented controller. Replacing the SwiftUI root with fresh store
/// values never resets the clock. No delayed callbacks survive dismissal.
@MainActor final class BearyTwilightOpening: ObservableObject {
    enum Phase: Equatable {
        case waiting, playing(TimeInterval), settled
    }
    static let duration: TimeInterval = 1.55
    @Published private(set) var phase: Phase = .waiting
    @Published private(set) var visible = false
    @Published var allowsIdle = false

    var playing: Bool {
        if case .playing = phase { return true }
        return false
    }

    func floats(reduceMotion: Bool, active: Bool) -> Bool {
        visible && phase == .settled && allowsIdle && active && !reduceMotion
    }

    func appear(reduceMotion: Bool, now: TimeInterval = CACurrentMediaTime()) {
        visible = true
        guard phase == .waiting else { return }
        phase = reduceMotion ? .settled : .playing(now)
    }

    func settle() {
        if phase != .settled { phase = .settled }
    }

    func disappear() {
        visible = false
        settle()
    }

    func progress(now: TimeInterval = CACurrentMediaTime()) -> Double {
        switch phase {
        case .waiting: return 0
        case .playing(let start): return min(1, max(0, (now - start) / Self.duration))
        case .settled: return 1
        }
    }

    /// The approved offsets use different easing per interval. Only transforms
    /// change; the scroll extent, safe-area inset and crown anchor stay mounted.
    struct Frame {
        let x, y, scale, sky, overflow, rise: CGFloat
        let rotation, mark: Double

        private struct Key {
            let t, y, x, angle, zoom: Double
            init(_ t: Double, _ y: Double, _ x: Double, _ angle: Double, _ zoom: Double) {
                self.t = t
                self.y = y
                self.x = x
                self.angle = angle
                self.zoom = zoom
            }
        }
        private static let keys = [
            Key(0, 30, 0, 0, 1), Key(0.14, 43, 0, 0, 0.96), Key(0.37, 238, -32, -17, 1.11),
            Key(0.72, -17, 9, 4, 1), Key(0.84, 4, 1, 0, 1), Key(0.92, -3, 0, 0, 1), Key(1, 0, 0, 0, 1)
        ]

        init(_ t: Double, width: CGFloat, compact: Bool, viewport: CGFloat) {
            func fraction(_ from: Double, _ to: Double) -> Double {
                min(1, max(0, (t - from) / (to - from)))
            }
            let index = Self.keys.firstIndex { $0.t >= t } ?? (Self.keys.count - 1)
            let a = Self.keys[max(0, index - 1)], b = Self.keys[max(1, index)]
            // WAAPI specifies CSS ease-in-out independently at each crown key.
            let crownEase = UnitCurve.bezier(startControlPoint: .init(x: 0.42, y: 0),
                                             endControlPoint: .init(x: 0.58, y: 1))
            let u = crownEase.value(at: fraction(a.t, b.t))
            func mix(_ first: Double, _ last: Double) -> Double { first + (last - first) * u }
            let k = width / 390 * (compact ? 0.68 : 1)
            x = CGFloat(mix(a.x, b.x)) * k
            y = CGFloat(mix(a.y, b.y)) * k
            scale = CGFloat(mix(a.zoom, b.zoom))
            rotation = mix(a.angle, b.angle)
            let end = fraction(0.58, 0.94)
            let zoom = UnitCurve.bezier(startControlPoint: .init(x: 0.2, y: 0.8),
                                        endControlPoint: .init(x: 0.2, y: 1))
            sky = CGFloat(t < 0.58 ? 4.3 - 0.7 * fraction(0, 0.58) : 1 + 2.6 * (1 - zoom.value(at: end)))
            overflow = max(900, viewport) * CGFloat(1 - end)
            mark = fraction(0.65, 1)
            let reveal = UnitCurve.bezier(startControlPoint: .init(x: 0.2, y: 0.7),
                                          endControlPoint: .init(x: 0.2, y: 1))
            rise = t < 0.9 ? (max(920, viewport) + 6) * CGFloat(1 - reveal.value(at: fraction(0.51, 0.9))) - 6
                           : -6 * CGFloat(1 - fraction(0.9, 1))
        }
    }
}

/// The parent already contains this hosting controller. Wait for UIKit's
/// completed appearance, including sheet and custom full-screen transitions.
@MainActor final class BearyTwilightHost<Plan: Hashable>: UIHostingController<BearyTwilightSurface<Plan>> {
    func apply(_ next: BearyTwilightSurface<Plan>) {
        assert(next.opening === rootView.opening)
        // SwiftUI may coalesce a short busy interval before its next render.
        if next.s.busy { next.opening.settle() }
        rootView = next
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        rootView.opening.appear(reduceMotion: UIAccessibility.isReduceMotionEnabled)
    }

    override func viewWillDisappear(_ animated: Bool) {
        rootView.opening.disappear()
        super.viewWillDisappear(animated)
    }
}
