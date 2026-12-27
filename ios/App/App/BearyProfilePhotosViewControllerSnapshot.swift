import UIKit

// O-2 拆分：快照与状态文案（自 BearyProfilePhotosViewController.swift 纯搬移，零行为变化）

extension BearyProfilePhotosViewController {

    func updatePhotosStatusLabel() {
        let text: String?
        if photosFromCache, photosRefreshFailed {
            text = NSLocalizedString("common.showing_previous_content", comment: "")
        } else {
            text = nil
        }
        if let text = text {
            photosStatusLabel.text = text
            photosStatusHeightConstraint?.constant = 20
        } else {
            photosStatusLabel.text = nil
            photosStatusHeightConstraint?.constant = 0
        }
    }

    func savePhotosSnapshotIfNeeded() {
        guard photoSourceIsCurrent, ownProfileValue, let accountId = SessionManager.shared.currentUser?.id,
              let authorId = authorIdValue, authorId == accountId, !photosValue.isEmpty else { return }
        let capped = Array(photosValue.prefix(BearyProfilePhotosCache.snapshotPhotoLimit))
        let items = capped.compactMap { photo -> BearyProfilePhotosCache.PhotoIndexItem? in
            guard let entryId = photo.entry.id, !entryId.isEmpty else { return nil }
            return BearyProfilePhotosCache.PhotoIndexItem(entryId: entryId, imageKey: photo.imageKey)
        }
        guard !items.isEmpty else { return }
        var seenIds = Set<String>()
        var entries: [Entry] = []
        for photo in capped {
            guard let entryId = photo.entry.id, !entryId.isEmpty, !seenIds.contains(entryId) else { continue }
            seenIds.insert(entryId)
            entries.append(photo.entry)
        }
        BearyProfilePhotosCache.save(
            accountId: accountId,
            sessionGeneration: SessionManager.shared.currentSessionGeneration,
            authorId: authorId,
            items: items,
            entries: entries,
            hasMore: photosHasMore
        )
    }

    // A cached row cannot prove visibility. Resolve its index against the
    // current source only, with no fallback to the persisted Entry payload.
    func restoreCachedPhotosIfNeeded() {
        guard photoSourceIsCurrent, ownProfileValue, photosValue.isEmpty, !photosFreshConfirmed,
              let accountId = SessionManager.shared.currentUser?.id, authorIdValue == accountId,
              let refresh = onRefreshEntries else { return }
        let session = SessionManager.shared.currentSessionGeneration
        let generation = photosGeneration
        BearyProfilePhotosCache.load(accountId: accountId, sessionGeneration: session, authorId: accountId) { [weak self] snap in
            guard let self, let snap, !self.photosFreshConfirmed, self.photosValue.isEmpty,
                  self.photoSourceIsCurrent, generation == self.photosGeneration,
                  SessionManager.shared.currentSessionGeneration == session,
                  let fresh = refresh(), fresh.source.isCurrent, fresh.source.owner == self.openingSource.owner else { return }
            let current = BearyProfileViewController.profilePhotoItems(
                from: fresh.entries, proof: fresh.source.proof,
                isOwnProfile: true, isMutualFriend: self.currentMutualFriend)
            guard !snap.items.isEmpty, current.count >= snap.items.count,
                  zip(current, snap.items).allSatisfy({ item, saved in
                      item.id.entryId == saved.entryId && item.imageKey == saved.imageKey
                  }) else { return }
            self.refreshFromPhotoSource()
        }
    }
}
