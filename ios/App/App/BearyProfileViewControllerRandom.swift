import UIKit

/// A key contains no diary body, only the display/owner/proof/name revisions.
struct BearyRandomPersonMemoryKey: Equatable {
    let displayRevision: Int
    let owner: BearyBookmarkProjection.Owner
    let scope: BearyPeopleStore.ExposureScope
    let peopleRevision: Int
}

/// Rapid swaps cancel queued work and old projections cannot publish.
final class BearyRandomPersonMemoryWork {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool { lock.withLock { cancelled } }
    func cancel() { lock.withLock { cancelled = true } }
}

private struct BearyRandomPersonMemoryResult {
    let text: String?

    /// Run only on the existing People presentation queue. Search the strict
    /// exposure once for the displayed ID, construct its canonical mention
    /// source once, and read and format the names off the UI thread.
    static func resolve(entry: Entry, proof: BearyPeopleStore.Exposure,
                        key: BearyRandomPersonMemoryKey,
                        template: String, locale: Locale,
                        work: BearyRandomPersonMemoryWork) -> Self? {
        guard !work.isCancelled, proof.sourceVerified, proof.scope == key.scope,
              proof.scope.isCurrent(),
              !BearyLocalClearDurableState.hasUnresolved,
              let id = entry.id, !id.isEmpty, entry.isContentExposable,
              entry.authorId == key.owner.accountId, entry.isMine != false,
              let fresh = proof.entries.first(where: { $0.id == id }),
              fresh.isContentExposable, fresh.authorId == key.owner.accountId, fresh.isMine != false,
              fresh.updatedAt == entry.updatedAt, fresh.title == entry.title,
              fresh.content == entry.content, !work.isCancelled else { return nil }

        let people = BearyPeopleStore.peopleForNamedMemory(expectedRevision: key.peopleRevision, scope: proof.scope) ?? []
        let body = BearyPeopleStore.mentionSourceText(for: fresh)
        var seen = Set<String>()
        var names: [String] = []
        for person in people {
            guard !work.isCancelled else { return nil }
            let name = person.name.trimmed
            guard !name.isEmpty, BearyPeopleStore.mentions(person.name, inSourceText: body),
                  seen.insert(name).inserted else { continue }
            names.append(name)
        }
        var text: String?
        if !names.isEmpty {
            let formatter = ListFormatter()
            formatter.locale = locale
            if let joined = formatter.string(from: names) {
                text = String(format: template, joined)
            }
        }
        // Last full archive check deliberately happens on the worker. Main
        // verifies the exact same in-process publication fence, owner and
        // name revision before rendering, with no repeated archive I/O.
        guard !work.isCancelled, proof.scope.isCurrent(),
              key.peopleRevision == BearyPeopleStore.currentPeopleNameRevision,
              !BearyLocalClearDurableState.hasUnresolved else { return nil }
        return Self(text: text)
    }
}

// O-2 拆分：记忆回访（原随机漫步）＋标签行＋年度回顾渲染（自 BearyProfileViewController.swift 纯搬移）

extension BearyProfileViewController {

    // MARK: 批 D —— 随机漫步

