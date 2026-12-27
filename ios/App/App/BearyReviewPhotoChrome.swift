import UIKit

/// Only attached by the review album and its contact sheet. The original viewer keeps its
/// full-screen geometry (including live/tiled images), gesture arbitration and transitions.
@MainActor
final class BearyReviewPhotoChrome: NSObject {
    private let top = UIView()
    private let foot = UIView()
    private let heading = UIStackView()
    private let date = UILabel()
    private let name = UILabel()
    private let previous = BearyHit44Button(type: .custom)
    private let next = BearyHit44Button(type: .custom)
    private weak var viewer: BearyEntryImageViewerViewController?
    var views: [UIView] { [top, foot, previous, next] }

    init(_ viewer: BearyEntryImageViewerViewController, canvas: UIView) {
        super.init()
        self.viewer = viewer
        viewer.dismissScrimView.backgroundColor = BearyReviewPaper.page
        viewer.dismissScrimView.alpha = 1
        viewer.placeholderView.backgroundColor = BearyReviewPaper.page
        viewer.counterLabel.textColor = BearyColors.ink
        viewer.loadingSpinner.setBright(false)
        viewer.loadMoreSpinner.color = BearyColors.gray
        viewer.loadMoreLabel.textColor = BearyColors.gray
        viewer.retryButton.setTitleColor(BearyColors.ink, for: .normal)
        viewer.closeButton.setImage(BearyIconImages.image(named: "icon_close", pointSize: 24), for: .normal)
        viewer.closeButton.tintColor = BearyColors.ink
        viewer.closeButton.accessibilityLabel = NSLocalizedString("common.close", comment: "")
        let read = viewer.viewEntryButton
        read.backgroundColor = .clear
        read.setTitleColor(BearyColors.ink, for: .normal)
        read.setTitleColor(BearyColors.gray, for: .disabled)
        read.contentEdgeInsets = .zero
        read.titleLabel?.numberOfLines = 2
        read.titleLabel?.textAlignment = .center
        viewer.dotsStack.isHidden = true
        for region in [top, foot] {
            BearyReviewViewerPolicy.clearOverlay(region)
            region.translatesAutoresizingMaskIntoConstraints = false
            canvas.insertSubview(region, belowSubview: viewer.counterLabel)
            NSLayoutConstraint.activate([
                region.leadingAnchor.constraint(equalTo: canvas.leadingAnchor),
                region.trailingAnchor.constraint(equalTo: canvas.trailingAnchor),
            ])
        }
        for link in [previous, next] {
            link.translatesAutoresizingMaskIntoConstraints = false
            link.tintColor = BearyColors.ink
            let icon = link === previous ? "icon_arrow_left" : "icon_arrow_right"
            link.setImage(BearyIconImages.image(named: icon, pointSize: 24), for: .normal)
            link.addTarget(self, action: #selector(turn(_:)), for: .touchUpInside)
            link.bearyAddPressFeedback()
            canvas.addSubview(link)
            NSLayoutConstraint.activate([
                link.centerYAnchor.constraint(equalTo: read.centerYAnchor),
                link.widthAnchor.constraint(equalToConstant: 44),
                link.heightAnchor.constraint(equalToConstant: 44),
            ])
        }
        heading.translatesAutoresizingMaskIntoConstraints = false
        heading.axis = .vertical
        heading.spacing = BearySpace.xs
        for line in [date, name] {
            line.adjustsFontForContentSizeCategory = true
            line.numberOfLines = 1
            line.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
            heading.addArrangedSubview(line)
        }
        date.textColor = BearyColors.gray
        date.font = BearyDynamicType.captionFont()
        name.font = BearyDynamicType.reviewExcerptTitleFont()
        name.accessibilityTraits = .header
        name.textColor = BearyColors.ink
        top.addSubview(heading)
        // A narrow halo follows the glyphs instead of painting a strip over a tall print.
        for mark in [date, name, viewer.counterLabel, viewer.closeButton, read, previous, next, viewer.loadMoreLabel] as [UIView] {
            mark.layer.shadowOffset = .zero
            mark.layer.shadowOpacity = 0.94
            mark.layer.shadowRadius = 1.6
            mark.layer.shadowColor = BearyReviewPaper.page.resolvedColor(with: canvas.traitCollection).cgColor
        }
        let width = heading.widthAnchor.constraint(equalTo: canvas.safeAreaLayoutGuide.widthAnchor, constant: -2 * BearySpace.lg)
        width.priority = .defaultHigh
        let counter = viewer.counterLabel
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: canvas.topAnchor),
            heading.topAnchor.constraint(equalTo: viewer.closeButton.bottomAnchor, constant: BearySpace.xs),
            heading.centerXAnchor.constraint(equalTo: canvas.safeAreaLayoutGuide.centerXAnchor),
            heading.widthAnchor.constraint(lessThanOrEqualToConstant: BearyDesktop.columnWidth),
            heading.widthAnchor.constraint(lessThanOrEqualTo: canvas.safeAreaLayoutGuide.widthAnchor, constant: -2 * BearySpace.lg),
            width,
            top.bottomAnchor.constraint(equalTo: heading.bottomAnchor, constant: BearySpace.md),
            top.bottomAnchor.constraint(greaterThanOrEqualTo: counter.bottomAnchor, constant: BearySpace.sm),
            foot.topAnchor.constraint(equalTo: read.topAnchor, constant: -BearySpace.sm),
            foot.bottomAnchor.constraint(equalTo: canvas.bottomAnchor),
            previous.leadingAnchor.constraint(equalTo: heading.leadingAnchor),
            next.trailingAnchor.constraint(equalTo: heading.trailingAnchor),
            read.leadingAnchor.constraint(greaterThanOrEqualTo: previous.trailingAnchor, constant: BearySpace.xs),
            read.trailingAnchor.constraint(lessThanOrEqualTo: next.leadingAnchor, constant: -BearySpace.xs),
            counter.leadingAnchor.constraint(greaterThanOrEqualTo: canvas.safeAreaLayoutGuide.leadingAnchor, constant: 60),
        ])
    }

    func owns(_ point: CGPoint) -> Bool {
        [previous, next].contains { !$0.isHidden && $0.alpha > 0 && $0.frame.contains(point) }
    }

    @objc private func turn(_ sender: UIButton) {
        guard let viewer, viewer.profileIsCurrent, !viewer.isNavigating,
              viewer.profilePages != nil, !sender.isHidden, sender.isEnabled, !viewer.imageKeys.isEmpty else { return }
        viewer.navigate(direction: sender === previous ? -1 : 1)
    }

    func clear() {
        date.text = nil
        name.text = nil
        heading.isHidden = true
        for link in [previous, next] { link.isHidden = true }
    }

    func update() {
        guard let viewer, viewer.profileIsCurrent, let pages = viewer.profilePages,
              pages.ids.indices.contains(viewer.currentIndex) else { clear(); return }
        let index = viewer.currentIndex
        let count = pages.ids.count
        for link in [previous, next] {
            link.isEnabled = !viewer.isNavigating
            link.isHidden = false
            switch BearyReviewViewerPolicy.turn(index: index, count: count, forward: link === next,
                                              more: viewer.hasMorePages || viewer.isRequestingMorePages) {
            case .none:
                link.isHidden = true
                link.accessibilityLabel = nil
            case .more:
                link.isEnabled = link.isEnabled && !viewer.isRequestingMorePages
                if viewer.isRequestingMorePages {
                    link.accessibilityLabel = NSLocalizedString("photowall.loading_more", comment: "")
                } else if viewer.loadMoreFailed {
                    link.accessibilityLabel = NSLocalizedString("photowall.load_more_failed", comment: "")
                } else {
                    link.accessibilityLabel = NSLocalizedString("profile.photos.more", comment: "")
                }
            case let .page(goal):
                link.accessibilityLabel = String(format: NSLocalizedString("detail.image_counter_accessibility", comment: ""),
                                                  goal + 1, count)
            }
        }
        let compact = viewer.view.bounds.height < 480 || !viewer.loadMoreStack.isHidden
        guard !compact, let visible = viewer.currentPhotoIdentity,
              let id = viewer.profileID(entryId: visible.entryId, imageKey: visible.imageKey),
              let row = viewer.reviewPhotoRead?(id), row.id == id.entryId, row.isContentExposable,
              viewer.profileIsCurrent else {
            date.text = nil
            name.text = nil
            heading.isHidden = true
            return
        }
        let zone = row.diaryCalendar.timeZone
        date.text = row.createdAt.flatMap { ms -> String? in
            guard ms > 0 else { return nil }
            let instant = Date(millisecondsSince1970: ms)
            return BearyLocalizedDate.yearMonthDayString(from: instant, timeZone: zone) + "   "
                + BearyLocalizedDate.timeStringPadded(from: instant, timeZone: zone)
        }
        name.text = row.title?.trimmed
        name.isHidden = (name.text ?? "").isEmpty
        date.isHidden = date.text == nil
        heading.isHidden = name.isHidden && date.isHidden
    }
}
