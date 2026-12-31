import XCTest
import UIKit
import LocalAuthentication

// Hostless. No application singleton, credentials, files or policy evaluations.
final class BearyAppLockSceneTests: XCTestCase {
    @MainActor
    func testInstalledShieldRequiresTopmostFullModalCoverageOfThisWindow() {
        let frame = CGRect(x: 0, y: 0, width: 768, height: 1024)
        let window = UIWindow(frame: frame)
        let other = UIWindow(frame: frame)
        let shield = BearyAppLockScene.shield(on: window)
        @MainActor func covered() -> Bool { BearyAppLockScene.hasInstalledShield(on: window) }
        XCTAssertTrue(covered())
        XCTAssertFalse(BearyAppLockScene.hasInstalledShield(on: other))
        let overlay = UIView(frame: frame)
        window.addSubview(overlay)
        XCTAssertFalse(covered())
        XCTAssertTrue(window.subviews.last === overlay)
        overlay.removeFromSuperview()
        shield.isHidden = true
        XCTAssertFalse(covered())
        shield.isHidden = false
        shield.alpha = 0.98
        XCTAssertFalse(covered())
        shield.alpha = 1
        shield.frame = frame.insetBy(dx: 1, dy: 0)
        XCTAssertFalse(covered())
        shield.frame = frame
        shield.isUserInteractionEnabled = false
        XCTAssertFalse(covered())
        shield.isUserInteractionEnabled = true
        shield.accessibilityViewIsModal = false
        XCTAssertFalse(covered())
        shield.accessibilityViewIsModal = true
        XCTAssertTrue(covered())
        shield.removeFromSuperview()
        XCTAssertFalse(covered())
    }

    @MainActor
    func testBeforeUncoverOnlyUnderOriginalTopmostShieldAfterLockResolution() {
        let state = BearyAppLockScene { BearyAppLockOwner(id: 7, generation: 1) }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        state.connect(UUID(), to: window)
        let shield = BearyAppLockScene.shield(on: window)
        var order: [String] = []
        #if DEBUG
        var removals = 0
        #endif
        state.enterForeground(on: window) {
            order.append("lock")
        } beforeUncover: {
            XCTAssertTrue(window.subviews.last === shield)
            XCTAssertTrue(BearyAppLockScene.hasInstalledShield(on: window))
            order.append("geometry")
            #if DEBUG
            BearyAppLockScene.observeReviewUncover(on: window, shield: shield) { [weak shield] in
                XCTAssertNil(shield?.superview)
                XCTAssertEqual(order, ["lock", "geometry"])
                removals += 1
            }
            #endif
        }
        XCTAssertNil(shield.superview)
        state.enterForeground(on: window) {
            order.append("active")
        } beforeUncover: { XCTFail("already uncovered") }
        XCTAssertEqual(order, ["lock", "geometry", "active"])
        #if DEBUG
        XCTAssertEqual(removals, 1)
        #endif

        let covered = BearyAppLockScene.shield(on: window)
        let overlay = UIView(frame: window.bounds)
        state.enterForeground(on: window) {
            _ = state.cover(nil, on: window) { overlay }
        } beforeUncover: { XCTFail("lock owns the window") }
        XCTAssertNil(covered.superview)
        XCTAssertTrue(window.subviews.last === overlay)
    }

    @MainActor
    func testBeforeUncoverCannotRemoveReplacementShieldOrCrossConnections() {
        let state = BearyAppLockScene { BearyAppLockOwner(id: 7, generation: 1) }
        let a = UIWindow(frame: CGRect(x: 0, y: 0, width: 768, height: 1024))
        let b = UIWindow(frame: a.bounds)
        state.connect(UUID(), to: a)
        let original = BearyAppLockScene.shield(on: a)
        state.enterForeground(on: a) {
            original.removeFromSuperview()
            BearyAppLockScene.shield(on: a)
        } beforeUncover: { XCTFail("replacement shield") }
        XCTAssertTrue(BearyAppLockScene.hasInstalledShield(on: a))
        let replacement = a.subviews.last
        state.enterForeground(on: a) {
            state.connect(UUID(), to: a)
        } beforeUncover: { XCTFail("reconnected during resolution") }
        XCTAssertTrue(a.subviews.last === replacement)
        let other = BearyAppLockScene.shield(on: b)
        state.enterForeground(on: a, resolveLock: {}) {
            state.connect(UUID(), to: b)
        }
        XCTAssertTrue(state.window === b)
        XCTAssertTrue(a.subviews.last === replacement)
        XCTAssertTrue(b.subviews.last === other)
        state.enterForeground(on: b, resolveLock: {}) {
            state.connect(UUID(), to: b)
        }
        XCTAssertTrue(b.subviews.last === other)
    }

