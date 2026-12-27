import UIKit

/// Bound to one confirmed identity generation. Only the current primary may supply fields.
/// Paging, the profile corpus and optimistic callbacks are never display authority.
@MainActor
final class DiaryMapSource {
    private typealias Proof = BearyBookmarkStore.CardPrivacyProof
    private static let queue = DispatchQueue(label: "beary.map.projection", qos: .userInitiated)
    private let owner = BearyBookmarkStore.currentOwner()
    private let ownerGeneration = BearyPeoplePublicationFence.shared.rowOwnerGeneration
    private var retired = false
    private var proof: Proof?
    private var rows: [String: Entry] = [:]
    private var orderedIds: [String] = []
    private var deletes = DiaryMapDeleteAttempts()
    private var denied: [String: DiaryMapDenial] = [:]
    private var generation = 0
    private var loading = false
    private var reviewVeto = BearyReviewMapVeto()
    private var tokens: [NSObjectProtocol] = []
    weak var profile: BearyProfileViewController?
    let maps = NSHashTable<BearyDiaryMapViewController>.weakObjects()

    init(replacing previous: DiaryMapSource? = nil) {
        // Only used by the same profile. Transfer restrictions, never display rows.
        if let previous, previous.owner.accountId == owner.accountId {
            deletes = previous.deletes
            denied = previous.denied
        }
        let events: [Notification.Name] = [
            .bearyLocalEntriesDidChange, .bearyLocalDataDidClear, .bearyUserDidChange,
            BearyAPI.authEpochDidChange, // local-first: allow identity observation only
            .bearyPeoplePrivacySourcesDidChange, BearyLocalClearDurableState.didBeginNotification,
            UIApplication.willEnterForegroundNotification
        ]
        for event in events {
            tokens.append(NotificationCenter.default.addObserver(forName: event, object: nil, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated { self?.invalidate() }
            })
        }
    }

    deinit {
        for token in tokens { NotificationCenter.default.removeObserver(token) }
    }

    private var sameOwner: Bool {
        !retired && owner == BearyBookmarkStore.currentOwner()
            && (profile == nil || profile?.viewerUserIdValue == owner.accountId)
            && ownerGeneration == BearyPeoplePublicationFence.shared.rowOwnerGeneration
            && !BearyLocalClearDurableState.hasUnresolved
    }

    private var bound: Bool {
        let session = SessionManager.shared
        guard let id = session.currentUser?.id else { return session.isConfirmedLocalGuest }
        return id > 0 && (session.currentSessionToken() == nil || session.handoffLocalOwner() == id)
    }

    var isCurrent: Bool {
        guard let proof, sameOwner, bound else { return false }
        return proof.trashSequence == BearyTrashSyncStore.currentWriteSequence()
            && proof.tombstoneRevision == BearyTombstoneStore.currentPeopleExposureRevision()
            && proof.publication == BearyPeoplePublicationFence.shared.current()
    }

    func makeMapLookups() -> BearyLocationDisplayNames.MapLookups {
        BearyLocationDisplayNames.MapLookups { [weak self] start in
            self?.submitIfCurrent(start) ?? false
        }
    }

    // Same admission order as Spotlight. Main owns the credential. Do all
    // identity checks before taking either lock. The OS start is synchronous
    // and nonblocking, and its callback only enqueues work on main.
    @discardableResult
    func submitIfCurrent(_ start: () -> Void) -> Bool {
        guard let proof, isCurrent else {
            if !retired { invalidate() }
            return false
        }
        var submitted = false
        let admitted = BearyTombstoneStore.performIfPeopleExposureCurrent(proof.tombstoneRevision) {
            submitted = BearyPeoplePublicationFence.shared.performIfCurrent(proof.publication, start)
        }
        guard admitted && submitted else {
            invalidate()
            return false
        }
        return true
    }

    // A cache can repeat the very lock that a newer strict row superseded.
    // Any different or unverifiable protection signal still vetoes display.
    private func veto(_ entry: Entry) -> String? {
        guard let id = entry.id, !entry.isMapEligible else { return nil }
        if rows[id] != nil, denied[id]?.recognizes(entry) == true { return nil }
        return id
    }

