import UIKit

/// An inert contact print. The entire line continues to open the authorized diary.
final class BearyReviewMapCell: UITableViewCell {
    private(set) var request = 0

    static func arrow() -> UIImageView {
        let image = UIImageView(image: BearyIconImages.image(named: "icon_chevron_right", pointSize: 16))
        image.tintColor = BearyColors.gray
        image.isAccessibilityElement = false
        image.contentMode = .center
        return image
    }

    func clearPrint() {
        request &+= 1
        (accessoryView as? UIImageView)?.image = nil
        accessoryType = .none
        accessoryView = Self.arrow()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        clearPrint()
        contentConfiguration = nil
    }
}

extension BearyDiaryMapViewController {
    func reviewMapConfiguration(for cell: UITableViewCell, group: Bool) -> UIListContentConfiguration {
        cell.backgroundColor = BearyReviewPaper.page
        cell.accessibilityTraits.insert(.button)
        var row = UIListContentConfiguration.subtitleCell()
        row.textProperties.font = group ? BearyDynamicType.cardTitleFont() : BearyDynamicType.reviewExcerptTitleFont()
        row.textProperties.color = BearyColors.ink
        row.textProperties.numberOfLines = group ? 0 : 3
        row.secondaryTextProperties.font = BearyDynamicType.secondaryFont()
        row.secondaryTextProperties.color = BearyColors.gray
        row.secondaryTextProperties.numberOfLines = 0
        row.textToSecondaryTextVerticalPadding = BearySpace.xs
        row.directionalLayoutMargins = NSDirectionalEdgeInsets(top: BearySpace.md, leading: BearySpace.lg,
                                                              bottom: BearySpace.md, trailing: BearySpace.lg)
        if group {
            row.image = BearyIconImages.image(named: "icon_location", pointSize: 24)
            row.imageProperties.tintColor = BearyColors.ink
            row.imageToTextPadding = BearySpace.md
        }
        return row
    }

    func withdrawReviewMapPrints() {
        guard isViewLoaded else { return }
        for case let cell as BearyReviewMapCell in tableView.visibleCells { cell.clearPrint() }
    }

    /// Borrow only a live, already presented print. A cold row stays a text link.
    /// No queued loader, cache access, background account recapture or decoding.
    func bindReviewMapPrint(to cell: BearyReviewMapCell, entry: Entry) {
        cell.clearPrint()
        guard !traitCollection.preferredContentSizeCategory.isAccessibilityCategory,
              let profile = mapSource.profile, profile.mapSource === mapSource,
              profile.photoSourceIsCurrent, profile.isOwnProfile,
              let ticket = profile.photoSource?.ticketOnly, ticket.isCurrent,
              let projected = mapSource.reviewEntry(entry),
              let current = profile.photoSource?.proof?.entry(projected),
              let entryID = current.id, let index = profile.reviewIndex,
              let id = index.firstByEntry[entryID], let offset = index.offsets[id],
              index.pages.matches(id, at: offset), let groupID = selectedGroup?.id else { return }
        let generation = profile.modulesGeneration
        let request = cell.request
        guard let image = profile.boundMapImage(id) else { return }
        let photo = BearyReviewMapCell.arrow()
        photo.frame = CGRect(x: 0, y: 0, width: 44, height: 44)
        photo.clipsToBounds = true
        photo.layer.cornerRadius = BearyCorners.small
        photo.contentMode = .scaleAspectFill
        BearyReviewHandoff.deliver(image, allowed: {
            cell.request == request && ticket.isCurrent && profile.photoSourceIsCurrent
                && profile.mapSource === self.mapSource && self.mapSource.isCurrent
                && profile.modulesGeneration == generation && profile.reviewPhotoRevision == index.revision
                && self.selectedGroup?.id == groupID && self.mapSource.reviewEntry(entry)?.id == entryID
        }) {
            photo.image = $0
            cell.accessoryView = photo
        }
    }
}

extension BearyProfileViewController {
    fileprivate func boundMapImage(_ id: BearyProfilePhotoID) -> UIImage? {
        // Three moment buttons or six footer buttons at most. The identity includes occurrence.
        if !reviewMoment.isHidden, !reviewMoment.photos.isHidden,
           let button = reviewMoment.photos.prints.first(where: { $0.photoID == id && !$0.isHidden && !$0.failed }) {
            return button.image(for: .normal)
        }
        guard let wall = cachedPhotosFooterView, !wall.isHidden, cachedPreviewIDs.contains(id) else { return nil }
        func image(in view: UIView) -> UIImage? {
            guard !view.isHidden else { return nil }
            if let button = view as? ProfilePhotoButton, button.photoID == id, !button.failed {
                return button.image(for: .normal)
            }
            for child in view.subviews {
                if let result = image(in: child) { return result }
            }
            return nil
        }
        return image(in: wall)
    }
}