    @MainActor
    func testWarmReplacementKeepsBothWindowsCoveredAndRejectsLateReply() throws {
        let state = BearyAppLockScene { BearyAppLockOwner(id: 7, generation: 1) }
        let a = UIWindow(frame: CGRect(x: 0, y: 0, width: 600, height: 800))
        let b = UIWindow(frame: CGRect(x: 0, y: 0, width: 360, height: 500))
        let old = UUID()
        state.connect(old, to: a)
        state.activate()
        let first = state.cover(nil, on: a) { UIView() }
        let attempt = try XCTUnwrap(state.begin(on: first, automatic: true))
        state.connect(UUID(), to: b)
        let second = state.cover(first, on: b) { UIView() }
        state.disconnect(old)
        state.activate()
        XCTAssertTrue(first.superview === a)
        XCTAssertTrue(second.superview === b)
        XCTAssertEqual(second.frame, b.bounds)
        XCTAssertNil(state.begin(on: second, automatic: true))
        XCTAssertNil(state.begin(on: first, automatic: false))
        let retry = try XCTUnwrap(state.begin(on: second, automatic: false))
        state.receive(attempt, on: first) { XCTFail("retired window") }
        var deliveries = 0
        state.receive(retry, on: first) { XCTFail("wrong overlay") }
        state.receive(retry, on: second) { deliveries += 1 }
        state.receive(retry, on: second) { deliveries += 1 }
        XCTAssertEqual(deliveries, 1)
    }

    @MainActor
    func testReuseRestoresOrderAndDetachedLockWithoutAnotherPrompt() throws {
        let state = BearyAppLockScene { BearyAppLockOwner(id: 7, generation: 1) }
        let window = UIWindow(frame: .zero)
        let id = UUID()
        state.connect(id, to: window)
        let lock = state.cover(nil, on: window) { UIView() }
        XCTAssertNil(state.begin(on: lock, automatic: true))
        state.activate()
        let first = try XCTUnwrap(state.begin(on: lock, automatic: true))
        window.addSubview(UIView())
        state.connect(id, to: window)
        XCTAssertTrue(state.cover(lock, on: window) { UIView() } === lock)
        XCTAssertTrue(window.subviews.last === lock)
        XCTAssertNil(state.begin(on: lock, automatic: false))
        state.receive(first, on: lock) {}
        XCTAssertNil(state.begin(on: lock, automatic: true))
        let retry = try XCTUnwrap(state.begin(on: lock, automatic: false))
        lock.removeFromSuperview()
        let replacement = state.cover(lock, on: window) { UIView() }
        XCTAssertTrue(replacement.superview === window)
        state.receive(retry, on: lock) { XCTFail("detached lock") }
        XCTAssertNil(state.begin(on: replacement, automatic: true))
    }

    @MainActor
    func testInterruptionWaitsForActiveButBackgroundDiscardsSuccess() throws {
        let state = BearyAppLockScene { BearyAppLockOwner(id: 7, generation: 1) }
        let window = UIWindow(frame: .zero)
        state.connect(UUID(), to: window)
        let lock = state.cover(nil, on: window) { UIView() }
        state.activate()
        var deliveries = 0
        let first = try XCTUnwrap(state.begin(on: lock, automatic: true))
        state.resign()
        state.receive(first, on: lock) { deliveries += 1 }
        XCTAssertEqual(deliveries, 0)
        state.activate()
        state.activate()
        XCTAssertEqual(deliveries, 1)
        let retry = try XCTUnwrap(state.begin(on: lock, automatic: false))
        state.resign()
        state.receive(retry, on: lock) { XCTFail("backgrounded") }
        state.background()
        state.activate()
        XCTAssertNil(state.begin(on: lock, automatic: true))
        state.receive(retry, on: lock) { XCTFail("late") }
        XCTAssertTrue(lock.superview === window)
        XCTAssertNotNil(state.begin(on: lock, automatic: false))
    }