    private func hold(_ entry: Entry) {
        guard let id = entry.id, !entry.isMapEligible else { return }
        let publication = BearyPeoplePublicationFence.shared.current()
        denied[id] = DiaryMapDenial(entry, accountId: owner.accountId,
                                    publication: publication, previous: denied[id])
    }

    // This index only vetoes. The existing strict rows dictionary remains the authority.
    private func corpusVeto() -> Set<String> {
        guard let profile else { return [] }
        let revision = profile.reviewPhotoRevision
        if let value = reviewVeto.value(for: revision) { return value }
        let value = Set(profile.modulesCorpus.compactMap { veto($0) })
        reviewVeto = BearyReviewMapVeto(revision: revision, denied: value)
        return value
    }

    func reviewEntry(_ candidate: Entry) -> Entry? {
        guard isCurrent, let id = candidate.id, veto(candidate) == nil,
              !corpusVeto().contains(id), isCurrent else { return nil }
        return rows[id]
    }

    func project(_ candidates: [Entry], includeMissingLocal: Bool = false) -> [Entry] {
        guard isCurrent else { return [] }
        // A newer lock may already be present in a page before the primary catches up.
        var protected = Set(candidates.compactMap { veto($0) })
        protected.formUnion(corpusVeto())
        // A restored row can be absent from an old profile or a complete
        // memory page. Never append it to a partial cursor or a detail lookup.
        if includeMissingLocal {
            return orderedIds.compactMap { protected.contains($0) ? nil : rows[$0] }
        }
        var seen = Set<String>()
        return candidates.compactMap { row in
            guard let id = row.id, !protected.contains(id), seen.insert(id).inserted else { return nil }
            return rows[id]
        }
    }

    // Capture provenance when the local read or server page starts. A
    // profile read may finish before the map's first strict projection.
    func corpusReceiver(accountId: Int) -> @MainActor ([Entry]) -> Void {
        guard sameOwner, bound, accountId == owner.accountId, profile?.mapSource === self,
              let publication = BearyPeoplePublicationFence.shared.current() else { return { _ in } }
        return { [weak self] batch in
            guard let self, self.profile?.mapSource === self else { return }
            self.acceptSignals(batch, publication: publication)
        }
    }

    @discardableResult
    private func acceptSignals(_ batch: [Entry], publication: Int) -> Bool {
        guard sameOwner, bound, publication == BearyPeoplePublicationFence.shared.current() else { return false }
        var next = denied
        let changed = DiaryMapDenial.ingest(batch, accountId: owner.accountId, publication: publication,
                                            primary: false, into: &next)
        guard sameOwner, bound, publication == BearyPeoplePublicationFence.shared.current() else { return false }
        guard changed else { return true }
        denied = next
        invalidate()
        return false
    }

    // Include hidden IDs. A later partial-page failure must not retain the
    // prior projection, and repeated pages must not start a refresh loop.
    func acceptPage(_ page: [Entry]) -> Bool {
        guard isCurrent, let proof else { return false }
        return acceptSignals(page, publication: proof.publication) && isCurrent
    }

    func edited(_ entry: Entry) {
        hold(entry)
        invalidate()
    }

    func remove(_ id: String) -> UUID {
        let ticket = deletes.begin(id)
        invalidate()
        return ticket
    }

    // A positive receipt only settles this attempt. A later restore must
    // still pass the strict primary, trash and tombstone read below.
    func didPersistDelete(_ id: String, accountId: Int, ticket: UUID) {
        guard profile?.viewerUserIdValue == accountId, deletes.settle(id, ticket: ticket) else { return }
        invalidate()
    }

    func restore(_ entry: Entry, ticket: UUID) {
        guard let id = entry.id, deletes.settle(id, ticket: ticket) else { return }
        edited(entry)
    }

