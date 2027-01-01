import UIKit
import LocalAuthentication

/// The app has one current connection. A window may outlive that connection.
/// Keep its cover in place, but retire its authority to finish authentication.
@MainActor
final class BearyAppLockScene {
    private(set) weak var window: UIWindow?
    private(set) var connection: UUID?
    private let owner: @MainActor () -> BearyAppLockOwner
    private(set) var attemptOwner: BearyAppLockOwner?
    private weak var attemptOverlay: UIView?
    private var active = false
    var isActive: Bool { active }
    private var needsPrompt = false
    private var context: LAContext?
    private var deferred: (() -> Void)?

    init(owner: @escaping @MainActor () -> BearyAppLockOwner) {
        self.owner = owner
    }

    func connect(_ id: UUID, to window: UIWindow) {
        guard connection != id || self.window !== window else { return }
        background()
        connection = id
        self.window = window
    }

    func disconnect(_ id: UUID) {
        guard connection == id else { return }
        background()
        connection = nil
        window = nil
    }

    func cover(_ existing: UIView?, on window: UIWindow, make: () -> UIView) -> UIView {
        if let existing, existing.superview === window {
            existing.frame = window.bounds
            window.bringSubviewToFront(existing)
            return existing
        }
        cancelAttempt()
        // Transfer a pending lock, never restart an already issued prompt.
        if existing == nil { needsPrompt = true }
        let overlay = make()
        overlay.frame = window.bounds
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        window.addSubview(overlay)
        return overlay
    }

    func resign() { active = false }

    func background() {
        resign()
        cancelAttempt()
    }

    private func cancelAttempt() {
        deferred = nil
        let old = context
        context = nil
        attemptOwner = nil
        attemptOverlay = nil
        old?.invalidate()
    }

    func retireStaleAuthentication() {
        if let attemptOwner, attemptOwner != owner() { cancelAttempt() }
    }

    func activate() {
        retireStaleAuthentication()
        active = true
        let resume = deferred
        deferred = nil
        resume?()
    }

    func begin(on overlay: UIView, automatic: Bool) -> LAContext? {
        retireStaleAuthentication()
        guard active, let window, overlay.superview === window, context == nil,
              !automatic || needsPrompt else { return nil }
        needsPrompt = false
        let attempt = LAContext()
        attemptOwner = owner()
        attemptOverlay = overlay
        context = attempt
        return attempt
    }

    // System authentication may itself interrupt the scene. Deliver only after
    // activation, unless a real background transition or replacement intervened.
    func receive(_ attempt: LAContext, on overlay: UIView, deliver: @escaping () -> Void) {
        retireStaleAuthentication()
        guard context === attempt, attemptOverlay === overlay, deferred == nil else { return }
        let finish = { [weak self, weak overlay] in
            guard let self, self.context === attempt else { return }
            guard let window = self.window, overlay?.superview === window,
                  self.attemptOwner == self.owner() else {
                self.cancelAttempt()
                return
            }
            self.context = nil
            self.attemptOwner = nil
            self.attemptOverlay = nil
            deliver()
        }
        if active { finish() } else { deferred = finish }
    }

    // A departing window keeps its own shield through the switcher snapshot.
    private final class Shield: UIView {
        #if DEBUG
        var didUncover: (@MainActor () -> Void)?
        #endif
    }

    #if DEBUG
    static func observeReviewUncover(on window: UIWindow, shield: UIView, _ completion: @escaping @MainActor () -> Void) {
        guard let original = shield as? Shield, window.subviews.last === original, hasInstalledShield(on: window) else { return }
        original.didUncover = completion
    }
    #endif

    static func hasInstalledShield(on window: UIWindow) -> Bool {
        guard let shield = window.subviews.last as? Shield, shield.window === window else { return false }
        return !shield.isHidden && shield.alpha >= 0.99 && shield.frame.contains(window.bounds)
            && shield.isUserInteractionEnabled && shield.accessibilityViewIsModal
    }

    @discardableResult
    static func shield(on window: UIWindow, configure: (UIView) -> Void = { _ in }) -> UIView {
        if let existing = window.subviews.first(where: { $0 is Shield }) {
            window.bringSubviewToFront(existing)
            return existing
        }
        let shield = Shield(frame: window.bounds)
        shield.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        shield.accessibilityViewIsModal = true
        configure(shield)
        window.addSubview(shield)
        return shield
    }