    @MainActor
    func testDisconnectAndReconnectSameWindowRejectsOldAttempt() throws {
        let state = BearyAppLockScene { BearyAppLockOwner(id: 7, generation: 1) }
        let window = UIWindow(frame: .zero)
        let old = UUID()
        state.connect(old, to: window)
        let lock = state.cover(nil, on: window) { UIView() }
        state.activate()
        let first = try XCTUnwrap(state.begin(on: lock, automatic: true))
        state.disconnect(old)
        XCTAssertTrue(lock.superview === window)
        state.connect(UUID(), to: window)
        state.activate()
        state.receive(first, on: lock) { XCTFail("disconnected") }
        XCTAssertNotNil(state.begin(on: lock, automatic: false))
    }

    @MainActor
    func testLogoutOrAccountChangeRejectsBothImmediateAndDeferredReplies() throws {
        var generation = 1
        let state = BearyAppLockScene { BearyAppLockOwner(id: 7, generation: generation) }
        let window = UIWindow(frame: .zero)
        state.connect(UUID(), to: window)
        let lock = state.cover(nil, on: window) { UIView() }
        state.activate()
        let first = try XCTUnwrap(state.begin(on: lock, automatic: true))
        generation += 1
        state.receive(first, on: lock) { XCTFail("signed out") }
        let retry = try XCTUnwrap(state.begin(on: lock, automatic: false))
        state.resign()
        state.receive(retry, on: lock) { XCTFail("session changed before activation") }
        generation += 2
        state.activate()
        XCTAssertTrue(lock.superview === window)
        XCTAssertNil(state.begin(on: lock, automatic: true))
        XCTAssertNotNil(state.begin(on: lock, automatic: false))
    }

    @MainActor
    func testForegroundOnlyUncoversCurrentWindowAfterLockResolution() {
        let state = BearyAppLockScene { BearyAppLockOwner(id: 7, generation: 1) }
        let a = UIWindow(frame: .zero)
        let b = UIWindow(frame: .zero)
        let first = BearyAppLockScene.shield(on: a)
        let second = BearyAppLockScene.shield(on: b)
        XCTAssertTrue(second === BearyAppLockScene.shield(on: b))
        XCTAssertTrue(second.accessibilityViewIsModal)
        state.connect(UUID(), to: a)
        state.enterForeground(on: a) {
            state.connect(UUID(), to: b)
        }
        state.enterForeground(on: a) { XCTFail("stale foreground") }
        XCTAssertTrue(a.subviews.last === first)
        let lock = UIView()
        state.enterForeground(on: b) {
            XCTAssertTrue(b.subviews.last === second)
            _ = state.cover(nil, on: b) { lock }
        }
        XCTAssertNil(second.superview)
        XCTAssertTrue(b.subviews.last === lock)
        XCTAssertTrue(a.subviews.last === first)
    }

    @MainActor
    func testTransferBeforeFirstActivationKeepsExactlyOneAutomaticAttempt() throws {
        let state = BearyAppLockScene { BearyAppLockOwner(id: 7, generation: 1) }
        let a = UIWindow(frame: .zero)
        let b = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 600))
        state.connect(UUID(), to: a)
        let old = state.cover(nil, on: a) { UIView() }
        state.connect(UUID(), to: b)
        let lock = state.cover(old, on: b) { UIView() }
        XCTAssertTrue(lock.autoresizingMask.contains([.flexibleWidth, .flexibleHeight]))
        state.activate()
        let attempt = try XCTUnwrap(state.begin(on: lock, automatic: true))
        state.receive(attempt, on: lock) {}
        state.activate()
        XCTAssertNil(state.begin(on: lock, automatic: true))
        XCTAssertTrue(old.superview === a)
    }
}

