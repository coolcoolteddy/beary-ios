import UIKit

/// A read ticket for a profile projection. Never re-authorize an old row after
/// a clear, a local write, or two sessions with the same numeric account.
final class BearyProfilePhotoSource {
    let owner: BearyBookmarkProjection.Owner
    private let clear: BearyLocalClearDurableState.LocalMutationTicket?
    private let rows: BearyEntrySyncStore.RowSnapshot?
    let proof: BearyProfilePhotoProof?

    init() {
        owner = BearyBookmarkStore.currentOwner()
        clear = BearyLocalClearDurableState.captureLocalMutation()
        rows = BearyEntrySyncStore.RowSnapshot.capture()
        proof = nil
    }

    private init(ticket: BearyProfilePhotoSource, proof: BearyProfilePhotoProof?) {
        owner = ticket.owner
        clear = ticket.clear
        rows = ticket.rows
        self.proof = proof
    }

    /// Only the original main-thread ticket may accompany the background result.
    /// Recheck the session on main before exposing it. Never stamp a late read
    /// with a fresh owner, clear ticket or publication generation.
    func readingPrimary(for accountId: Int) -> BearyProfilePhotoSource {
        guard !Thread.isMainThread, owner.accountId == accountId, let rows,
              !BearyLocalClearDurableState.hasUnresolved,
              BearyLocalClearDurableState.acceptsLocalMutation(clear) else { return self }
        let proof = BearyProfilePhotoProof.read(accountId: accountId, rows: rows)
        return BearyProfilePhotoSource(ticket: self, proof: proof)
    }

    func readingAnnual(for accountId: Int) -> BearyProfilePhotoSource? {
        guard !Thread.isMainThread, accountId == owner.accountId, let rows,
              BearyLocalClearDurableState.acceptsLocalMutation(clear),
              let proof = BearyProfilePhotoProof.read(accountId: accountId, rows: rows, annual: true),
              rows.current(), BearyLocalClearDurableState.acceptsLocalMutation(clear) else { return nil }
        return BearyProfilePhotoSource(ticket: self, proof: proof)
    }

    #if DEBUG
    static func screenshot(_ seed: [Entry]) -> BearyProfilePhotoSource {
        BearyProfilePhotoSource(ticket: BearyProfilePhotoSource(),
                                proof: BearyProfilePhotoProof(primary: seed, blocked: []))
    }
    #endif

    // The opening owner outlives replacements. Do not retain an invalidated
    // primary corpus just to test whether the sheet may accept a fresh one.
    var ticketOnly: BearyProfilePhotoSource { BearyProfilePhotoSource(ticket: self, proof: nil) }

    var ownerIsCurrent: Bool {
        owner == BearyBookmarkStore.currentOwner()
            && (owner.accountId != BearySampleDiaries.guestAccountId || SessionManager.shared.isConfirmedLocalGuest)
            && !BearyLocalClearDurableState.hasUnresolved
            && BearyLocalClearDurableState.acceptsLocalMutation(clear)
    }

    var isCurrent: Bool { ownerIsCurrent && rows?.current() == true }

    // A derived cache write must drain with the original read's clear generation.
    func withCurrentRead(_ body: () -> Void) {
        _ = BearyLocalClearDurableState.withLocalMutation(clear) {
            guard isCurrent else { return }
            body()
        }
    }

    // Immutable identity-only authorization captured before worker enqueue.
    // The retained source has no diary payload or media bytes.
    struct PrivateMediaRead {
        fileprivate let source: BearyProfilePhotoSource
        fileprivate let permit: BearyAppLockReadAuthority.Permit
        let photo: BearyProfilePhotoProof.AnnualOccurrence
        var accountId: Int { source.owner.accountId }

        // Each check is a short start admission; a running syscall cannot be
        // recalled. The caller must check before each read/decode and delivery.
        var mayStartStage: Bool {
            permit.isCurrent && source.isCurrent && permit.isCurrent
        }

        func withRead(_ body: () -> UIImage?) -> UIImage? {
            guard !Thread.isMainThread, mayStartStage else { return nil }
            var result: UIImage?
            source.withCurrentRead {
                guard mayStartStage else { return }
                result = body()
            }
            return mayStartStage ? result : nil
        }
    }

