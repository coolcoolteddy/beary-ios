import UIKit

// Compiled directly into the app and the hostless core tests. No account identifier,
// raw Apple response or API error leaves the adapter.
enum BearyAgeBand: Equatable {
    case unknown, under13, from13To15, from16To17, atLeast18

    init(lower: Int?, upper: Int?) {
        switch (lower, upper) {
        case (nil, 12?): self = .under13
        case (13?, 15?): self = .from13To15
        case (16?, 17?): self = .from16To17
        case (18?, nil): self = .atLeast18
        default: self = .unknown
        }
    }
}

@MainActor
protocol BearyAgeService {
    func eligible() async throws -> Bool
    func required() async throws -> Bool
    func request(in presenter: UIViewController) async throws -> BearyAgeBand
}

// Generations are revocation fences only. No age is assigned to a Beary identity.
struct BearyAgeScope: Equatable {
    let authEpoch: Int
    let sessionGeneration: Int
}

struct BearyAgeTicket: Equatable {
    let scope: BearyAgeScope
    let connection: UUID
    let activation: UUID
    let scene: ObjectIdentifier
    let window: ObjectIdentifier
    let presenter: ObjectIdentifier
}

struct BearyAgeReadiness {
    let foreground: Bool
    let locked: Bool
    let launching: Bool
    let occupied: Bool
    let editing: Bool
    let transitioning: Bool
    let clearing: Bool

    var validHost: Bool {
        foreground && !locked && !launching && !occupied && !editing && !clearing
    }

    var ready: Bool { validHost && !transitioning }
}

@MainActor
enum BearyAgeUI {
    static func hasInput(_ view: UIView) -> Bool {
        if view.isFirstResponder, view is UITextInput { return true }
        return view.subviews.contains { hasInput($0) }
    }

    static func settled(_ controller: UIViewController) -> Bool {
        guard !controller.isBeingPresented, !controller.isBeingDismissed,
              !controller.isMovingToParent, !controller.isMovingFromParent,
              controller.transitionCoordinator == nil, controller.presentedViewController == nil,
              controller.viewIfLoaded?.layer.animationKeys()?.isEmpty != false else { return false }
        return controller.children.allSatisfy { settled($0) }
    }
}

@MainActor
final class BearyAgeCoordinator {
    typealias Resolve = @MainActor () -> (BearyAgeTicket, UIViewController, settled: Bool)?
    enum Phase { case idle, checking, requesting, finished, retired }
    private(set) var phase = Phase.idle
    private(set) var band = BearyAgeBand.unknown

    private let service: BearyAgeService
    private let launchScope: BearyAgeScope
    private var work: Task<Void, Never>?
    private let pause: @MainActor (Int) async -> Void

    init(service: BearyAgeService, scope: BearyAgeScope,
         pause: @escaping @MainActor (Int) async -> Void = { step in
             let delay = min(350 << step, 4_000)
             try? await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000)
         }) {
        self.service = service
        self.launchScope = scope
        self.pause = pause
    }

    // Only a wait for a usable UI can be replaced. Once eligibility starts, the
    // entire process opportunity is spent even if the service ignores cancellation.
    func leaveForeground() {
        if phase == .idle {
            work?.cancel()
            work = nil
        } else {
            retire()
        }
    }

    func retire() {
        phase = .retired
        band = .unknown
        work?.cancel()
        work = nil
    }

    // The resolver checks the live host, including foreground, keyboard and
    // modal state. It never searches other scenes or presents from a fallback.
    @discardableResult
    func consider(_ ticket: BearyAgeTicket, resolve: @escaping Resolve) -> Task<Void, Never>? {
        guard phase == .idle else { return nil }
        guard ticket.scope == launchScope else {
            retire()
            return nil
        }
        work?.cancel()
        let next = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.run(ticket, resolve: resolve)
        }
        work = next
        return next
    }

    private func run(_ ticket: BearyAgeTicket, resolve: Resolve) async {
        defer {
            if !Task.isCancelled {
                work = nil
                if phase == .checking || phase == .requesting { phase = .finished }
            }
        }
        @MainActor func presenter(requireSettled: Bool = true) -> UIViewController? {
            guard !Task.isCancelled, phase != .retired, let (live, current, settled) = resolve(), live == ticket,
                  (!requireSettled || settled),
                  ObjectIdentifier(current) == ticket.presenter else { return nil }
            return current
        }

        // Bounded, local readiness sampling only. Require two stable observations
        // across an animation interval. Never repeat an SDK call.
        var stable = false
        for step in 0..<8 {
            guard !Task.isCancelled, phase == .idle else { return }
            let ready = presenter() != nil
            await pause(ready ? 0 : step)
            guard !Task.isCancelled, phase == .idle else { return }
            if ready, presenter() != nil {
                stable = true
                break
            }
        }
        guard stable else { return }
        phase = .checking
        do {
            guard try await service.eligible(), presenter() != nil else { return }
            guard try await service.required(), let owner = presenter() else { return }
            phase = .requesting
            let answer = try await service.request(in: owner)
            // UIKit can resume the request before the sheet has finished dismissing.
            // Only UI settling may wait. A missing host or revoked ticket is terminal.
            guard answer != .unknown else { return }
            for _ in 0..<2 {
                guard presenter(requireSettled: false) === owner else { return }
                if presenter() === owner { break }
                await pause(0)
            }
            guard presenter() === owner else { return }
            band = answer
        } catch {
            // Unavailable, offline, cancellation and future failures stay unknown.
        }
    }
}
