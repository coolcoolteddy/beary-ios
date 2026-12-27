import UIKit

extension BearyProfileViewController {
    func presentReviewPeople(_ person: BearyPerson?) {
        guard presentedViewController == nil, viewIfLoaded?.window != nil else { return }
        let list = BearyPeopleListViewController()
        list.reviewOwner = self
        let nav = UINavigationController(rootViewController: list)
        nav.modalPresentationStyle = .fullScreen
        if let person {
            guard let proof = liveLeafExposure, proof.scope.isCurrent(),
                  BearyPeopleStore.displayedPeople(in: proof).contains(person) else { return }
            let album = BearyPersonDetailViewController(person: person)
            album.reviewOwner = self
            nav.setViewControllers([list, album], animated: false)
        }
        present(nav, animated: BearyMotion.animated(true))
    }
}

extension BearyPersonDetailViewController {
    /// Never extend a person's permitted set to every use of the same bitmap.
    /// People supplies entry + key; only the profile's verified ordered media supplies occurrences.
    func openReviewPrint(_ id: BearyProfilePhotoID, imageView: UIImageView, stamp: BearyPeopleStore.PresentationStamp) {
        guard let owner = reviewOwner, owner.photoSourceIsCurrent, navigationController?.topViewController === self,
              let ticket = owner.photoSource?.ticketOnly, stamp.isFullyCurrent(), acceptsReviewPrint(id, stamp: stamp),
              presentedViewController == nil, let photo = imageView.image else { return }
        guard let book = reviewBook, book.revision == owner.reviewPhotoRevision else { return }
        let revision = book.revision
        let pages = book.pages
        guard let start = pages.index(of: id), stamp.isFullyCurrent(), ticket.isCurrent else { return }
        let generation = owner.modulesGeneration
        let current = { [weak self, weak owner] in
            guard let self, let owner, self.reviewOwner === owner else { return false }
            return owner.modulesGeneration == generation && owner.reviewPhotoRevision == revision && ticket.isCurrent && owner.photoSourceIsCurrent
                && self.acceptsReviewPrint(id, stamp: stamp)
        }
        presentImageViewer(imageKeys: pages.imageKeys, startIndex: start, entryIds: pages.entryIds,
                           thumbnail: photo, originFrame: imageView.convert(imageView.bounds, to: nil),
                           originCornerRadius: imageView.layer.cornerRadius) { [weak self] viewer in
            guard let self else { viewer.profileSourceIsCurrent = { false }; return }
            self.reviewViewer = viewer
            owner.reviewPeopleMedia.register { [weak viewer] in viewer?.retireProfilePages() }
            viewer.profilePages = pages
            viewer.profileSourceIsCurrent = current
            let read: (BearyProfilePhotoID) -> Entry? = { [weak self, weak owner] selected in
                guard current(), let self, let owner, pages.index(of: selected) != nil,
                      self.acceptsReviewPrint(selected, stamp: stamp),
                      let projection = owner.reviewIndex, projection.revision == revision,
                      let offset = projection.offsets[selected], projection.pages.matches(selected, at: offset),
                      projection.items.indices.contains(offset),
                      let row = owner.photoSource?.proof?.entry(projection.items[offset].entry), row.id == selected.entryId,
                      row.isContentExposable, current() else { return nil }
                return row
            }
            viewer.reviewPhotoRead = read
            viewer.dismissOriginKeyProvider = { [weak self, weak viewer, weak imageView] entry, key in
                guard let self, let viewer, self.reviewViewer === viewer,
                      let keyID = viewer.profileID(entryId: entry, imageKey: key), keyID == id,
                      read(id) != nil, let imageView, imageView.window != nil,
                      let scroller = imageView.superview as? UIScrollView,
                      scroller.bounds.contains(imageView.frame) else { return nil }
                return (frame: imageView.convert(imageView.bounds, to: nil), element: imageView)
            }
            viewer.onViewEntryAtKey = { [weak self, weak viewer] entry, key in
                guard let self, let viewer, self.reviewViewer === viewer,
                      let selected = viewer.profileID(entryId: entry, imageKey: key),
                      read(selected) != nil else { return }
                viewer.dismiss(animated: BearyMotion.animated(true)) { [weak self] in
                    guard let self, self.navigationController?.topViewController === self,
                          self.presentedViewController == nil, let row = read(selected) else { return }
                    self.reviewOwner?.onOpenEntry?(row)
                }
            }
        }
    }
}

extension BearyReviewPaper {
    static func center(_ table: UITableView, in canvas: UIView) {
        let safe = canvas.safeAreaLayoutGuide
        let width = table.widthAnchor.constraint(equalTo: safe.widthAnchor)
        width.priority = .defaultHigh
        NSLayoutConstraint.activate([
            table.widthAnchor.constraint(lessThanOrEqualTo: safe.widthAnchor),
            table.widthAnchor.constraint(lessThanOrEqualToConstant: BearyDesktop.columnWidth),
            table.centerXAnchor.constraint(equalTo: safe.centerXAnchor), width,
            table.topAnchor.constraint(equalTo: safe.topAnchor),
            table.bottomAnchor.constraint(equalTo: canvas.bottomAnchor),
        ])
    }
}
