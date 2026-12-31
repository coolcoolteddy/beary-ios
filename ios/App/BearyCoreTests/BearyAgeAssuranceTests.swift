import XCTest
import UIKit

// Hostless. Both the scene and the window are synthetic identity tokens.
// A service can change the owner during any await and ignore cancellation.
private enum Step: CaseIterable { case eligibility, regulation, request }
private enum ProbeFailure: Error { case unavailable }

@MainActor
private final class Probe: BearyAgeService {
    var permitted = true
    var mandated = true
    var result = BearyAgeBand.atLeast18
    var failure: Step?
    var cancelled: Step?
    var hook: ((Step) -> Void)?
    private(set) var calls: [Step] = []
    private(set) weak var owner: UIViewController?

    private func record(_ step: Step) async throws {
        calls.append(step)
        hook?(step)
        await Task.yield()
        if cancelled == step { throw CancellationError() }
        if failure == step { throw ProbeFailure.unavailable }
    }

    func eligible() async throws -> Bool {
        try await record(.eligibility)
        return permitted
    }

    func required() async throws -> Bool {
        try await record(.regulation)
        return mandated
    }

    func request(in presenter: UIViewController) async throws -> BearyAgeBand {
        owner = presenter
        try await record(.request)
        return result
    }
}

@MainActor
private final class Host {
    let probe = Probe()
    var auth = 0
    var session = 0
    var connection = UUID()
    var activation = UUID()
    var scene = NSObject()
    var window = NSObject()
    var presenter = UIViewController()
    var blocked = false
    var settled = true
    var ticks: [Int] = []
    var onTick: (() -> Void)?
    lazy var coordinator = BearyAgeCoordinator(
        service: probe, scope: BearyAgeScope(authEpoch: 0, sessionGeneration: 0),
        pause: { [weak self] delay in
            self?.ticks.append(delay)
            self?.onTick?()
        }
    )

    var ticket: BearyAgeTicket {
        BearyAgeTicket(scope: BearyAgeScope(authEpoch: auth, sessionGeneration: session),
                       connection: connection, activation: activation,
                       scene: ObjectIdentifier(scene), window: ObjectIdentifier(window),
                       presenter: ObjectIdentifier(presenter))
    }

    func start() -> Task<Void, Never>? {
        coordinator.consider(ticket) { [weak self] in
            guard let self, !self.blocked else { return nil }
            return (self.ticket, self.presenter, settled: self.settled)
        }
    }

    func run() async {
        let job = start()
        await job?.value
        probe.hook = nil
        onTick = nil
    }
}

final class BearyAgeAssuranceTests: XCTestCase {
    func testOnlyFourExactPairsAreKnown() {
        let endpoints: [Int?] = [nil, -1, 0, 11, 12, 13, 14, 15, 16, 17, 18, 19, 99]
        var known = 0
        for lower in endpoints {
            for upper in endpoints {
                let band = BearyAgeBand(lower: lower, upper: upper)
                if band != .unknown { known += 1 }
            }
        }
        XCTAssertEqual(known, 4)
        XCTAssertEqual(BearyAgeBand(lower: nil, upper: 12), .under13)
        XCTAssertEqual(BearyAgeBand(lower: 13, upper: 15), .from13To15)
        XCTAssertEqual(BearyAgeBand(lower: 16, upper: 17), .from16To17)
        XCTAssertEqual(BearyAgeBand(lower: 18, upper: nil), .atLeast18)
    }

    func testReadinessTruthTable() {
        for mask in 0..<128 {
            let state = BearyAgeReadiness(
                foreground: mask & 1 != 0, locked: mask & 2 != 0,
                launching: mask & 4 != 0, occupied: mask & 8 != 0,
                editing: mask & 16 != 0, transitioning: mask & 32 != 0,
                clearing: mask & 64 != 0
            )
            XCTAssertEqual(state.ready, mask == 1)
        }
    }

    @MainActor
    func testBandsAndDeclineUseExactPresenterOnce() async {
        for answer in [BearyAgeBand.under13, .from13To15, .from16To17, .atLeast18, .unknown] {
            let host = Host()
            host.probe.result = answer
            await host.run()
            XCTAssertEqual(host.coordinator.phase, .finished)
            XCTAssertEqual(host.coordinator.band, answer)
            XCTAssertTrue(host.probe.owner === host.presenter)
            XCTAssertNil(host.start())
            host.coordinator.leaveForeground()
            XCTAssertEqual(host.coordinator.band, .unknown)
            XCTAssertNil(host.start())
            XCTAssertEqual(host.probe.calls, Step.allCases)
        }
    }

