import UIKit

extension BearyProfilePhotosViewController {
    func flatIndex(for indexPath: IndexPath) -> Int? {
        presentation.flatIndex(section: indexPath.section, item: indexPath.item)
    }

    func indexPath(forFlatIndex flat: Int) -> IndexPath? {
        guard let path = presentation.position(of: flat) else { return nil }
        return IndexPath(item: path.item, section: path.section)
    }

    func currentPhotoEntry(_ id: BearyProfilePhotoID) -> Entry? {
        guard photoSourceIsCurrent, presentation.pages.index(of: id) != nil else { return nil }
        // Read the current diary again, including any metadata-only edit.
        let entries: [Entry]
        if parentEntryIDs.contains(id.entryId), let refresh = onRefreshEntries {
            guard let fresh = refresh(), fresh.source.isCurrent, fresh.source.owner == openingSource.owner,
                  fresh.source === photoSource else { return nil }
            entries = fresh.entries.filter { $0.id == id.entryId }
        } else {
            entries = diaryEntriesValue.filter { $0.id == id.entryId }
        }
        guard entries.count == 1, let candidate = entries.first,
              let entry = photoSource?.proof?.entry(candidate),
              BearyProfileViewController.isProfileDiaryDisplayable(
                entry: entry, isOwnProfile: ownProfileValue, isMutualFriend: currentMutualFriend),
              BearyProfilePhotoItem.items(in: [entry]).contains(where: { $0.id == id }) else { return nil }
        return entry
    }

    func presentLightbox(id: BearyProfilePhotoID, originFrame: CGRect?, thumbnail: UIImage?) {
        let pages = presentation.pages
        guard presentedViewController == nil, let startIndex = pages.index(of: id),
              currentPhotoEntry(id) != nil, let source = photoSource?.ticketOnly else { return }
        presentImageViewer(imageKeys: pages.imageKeys, startIndex: startIndex, entryIds: pages.entryIds,
                           thumbnail: thumbnail, originFrame: originFrame, originCornerRadius: BearyCorners.small) { [weak self] viewer in
            guard let self else { return }
            self.presentedViewer = viewer
            viewer.profilePages = pages
            viewer.profileSourceIsCurrent = { [weak self] in source.isCurrent && self?.photoSourceIsCurrent == true }
            viewer.reviewPhotoRead = { [weak self, weak viewer] id in
                guard let self, let viewer, self.presentedViewer === viewer,
                      source.isCurrent else { return nil }
                return self.currentPhotoEntry(id)
            }
            viewer.hasMorePages = self.photosHasMore
            viewer.onRequestMorePages = { [weak self] in self?.requestNextPageFromLightbox() }
            viewer.dismissOriginKeyProvider = { [weak self, weak viewer] entryId, imageKey in
                guard let self, let viewer, self.presentedViewer === viewer,
                      let id = viewer.profileID(entryId: entryId, imageKey: imageKey),
                      self.currentPhotoEntry(id) != nil, let index = self.presentation.pages.index(of: id),
                      let path = self.indexPath(forFlatIndex: index) else { return nil }
                self.collectionView.layoutIfNeeded()
                guard let cell = self.collectionView.cellForItem(at: path) as? BearyProfilePhotoCell,
                      cell.configuredPhotoID == id, cell.configuredImageKey == imageKey else { return nil }
                let frame = cell.printFrame
                let visible = self.collectionView.convert(self.collectionView.bounds, to: nil)
                guard visible.insetBy(dx: -0.5, dy: -0.5).contains(frame) else { return nil }
                return (frame: frame, element: cell.printOrigin)
            }
            viewer.onViewEntryAtKey = { [weak self, weak viewer] entryId, imageKey in
                guard let self, let viewer, self.presentedViewer === viewer,
                      let id = viewer.profileID(entryId: entryId, imageKey: imageKey),
                      self.currentPhotoEntry(id) != nil else { return }
                let generation = self.photosGeneration
                viewer.dismiss(animated: BearyMotion.animated(true)) { [weak self] in
                    guard let self, let entry = id.resolve(
                        request: generation, current: self.photosGeneration, sourceIsCurrent: source.isCurrent,
                        lookup: { self.currentPhotoEntry(id) }) else { return }
                    self.detailPhotoID = id
                    self.onOpenEntry?(entry)
                }
            }
        }
    }

    @objc func backButtonTapped() {
        dismiss(animated: BearyMotion.animated(true), completion: nil)
    }
}