    @objc func randomContentTapped() {
        // 随机漫步闪退修复：点按时不再直接传 currentWalkEntry。卡片在语料刷新、
        // 删除、可见性翻转后可能已不在当前可见池里（renderRandom 的隐藏分支
        // 旧代码不清空 currentWalkEntry，旧篇仍可被点按传进详情）；此处按 id
        // 在当前可见池里复核一次，池里没有、id 为空、占位篇一律不进详情，
        // 而是就地重抽一张（池空则藏卡 + toast），绝不把过期模型传给详情。
        guard let entry = currentWalkEntry,
              let entryId = entry.id, !entryId.isEmpty,
              entry.placeholder != true else {
            currentWalkEntry = nil
            randomBookmarkEntrySourceOwner = nil
            resetRandomPersonMemoryPresentation()
            return
        }
        let pool = BearyProfilePersonalLogic.visibleEntries(modulesCorpus, isOwn: isOwnProfile, isMutualFriend: isMutualFriend)
        guard let fresh = pool.first(where: { $0.id == entryId }) else {
            // 旧篇已不在池里（已删 / 翻回私密 / 语料已换目标）：不进详情，
            // 就地按现行口径重抽，池空则藏卡并明示，不静默无反应。
            if let next = BearyProfilePersonalLogic.memoryEntry(pool: pool, excludingId: lastWalkId) ?? pool.first {
                currentWalkEntry = next
                randomBookmarkEntrySourceOwner = reviewBookmarkCorpusOwner
                lastWalkId = next.id
                renderRandom(visible: pool)
                // 随机卡内容换了高度：只重算表头脚部高度钉住旧值（与
                // thisDay 展开同款），须一并重算脚部。
                refreshModulesLayoutPreservingInputFocus()
            } else {
                currentWalkEntry = nil
                randomBookmarkEntrySourceOwner = nil
                resetRandomPersonMemoryPresentation()
                BearyMotion.setHidden(true, on: randomCard)
                refreshModulesLayoutPreservingInputFocus()
                BearyToast.show(in: view, message: NSLocalizedString("profile.random.entry_gone", comment: ""))
            }
            return
        }
        currentWalkEntry = fresh
        randomBookmarkEntrySourceOwner = reviewBookmarkCorpusOwner
        onOpenEntry?(fresh)
    }

    @objc func randomShuffleTapped() {
        let pool = BearyProfilePersonalLogic.visibleEntries(modulesCorpus, isOwn: isOwnProfile, isMutualFriend: isMutualFriend)
        guard !pool.isEmpty else {
            // 池空：旧代码静默返回、无任何提示；明示并藏卡，不留旧篇空壳。
            BearyToast.show(in: view, message: NSLocalizedString("profile.random.no_entries", comment: ""))
            renderRandom(visible: pool)
            // 藏卡改了脚部高度，一并重算脚部（同下换篇过渡）。
            refreshModulesLayoutPreservingInputFocus()
            return
        }
        if pool.count <= 1 {
            // 单篇池换不出新篇：保留当前卡、明示原因，不跳空卡、不假装换了一篇。
            BearyToast.show(in: view, message: NSLocalizedString("profile.random.only_one", comment: ""))
            return
        }
        guard let next = BearyProfilePersonalLogic.memoryEntry(pool: pool, excludingId: currentWalkEntry?.id) else { return }
        currentWalkEntry = next
        randomBookmarkEntrySourceOwner = reviewBookmarkCorpusOwner
        lastWalkId = next.id
        animateRandomSwap(to: next)
        if headerWidthValue > 0 { layoutHeaderForced(widthValue: headerWidthValue) }
    }

    /// 换篇过渡（2026-12-14 记忆回访定版）：新篇内容淡入，卡高以弹簧
    /// （0.25 秒、damping 0.7）同步脚部高度，不跳。减动效直接换。
    /// 以目标篇 id 为令牌：连续点按改写令牌，旧过渡完成时凭令牌丢弃。
    func animateRandomSwap(to entry: Entry) {
        guard let entryId = entry.id, !entryId.isEmpty else {
            renderRandom(visible: BearyProfilePersonalLogic.visibleEntries(modulesCorpus, isOwn: isOwnProfile, isMutualFriend: isMutualFriend))
            refreshModulesLayoutPreservingInputFocus()
            return
        }
        randomWalkSwapEntryId = entryId
        guard !UIAccessibility.isReduceMotionEnabled, randomContentStack.window != nil else {
            applyRandomEntryContent(entry)
            randomContentStack.alpha = 1
            randomThumbView.alpha = 1
            refreshModulesLayoutPreservingInputFocus()
            randomWalkSwapEntryId = nil
            if !randomMemoryAXRevoked, let announcement = randomContentStack.accessibilityLabel {
                UIAccessibility.post(notification: .announcement, argument: announcement)
            }
            return
        }
        applyRandomEntryContent(entry)
        randomContentStack.alpha = 0
        randomThumbView.alpha = 0
        // 先量新高再弹簧落位：脚部高度重算与淡入同动画，高度变化不跳。
        UIView.animate(withDuration: 0.25, delay: 0, usingSpringWithDamping: 0.7, initialSpringVelocity: 0, options: [.beginFromCurrentState], animations: { // beary-lint: allow —— 2026-12-14 Li 定换篇弹簧 0.25/damping 0.7
            self.randomContentStack.alpha = 1
            self.randomThumbView.alpha = 1
            self.refreshModulesLayoutPreservingInputFocus()
            self.view.layoutIfNeeded()
        }, completion: { [weak self] _ in
            guard let self = self, self.randomWalkSwapEntryId == entryId else { return }
            self.randomWalkSwapEntryId = nil
            if !self.randomMemoryAXRevoked, let announcement = self.randomContentStack.accessibilityLabel {
                UIAccessibility.post(notification: .announcement, argument: announcement)
            }
        })
    }