private final class SyntheticLockEffects: BearyAppLockEffects {
    var enabled = true
    var graceSeconds = 900
    var id: Int? = 7
    var generation = 1
    var cloudEpoch = 0
    var offline = false
    var active = true
    var now = ContinuousClock().now
    var prompts: [(context: LAContext, reply: @MainActor (Bool) -> Void)] = []
    var failures = 0
    var redactions = 0
    var unlocks = 0
    var simulateFade = false

    @MainActor var owner: BearyAppLockOwner { BearyAppLockOwner(id: id, generation: generation) }
    @MainActor func isActive(_ window: UIWindow) -> Bool { active }
    @MainActor func makeOverlay(for window: UIWindow) -> UIView { UIView(frame: window.bounds) }
    @MainActor func installed(_ overlay: UIView, in window: UIWindow) {}
    @MainActor func redact() { redactions += 1 }
    @MainActor func requestUnlock(_ attempt: LAContext, reply: @escaping @MainActor (Bool) -> Void) {
        prompts.append((attempt, reply))
    }
    @MainActor func failed() { failures += 1 }
    @MainActor func unlocked(_ overlay: UIView, stillCurrent: @escaping @MainActor () -> Bool) {
        XCTAssertTrue(stillCurrent())
        unlocks += 1
        if !simulateFade { overlay.removeFromSuperview() }
    }
}

final class BearyAppLockManagerTests: XCTestCase {
    @MainActor
    private func start(_ effects: SyntheticLockEffects, on window: UIWindow) throws -> BearyAppLockManager {
        let manager = BearyAppLockManager(effects: effects, now: { effects.now })
        manager.connect(UUID(), to: window) { true }
        XCTAssertTrue(manager.isColdLocked)
        XCTAssertTrue(manager.isLocked)
        XCTAssertEqual(manager.widgetRedactAfterMs, 0)
        XCTAssertTrue(effects.prompts.isEmpty)
        manager.activate(on: window)
        let first = try XCTUnwrap(effects.prompts.first)
        first.reply(true)
        XCTAssertFalse(manager.isLocked)
        XCTAssertFalse(manager.isColdLocked)
        XCTAssertNil(manager.widgetRedactAfterMs)
        return manager
    }