    @MainActor func capturePrivateMediaRead(_ photo: BearyProfilePhotoProof.AnnualOccurrence, on window: UIWindow) -> PrivateMediaRead? {
        guard isCurrent, proof?.permitsAnnualPhoto(photo) == true,
              BearyCloudKitSync.isCanonicalPrivateMediaHash(photo.imageKey), let permit = BearyAppLockManager.shared.capturePrivateRead(on: window,
                owner: BearyAppLockOwner(id: owner.accountId, generation: owner.sessionGeneration)),
              isCurrent, permit.isCurrent else { return nil }
        return PrivateMediaRead(source: ticketOnly, permit: permit, photo: photo)
    }

    // A repeated complete read may keep the original presentation ticket
    // only when both independently proven reads are still the same authority.
    // The new ticket never re-authorizes the old proof.
    func hasSameCurrentRead(as other: BearyProfilePhotoSource) -> Bool {
        guard isCurrent, other.isCurrent, proof != nil, other.proof != nil,
              let clear, let otherClear = other.clear, clear == otherClear,
              let rows, let otherRows = other.rows, owner == other.owner,
              rows.publication == otherRows.publication,
              rows.trash == otherRows.trash,
              rows.tombstones == otherRows.tombstones else { return false }
        return isCurrent && other.isCurrent
    }

    static let invalidations: [Notification.Name] = [
        .bearyUserDidChange, BearyAPI.authEpochDidChange, // local-first: allow local invalidation only
        .bearyLocalEntriesDidChange, .bearyPeoplePrivacySourcesDidChange,
        BearyLocalClearDurableState.didBeginNotification, .bearyLocalDataDidClear
    ]
}

extension BearyProfilePhotosViewController {
    @objc func emptyRetryButtonTapped() {
        retryNextPage()
    }

    @objc func handlePermissionsMayHaveChanged() {
        guard photoSourceIsCurrent else { withdrawPhotos(); return }
        refreshFromPhotoSource()
    }

    func invalidatePhotoRequests() {
        photosGeneration += 1
        if photoSource != nil { renewPrintDates() }
        photosFetching = false
        isReloadingPhotos = false
        if photosFooterLoadingShown {
            photosFooterLoadingShown = false
            if isViewLoaded { collectionView.reloadData() }
        }
    }

    func withdrawPhotos(reloading: Bool = true) {
        presentedViewer?.retireProfilePages()
        photoSource = nil
        detailPhotoID = nil
        photosFooterLoadingShown = false
        invalidatePhotoRequests()
        diaryEntriesValue = []
        parentEntryIDs = []
        photosValue = []
        photosFromCache = false
        photosRefreshFailed = false
        photosHasMore = false
        isReloadingPhotos = reloading && openingSource.ownerIsCurrent && onRefreshEntries != nil
        photosPageLoadFailed = false
        photosEmptyLoadFailed = false
        guard isViewLoaded else { return }
        reloadPhotoGrid()
        updateTitleAndEmpty()
        updatePhotosStatusLabel()
    }

    func refreshFromPhotoSource() {
        guard openingSource.ownerIsCurrent else { withdrawPhotos(); return }
        if let refresh = onRefreshEntries {
            guard let fresh = refresh(), fresh.source.isCurrent,
                  fresh.source.owner == openingSource.owner else { withdrawPhotos(); return }
            // Only independently paged entries can outlive the parent's partial range.
            // A former parent row missing from the new response is never a cached tail.
            let ids = Set(fresh.entries.compactMap { $0.id })
            let sameSource = photoSourceIsCurrent
            let kept = diaryEntriesValue.filter { entry in
                guard sameSource, fresh.hasMore, let id = entry.id else { return false }
                return !parentEntryIDs.contains(id) && !ids.contains(id)
            }
            if !sameSource {
                withdrawPhotos()
                photosHasMore = fresh.hasMore && authorIdValue != nil
            } else {
                if photosFetching && (!fresh.hasMore || photoSource !== fresh.source || ids != parentEntryIDs) {
                    invalidatePhotoRequests()
                }
                if !fresh.hasMore { photosHasMore = false }
            }
            photoSource = fresh.source
            parentEntryIDs = ids
            diaryEntriesValue = fresh.entries + kept
        }
        guard photoSourceIsCurrent else { withdrawPhotos(); return }
        isReloadingPhotos = false
        refreshPhotosFromDiaryEntriesIfChanged()
        if isViewLoaded, photosValue.isEmpty {
            updateTitleAndEmpty()
            fetchMoreWhileEmptyIfNeeded()
        }
    }
}
