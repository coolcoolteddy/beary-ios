import UIKit

/// A presented review of an immutable collection can only live as long as its opening read.
/// Annual chapters share their opening proof. Other views may pass a ticket without content.
@MainActor
final class BearyReviewPresentation: NSObject {
    private weak var root: UIViewController?
    private let ticket: BearyProfilePhotoSource
    private let annual: Bool
    private var retired = false
    private var covers: [UIView] = []
    var onRetire: (() -> Void)?
    var onReportRetire: (() -> Void)?
    private var obscured: [(UIView, Bool)] = []

    static func clearOwnedContent(_ canvas: UIView?) {
        guard let canvas else { return }
        BearyReviewHandoff.neutralize(canvas) { element in
            if let retry = element as? BearyFeedRetryButton {
                retry.targetImageView?.bearySetImage(url: nil)
                retry.retryURL = nil
                retry.retryOnSuccess = nil
                retry.targetImageView = nil
            }
        }
        canvas.subviews.forEach { $0.removeFromSuperview() }
        canvas.backgroundColor = BearyReviewPaper.page
    }

    var current: Bool { !retired && ticket.isCurrent && (!annual || ticket.proof?.annualRows != nil) }

    /// Sharing requires this report's original full proof, including at the destination request.
    var canShareAnnualReport: Bool {
        annual && UIApplication.shared.applicationState == .active
            && !BearyAppLockManager.shared.isLocked && current
    }

    init(_ root: UIViewController, source: BearyProfilePhotoSource, annual: Bool = false) {
        self.root = root
        self.annual = annual
        ticket = annual ? source : source.ticketOnly
        super.init()
        for name in BearyProfilePhotoSource.invalidations + [UIApplication.didBecomeActiveNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(check), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(obscure),
                                               name: UIApplication.willResignActiveNotification, object: nil)
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    @objc private func obscure() {
        var page = root
        while let visible = page {
            if let canvas = visible.viewIfLoaded, !covers.contains(where: { $0.superview === canvas }) {
                obscured.append((canvas, canvas.accessibilityElementsHidden))
                canvas.accessibilityElementsHidden = true
                let cover = UIView(frame: canvas.bounds)
                cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                cover.backgroundColor = BearyReviewPaper.page
                cover.accessibilityViewIsModal = true
                canvas.addSubview(cover)
                covers.append(cover)
            }
            page = visible.presentedViewController
        }
    }

    @objc func check() {
        guard current else {
            let first = !retired
            retired = true
            obscure()
            if first {
                onReportRetire?()
                onRetire?()
                onReportRetire = nil
                onRetire = nil
            }
            // The highest presenter can dismiss the whole nested report, including any word sheet.
            if let root, !root.isBeingPresented, !root.isBeingDismissed,
               let parent = root.presentingViewController, parent.presentedViewController === root {
                parent.dismiss(animated: false)
            }
            return
        }
        guard UIApplication.shared.applicationState == .active else { return }
        obscured.forEach { $0.0.accessibilityElementsHidden = $0.1 }
        obscured.removeAll()
        covers.forEach { $0.removeFromSuperview() }
        covers.removeAll()
    }
}
