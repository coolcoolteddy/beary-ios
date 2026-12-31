import UIKit

/// The chrome container retains this driver. The search controller remains
/// owned by the existing route and is not activated until the gesture commits.
@MainActor
final class BearySearchPull: NSObject, UIGestureRecognizerDelegate {
    private weak var host: BearyChromeViewController?
    private weak var table: UITableView?
    private weak var pane: UIView?
    private var restore: (() -> Void)?
    private var animator: UIViewPropertyAnimator?
    private var width: CGFloat = 0
    private var sign: CGFloat = 1
    private var generation = 0
    private var inFlight = false
    private lazy var pan = UIPanGestureRecognizer(target: self, action: #selector(move(_:)))

    init(host: BearyChromeViewController, table: UITableView) {
        self.host = host
        self.table = table
        super.init()
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        table.addGestureRecognizer(pan)
        table.panGestureRecognizer.require(toFail: pan)
        for name in [UIApplication.willResignActiveNotification, UIAccessibility.reduceMotionStatusDidChangeNotification,
                     .bearyLocalEntriesDidChange, .bearyUserDidChange,
            BearyAPI.authEpochDidChange, // local-first: allow Observe local session invalidation only, no request.
            .bearyPeoplePrivacySourcesDidChange,
                     BearyLocalClearDurableState.didBeginNotification, .bearyLocalDataDidClear] {
            NotificationCenter.default.addObserver(self, selector: #selector(cancelPull), name: name, object: nil)
        }
    }

    @objc private nonisolated func cancelPull() {
        if Thread.isMainThread { MainActor.assumeIsolated { interrupt() } }
        else { DispatchQueue.main.async { [weak self] in self?.interrupt() } }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let table, !inFlight, !table.isEditing else { return false }
        var node = touch.view
        while let view = node, view !== table {
            if view is UITableViewCell || view is UIControl || view is UIScrollView || view is BearyCalendarCardView { return false }
            node = view.superview
        }
        let x = touch.location(in: table).x
        return x > 28 && x < table.bounds.width - 28
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let host, let table, host.currentPage == .timeline,
              host.presentedViewController == nil, host.splitComposerVC == nil,
              host.timelineDrawerVC?.isOpen != true, !table.isDecelerating,
              !BearyBatchSelectController.isAnyActive, !table.isDragging, !inFlight else { return false }
        sign = table.effectiveUserInterfaceLayoutDirection == .rightToLeft ? -1 : 1
        let v = pan.velocity(in: table)
        return -v.x * sign > max(50, abs(v.y) * 1.6)
    }

    func interrupt() {
        guard inFlight else { return }
        generation += 1
        animator?.stopAnimation(true)
        animator = nil
        restore?()
        restore = nil
        pane = nil
        inFlight = false
    }

    @objc private func move(_ sender: UIPanGestureRecognizer) {
        guard let host, let table, host.currentPage == .timeline else { interrupt(); return }
        let stationary: UIView = host.view
        if sender.state == .began {
            width = table.bounds.width
            guard width > 0 else { return }
            inFlight = true
            if !UIAccessibility.isReduceMotionEnabled && !BearyDesktop.isSplitLayout(host.view.bounds.width) {
                let search = host.ensureSearchVC()
                search.clearRetainedSearchDisplayIfOwnerChanged()
                guard let shell = search.view, shell.isHidden else { interrupt(); return }
                stationary.layoutIfNeeded()
                let oldScroll = search.scrollView.isHidden
                let oldBox = search.searchBoxView.isHidden
                let oldAX = shell.accessibilityElementsHidden
                let oldTouch = shell.isUserInteractionEnabled
                // Move the actual navigation surface, but keep previous search
                // results and populated queries private until route admission.
                search.scrollView.isHidden = true
                if search.searchField.hasText { search.searchBoxView.isHidden = true }
                shell.isUserInteractionEnabled = false
                shell.accessibilityElementsHidden = true
                shell.transform = CGAffineTransform(translationX: sign * width, y: 0)
                host.view.bringSubviewToFront(shell)
                host.bringChromeToFront()
                if let pad = host.bottomBlurPad, pad.superview === host.view {
                    host.view.insertSubview(shell, belowSubview: pad)
                }
                shell.isHidden = false
                restore = { [weak search, weak shell] in
                    shell?.isHidden = true
                    shell?.transform = .identity
                    shell?.accessibilityElementsHidden = oldAX
                    shell?.isUserInteractionEnabled = oldTouch
                    search?.scrollView.isHidden = oldScroll
                    search?.searchBoxView.isHidden = oldBox
                }
                pane = shell
            }
        }
        guard inFlight, table.bounds.width == width else { interrupt(); return }
        let distance = min(width, max(0, -sign * sender.translation(in: stationary).x))
        switch sender.state {
        case .began, .changed:
            pane?.transform = CGAffineTransform(translationX: sign * (width - distance), y: 0)
        case .ended, .cancelled, .failed:
            let speed = -sign * sender.velocity(in: stationary).x
            let commit = sender.state == .ended && speed > -450 &&
                (distance > width * 0.3 || (distance > width * 0.06 && speed > 550))
            let run = generation
            let finish = { [weak self] in
                guard let self, self.generation == run else { return }
                self.animator = nil
                self.interrupt()
                if commit, let host = self.host, host.currentPage == .timeline,
                   host.presentedViewController == nil, self.table?.bounds.width == self.width {
                    host.showPage(.search)
                }
            }
            guard let pane else { finish(); return }
            let target = commit ? CGFloat.zero : sign * width
            let animation = UIViewPropertyAnimator(duration: BearyMotion.micro, curve: .easeOut) {
                pane.transform = CGAffineTransform(translationX: target, y: 0)
            }
            animator = animation
            animation.addCompletion { _ in finish() }
            animation.startAnimation()
        default: break
        }
    }
}