    @MainActor
    func testIneligibleAndNotRequiredStopBeforeRequest() async {
        for eligible in [false, true] {
            let host = Host()
            host.probe.permitted = eligible
            host.probe.mandated = false
            await host.run()
            XCTAssertEqual(host.probe.calls, eligible ? [.eligibility, .regulation] : [.eligibility])
            XCTAssertEqual(host.coordinator.band, .unknown)
            XCTAssertNil(host.start())
        }
    }

    @MainActor
    func testCancelledAtEachStageStaysUnknownWithoutRetry() async {
        for (index, step) in Step.allCases.enumerated() {
            let host = Host()
            host.probe.cancelled = step
            await host.run()
            XCTAssertEqual(host.coordinator.band, .unknown)
            XCTAssertEqual(host.probe.calls, Array(Step.allCases.prefix(index + 1)))
            XCTAssertNil(host.start())
        }
    }

    @MainActor
    func testUnavailableOrErrorNeverRetries() async {
        for (index, step) in Step.allCases.enumerated() {
            let host = Host()
            host.probe.failure = step
            await host.run()
            XCTAssertEqual(host.probe.calls, Array(Step.allCases.prefix(index + 1)))
            XCTAssertEqual(host.coordinator.band, .unknown)
            XCTAssertNil(host.start())
        }
    }

    @MainActor
    func testEveryOwnerFieldAndVisibilityRecheckedAfterEveryAwait() async {
        let changes: [(Host) -> Void] = [
            { $0.auth += 2 }, { $0.session += 2 }, { $0.connection = UUID() },
            { $0.activation = UUID() }, { $0.scene = NSObject() }, { $0.window = NSObject() },
            { $0.presenter = UIViewController() }, { $0.blocked = true }
        ]
        for change in changes {
            for (index, step) in Step.allCases.enumerated() {
                let host = Host()
                host.probe.hook = { if $0 == step { change(host) } }
                await host.run()
                XCTAssertEqual(host.probe.calls, Array(Step.allCases.prefix(index + 1)))
                XCTAssertEqual(host.coordinator.band, .unknown)
                XCTAssertNil(host.start())
            }
        }
    }

    @MainActor
    func testDismissalSettlesWithoutAnotherRequest() async {
        let host = Host()
        host.probe.result = .from16To17
        host.probe.hook = { step in
            guard step == .request else { return }
            host.settled = false
            host.onTick = {
                XCTAssertEqual(host.coordinator.band, .unknown)
                XCTAssertNil(host.start())
                host.settled = true
            }
        }
        await host.run()
        XCTAssertEqual(host.ticks, [0, 0])
        XCTAssertEqual(host.coordinator.band, .from16To17)
        XCTAssertEqual(host.probe.calls, Step.allCases)
    }

    @MainActor
    func testDismissalTimeoutAndRevocationFailClosed() async {
        let changes: [(Host) -> Void] = [
            { $0.auth += 1 }, { $0.session += 1 }, { $0.connection = UUID() },
            { $0.activation = UUID() }, { $0.scene = NSObject() }, { $0.window = NSObject() },
            { $0.presenter = UIViewController() }, { $0.blocked = true },
            { $0.coordinator.retire() }, { $0.coordinator.leaveForeground() },
            { $0.settled = false }
        ]
        for change in changes {
            let host = Host()
            host.probe.hook = { step in
                guard step == .request else { return }
                host.settled = false
                host.onTick = {
                    host.settled = true
                    change(host)
                }
            }
            await host.run()
            XCTAssertEqual(host.ticks.count, host.settled ? 2 : 3)
            XCTAssertEqual(host.coordinator.band, .unknown)
            XCTAssertEqual(host.probe.calls, Step.allCases)
            XCTAssertNil(host.start())
        }
    }

    @MainActor
    func testClearAndSceneEndIgnoreUncooperativeCompletion() async {
        for clear in [false, true] {
            for (index, step) in Step.allCases.enumerated() {
                let host = Host()
                host.probe.hook = { current in
                    guard current == step else { return }
                    if clear {
                        host.coordinator.retire() // prepare
                        host.coordinator.retire() // withdraw or completed clear
                    } else {
                        host.coordinator.leaveForeground()
                        host.activation = UUID()
                    }
                    XCTAssertNil(host.start())
                }
                await host.run()
                XCTAssertEqual(host.probe.calls, Array(Step.allCases.prefix(index + 1)))
                XCTAssertEqual(host.coordinator.band, .unknown)
                XCTAssertEqual(host.coordinator.phase, .retired)
                XCTAssertNil(host.start())
            }
        }
    }