    // Resolve the lock before removing the shield, including on active-only returns.
    func enterForeground(on window: UIWindow, resolveLock: () -> Void) {
        enterForeground(on: window, resolveLock: resolveLock, beforeUncover: {})
    }

    func enterForeground(on window: UIWindow, resolveLock: () -> Void, beforeUncover: () -> Void) {
        guard self.window === window, let id = connection else { return }
        let original = window.subviews.first { $0 is Shield }
        resolveLock()
        guard self.window === window, connection == id, let original, original.superview === window else { return }
        // A lock overlay or a replacement shield must never authorize Review work.
        if window.subviews.last === original, Self.hasInstalledShield(on: window) {
            beforeUncover()
        }
        guard self.window === window, connection == id, original.superview === window else { return }
        original.removeFromSuperview()
        #if DEBUG
        if let removed = original as? Shield, removed.superview == nil {
            let completion = removed.didUncover
            removed.didUncover = nil
            completion?()
        }
        #endif
    }
}

/// A local authority change retires a device prompt. Cloud availability and
/// request epochs are deliberately absent. An unresolved owner cannot lend grace.
struct BearyAppLockOwner: Equatable {
    let id: Int?
    let generation: Int
}

/// Read start admission mirrored only by the owning AppLock manager. The lock
/// never surrounds I/O, decoding, UIKit access or an arbitrary callback.
/// Revocation denies later stages, not a syscall already admitted to start.
final class BearyAppLockReadAuthority: @unchecked Sendable {
    struct Stamp: Equatable {
        let connection: UUID
        let owner: BearyAppLockOwner
        let epoch: UInt64
    }
    struct Permit {
        fileprivate let authority: BearyAppLockReadAuthority
        fileprivate let stamp: Stamp
        var isCurrent: Bool { authority.current(stamp) }
    }
    private let lock = NSLock()
    private var epoch: UInt64 = 0
    private var stamp: Stamp?

    fileprivate func revoke() -> Bool {
        lock.withLock { let had = stamp != nil; epoch &+= 1; stamp = nil; return had }
    }
    fileprivate func publish(connection: UUID, owner: BearyAppLockOwner) -> Bool {
        lock.withLock {
            guard owner.id != nil else { epoch &+= 1; stamp = nil; return false }
            if stamp?.connection == connection, stamp?.owner == owner { return false }
            epoch &+= 1
            stamp = Stamp(connection: connection, owner: owner, epoch: epoch)
            return true
        }
    }
    fileprivate func capture(connection: UUID, owner: BearyAppLockOwner) -> Permit? {
        lock.withLock {
            guard let stamp, stamp.connection == connection, stamp.owner == owner else { return nil }
            return Permit(authority: self, stamp: stamp)
        }
    }
    private func current(_ expected: Stamp) -> Bool {
        lock.withLock { stamp == expected }
    }
}

/// The hostless tests supply only synthetic inputs and effects. All lifecycle,
/// timing, ownership and authentication decisions live in the real manager.
protocol BearyAppLockEffects {
    var enabled: Bool { get }
    var graceSeconds: Int { get }
    @MainActor var owner: BearyAppLockOwner { get }
    @MainActor func isActive(_ window: UIWindow) -> Bool
    @MainActor func makeOverlay(for window: UIWindow) -> UIView
    @MainActor func installed(_ overlay: UIView, in window: UIWindow)
    @MainActor func redact()
    @MainActor func requestUnlock(_ attempt: LAContext, reply: @escaping @MainActor (Bool) -> Void)
    @MainActor func failed()
    @MainActor func unlocked(_ overlay: UIView, stillCurrent: @escaping @MainActor () -> Bool)
}

final class BearyAppLockManager {
    private let effects: BearyAppLockEffects
    private let now: () -> ContinuousClock.Instant
    private(set) var isColdLocked = false
    private var backgroundedAt: ContinuousClock.Instant?
    private var backgroundedAtDate: Date?
    private var lockOverlay: UIView?
    // The lock may still be fading after its logical state changes.
    private weak var departingOverlay: UIView?

    @MainActor func canPresentAgeSheet(on window: UIWindow) -> Bool {
        scene.isActive && scene.window === window && ownsConnection?() == true &&
            effects.isActive(window) && !isLocked && !isColdLocked &&
            (!effects.enabled || canContinue) && departingOverlay?.superview == nil &&
            !BearyAppLockScene.hasInstalledShield(on: window) &&
            !window.subviews.contains { $0.accessibilityViewIsModal }
    }
    private let privateReads = BearyAppLockReadAuthority()
    var isLocked: Bool { lockOverlay != nil }
    var onUnlocked: (() -> Void)?
    var onEveryUnlock: (() -> Void)?