    func invalidate() {
        if !sameOwner || !bound { retired = true }
        generation &+= 1
        proof = nil
        reviewVeto = BearyReviewMapVeto()
        rows.removeAll()
        orderedIds.removeAll()
        for map in maps.allObjects { map.clearMapDataForIdentityChange() }
        notifyProfile()
        // Coalesce notifications from one write without deferring withdrawal.
        let ticket = generation
        DispatchQueue.main.async { [weak self] in
            guard let self, ticket == self.generation else { return }
            self.requestIfNeeded()
        }
    }

    private func notifyProfile() {
        guard let profile, profile.isViewLoaded else { return }
        profile.refreshMapEntry()
        profile.refreshFooter()
    }

    // Keep at most one primary scan in flight for this profile.
    private func finishRead(_ ticket: Int) -> Bool {
        loading = false
        guard ticket == generation else {
            requestIfNeeded()
            return false
        }
        return sameOwner && bound
    }

    func requestIfNeeded() {
        if !sameOwner || !bound {
            if !retired { invalidate() }
            // Old controllers remain withdrawn even if the same user returns.
            // Keep observing while unbound, so confirmation can retry the bind.
            guard let profile, profile.mapSource === self,
                  profile.viewerUserIdValue == BearyBookmarkStore.accountId,
                  bound, !BearyLocalClearDurableState.hasUnresolved else { return }
            self.profile = nil
            for token in tokens { NotificationCenter.default.removeObserver(token) }
            tokens.removeAll()
            let next = DiaryMapSource(replacing: self)
            next.profile = profile
            profile.mapSource = next
            next.requestIfNeeded()
            return
        }
        if proof != nil && !isCurrent {
            invalidate()
            return
        }
        guard profile?.isViewLoaded == true || !maps.allObjects.isEmpty,
              !loading, !isCurrent,
              let publication = BearyPeoplePublicationFence.shared.current() else { return }
        loading = true
        let accountId = owner.accountId
        let ticket = generation
        let excluded = deletes.excluded
        let held = denied
        Self.queue.async { [weak self] in
            guard let proof = Proof.current(accountId: accountId), proof.publication == publication,
                  let primary = BearyEntrySyncStore.strictPeopleProjectionEntries(
                    accountId: accountId, expectedPublication: publication),
                  let trash = BearyTrashSyncStore.strictPeopleTrashIds(
                    accountId: accountId, expectedSequence: proof.trashSequence, expectedPublication: publication),
                  let tombstones = BearyTombstoneStore.strictPeopleBlockedIds(accountId: accountId),
                  proof.isCurrent() else {
                DispatchQueue.main.async {
                    guard let self, self.finishRead(ticket) else { return }
                    for map in self.maps.allObjects where map.isViewLoaded { map.showFailureState() }
                }
                return
            }
            var resolved = held
            DiaryMapDenial.ingest(primary, accountId: accountId, publication: proof.publication,
                                  primary: true, into: &resolved)
            let eligible = Entry.mapEntries(in: primary, blockedIds: trash.union(tombstones))
            let verified = Dictionary(uniqueKeysWithValues: eligible.compactMap { row -> (String, Entry)? in
                guard let id = row.id, !excluded.contains(id) else { return nil }
                if var denial = resolved[id] {
                    let allowed = denial.superseded(by: row, accountId: accountId, publication: proof.publication)
                    resolved[id] = denial
                    guard allowed else { return nil }
                }
                return (id, row)
            })
            let completed = resolved
            let ordered = verified.keys.sorted { a, b in
                let left = verified[a]?.createdAt ?? 0
                let right = verified[b]?.createdAt ?? 0
                return left == right ? a > b : left > right
            }
            DispatchQueue.main.async {
                guard let self, self.finishRead(ticket) else { return }
                // No old scan can retire a later attempt, even for identical row bytes.
                guard self.denied == held else { return }
                self.proof = proof
                guard self.isCurrent else { self.proof = nil; return }
                self.denied = completed
                self.rows = verified
                self.orderedIds = ordered
                self.notifyProfile()
                for map in self.maps.allObjects where map.isViewLoaded { map.fetchAllEntries() }
            }
        }
    }
}
