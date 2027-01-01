import UIKit

/// The HTML's two overlapping contact prints; the single-photo state keeps
/// the existing un-cropped natural-aspect layout. Each real image retains its
/// own photo button/occurrence identity and never stands in for a missing one.
final class BearyMemoryPrintsHost: UIView {
    let primary: UIImageView
    let secondary: UIImageView
    var hasPair: Bool { !primary.isHidden && !secondary.isHidden }
    init(primary: UIImageView, secondary: UIImageView) {
        self.primary = primary
        self.secondary = secondary
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isHidden = true
        addSubview(primary)
        addSubview(secondary)
    }
    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        for image in [primary, secondary] {
            image.transform = .identity
            image.layer.borderWidth = 0
            image.layer.cornerRadius = 0
            image.contentMode = .scaleAspectFit
        }
        guard hasPair else {
            primary.frame = bounds
            secondary.frame = bounds
            return
        }
        let w = bounds.width, h = bounds.height
        let accessible = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        for image in [primary, secondary] {
            image.contentMode = .scaleAspectFill
            image.layer.cornerRadius = BearyCorners.single
        }
        if accessible {
            let gap: CGFloat = BearySpace.sm
            let width = max(0, (w - gap) / 2)
            primary.frame = CGRect(x: 0, y: 0, width: width, height: h)
            secondary.frame = CGRect(x: width + gap, y: 0, width: width, height: h)
        } else {
            // PaperFinal .walkA/.walkB: right print 83%×76%, foreground
            // left print 73%×48%, restrained 4°/-5° card rotations.
            primary.frame = CGRect(x: w * 0.14, y: 2, width: w * 0.83, height: h * 0.76)
            secondary.frame = CGRect(x: 0, y: h * 0.52, width: w * 0.73, height: h * 0.48)
            primary.transform = CGAffineTransform(rotationAngle: 4 * .pi / 180)
            secondary.transform = CGAffineTransform(rotationAngle: -5 * .pi / 180)
            secondary.layer.borderWidth = 3
            secondary.layer.borderColor = BearyReviewPaper.page.cgColor
        }
    }
}

extension BearyProfileViewController {
    func updateReviewFragmentLayout() {
        reviewFragment.axis = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? .vertical : .horizontal
        reviewFragment.alignment = reviewFragment.axis == .vertical ? .leading : .top
        updateMemoryPrintWidth()
        if memoryPrintsHost.hasPair { updateMemoryPrintHeight(refreshLayout: false) }
        thisDayCard.updateAnniversaryLayout()
    }