    var widgetRedactAfterMs: Int? {
        guard effects.enabled else { return nil }
        if lockOverlay != nil { return 0 }
        guard let backgroundedAtDate else { return nil }
        let redactAt = backgroundedAtDate.addingTimeInterval(TimeInterval(effects.graceSeconds))
        return Int(redactAt.timeIntervalSince1970 * 1000)
    }

    @MainActor private lazy var scene = BearyAppLockScene { [effects = self.effects] in effects.owner }
    @MainActor private var ownsConnection: (() -> Bool)?
    @MainActor private var hasConnected = false
    @MainActor private var unlockedOwner: BearyAppLockOwner?
    @MainActor private var checkingReconnect = false

    init(effects: BearyAppLockEffects, now: @escaping () -> ContinuousClock.Instant = { ContinuousClock().now }) {
        self.effects = effects
        self.now = now
    }

    // Consumers clear their private projections synchronously on retirement.
    // A published event is merely a wakeup to sample the original source;
    // it carries no permission and is never sent by beforeUncover.
    static let didInstallLock = Notification.Name("bearyAppLockDidInstallLock")
    static let privateReadsRetired = Notification.Name("bearyAppLockPrivateReadsRetired")
    static let privateReadsActivated = Notification.Name("bearyAppLockPrivateReadsActivated")

    @MainActor private func revokePrivateReadState() {
        if privateReads.revoke() { BearyBroadcast.post(name: Self.privateReadsRetired, object: self) }
    }

    // Never grant a read from a background or replacement scene. Only real
    // lifecycle activation/unlock publishes a current permit.
    @MainActor private func publishPrivateReadState() {
        let owner = effects.owner
        guard owner.id != nil, !isLocked, scene.isActive, let connection = scene.connection,
              let window = scene.window, ownsConnection?() == true,
              effects.isActive(window), !effects.enabled || canContinue else {
            revokePrivateReadState(); return
        }
        if privateReads.publish(connection: connection, owner: owner) {
            BearyBroadcast.post(name: Self.privateReadsActivated, object: self)
        }
    }

    @MainActor func capturePrivateRead(on window: UIWindow, owner: BearyAppLockOwner) -> BearyAppLockReadAuthority.Permit? {
        guard !isLocked, scene.isActive, scene.window === window,
              let connection = scene.connection, ownsConnection?() == true,
              effects.isActive(window), effects.owner == owner,
              !effects.enabled || canContinue else { return nil }
        return privateReads.capture(connection: connection, owner: owner)
    }

    @MainActor
    func connect(_ id: UUID, to window: UIWindow, isCurrent: @escaping () -> Bool) {
        guard isCurrent() else { return }
        ownsConnection = isCurrent
        if scene.connection == id, scene.window === window {
            restoreCover(on: window)
            return
        }
        revokePrivateReadState()
        let cold = !hasConnected
        hasConnected = true
        scene.connect(id, to: window)
        checkingReconnect = !cold
        if isLocked {
            restoreCover(on: window)
        } else if !effects.enabled {
            // Enabling the setting already requires a device challenge.
            unlockedOwner = effects.owner
        } else if cold || !canContinue || expired {
            installLockIfNeeded(on: window, isColdStart: cold)
        }
        // A connection is not a foreground event. Never consume the timer here.
    }

    @MainActor
    private var canContinue: Bool {
        guard let unlockedOwner, unlockedOwner.id != nil else { return false }
        return unlockedOwner == effects.owner
    }

    @MainActor
    private var expired: Bool {
        guard let backgroundedAt else { return false }
        let elapsed = backgroundedAt.duration(to: now())
        return elapsed >= .seconds(effects.graceSeconds)
    }

    @MainActor
    func disconnect(_ id: UUID) {
        guard scene.connection == id else { return }
        revokePrivateReadState()
        scene.disconnect(id)
        ownsConnection = nil
        onUnlocked = nil
        onEveryUnlock = nil
    }

    @MainActor
    func resign(on window: UIWindow) {
        guard scene.window === window else { return }
        revokePrivateReadState()
        scene.resign()
    }

