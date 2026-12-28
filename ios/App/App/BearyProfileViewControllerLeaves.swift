import UIKit

extension BearyProfileViewController {
    func updateReviewFragmentLayout() {
        reviewFragment.axis = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? .vertical : .horizontal
        reviewFragment.alignment = reviewFragment.axis == .vertical ? .leading : .top
        thisDayCard.updateAnniversaryLayout()
    }

    func installReviewLeaves() {
        reviewYears.onChoose = { [weak self] year in
            guard let self, self.reviewLeafScope == self.liveLeafExposure?.scope,
                  self.reviewLeafScope != nil else { return }
            self.reviewPastYear = year
            self.refreshPastLeaf()
            self.refreshModulesLayoutPreservingInputFocus()
            if let date = self.thisDayMetaLabel.accessibilityLabel ?? self.thisDayMetaLabel.text {
                UIAccessibility.post(notification: .announcement, argument: date)
            }
        }
        for direction in [UISwipeGestureRecognizer.Direction.left, .right] {
            let swipe = UISwipeGestureRecognizer(target: self, action: #selector(flipPastYear(_:)))
            swipe.direction = direction
            reviewSlip.addGestureRecognizer(swipe)
        }
        for (print, thumb) in [(pastPrint, thisDayThumbView), (memoryPrint, randomThumbView)] {
            thumb.addSubview(print)
            thumb.isUserInteractionEnabled = true
            print.translatesAutoresizingMaskIntoConstraints = false
            print.addTarget(self, action: #selector(photosWallButtonTapped(_:)), for: .touchUpInside)
            print.accessibilityLabel = NSLocalizedString("diary.image.accessibility_hint_view", comment: "")
            NSLayoutConstraint.activate([
                print.leadingAnchor.constraint(equalTo: thumb.leadingAnchor),
                print.trailingAnchor.constraint(equalTo: thumb.trailingAnchor),
                print.topAnchor.constraint(equalTo: thumb.topAnchor),
                print.bottomAnchor.constraint(equalTo: thumb.bottomAnchor),
            ])
        }
        NotificationCenter.default.addObserver(self, selector: #selector(withdrawReviewLeaves),
                                                name: UIApplication.willResignActiveNotification, object: nil)
    }

    @objc private func flipPastYear(_ swipe: UISwipeGestureRecognizer) {
        guard !reviewYears.isHidden, !UIAccessibility.isVoiceOverRunning else { return }
        reviewYears.move(by: swipe.direction == .left ? 1 : -1)
    }

    var liveLeafExposure: BearyPeopleStore.Exposure? {
        guard isOwnProfile, UIApplication.shared.applicationState == .active,
              let proof = BearyPeopleStore.currentExposure(), proof.sourceVerified,
              proof.scope.accountId == viewerUserIdValue else { return nil }
        return proof
    }

    /// A snapshot or a partial page may give us candidate IDs, never authority to revive a body.
    private func alignReviewLeaves() {
        if leafCursor.move(to: BearyBookmarkStore.currentOwner(), day: Self.deviceDateString(from: Date())) {
            lastWalkId = nil
            currentWalkEntry = nil
        }
    }

    var reviewPresentedIDs: Set<BearyProfilePhotoID> {
        var shown = reviewMoment.photos.presented.shown
        for (button, thumb, card) in [(pastPrint, thisDayThumbView, thisDayCard), (memoryPrint, randomThumbView, randomCard)] {
            if !card.isHidden, !thumb.isHidden, thumb.image != nil, !button.isHidden, let id = button.photoID {
                shown.insert(id)
            }
        }
        return shown
    }

    func reviewLeafRows(_ rows: [Entry]) -> [Entry] {
        alignReviewLeaves()
        guard let proof = liveLeafExposure else { return [] }
        let ids = Set(rows.filter { $0.isContentExposable }.compactMap(\.id))
        reviewLeafScope = proof.scope
        return proof.entries.filter { $0.isContentExposable && $0.id.map(ids.contains) == true }
    }

    func liveReviewEntry(_ id: String?) -> Entry? {
        guard let id, let proof = liveLeafExposure, reviewLeafScope == proof.scope else { return nil }
        return proof.entries.first { $0.id == id && $0.isContentExposable }
    }

    @objc func withdrawReviewLeaves() {
        reviewLeafScope = nil
        alignReviewLeaves()
        reviewYears.set(years: [], selected: nil)
        reviewSlipDate.text = ""
        thisDayCard.isHidden = true
        randomCard.isHidden = true
        thisDayMainEntry = nil
        currentWalkEntry = nil
        thisDayContentStack.accessibilityLabel = nil
        thisDayMetaLabel.accessibilityLabel = nil
        randomBookmarkEntrySourceOwner = nil
        randomPhotoKeys = []
        randomWalkSwapEntryId = nil
        resetRandomPersonMemoryPresentation(privacyInvalidation: true)
        thisDayBookmarkMarker.clearBinding()
        randomBookmarkMarker.clearBinding()
        for label in [thisDayTitleLabel, thisDayBodyLabel, thisDayMetaLabel, randomTitleLabel, randomBodyLabel, randomMetaLabel] {
            label.attributedText = nil
            label.text = nil
        }
        for overlay in [thisDayTitleGIFOverlay, thisDayBodyGIFOverlay, randomTitleGIFOverlay, randomBodyGIFOverlay] {
            overlay.clear()
        }
        for overlay in thisDayRowGIFOverlays.values { overlay.clear() }
        thisDayRowGIFOverlays = [:]
        for group in [thisDayExpandStack, thisDayTagsStack, randomTagsStack] {
            group.arrangedSubviews.forEach { $0.removeFromSuperview() }
        }
        for button in [pastPrint, memoryPrint] { clearLeafPrint(button) }
    }

    private func refreshPastLeaf() {
        if showingCachedStats, let snap = cachedStatsSnapshot {
            let current = snap.deviceDate.map { $0 == Self.deviceDateString(from: Date()) }
                ?? (snap.beijingDate == Self.beijingDateString(from: Date()))
            guard current else {
                thisDayCard.isHidden = true
                thisDayMainEntry = nil
                return
            }
            renderThisDayFromSnapshot(snap)
        } else if modulesCorpusComplete || modulesCorpusPartial {
            renderThisDay(visible: BearyProfilePersonalLogic.visibleEntries(modulesCorpus, isOwn: isOwnProfile))
        }
    }

    // Exposure and activation share the page's footer pass. Photo completion still owns its pass.
    func reconcileReviewLeaves(layout: Bool = true) {
        defer { if layout { refreshFooter() } }
        guard let live = liveLeafExposure else {
            withdrawReviewLeaves()
            return
        }
        if reviewLeafScope != nil && reviewLeafScope != live.scope { withdrawReviewLeaves() }
        refreshPastLeaf()
        if (modulesCorpusComplete || modulesCorpusPartial) && !showingCachedStats {
            renderRandom(visible: BearyProfilePersonalLogic.visibleEntries(modulesCorpus, isOwn: isOwnProfile))
        }
    }

    private func clearLeafPrint(_ button: ProfilePhotoButton) {
        button.bindingRevision &+= 1
        button.cancelTracking(with: nil)
        button.photoID = nil
        button.accessibilityElementsHidden = true
        button.isHidden = true
        let image = button === pastPrint ? thisDayThumbView : randomThumbView
        image.isHidden = true
        image.image = nil
    }

    func liveReviewPrint(_ button: ProfilePhotoButton, id: BearyProfilePhotoID) -> Bool {
        let isPast = button === pastPrint
        guard isPast || button === memoryPrint, !button.isHidden, button.photoID == id,
              photoSourceIsCurrent, liveReviewEntry(id.entryId) != nil,
              !(isPast ? thisDayCard : randomCard).isHidden else { return false }
        return id.entryId == (isPast ? thisDayMainEntry : currentWalkEntry)?.id
    }

    func bindReviewPrint(_ button: ProfilePhotoButton, entry: Entry, onSuccess: ((UIImage, BearyProfilePhotoID) -> Void)? = nil) {
        clearLeafPrint(button)
        let past = button === pastPrint
        if !past { randomPhotoKeys = [] }
        guard let id = entry.id, liveReviewEntry(id) != nil, let source = photoSource?.ticketOnly,
              source.isCurrent, photoSourceIsCurrent, let identity = reviewIndex?.firstByEntry[id],
              let url = BearyImageURLs.imageURL(key: identity.imageKey, thumb: true) else { return }
        let epoch = reviewPhotoRevision
        let revision = button.bindingRevision
        let imageView = past ? thisDayThumbView : randomThumbView
        button.photoID = identity
        button.accessibilityElementsHidden = false
        button.isHidden = false
        imageView.isHidden = false
        if !past { randomPhotoKeys = [identity.imageKey] }
        // A's image fills the content column; preserve the exact admitted
        // thumbnail identity but request its actual display pixel width.
        let printWidth = past ? max(headerWidthValue - 2 * reviewSectionInset, 0) : headerWidthValue * 0.36
        let pixels = max(printWidth, 160) * traitCollection.displayScale
        BearyImageLoader.shared.load(url: url, downsampleToWidth: pixels) { [weak self, weak button, weak imageView] image in
            guard let self, let button, button.bindingRevision == revision, self.reviewPhotoRevision == epoch, source.isCurrent, self.liveReviewPrint(button, id: identity) else { return }
            guard let image else {
                self.clearLeafPrint(button)
                self.refreshModulesLayoutPreservingInputFocus()
                return
            }
            imageView?.image = image
            self.reviewPrintDidChange()
            onSuccess?(image, identity)
        }
    }
}