    /// 回访卡内容赋值（日期 / 标题 / 正文三行 + 右侧缩略图）：换篇过渡与直接渲染共用，
    /// 直接渲染（语料刷新、切号复位等）不走淡变，见 renderRandom。
    /// 模块卡标签行（卡片 refreshTagsRow 同款）：清旧 chips 后按 tags 重建；
    /// 无标签时隐藏整行并停用定高约束，不占位。chip 点按进标签聚合页。
    func refreshModuleTagsRow(scrollView: UIScrollView, stack: UIStackView, heightConstraint: NSLayoutConstraint, tags: [String]?) {
        for view in stack.arrangedSubviews {
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        guard let tags = tags, !tags.isEmpty else {
            scrollView.isHidden = true
            heightConstraint.isActive = false
            return
        }
        for tag in tags {
            // polish-p1-16：Hit44 扩命中（行高已扩 44，见标签行定义），
            // 语义字号补 adjusts 跟随字号档。
            let chip = BearyHit44Button(type: .system)
            chip.translatesAutoresizingMaskIntoConstraints = false
            chip.setTitle(tag, for: .normal)
            chip.titleLabel?.font = BearyDynamicType.secondaryFont()
            chip.titleLabel?.adjustsFontForContentSizeCategory = true
            chip.setTitleColor(BearyColors.ink, for: .normal)
            chip.backgroundColor = BearyColors.surface2
            chip.layer.cornerRadius = 999
            chip.contentEdgeInsets = UIEdgeInsets(top: 0, left: 10, bottom: 0, right: 10) // beary-lint: allow —— 与卡片标签 chip 同值（10pt 内边距），改 token 会与卡片不一致
            chip.heightAnchor.constraint(greaterThanOrEqualToConstant: 28).isActive = true
            chip.addTarget(self, action: #selector(moduleTagChipTapped(_:)), for: .touchUpInside)
            chip.accessibilityLabel = String(format: NSLocalizedString("diary_card.tag_chip_a11y", comment: ""), tag)
            stack.addArrangedSubview(chip)
        }
        scrollView.isHidden = false
        heightConstraint.isActive = true
    }

    /// 模块卡标签 chip 点按（卡片 tagChipTapped 同款）：去 “#” 后进标签聚合页。
    @objc func moduleTagChipTapped(_ sender: UIButton) {
        guard let title = sender.title(for: .normal) else { return }
        let tag = title.hasPrefix("#") ? String(title.dropFirst()) : title
        onOpenTag?(tag)
    }

    private var randomMemoryPageIsActive: Bool {
        yearReviewPageActive && isViewLoaded && !view.isHidden && view.window != nil
            && UIApplication.shared.applicationState == .active
    }

    /// The actual source owner is captured with the displayed card. This
    /// path reads no journal file and scans neither the corpus nor names.
    private func randomMemoryCurrentOwner(for entry: Entry) -> BearyBookmarkProjection.Owner? {
        guard !BearyLocalClearDurableState.hasUnresolved, isOwnProfile, randomMemoryPageIsActive,
              let id = entry.id, !id.isEmpty, entry.isContentExposable,
              currentWalkEntry?.id == id,
              let owner = randomBookmarkEntrySourceOwner,
              owner == reviewBookmarkCorpusOwner, owner == BearyBookmarkStore.currentOwner(),
              owner.accountId == viewerUserIdValue, owner.accountId == modulesProfileId,
              entry.authorId == owner.accountId, entry.isMine != false else { return nil }
        if isGuestProfile, !SessionManager.shared.isConfirmedLocalGuest { return nil }
        return owner
    }

    private func setRandomPersonMemory(_ text: String?) {
        let shown = randomMemoryAXRevoked ? nil : text
        if randomPersonMemoryLabel.text != shown { randomPersonMemoryLabel.text = shown }
        if randomPersonMemoryLabel.isHidden != (shown == nil) { randomPersonMemoryLabel.isHidden = shown == nil }
        // A privacy withdrawal must not reconstruct an older title/body from
        // these parts. Only a validated current source may lift the gate.
        if randomMemoryAXRevoked {
            // An explicit non-content label prevents UIKit/VoiceOver from
            // falling back to stale label text within this grouped element.
            randomContentStack.accessibilityLabel = NSLocalizedString("profile.random_walk_title", comment: "")
            return
        }
        var parts = randomMemoryAccessibilityParts
        if let shown, !parts.isEmpty { parts.insert(shown, at: 1) }
        let joined = parts.filter { !$0.isEmpty }.joined(separator: "，")
        let accessibility = joined.isEmpty ? nil
            : String(format: NSLocalizedString("profile.random.accessibility_label", comment: ""), joined)
        if randomContentStack.accessibilityLabel != accessibility {
            randomContentStack.accessibilityLabel = accessibility
        }
    }

    private var hasRandomMemoryProjection: Bool {
        randomMemoryRequestKey != nil || randomMemoryWork != nil || randomPersonMemoryLabel.text != nil
    }

    private func cancelRandomPersonMemoryWork() {
        randomMemoryWork?.cancel()
        randomMemoryWork = nil
        randomMemoryRequestKey = nil
    }

    @objc func clearRandomPersonMemory() {
        cancelRandomPersonMemoryWork()
        randomMemoryAXRevoked = true
        randomWalkSwapEntryId = nil
        setRandomPersonMemory(nil)
    }

    func resetRandomPersonMemoryPresentation(privacyInvalidation: Bool = false) {
        cancelRandomPersonMemoryWork()
        randomMemoryAccessibilityParts = []
        randomMemoryDisplayedEntry = nil
        randomMemoryDisplayRevision &+= 1
        if privacyInvalidation { clearRandomPersonMemory() }
        else { setRandomPersonMemory(nil) }
    }

    @objc func refreshRandomPersonMemory() {
        guard randomMemoryPageIsActive else {
            // Initial rendering can precede attachment to a window. It is
            // not an exposure revocation; real disappearance/resign events
            // have already set the fail-closed AX gate.
            if hasRandomMemoryProjection {
                clearRandomPersonMemory()
            } else {
                cancelRandomPersonMemoryWork()
                setRandomPersonMemory(nil)
            }
            return
        }
        guard !randomCard.isHidden, let entry = randomMemoryDisplayedEntry else {
            cancelRandomPersonMemoryWork()
            setRandomPersonMemory(nil)
            return
        }
        guard let owner = randomMemoryCurrentOwner(for: entry) else {
            clearRandomPersonMemory()
            return
        }
        guard let proof = BearyPeopleStore.currentNamedMemoryExposure(),
              proof.scope.accountId == owner.accountId, proof.scope.authEpoch == owner.authEpoch,
              proof.scope.sessionGeneration == owner.sessionGeneration else {
            // A proven no-person result has no visual label but its key
            // still authorizes the current body. A lost proof revokes that
            // body as well; only an initial, never-proven card may keep its
            // ordinary baseline accessibility.
            if hasRandomMemoryProjection { clearRandomPersonMemory() }
            else {
                cancelRandomPersonMemoryWork()
                setRandomPersonMemory(nil)
            }
            return
        }
        let key = BearyRandomPersonMemoryKey(displayRevision: randomMemoryDisplayRevision,
            owner: owner, scope: proof.scope, peopleRevision: BearyPeopleStore.currentPeopleNameRevision)
        // Group-only updates have no effect on this named-person projection.
        // A completed or in-flight identical key is never rescheduled.
        guard randomMemoryRequestKey != key else { return }
        cancelRandomPersonMemoryWork()
        setRandomPersonMemory(nil)
        let work = BearyRandomPersonMemoryWork()
        randomMemoryRequestKey = key
        randomMemoryWork = work
        let template = NSLocalizedString("profile.random.person_memory", comment: "")
        let locale = BearyLocalizedDate.locale
        BearyPeopleStore.presentationQueue.async { [weak self] in
            guard !work.isCancelled else { return }
            let result = BearyRandomPersonMemoryResult.resolve(entry: entry, proof: proof,
                key: key, template: template, locale: locale, work: work)
            DispatchQueue.main.async { [weak self] in
                guard let self, !work.isCancelled, self.randomMemoryWork === work,
                      self.randomMemoryRequestKey == key else { return }
                self.randomMemoryWork = nil
                guard let result, self.randomMemoryDisplayRevision == key.displayRevision,
                      self.randomMemoryPageIsActive, !self.randomCard.isHidden,
                      self.randomMemoryCurrentOwner(for: entry) == key.owner,
                      key.scope.isCurrentInProcess(),
                      key.peopleRevision == BearyPeopleStore.currentPeopleNameRevision else {
                    self.clearRandomPersonMemory()
                    return
                }
                self.randomMemoryAXRevoked = false
                self.setRandomPersonMemory(result.text)
            }
        }
    }

    func applyRandomEntryContent(_ entry: Entry) {
        let meta = personalDateString(timestampMs: entry.createdAt)
        randomMetaLabel.text = meta
        bindReviewBookmarkMarker(randomBookmarkMarker, entryId: entry.id, sourceOwner: randomBookmarkEntrySourceOwner, row: randomContentStack)
        // 空标题时整行标题不渲染（同那年今日主卡；不再用摘要回退充当标题）。
        let randomTitle = (entry.title ?? "").trimmed
        // 标题行距 pitch = 行高 ×1.36（与本页 personalExcerptAttributed 同款 lineHeightMultiple 机制，2026-12-10 Li 定）。
        let titleParagraph = NSMutableParagraphStyle()
        titleParagraph.lineHeightMultiple = 1.36
        randomTitleLabel.attributedText = randomTitle.isEmpty ? nil : BearyText.inlineAttributedText(from: randomTitle, font: randomTitleLabel.font, color: BearyColors.ink, paragraphStyle: titleParagraph, dark: traitCollection.userInterfaceStyle == .dark, gifImageKeys: entry.images)
        randomTitleLabel.isHidden = randomTitle.isEmpty
        if randomTitle.isEmpty {
            randomTitleGIFOverlay.clear()
        } else {
            randomTitleGIFOverlay.attach(to: randomTitleLabel, gifKeys: entry.images ?? [])
        }
        let body = personalExcerptAttributed(entry: entry, limit: 120, font: randomBodyLabel.font)
        // 仅完整原文与标题相同才略去重复摘要，不能因截断或渲染记号而误藏正文。
        let duplicateBody = !randomTitle.isEmpty && (entry.content ?? "").trimmed == randomTitle
        randomBodyLabel.attributedText = duplicateBody ? nil : body
        randomContentStack.accessibilityTraits = .button
        // Do not erase evidence of an already-authorized presentation before
        // noticing that its source was withdrawn. A new render can arrive
        // before the queued privacy notification, including a no-person card.
        if let previous = randomMemoryRequestKey,
           BearyPeopleStore.currentNamedMemoryExposure()?.scope != previous.scope
            || !previous.scope.isCurrentInProcess()
            || previous.owner != BearyBookmarkStore.currentOwner()
            || BearyLocalClearDurableState.hasUnresolved {
            clearRandomPersonMemory()
        }
        cancelRandomPersonMemoryWork()
        randomMemoryDisplayedEntry = entry
        randomMemoryDisplayRevision &+= 1
        randomMemoryAccessibilityParts = [meta, randomTitle, duplicateBody ? "" : body.string]
        refreshRandomPersonMemory()
        randomBodyLabel.isHidden = duplicateBody || body.length == 0
        if randomBodyLabel.isHidden {
            randomBodyGIFOverlay.clear()
        } else {
            randomBodyGIFOverlay.attach(to: randomBodyLabel, gifKeys: entry.images ?? [])
        }
        // 无卡片改版：正文下双图并排，取前两图；无图整行隐藏不占位。
        // 换篇先拆掉上一篇的高度约束，再按占位高重装，避免旧高度叠在新图上。
        let photoKeys = Array((entry.images ?? []).filter { !$0.isEmpty }.prefix(2))
        randomPhotoKeys = photoKeys
        resetMemoryPhotoHeight(randomThumbView, slot: 0)
        resetMemoryPhotoHeight(randomThumbView2, slot: 1)
        for (index, thumbView) in [randomThumbView, randomThumbView2].enumerated() {
            guard index < photoKeys.count else {
                thumbView.isHidden = true
                thumbView.bearySetImage(url: nil)
                continue
            }
            thumbView.isHidden = false
            let key = photoKeys[index]
            if let localImage = BearySampleDiaries.bundledImage(forKey: key) {
                thumbView.bearySetImage(url: nil)
                thumbView.image = localImage
                applyMemoryPhotoHeight(thumbView, image: localImage, slot: index, key: key, attempt: 0)
            } else {
                thumbView.bearySetImage(
                    url: BearyImageURLs.imageURL(key: key, thumb: true),
                    placeholder: nil,
                    downsampleToWidth: 200 * UIScreen.main.scale,
                    onSuccess: { [weak self] image in
                        self?.applyMemoryPhotoHeight(thumbView, image: image, slot: index, key: key, attempt: 0)
                    })
                // 同 URL 重配会直接返回、不再回调；已显示或缓存命中的图当场定高。
                if let shown = thumbView.image {
                    applyMemoryPhotoHeight(thumbView, image: shown, slot: index, key: key, attempt: 0)
                }
            }
        }
        refreshModuleTagsRow(scrollView: randomTagsScrollView, stack: randomTagsStack, heightConstraint: randomTagsHeightConstraint, tags: entry.tags)
    }

    func renderRandom(visible: [Entry]) {
        guard !visible.isEmpty else {
            // 卡片隐藏时必须同步清空当前条目：旧代码只藏卡不清空，
            // 隐藏后的旧篇仍留在 currentWalkEntry 里，可被点按传进详情。
            currentWalkEntry = nil
            randomBookmarkEntrySourceOwner = nil
            resetRandomPersonMemoryPresentation()
            BearyMotion.setHidden(true, on: randomCard)
            return
        }
        BearyMotion.setHidden(false, on: randomCard)
        if let current = currentWalkEntry, let fresh = visible.first(where: { $0.id == current.id }) {
            // 保留同篇，不保留旧模型：新语料到达后正文、人物和来源一起更新。
            currentWalkEntry = fresh
            randomBookmarkEntrySourceOwner = reviewBookmarkCorpusOwner
        } else if let next = BearyProfilePersonalLogic.memoryEntry(pool: visible, excludingId: lastWalkId) ?? visible.first {
            currentWalkEntry = next
            randomBookmarkEntrySourceOwner = reviewBookmarkCorpusOwner
            lastWalkId = next.id
        } else {
            // 同上：隐藏分支必须清空当前条目，防旧篇残留后被点按。
            currentWalkEntry = nil
            randomBookmarkEntrySourceOwner = nil
            resetRandomPersonMemoryPresentation()
            BearyMotion.setHidden(true, on: randomCard)
            return
        }
        guard let entry = currentWalkEntry else {
            resetRandomPersonMemoryPresentation()
            BearyMotion.setHidden(true, on: randomCard)
            return
        }
        // 直接渲染路径（语料刷新、切号复位、卡片点按重抽）：立即赋值、不淡变；
        // 若此前有换篇过渡在途，令牌清零使其完成回调丢弃、不再覆写此处内容，
        // alpha 归 1 防止过渡半途的淡出态残留。
        randomWalkSwapEntryId = nil
        applyRandomEntryContent(entry)
        randomContentStack.alpha = 1
    }

    // MARK: 批 D —— 年度回顾入口

    @objc func yearReviewTapped() {
        openYearReview()
    }

    /// The owner belongs to the accepted sources, never to the renderer alone.
    func yearReviewCurrentSourceOwner() -> BearyBookmarkProjection.Owner? {
        let owner = BearyBookmarkStore.currentOwner()
        guard let profileId = viewerUserIdValue, profileId == modulesProfileId,
              profileId == owner.accountId, yearReviewLocalOwner == owner,
              modulesServerCorpus.isEmpty || yearReviewServerOwner == owner else { return nil }
        if isGuestProfile, !SessionManager.shared.isConfirmedLocalGuest { return nil }
        return owner
    }

    func renderYear(visible: [Entry], now: Date = Date(), animated: Bool = true) {
        let owner = yearReviewCurrentSourceOwner()
        let entrance = owner.flatMap { _ in
            BearyProfilePersonalLogic.yearReviewEntrance(countable: visible, isOwn: isOwnProfile, now: now)
        }
        applyYearEntrance(entrance, owner: owner, animated: animated)
        scheduleYearReviewBoundary(now: now, calendar: owner == nil || visible.isEmpty
            ? nil : BearyProfilePersonalLogic.reviewCalendar(entries: visible))
    }

    func applyYearEntrance(_ entrance: AnnualReportFillLogic.Entrance?, owner: BearyBookmarkProjection.Owner?, animated: Bool) {
        renderedYearEntrance = entrance
        renderedYearEntranceOwner = entrance == nil ? nil : owner
        BearyMotion.setHidden(entrance == nil, on: yearCard, animated: animated)
        guard let entrance else {
            yearSummaryLabel.text = nil
            yearCard.accessibilityLabel = nil
            return
        }
        yearSummaryLabel.text = NSString.localizedStringWithFormat(NSLocalizedString("profile.year_summary", comment: "") as NSString, entrance.count) as String
        yearCard.accessibilityLabel = [String(format: NSLocalizedString("profile.year_review.accessibility_label", comment: ""), entrance.year), yearSummaryLabel.text ?? ""].joined(separator: "，")
    }

    func cancelYearReviewBoundary() {
        yearReviewBoundaryTimer?.invalidate()
        yearReviewBoundaryTimer = nil
    }

    func scheduleYearReviewBoundary(now: Date, calendar: Calendar?) {
        cancelYearReviewBoundary()
        guard yearReviewPageActive, let calendar,
              let boundary = AnnualReportFillLogic.nextEntranceBoundary(now: now, calendar: calendar) else { return }
        let timer = Timer(fire: boundary, interval: 0, repeats: false) { [weak self] timer in
            guard let self, self.yearReviewPageActive, self.yearReviewBoundaryTimer === timer else { return }
            self.yearReviewBoundaryTimer = nil
            self.refreshYearEntranceForCurrentDate()
        }
        yearReviewBoundaryTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func resetMemoryPhotoHeight(_ thumb: UIImageView, slot: Int) {
        let existing = slot == 0 ? randomThumbHeightConstraint : randomThumb2HeightConstraint
        let constraint = BearyMemoryPhotoLayout.replaceHeightConstraint(
            on: thumb, existing: existing, height: BearyMemoryPhotoLayout.placeholderHeight)
        if slot == 0 {
            randomThumbHeightConstraint = constraint
        } else {
            randomThumb2HeightConstraint = constraint
        }
    }

    func applyMemoryPhotoHeight(_ thumb: UIImageView, image: UIImage, slot: Int, key: String, attempt: Int) {
        guard slot < randomPhotoKeys.count, randomPhotoKeys[slot] == key else { return }
        view.layoutIfNeeded()
        let width = memoryPhotoDisplayWidth(thumb)
        if width <= 1 {
            guard attempt < 3 else { return }
            DispatchQueue.main.async { [weak self] in
                self?.applyMemoryPhotoHeight(thumb, image: image, slot: slot, key: key, attempt: attempt + 1)
            }
            return
        }
        let height = BearyMemoryPhotoLayout.displayHeight(imageSize: image.size, displayWidth: width)
        let existing = slot == 0 ? randomThumbHeightConstraint : randomThumb2HeightConstraint
        if let existing, existing.isActive, abs(existing.constant - height) < 0.5 {
            return
        }
        let constraint = BearyMemoryPhotoLayout.replaceHeightConstraint(on: thumb, existing: existing, height: height)
        if slot == 0 {
            randomThumbHeightConstraint = constraint
        } else {
            randomThumb2HeightConstraint = constraint
        }
        refreshModulesLayoutPreservingInputFocus()
    }

    func memoryPhotoDisplayWidth(_ thumb: UIImageView) -> CGFloat {
        if thumb.bounds.width > 1 { return thumb.bounds.width }
        let rowWidth = thumb.superview?.bounds.width ?? 0
        if rowWidth > 1 { return max((rowWidth - BearySpace.sm) / 2, 1) }
        return 0
    }
}