    @MainActor
    func activate(on window: UIWindow, beforeUncover: () -> Void = {}) {
        let connection = scene.connection
        enterForeground(on: window, beforeUncover: beforeUncover)
        guard scene.connection == connection, scene.window === window, ownsConnection?() == true else { return }
        checkingReconnect = false
        scene.activate()
        evaluateForUnlock(automatic: true)
        publishPrivateReadState()
    }

    @MainActor
    func noteEnteredBackground(on window: UIWindow) {
        guard scene.window === window else { return }
        revokePrivateReadState()
        scene.background()
        guard effects.enabled, !isLocked, backgroundedAt == nil else { return }
        backgroundedAt = now()
        backgroundedAtDate = Date()
        effects.redact()
    }

    @MainActor
    func enterForeground(on window: UIWindow, beforeUncover: () -> Void = {}) {
        guard ownsConnection?() == true else { return }
        scene.enterForeground(on: window) {
            let returning = checkingReconnect || backgroundedAt != nil
            let due = !isLocked && effects.enabled && (expired || (returning && !canContinue))
            // Consume only this foreground transaction's timer, before any
            // overlay or snapshot effect can reenter the lifecycle.
            backgroundedAt = nil
            backgroundedAtDate = nil
            if isLocked {
                restoreCover(on: window)
            } else if due {
                installLockIfNeeded(on: window, isColdStart: false)
            }
        } beforeUncover: {
            guard ownsConnection?() == true else { return }
            beforeUncover()
        }
    }

    @MainActor
    func restoreCover(on window: UIWindow) {
        guard scene.window === window, isLocked else { return }
        installLockIfNeeded(on: window, isColdStart: isColdLocked)
    }

    @MainActor
    private func installLockIfNeeded(on window: UIWindow, isColdStart: Bool) {
        let existing = lockOverlay
        guard existing != nil || effects.enabled else { return }
        revokePrivateReadState()
        if existing == nil { isColdLocked = isColdStart }
        let overlay = scene.cover(existing, on: window) { effects.makeOverlay(for: window) }
        guard overlay !== existing else { return }
        lockOverlay = overlay
        if existing == nil { BearyBroadcast.post(name: Self.didInstallLock, object: self) }
        if existing == nil { effects.redact() }
        let connection = scene.connection
        DispatchQueue.main.async { [weak self, weak overlay] in
            guard let self, let overlay, self.scene.connection == connection,
                  self.ownsConnection?() == true, self.lockOverlay === overlay, let owner = self.scene.window,
                  overlay.superview === owner else { return }
            self.effects.installed(overlay, in: owner)
        }
    }

    @MainActor
    func retireStaleAuthentication() {
        revokePrivateReadState()
        if isLocked { scene.retireStaleAuthentication() }
        else { publishPrivateReadState() }
    }

    @MainActor
    func retry() { evaluateForUnlock(automatic: false) }

    @MainActor
    private func evaluateForUnlock(automatic: Bool) {
        guard ownsConnection?() == true, let overlay = lockOverlay, let window = scene.window,
              effects.isActive(window),
              let attempt = scene.begin(on: overlay, automatic: automatic),
              let authority = scene.attemptOwner else { return }
        effects.requestUnlock(attempt) { [weak self, weak attempt, weak overlay] success in
            guard let self, let attempt, let overlay else { return }
            self.scene.receive(attempt, on: overlay) { [weak self, weak overlay] in
                guard let self, let overlay, self.lockOverlay === overlay,
                      self.ownsConnection?() == true, let owner = self.scene.window,
                      self.effects.isActive(owner) else { return }
                if success { self.unlock(overlay, authority: authority) } else { self.effects.failed() }
            }
        }
    }

    @MainActor
    private func unlock(_ overlay: UIView, authority: BearyAppLockOwner) {
        let callback = isColdLocked ? onUnlocked : nil
        let everyUnlock = onEveryUnlock
        departingOverlay = overlay
        let connection = scene.connection
        // Keep the authority that actually passed the challenge. Never mint a
        // grace period for a fresh identity by resampling after delivery.
        unlockedOwner = authority
        onUnlocked = nil
        isColdLocked = false
        lockOverlay = nil
        backgroundedAt = nil
        backgroundedAtDate = nil
        effects.unlocked(overlay) { [weak self] in
            guard let self, !self.isLocked, self.scene.connection == connection, self.ownsConnection?() == true,
                  let window = self.scene.window else { return false }
            return self.effects.isActive(window)
        }
        publishPrivateReadState()
        callback?()
        everyUnlock?()
    }
}