    @MainActor
    func testAgePresentationRequiresCurrentUncoveredUnlockedWindow() throws {
        let fx = SyntheticLockEffects()
        fx.simulateFade = true
        let manager = BearyAppLockManager(effects: fx, now: { fx.now })
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 640))
        manager.connect(UUID(), to: window) { true }
        XCTAssertFalse(manager.canPresentAgeSheet(on: window))
        manager.activate(on: window)
        XCTAssertFalse(manager.canPresentAgeSheet(on: window))
        let overlay = try XCTUnwrap(window.subviews.last)
        try XCTUnwrap(fx.prompts.last).reply(true)
        XCTAssertFalse(manager.canPresentAgeSheet(on: window))
        overlay.removeFromSuperview()
        XCTAssertTrue(manager.canPresentAgeSheet(on: window))
        XCTAssertFalse(manager.canPresentAgeSheet(on: UIWindow(frame: .zero)))
        let shield = BearyAppLockScene.shield(on: window)
        XCTAssertFalse(manager.canPresentAgeSheet(on: window))
        shield.removeFromSuperview()
        XCTAssertTrue(manager.canPresentAgeSheet(on: window))
        fx.generation += 1
        XCTAssertFalse(manager.canPresentAgeSheet(on: window))
        manager.resign(on: window)
        XCTAssertFalse(manager.canPresentAgeSheet(on: window))
    }

    @MainActor
    func testPrivateReadRequiresRealActivationAndRetiresAcrossSameOwnerLockAndReconnect() throws {
        let fx = SyntheticLockEffects()
        let manager = BearyAppLockManager(effects: fx, now: { fx.now })
        let a = UIWindow(frame: .zero), b = UIWindow(frame: .zero)
        let connection = UUID()
        manager.connect(connection, to: a) { true }
        XCTAssertNil(manager.capturePrivateRead(on: a, owner: fx.owner))
        manager.activate(on: a)
        XCTAssertNil(manager.capturePrivateRead(on: a, owner: fx.owner))
        try XCTUnwrap(fx.prompts.last).reply(true)
        let first = try XCTUnwrap(manager.capturePrivateRead(on: a, owner: fx.owner))
        XCTAssertTrue(first.isCurrent)
        manager.resign(on: a)
        XCTAssertFalse(first.isCurrent)
        XCTAssertNil(manager.capturePrivateRead(on: a, owner: fx.owner))
        manager.noteEnteredBackground(on: a)
        fx.now = fx.now.advanced(by: .seconds(901))
        manager.activate(on: a)
        XCTAssertTrue(manager.isLocked)
        XCTAssertNil(manager.capturePrivateRead(on: a, owner: fx.owner))
        try XCTUnwrap(fx.prompts.last).reply(true)
        let second = try XCTUnwrap(manager.capturePrivateRead(on: a, owner: fx.owner))
        XCTAssertTrue(second.isCurrent)
        XCTAssertFalse(first.isCurrent)
        manager.connect(UUID(), to: b) { true }
        XCTAssertFalse(second.isCurrent)
        XCTAssertNil(manager.capturePrivateRead(on: a, owner: fx.owner))
        XCTAssertNil(manager.capturePrivateRead(on: b, owner: fx.owner))
        manager.activate(on: b)
        XCTAssertTrue(try XCTUnwrap(manager.capturePrivateRead(on: b, owner: fx.owner)).isCurrent)
    }

    @MainActor
    func testAnnualPrivateReadRetirementAndActivationWakeupsFollowRealScenePermit() throws {
        let fx = SyntheticLockEffects(); fx.enabled = false
        let manager = BearyAppLockManager(effects: fx)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        manager.connect(UUID(), to: window) { true }
        final class Counts: @unchecked Sendable {
            private let lock = NSLock()
            private var opened = 0, closed = 0
            func add(open: Bool) { lock.withLock { if open { opened += 1 } else { closed += 1 } } }
            var activated: Int { lock.withLock { opened } }
            var retired: Int { lock.withLock { closed } }
        }
        let counts = Counts()
        let center = NotificationCenter.default
        let opened = center.addObserver(forName: BearyAppLockManager.privateReadsActivated, object: manager, queue: .main) { _ in counts.add(open: true) }
        let closed = center.addObserver(forName: BearyAppLockManager.privateReadsRetired, object: manager, queue: .main) { _ in counts.add(open: false) }
        defer { center.removeObserver(opened); center.removeObserver(closed) }
        XCTAssertEqual(counts.activated, 0)
        manager.activate(on: window)
        let first = try XCTUnwrap(manager.capturePrivateRead(on: window, owner: fx.owner))
        XCTAssertEqual(counts.activated, 1)
        manager.resign(on: window)
        XCTAssertFalse(first.isCurrent)
        XCTAssertEqual(counts.retired, 1)
        BearyAppLockScene.shield(on: window)
        manager.noteEnteredBackground(on: window)
        manager.enterForeground(on: window) {
            XCTAssertNil(manager.capturePrivateRead(on: window, owner: fx.owner))
            XCTAssertEqual(counts.activated, 1)
        }
        XCTAssertNil(manager.capturePrivateRead(on: window, owner: fx.owner))
        manager.activate(on: window)
        XCTAssertEqual(counts.activated, 2)
        XCTAssertFalse(first.isCurrent)
        XCTAssertTrue(try XCTUnwrap(manager.capturePrivateRead(on: window, owner: fx.owner)).isCurrent)
    }

    @MainActor
    func testPrivateReadOwnerABACannotRefreshOldPermit() throws {
        let fx = SyntheticLockEffects()
        fx.enabled = false
        let manager = BearyAppLockManager(effects: fx)
        let window = UIWindow(frame: .zero)
        let connection = UUID()
        manager.connect(connection, to: window) { true }
        manager.activate(on: window)
        let a = try XCTUnwrap(manager.capturePrivateRead(on: window, owner: fx.owner))
        fx.id = 8; fx.generation += 1
        manager.retireStaleAuthentication()
        let b = try XCTUnwrap(manager.capturePrivateRead(on: window, owner: fx.owner))
        XCTAssertFalse(a.isCurrent)
        fx.id = 7; fx.generation += 1
        manager.retireStaleAuthentication()
        XCTAssertFalse(a.isCurrent)
        XCTAssertFalse(b.isCurrent)
        let fresh = try XCTUnwrap(manager.capturePrivateRead(on: window, owner: fx.owner))
        XCTAssertTrue(fresh.isCurrent)
        manager.disconnect(connection)
        XCTAssertFalse(fresh.isCurrent)
    }

    @MainActor
    func testManagerCoversForegroundAndActiveOnlyWithoutDoubleUncover() {
        let fx = SyntheticLockEffects()
        fx.enabled = false
        let manager = BearyAppLockManager(effects: fx, now: { fx.now })
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        var current = true
        manager.connect(UUID(), to: window) { current }
        var calls = 0
        manager.activate(on: window) { XCTFail("cold start without shield") }
        manager.resign(on: window)
        BearyAppLockScene.shield(on: window)
        manager.noteEnteredBackground(on: window)
        manager.enterForeground(on: window) {
            XCTAssertTrue(BearyAppLockScene.hasInstalledShield(on: window))
            calls += 1
        }
        manager.activate(on: window) { XCTFail("already uncovered") }
        XCTAssertEqual(calls, 1)
        manager.resign(on: window)
        BearyAppLockScene.shield(on: window)
        manager.activate(on: window) {
            XCTAssertTrue(BearyAppLockScene.hasInstalledShield(on: window))
            calls += 1
        }
        XCTAssertEqual(calls, 2)
        XCTAssertFalse(BearyAppLockScene.hasInstalledShield(on: window))
        BearyAppLockScene.shield(on: window)
        current = false
        manager.activate(on: window) { XCTFail("stale scene observation") }
        XCTAssertTrue(BearyAppLockScene.hasInstalledShield(on: window))
    }

    @MainActor
    func testCloudOnlyExpiryAndOfflineAllowDeferredLocalSuccessAndWarmReconnect() throws {
        let fx = SyntheticLockEffects()
        let manager = BearyAppLockManager(effects: fx, now: { fx.now })
        let a = UIWindow(frame: .zero)
        let b = UIWindow(frame: .zero)
        let id = UUID()
        manager.connect(id, to: a) { true }
        var cold = 0
        manager.onUnlocked = { cold += 1 }
        manager.activate(on: a)
        let prompt = try XCTUnwrap(fx.prompts.first)
        manager.resign(on: a)
        fx.cloudEpoch += 1
        fx.offline = true
        manager.retireStaleAuthentication()
        prompt.reply(true)
        XCTAssertTrue(manager.isLocked)
        manager.activate(on: a)
        XCTAssertEqual(cold, 1)
        XCTAssertFalse(manager.isLocked)
        manager.noteEnteredBackground(on: a)
        let deadline = try XCTUnwrap(manager.widgetRedactAfterMs)
        manager.disconnect(id)
        fx.now = fx.now.advanced(by: .seconds(899))
        manager.connect(UUID(), to: b) { true }
        XCTAssertFalse(manager.isLocked)
        XCTAssertEqual(manager.widgetRedactAfterMs, deadline)
        manager.activate(on: b)
        XCTAssertNil(manager.widgetRedactAfterMs)
        XCTAssertEqual(fx.prompts.count, 1)
        XCTAssertEqual(fx.unlocks, 1)
    }

    @MainActor
    func testDeadlineSurvivesMultipleConnectionsAndForegroundRechecksBeforeUnshield() throws {
        let fx = SyntheticLockEffects()
        let a = UIWindow(frame: .zero)
        let b = UIWindow(frame: .zero)
        let c = UIWindow(frame: .zero)
        let manager = try start(fx, on: a)
        manager.noteEnteredBackground(on: a)
        fx.now = fx.now.advanced(by: .seconds(899))
        manager.connect(UUID(), to: b) { true }
        manager.noteEnteredBackground(on: b)
        manager.connect(UUID(), to: c) { true }
        XCTAssertFalse(manager.isLocked)
        fx.now = fx.now.advanced(by: .seconds(1))
        let shield = BearyAppLockScene.shield(on: c)
        manager.enterForeground(on: c)
        XCTAssertNil(shield.superview)
        XCTAssertNotNil(c.subviews.last)
        XCTAssertTrue(manager.isLocked)
        XCTAssertFalse(manager.isColdLocked)
        XCTAssertEqual(manager.widgetRedactAfterMs, 0)
        manager.activate(on: c)
        manager.activate(on: c)
        XCTAssertEqual(fx.prompts.count, 2)
    }

    @MainActor
    func testImmediateNeedsRealBackgroundAndTimeoutLocksBeforeVisibility() throws {
        for grace in [0, 900] {
            let fx = SyntheticLockEffects()
            fx.graceSeconds = grace
            let a = UIWindow(frame: .zero)
            let b = UIWindow(frame: .zero)
            let c = UIWindow(frame: .zero)
            let manager = try start(fx, on: a)
            manager.resign(on: a)
            manager.connect(UUID(), to: b) { true }
            manager.activate(on: b)
            XCTAssertFalse(manager.isLocked)
            manager.noteEnteredBackground(on: a)
            XCTAssertNil(manager.widgetRedactAfterMs)
            manager.noteEnteredBackground(on: b)
            fx.now = fx.now.advanced(by: .seconds(grace))
            manager.connect(UUID(), to: c) { true }
            XCTAssertTrue(manager.isLocked)
            XCTAssertFalse(manager.isColdLocked)
            XCTAssertNotNil(c.subviews.last)
            XCTAssertEqual(fx.prompts.count, 1)
        }
    }

    @MainActor
    func testPendingWarmCoverAndLateReplyAcrossOverlappingWindows() throws {
        let fx = SyntheticLockEffects()
        let a = UIWindow(frame: .zero)
        let b = UIWindow(frame: .zero)
        let manager = try start(fx, on: a)
        fx.graceSeconds = 0
        manager.noteEnteredBackground(on: a)
        manager.activate(on: a)
        let attempt = try XCTUnwrap(fx.prompts.last)
        let first = try XCTUnwrap(a.subviews.last)
        let next = UUID()
        manager.connect(next, to: b) { true }
        let second = try XCTUnwrap(b.subviews.last)
        manager.connect(next, to: b) { true }
        manager.activate(on: b)
        attempt.reply(true)
        XCTAssertTrue(first.superview === a)
        XCTAssertTrue(second.superview === b)
        XCTAssertTrue(manager.isLocked)
        XCTAssertFalse(manager.isColdLocked)
        XCTAssertEqual(fx.prompts.count, 2)
        manager.onUnlocked = { XCTFail("warm lock triggered cold callback") }
        var delivered = 0
        manager.onEveryUnlock = { delivered += 1 }
        manager.retry()
        let retry = try XCTUnwrap(fx.prompts.last)
        retry.reply(false)
        XCTAssertEqual(fx.failures, 1)
        XCTAssertTrue(manager.isLocked)
        manager.retry()
        let last = try XCTUnwrap(fx.prompts.last)
        last.reply(true)
        last.reply(true)
        XCTAssertEqual(delivered, 1)
        XCTAssertTrue(first.superview === a)
        XCTAssertNil(second.superview)
    }

    @MainActor
    func testLogoutOwnerOrCredentialChangeRetiresContextAndDelayedNoticeKeepsNewAttempt() throws {
        for (id, generation) in [(8, 1), (7, 2), (-1, 2), (7, 3)] {
            let fx = SyntheticLockEffects()
            let window = UIWindow(frame: .zero)
            let manager = BearyAppLockManager(effects: fx)
            manager.connect(UUID(), to: window) { true }
            manager.activate(on: window)
            let old = try XCTUnwrap(fx.prompts.first)
            fx.id = id
            fx.generation = generation
            manager.retireStaleAuthentication()
            manager.retry()
            let retry = try XCTUnwrap(fx.prompts.last)
            XCTAssertFalse(retry.context === old.context)
            manager.retireStaleAuthentication()
            old.reply(true)
            XCTAssertTrue(manager.isLocked)
            retry.reply(true)
            XCTAssertFalse(manager.isLocked)
            XCTAssertEqual(fx.unlocks, 1)
        }
    }

    @MainActor
    func testUnknownChangedOrReplacedOwnerCannotBorrowGrace() throws {
        let cases: [(Int?, Int)] = [(nil, 1), (8, 1), (7, 2), (-1, 2)]
        for (id, generation) in cases {
            let fx = SyntheticLockEffects()
            let a = UIWindow(frame: .zero)
            let b = UIWindow(frame: .zero)
            let manager = try start(fx, on: a)
            fx.id = id
            fx.generation = generation
            manager.connect(UUID(), to: b) { true }
            XCTAssertTrue(manager.isLocked)
            XCTAssertFalse(manager.isColdLocked)
        }
    }

    @MainActor
    func testGuestReconnectOwnerChangeBeforeActivationAndNewProcess() throws {
        let fx = SyntheticLockEffects()
        fx.id = -1
        let a = UIWindow(frame: .zero)
        let b = UIWindow(frame: .zero)
        let manager = try start(fx, on: a)
        manager.connect(UUID(), to: b) { true }
        manager.enterForeground(on: b)
        XCTAssertFalse(manager.isLocked)
        fx.id = 23
        fx.generation += 1
        manager.activate(on: b)
        XCTAssertTrue(manager.isLocked)
        XCTAssertFalse(manager.isColdLocked)
        let fresh = BearyAppLockManager(effects: fx)
        fresh.connect(UUID(), to: a) { true }
        XCTAssertTrue(fresh.isColdLocked)
    }

    @MainActor
    func testUnresolvedOwnerMayUseDeviceButCannotTransferItsGrace() throws {
        let fx = SyntheticLockEffects()
        fx.id = nil
        let a = UIWindow(frame: .zero)
        let b = UIWindow(frame: .zero)
        let manager = try start(fx, on: a)
        manager.connect(UUID(), to: b) { true }
        XCTAssertTrue(manager.isLocked)
        XCTAssertFalse(manager.isColdLocked)
    }

    @MainActor
    func testDelayedLogoutReplyCannotWinEvenBeforeCancellationNotice() throws {
        let fx = SyntheticLockEffects()
        let window = UIWindow(frame: .zero)
        let manager = BearyAppLockManager(effects: fx)
        manager.connect(UUID(), to: window) { true }
        manager.activate(on: window)
        let prompt = try XCTUnwrap(fx.prompts.first)
        manager.resign(on: window)
        prompt.reply(true)
        fx.generation += 1
        manager.activate(on: window)
        XCTAssertTrue(manager.isLocked)
        XCTAssertEqual(fx.prompts.count, 1)
        XCTAssertEqual(fx.unlocks, 0)
    }

    @MainActor
    func testDisabledAndStaleConnectionNeverPrompt() throws {
        let fx = SyntheticLockEffects()
        fx.enabled = false
        let window = UIWindow(frame: .zero)
        let manager = BearyAppLockManager(effects: fx)
        manager.connect(UUID(), to: window) { true }
        manager.activate(on: window)
        XCTAssertFalse(manager.isLocked)
        XCTAssertEqual(fx.redactions, 0)
        XCTAssertTrue(fx.prompts.isEmpty)
        fx.enabled = true
        let b = UIWindow(frame: .zero)
        manager.connect(UUID(), to: b) { true }
        XCTAssertFalse(manager.isLocked)
        fx.generation += 1
        var current = true
        manager.connect(UUID(), to: window) { current }
        manager.activate(on: window)
        let prompt = try XCTUnwrap(fx.prompts.last)
        current = false
        prompt.reply(true)
        XCTAssertTrue(manager.isLocked)
    }
}