    func updateMemoryPrintWidth() {
        // Preserve the existing single-photo column; only the final two-print
        // accessibility layout uses a full-width row beneath the text.
        let wide = reviewFragment.axis == .vertical && memoryPrintsHost.hasPair
        if let compact = memoryPrintsCompactWidth, let wideConstraint = memoryPrintsWideWidth,
           wideConstraint.isActive != wide {
            compact.isActive = false
            wideConstraint.isActive = false
            compact.isActive = !wide
            wideConstraint.isActive = wide
        }
        reviewFragment.alignment = reviewFragment.axis == .vertical ? .leading :
            (memoryPrintsHost.hasPair ? .center : .top)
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
        for (print, thumb) in [(pastPrint, thisDayThumbView), (memoryPrint, randomThumbView), (memorySecondPrint, randomSecondThumbView)] {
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
        for (button, thumb, card) in [(pastPrint, thisDayThumbView, thisDayCard), (memoryPrint, randomThumbView, randomCard), (memorySecondPrint, randomSecondThumbView, randomCard)] {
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
        for button in [pastPrint, memoryPrint, memorySecondPrint] { clearLeafPrint(button) }
        memoryPrintsHost.isHidden = true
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
        let image = imageView(forLeafPrint: button)
        image.isHidden = true
        image.isUserInteractionEnabled = false
        button.isUserInteractionEnabled = false
        button.isAccessibilityElement = false
        image.image = nil
    }

    private func imageView(forLeafPrint button: ProfilePhotoButton) -> UIImageView {
        button === pastPrint ? thisDayThumbView : (button === memorySecondPrint ? randomSecondThumbView : randomThumbView)
    }

    func liveReviewPrint(_ button: ProfilePhotoButton, id: BearyProfilePhotoID) -> Bool {
        let isPast = button === pastPrint
        guard isPast || button === memoryPrint || button === memorySecondPrint,
              !button.isHidden, button.photoID == id, reviewIndex?.offsets[id] != nil,
              photoSourceIsCurrent, liveReviewEntry(id.entryId) != nil,
              !(isPast ? thisDayCard : randomCard).isHidden else { return false }
        return id.entryId == (isPast ? thisDayMainEntry : currentWalkEntry)?.id
    }

    func clearReviewMemoryPrints() {
        clearLeafPrint(memoryPrint)
        clearLeafPrint(memorySecondPrint)
        randomPhotoKeys = []
        memoryPrintsHost.isHidden = true
    }

    func bindReviewMemoryPrints(entry: Entry, onSuccess: ((UIImage, BearyProfilePhotoID) -> Void)? = nil) {
        clearReviewMemoryPrints()
        guard let id = entry.id, liveReviewEntry(id) != nil, photoSourceIsCurrent,
              let projection = reviewIndex else { return }
        // Only actual distinct occurrences belonging to the *same* entry,
        // independently admitted by the existing current photo index. The
        // full album remains unchanged; don't reuse the week or past print.
        var reserved = Set(reviewMoment.isHidden ? [] : reviewMoment.photos.ids)
        if !thisDayCard.isHidden, !pastPrint.isHidden, let previous = pastPrint.photoID { reserved.insert(previous) }
        var keys = Set<String>()
        var identities: [BearyProfilePhotoID] = []
        for identity in projection.idsByEntry[id] ?? [] {
            guard projection.offsets[identity] != nil, !reserved.contains(identity),
                  keys.insert(identity.imageKey).inserted else { continue }
            identities.append(identity)
            if identities.count == 2 { break }
        }
        for (button, identity) in zip([memoryPrint, memorySecondPrint], identities) {
            bindReviewPrint(button, entry: entry, identity: identity, onSuccess: onSuccess)
        }
        updateMemoryPrintHeight(refreshLayout: false)
    }

    func bindReviewPrint(_ button: ProfilePhotoButton, entry: Entry, identity requested: BearyProfilePhotoID? = nil,
                         onSuccess: ((UIImage, BearyProfilePhotoID) -> Void)? = nil) {
        clearLeafPrint(button)
        let past = button === pastPrint
        guard let id = entry.id, liveReviewEntry(id) != nil, let source = photoSource?.ticketOnly,
              source.isCurrent, photoSourceIsCurrent, let identity = requested ?? reviewIndex?.firstByEntry[id],
              identity.entryId == id, reviewIndex?.offsets[identity] != nil,
              let url = BearyImageURLs.imageURL(key: identity.imageKey, thumb: true) else { return }
        let epoch = reviewPhotoRevision
        let revision = button.bindingRevision
        let imageView = imageView(forLeafPrint: button)
        button.photoID = identity
        // Keep the layout while loading, but a transparent front print must
        // never intercept a touch intended for the visible photo behind it.
        button.accessibilityElementsHidden = true
        button.isAccessibilityElement = false
        button.isUserInteractionEnabled = false
        imageView.isUserInteractionEnabled = false
        button.isHidden = false
        imageView.isHidden = false
        if !past {
            randomPhotoKeys = [memoryPrint, memorySecondPrint].compactMap { $0.photoID?.imageKey }
            memoryPrintsHost.isHidden = false
        }
        // A's image fills the content column; preserve the exact admitted
        // thumbnail identity but request its actual display pixel width.
        let printWidth = past ? max(headerWidthValue - 2 * reviewSectionInset, 0) : headerWidthValue * 0.36
        let pixels = max(printWidth, 160) * traitCollection.displayScale
        BearyImageLoader.shared.load(url: url, downsampleToWidth: pixels) { [weak self, weak button, weak imageView] image in
            guard let self, let button, button.bindingRevision == revision, self.reviewPhotoRevision == epoch, source.isCurrent, self.liveReviewPrint(button, id: identity) else { return }
            guard let image else {
                self.clearLeafPrint(button)
                if button !== self.pastPrint { self.updateMemoryPrintHeight() }
                self.refreshModulesLayoutPreservingInputFocus()
                return
            }
            guard let imageView else { return }
            imageView.image = image
            imageView.isUserInteractionEnabled = true
            button.isUserInteractionEnabled = true
            button.isAccessibilityElement = true
            button.accessibilityElementsHidden = false
            self.reviewPrintDidChange()
            onSuccess?(image, identity)
        }
    }
}
