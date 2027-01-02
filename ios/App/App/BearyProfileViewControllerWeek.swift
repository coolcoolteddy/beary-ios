import UIKit

extension BearyProfileViewController {
    func installReviewWeek() {
        reviewMoment.rail.onPick = { [weak self] in self?.pickReviewDay($0, animate: true) }
        reviewMoment.rail.onScrubEnd = { [weak self] in self?.settleReviewPeek() }
        reviewMoment.rail.onOpenSelected = { [weak self] in self?.readReviewMoment() }
        reviewMoment.read.addTarget(self, action: #selector(readReviewMoment), for: .touchUpInside)
        reviewMoment.more.addTarget(self, action: #selector(showReviewDay), for: .touchUpInside)
        reviewMoment.more.bearyAddPressFeedback()
        reviewMoment.place.addTarget(self, action: #selector(openReviewPlace), for: .touchUpInside)
        NotificationCenter.default.addObserver(self, selector: #selector(reviewWillResignActive),
                                               name: UIApplication.willResignActiveNotification, object: nil)
    }

    @objc private func reviewWillResignActive() {
        #if DEBUG
        reviewForegroundProbe?.captureViewport()
        #endif
        let hadSheet = reviewDaySheet != nil || presentedViewController != nil || parent?.presentedViewController != nil
        reviewDeferredShield = nil
        reviewActivationHandled = false
        reviewForegroundLayoutDeferred = false
        reviewInactiveSource = photoSourceIsCurrent ? photoSource : nil
        withdrawReviewWeek()
        if hadSheet { reviewInactiveSource = nil }
        #if DEBUG
        reviewForegroundProbe?.resigns += 1
        if let probe = reviewForegroundProbe, BearyScreenshotSeed.retireReviewSeedTicketIfRequested() {
            photoAuthorityChanged()
            if photoSource == nil, reviewInactiveSource == nil, reviewDeferredShield == nil,
               reviewWeek == nil, reviewMoment.isHidden, reviewMoment.read.accessibilityLabel == nil {
                probe.clears += 1
            }
        }
        #endif
    }

    /// Reuse the existing verified local projection. No second read, list of bodies or URL cache.
    func reviewExposure() -> BearyPeopleStore.Exposure? {
        guard UIApplication.shared.applicationState == .active, isOwnProfile, modulesCorpusComplete,
              !modulesCorpusPartial, !modulesLoadFailed, photoSourceIsCurrent,
              let exposure = BearyPeopleStore.currentExposure(), exposure.sourceVerified,
              exposure.scope.accountId == photoSource?.owner.accountId else { return nil }
        return exposure
    }

    func currentReviewExposure() -> BearyPeopleStore.Exposure? {
        guard let week = reviewWeek, week.generation == reviewPhotoRevision,
              let exposure = reviewExposure(), exposure.scope == week.scope else { return nil }
        return exposure
    }

    @objc func withdrawReviewWeek() {
        reviewWeekPendingRequest = nil
        sprout.withdraw()
        reviewDayTimer?.invalidate()
        reviewDayTimer = nil
        reviewWeekRequest &+= 1
        reviewWeek = nil
        reviewMoment.clear()
        reviewDaySheet?.withdraw()
        if reviewRetainedOwner != BearyBookmarkStore.currentOwner() {
            reviewRetainedOwner = nil
            reviewRetainedDate = nil
        }
    }

    @objc func refreshReviewWeek() {
        guard reviewIndex != nil, let exposure = reviewExposure(), let source = photoSource, let proof = source.proof else {
            withdrawReviewWeek()
            return
        }
        if reviewWeek?.scope != exposure.scope || reviewWeek?.generation != reviewPhotoRevision {
            withdrawReviewWeek()
        }
        reviewWeekRequest &+= 1
        let request = reviewWeekRequest
        reviewWeekPendingRequest = request
        let generation = reviewPhotoRevision
        let rows = profilePhotoEntries
        let ticket = source.ticketOnly
        let now = Date()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let plant = BearySprout.project(exposure, now: now)
            let result = BearyReviewWeek(exposure: exposure, generation: generation,
                                         rows: rows, proof: proof, now: now)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.reviewWeekRequest == request else { return }
                self.reviewWeekPendingRequest = nil
                guard self.reviewPhotoRevision == generation, ticket.isCurrent,
                      self.reviewExposure()?.scope == exposure.scope else {
                    self.reviewInactiveSource = nil
                    self.withdrawReviewWeek()
                    self.refreshFooter()
                    return
                }
                guard let result else {
                    self.reviewInactiveSource = nil
                    self.withdrawReviewWeek()
                    self.refreshFooter()
                    self.sprout.apply(plant, to: self)
                    return
                }
                guard let end = result.days.last, !BearyReviewMidnight.changed(from: end.date, to: Date(), calendar: end.calendar)
                else { self.refreshReviewWeek(); return }
                self.reviewWeek = result
                self.reviewInactiveSource = nil
                self.sprout.apply(plant, to: self)
                self.scheduleReviewMidnight()
                let retained = self.reviewRetainedOwner == ticket.owner ? self.reviewRetainedDate : nil
                self.pickReviewDay(result.selection(retaining: retained), animate: false)
            }
        }
    }

    func scheduleReviewMidnight() {
        reviewDayTimer?.invalidate()
        guard yearReviewPageActive, let day = reviewWeek?.days.last,
              let end = BearyReviewMidnight.next(after: day.date, in: day.calendar) else { return }
        let timer = Timer(fire: end, interval: 0, repeats: false) { [weak self] fired in
            DispatchQueue.main.async { [weak self, weak fired] in
                guard let self, let fired, self.reviewDayTimer === fired, self.yearReviewPageActive else { return }
                self.checkBeijingDayRollover()
            }
        }
        reviewDayTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func reviewPrintDidChange() {
        guard let projection = reviewIndex, photoSourceIsCurrent else { return }
        let wall = reviewWall(in: projection).map(\.id)
        if wall != cachedPreviewIDs { refreshFooter() }
    }

    private func pickReviewDay(_ index: Int, animate: Bool) {
        guard let week = reviewWeek, week.days.indices.contains(index),
              let exposure = currentReviewExposure() else {
            withdrawReviewWeek()
            refreshFooter()
            return
        }
        let day = week.days[index]
        let entry = day.ids.first.flatMap { week.resolve($0, in: exposure) }
        guard entry != nil || day.ids.isEmpty else { withdrawReviewWeek(); refreshFooter(); return }
        let previous = reviewSlot
        let moves = animate && previous != index && week.days.indices.contains(previous) &&
            !week.days[previous].ids.isEmpty && entry != nil && reviewMoment.canAnimatePeek &&
            yearReviewPageActive && !moduleScrollView.isDragging && !moduleScrollView.isDecelerating
        let live = moves && reviewMoment.rail.isScrubbing
        let oldHeight = reviewMoment.displayedPeekHeight
        reviewMoment.finishPeekResize()
        if live { reviewMoment.holdPeekHeight() }
        else { reviewMoment.releasePeekHold() }
        reviewSlot = index
        reviewRetainedOwner = photoSource?.owner
        reviewRetainedDate = day.date
        // Replace authoritatively visible text *before* any visual transition.
        reviewMoment.render(week, at: index, entry: entry, owner: self, animate: animate)
        if !animate {
            refreshFooter()
            return
        }
        layoutReviewPeek(from: oldHeight, animateHeight: moves && !live)
        if moves { reviewMoment.revealSelectedDay(direction: index > previous ? 1 : -1, live: live) }
    }

    private func settleReviewPeek() {
        let height = reviewMoment.displayedPeekHeight
        guard reviewMoment.releasePeekHold() else { return }
        guard currentReviewExposure() != nil else {
            withdrawReviewWeek()
            refreshFooter()
            return
        }
        layoutReviewPeek(from: height, animateHeight: reviewMoment.canAnimatePeek && yearReviewPageActive)
    }

    /// Only geometry moves, using the existing module layout. A changed photo
    /// wall or stale projection takes the existing immediate full-refresh path.
    private func layoutReviewPeek(from oldHeight: CGFloat, animateHeight: Bool) {
        let width = headerWidthValue > 0 ? headerWidthValue : moduleScrollView.bounds.width
        let footer = cachedPhotosFooterView.flatMap {
            $0.superview === moduleContentView && !$0.isHidden ? $0 : nil
        }
        guard width > 0, photoSourceIsCurrent, let projection = reviewIndex,
              cachedPreviewIDs == reviewWall(in: projection).map(\.id),
              footer != nil || cachedPreviewIDs.isEmpty else {
            reviewMoment.releasePeekHold()
            refreshFooter()
            return
        }
        // Determine the same natural height that layoutModuleLayer will use.
        let columnWidth = max(width - 2 * reviewSectionInset, 0)
        let weekWidth = min(width, max(7 * 44, columnWidth))
        reviewMoment.fit(width: weekWidth, inset: (weekWidth - columnWidth) / 2)
        let difference = abs(reviewMoment.targetPeekHeight - oldHeight)
        let layout = { [weak self, weak footer] in
            guard let self else { return }
            self.layoutModuleLayer(photosView: footer, footerWidth: width)
            self.moduleContentView.layoutIfNeeded()
        }
        guard animateHeight, oldHeight.isFinite, oldHeight > 0, difference >= 0.5,
              reviewMoment.canAnimatePeek, currentReviewExposure() != nil else {
            UIView.performWithoutAnimation(layout)
            return
        }
        let duration = min(0.248, 0.180 + 0.00057 * Double(difference))
        reviewMoment.resizePeek(duration: duration, layout: layout)
    }

    @objc private func readReviewMoment() {
        guard presentedViewController == nil, !reviewMoment.isHidden, let week = reviewWeek,
              week.days.indices.contains(reviewSlot), let id = week.days[reviewSlot].ids.first,
              let proof = currentReviewExposure(), let entry = week.resolve(id, in: proof)
        else { return }
        onOpenEntry?(entry)
    }

    @objc private func showReviewDay() {
        guard let week = reviewWeek, week.days.indices.contains(reviewSlot),
              currentReviewExposure() != nil else { return }
        let day = week.days[reviewSlot]
        guard day.ids.count > 1 else { return }
        presentReviewDay(day)
    }

    func presentReviewDay(_ day: BearyReviewWeek.Day) {
        guard presentedViewController == nil, !day.ids.isEmpty, let scope = reviewExposure()?.scope,
              let source = photoSource?.ticketOnly else { return }
        let generation = reviewPhotoRevision
        let resolve: (String) -> Entry? = { [weak self] id in
            guard let self, self.reviewPhotoRevision == generation, source.isCurrent,
                  let proof = self.reviewExposure(), proof.scope == scope else { return nil }
            return proof.entries.first { $0.id == id && $0.isContentExposable }
        }
        let list = BearyReviewDayViewController(style: .plain)
        list.title = day.label
        list.ids = day.ids
        list.resolve = resolve
        list.place = { [weak self] entry in self?.reviewMapPlace(for: entry) }
        list.open = { [weak self] id in
            guard let self, let entry = resolve(id) else { return }
            self.onOpenEntry?(entry)
        }
        let nav = UINavigationController(rootViewController: list)
        nav.view.backgroundColor = BearyReviewPaper.page
        reviewDaySheet = list
        present(nav, animated: BearyMotion.animated(true))
    }
}