    @MainActor
    func testIdentityChangeBeforeCheckingAndAfterCompletion() async {
        let before = Host()
        before.auth += 2
        await before.run()
        XCTAssertTrue(before.probe.calls.isEmpty)
        XCTAssertEqual(before.coordinator.phase, .retired)

        let after = Host()
        await after.run()
        after.session += 1
        after.coordinator.retire()
        XCTAssertEqual(after.coordinator.band, .unknown)
        XCTAssertNil(after.start())
        XCTAssertEqual(after.probe.calls, Step.allCases)
    }

    @MainActor
    func testPreflightIsBoundedAndCannotRunWithSingleReadySample() async {
        let host = Host()
        host.blocked = true
        await host.run()
        XCTAssertEqual(host.ticks, Array(0..<8))
        XCTAssertTrue(host.probe.calls.isEmpty)
        host.blocked = false
        host.onTick = { host.blocked = true }
        await host.run()
        XCTAssertTrue(host.probe.calls.isEmpty)
        host.onTick = { host.blocked = false }
        await host.run()
        XCTAssertEqual(host.probe.calls, Step.allCases)
        XCTAssertEqual(host.ticks.last, 0)
    }

    @MainActor
    func testRevokedDuringReadinessCannotStart() async {
        let host = Host()
        host.onTick = { host.coordinator.retire() }
        await host.run()
        XCTAssertTrue(host.probe.calls.isEmpty)
        XCTAssertNil(host.start())
    }

    @MainActor
    func testOnlyPendingWaitCanBeReplaced() async {
        let host = Host()
        let old = host.start()
        host.coordinator.leaveForeground()
        host.activation = UUID()
        let current = host.start()
        await old?.value
        await current?.value
        XCTAssertTrue(old?.isCancelled == true)
        XCTAssertEqual(host.probe.calls, Step.allCases)
        XCTAssertEqual(host.coordinator.band, .atLeast18)
    }

    @MainActor
    func testConcurrentAndReentrantEventsAreCoalesced() async {
        let host = Host()
        host.probe.hook = { _ in
            for _ in 0..<16 { XCTAssertNil(host.start()) }
        }
        let jobs = (0..<32).compactMap { _ in host.start() }
        for job in jobs { await job.value }
        host.probe.hook = nil
        XCTAssertEqual(jobs.count, 32)
        XCTAssertEqual(jobs.filter { !$0.isCancelled }.count, 1)
        XCTAssertEqual(host.probe.calls, Step.allCases)
    }

    @MainActor
    func testStaleTicketWithUnrelatedPresentedControllerIsRejected() async {
        let host = Host()
        let unrelated = UIViewController()
        let job = host.coordinator.consider(host.ticket) { (host.ticket, unrelated, settled: true) }
        await job?.value
        XCTAssertTrue(host.probe.calls.isEmpty)
        XCTAssertEqual(host.coordinator.band, .unknown)
    }

    @MainActor
    func testChildTransitionMustFinishBeforePresentation() async {
        let root = UIViewController()
        let child = UIViewController()
        root.addChild(child)
        root.view.addSubview(child.view)
        child.didMove(toParent: root)
        XCTAssertTrue(BearyAgeUI.settled(root))
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.duration = 10
        child.view.layer.add(animation, forKey: "synthetic")
        XCTAssertFalse(BearyAgeUI.settled(root))
        child.view.layer.removeAnimation(forKey: "synthetic")
        XCTAssertTrue(BearyAgeUI.settled(root))
        XCTAssertFalse(BearyAgeUI.hasInput(root.view))
    }

    @MainActor
    func testOwnerChangesBetweenFirstAndSecondSample() async {
        let host = Host()
        host.onTick = { host.auth += 1 }
        await host.run()
        XCTAssertTrue(host.probe.calls.isEmpty)
        XCTAssertEqual(host.coordinator.band, .unknown)
        XCTAssertNil(host.start())
        XCTAssertEqual(host.coordinator.phase, .retired)
    }
}
