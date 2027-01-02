import UIKit

// O-2 拆分：执行搜索＋状态机＋快照横幅＋开发模式（自 BearySearchViewController.swift 纯搬移，零行为变化）

extension BearySearchViewController {

    func runSearch(query: String, allowIndexCatchUp: Bool = true) {
        clearRetainedSearchDisplayIfOwnerChanged()
        let trimmed = query.trimmed
        // Defensive fallback for retry/other callers; empty text is not a
        // request and must not advance another scene's shared FTS generation.
        guard !trimmed.isEmpty else {
            searchDebouncer.cancel()
            searchSeq += 1
            cancelOwnedSearchIndexLease()
            searchPresentationIntent.reset()
            resetDiscardedSearchDisplay()
            return
        }
        _ = discardInvalidMineSearchSource()
        needsMineSourceRefresh = false
        mineSourceRefreshLease = nil
        awaitingMineIndexSequence = nil
        awaitingMineIndexGeneration = nil
        mineIndexCatchUpCompletion = nil
        lastQuery = trimmed
        // 序号防旧请求：每次执行序号 +1，在途回包凭序号失效（与网页 srchSeq 同口径）。
        searchSeq += 1
        let seq = searchSeq
        let bookmarkSourceOwner = BearyBookmarkStore.currentOwner()
        // 可取消（2026-12-21 搜索卡死）：新一轮作废旧轮，旧轮在
        // 索引串行队列里排到即返回、重活中途过期即停，不再排队跑完；
        // searchSeq 仍作回包第二道守卫。
        let generation = BearyMineSearchIndex.shared.beginSearch()
        // Keep local search loading-free without inferring pending work from UI.
        resetSearchPagination()
        resetBoxSearchIcon()
        let ticket = searchPresentationIntent.begin(
            owner: currentSearchPresentationOwner(), query: trimmed, sequence: seq, indexGeneration: generation)
        if showingResults {
            setSearchFooter(failed: false)
        } else {
            showLoadingState()
        }
        // 本地优先：只搜本机 FTS（BearyMineSearchIndex），不再发服务端搜索。
        // 后台算、回主线程交结果；旧轮凭轮次取消、回包凭 searchSeq 丢弃。
        let catchUp: ((Bool, BearyMineSearchIndex.PageSourceStamp?) -> Void)? = allowIndexCatchUp ? { [weak self] success, source in
            guard let self, self.searchSeq == seq, self.currentSearchPresentationOwner() == ticket.owner,
                  (self.searchField.text ?? "").trimmed == trimmed else { return }
            self.mineIndexCatchUpCompletion = (seq, generation, ticket.owner, success, source)
            self.finishMineIndexCatchUpIfNeeded()
        } : nil
        DispatchQueue.global(qos: .userInitiated).async {
            let mineResult = BearyMineSearchIndex.shared.searchMine(query: trimmed, accountId: ticket.owner.accountId ?? SessionManager.localAccountId,
                sessionGeneration: ticket.owner.sessionGeneration,
                authEpoch: ticket.owner.authEpoch, generation: generation, onCatchUp: catchUp)
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.stateEmptyDecorPageActive,
                      self.viewIfLoaded?.window != nil, !self.view.isHidden else { return }
                let owner = self.currentSearchPresentationOwner()
                switch self.searchPresentationIntent.finish(ticket, owner: owner, sequence: self.searchSeq,
                    indexGeneration: BearyMineSearchIndex.shared.currentSearchGeneration()) {
                case .accepted:
                    break
                case .discarded:
                    self.discardOwnedSearchPresentation(sequence: ticket.sequence)
                    return
                case .invalidated:
                    // Another scene/new global query owns that index now.
                    // Do not cancel it or mistake cancellation for zero hits.
                    self.resetBoxSearchIcon()
                    self.clearRetainedSearchDisplayIfOwnerChanged()
                    if !self.showingResults { self.showInitialState() }
                    return
                case .obsolete:
                    return
                }
                self.resetBoxSearchIcon()
                if mineResult.outcome == .awaitingIndex, allowIndexCatchUp,
                   mineResult.source?.isCurrentForPresentation() == true {
                    self.awaitingMineIndexSequence = seq
                    self.awaitingMineIndexGeneration = generation
                    if !self.discardInvalidMineSearchSource(), !self.showingResults { self.showLoadingState() }
                    self.finishMineIndexCatchUpIfNeeded()
                    return
                }
                self.awaitingMineIndexSequence = nil
                self.awaitingMineIndexGeneration = nil
                self.mineIndexCatchUpCompletion = nil
                guard mineResult.isAvailableForPresentation, let source = mineResult.source else {
                    // A privacy notification may have withdrawn an older
                    // display while this first-page ticket was running.
                    if self.refreshInvalidMineSearchIfNeeded() { return }
                    // Keep prior results only when their source and owner remain valid.
                    if self.showingResults, self.retainedSearchDisplayOwner == ticket.owner,
                       self.retainedMineSearchSource?.isCurrentForPresentation() == true {
                        self.showFailedStateKeepingResults()
                    } else {
                        self.showFailedState()
                    }
                    return
                }
                self.needsMineSourceRefresh = false
                self.mineSourceRefreshLease = nil
                self.searchPaginationIntent.commitFirst(ticket)
                self.searchBookmarkDataOwner = bookmarkSourceOwner == BearyBookmarkStore.currentOwner()
                    ? bookmarkSourceOwner : nil
                self.searchLocalMineEntries = mineResult.entries
                self.searchMineLocalOffset = mineResult.entries.count
                self.searchMineLocalHasMore = BearyPagination.hasMoreByPage(count: mineResult.entries.count, pageSize: 20)
                self.ftsMineEntryIds = Set(mineResult.entries.compactMap { $0.id })
                self.partialArchiveNotice = mineResult.partialArchive
                self.searchMineLocalOnly = true
                let localOnly = SearchResult(users: nil, entries: nil, mine: self.searchLocalMineEntries)
                self.renderResults(data: localOnly, query: trimmed, bindThumbnails: false)
                self.retainedSearchDisplayOwner = self.showingResults ? ticket.owner : nil
                self.retainedMineSearchSource = self.showingResults ? source : nil
                self.bindSearchThumbnails(mineResult.entries)
                self.bindFreshSearchBookmarkMarkers(entries: mineResult.entries)
                if self.searchMineLocalHasMore {
                    self.loadMoreFailed = false
                    self.searchFooterRetryIsLoadMore = false
                    self.updateSearchFooter()
                }
            }
        }
    }

    /// Source withdrawals remove summaries and pagination state immediately.
    /// No archive reads on UI paths; a fresh query is a separate owned request.
    @discardableResult
    func discardInvalidMineSearchSource() -> Bool {
        guard showingResults, retainedMineSearchSource?.isCurrentForPresentation() != true else { return false }
        needsMineSourceRefresh = true
        mineSourceRefreshLease = searchPresentationIntent.pending?.indexGeneration
            ?? searchPaginationIntent.indexLease ?? awaitingMineIndexGeneration
        resetSearchPagination()
        retainedMineSearchSource = nil
        retainedSearchDisplayOwner = nil
        searchBookmarkDataOwner = nil
        lastRenderedData = nil
        lastRenderedQuery = nil
        lastResultQuery = nil
        lastResultRowKeys = []
        savedResultsOffsetY = nil
        partialArchiveNotice = false
        showingSearchSnapshot = false
        searchSnapshotSavedAt = nil
        showLoadingState()
        return true
    }

    @objc func handleMinePrivacySourceChanged() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.handleMinePrivacySourceChanged() }
            return
        }
        guard isViewLoaded else { return }
        clearRetainedSearchDisplayIfOwnerChanged()
        let revoked = discardInvalidMineSearchSource()
        if refreshInvalidMineSearchIfNeeded() { return }
        // A disk snapshot or another scene may not own an index lease.
        // Do not seize it on a notification; show the existing retry UI.
        if revoked, stateEmptyDecorPageActive, viewIfLoaded?.window?.isKeyWindow == true,
           searchPresentationIntent.pending == nil, awaitingMineIndexSequence == nil,
           mineSourceRefreshLease != BearyMineSearchIndex.shared.currentSearchGeneration() {
            showFailedState()
        }
    }

    @discardableResult
    func refreshInvalidMineSearchIfNeeded(allowNewOwner: Bool = false) -> Bool {
        guard needsMineSourceRefresh, stateEmptyDecorPageActive, viewIfLoaded?.window?.isKeyWindow == true,
              !view.isHidden, UIApplication.shared.applicationState == .active,
              allowNewOwner || mineSourceRefreshLease == BearyMineSearchIndex.shared.currentSearchGeneration(),
              searchPresentationIntent.pending == nil, awaitingMineIndexSequence == nil,
              searchField.markedTextRange == nil,
              BearyPeoplePublicationFence.shared.current() != nil else { return false }
        let query = (searchField.text ?? "").trimmed
        guard !query.isEmpty else { needsMineSourceRefresh = false; return false }
        needsMineSourceRefresh = false
        mineSourceRefreshLease = nil
        runSearch(query: query)
        return true
    }

    func retireMineCatchUpForLeave() {
        if awaitingMineIndexSequence != nil {
            needsMineSourceRefresh = true
            mineSourceRefreshLease = awaitingMineIndexGeneration
        }
        awaitingMineIndexSequence = nil
        awaitingMineIndexGeneration = nil
        mineIndexCatchUpCompletion = nil
    }

    func finishMineIndexCatchUpIfNeeded() {
        guard let sequence = awaitingMineIndexSequence,
              let completion = mineIndexCatchUpCompletion,
              completion.sequence == sequence, sequence == searchSeq,
              awaitingMineIndexGeneration == completion.indexGeneration else { return }
        awaitingMineIndexSequence = nil
        awaitingMineIndexGeneration = nil
        mineIndexCatchUpCompletion = nil
        guard completion.owner == currentSearchPresentationOwner(),
              (searchField.text ?? "").trimmed == lastQuery else { return }
        guard stateEmptyDecorPageActive, viewIfLoaded?.window?.isKeyWindow == true, !view.isHidden,
              UIApplication.shared.applicationState == .active,
              searchPresentationIntent.pending == nil, searchField.markedTextRange == nil,
              BearyMineSearchIndex.shared.currentSearchGeneration() == completion.indexGeneration else {
            needsMineSourceRefresh = true
            mineSourceRefreshLease = completion.indexGeneration
            return
        }
        if completion.success, completion.source?.isCurrentForPresentation() == true {
            // A single automatic retry for this successful catch-up. If
            // the next request is unavailable, the ordinary retry UI wins.
            runSearch(query: lastQuery, allowIndexCatchUp: false)
        } else if showingResults, retainedMineSearchSource?.isCurrentForPresentation() == true,
                  retainedSearchDisplayOwner == currentSearchPresentationOwner() {
            showFailedStateKeepingResults()
        } else {
            showFailedState()
        }
    }

    /// The local query has no busy ring. Also stop any previously installed
    /// spin when an intent is cancelled or a page leaves.
    func resetBoxSearchIcon() {
        BearyMotion.setHidden(false, on: searchIconView)
        BearyMotion.setHidden(true, on: boxRingView)
        BearyIconMotion.stopSpin(on: boxRingView, key: "bearyBoxSpin")
    }

    // MARK: - 状态渲染（网页 srchStateHtml 四态口径）

    /// 无结果空态上三分之一（Li 2026-12-21 定）：wrap 撑满视口、
    /// 栈中心坐 wrap 上三分之一；其余态切回贴顶原样。离开无结果态（结果／失败／
    /// 加载藏起 wrap）必须关掉视口高约束，否则与栈内隐藏塌高打架。
    func setNoneStateCentered(_ centered: Bool) {
        if !centered { setEmptyIllustration(nil) }
        stateStackTopConstraint?.isActive = !centered
        stateStackBottomConstraint?.isActive = !centered
        stateStackCenterYConstraint?.isActive = centered
        stateWrapViewportHeightConstraint?.isActive = centered
    }

    private func setEmptyIllustration(_ illustration: BearyIllustration?) {
        emptyIllustration.update(illustration, in: stateEmptyIconWrap)
        stateEmptyCircleView.isHidden = emptyIllustration.isInstalled
        stateEmptyDecorViews.forEach { $0.isHidden = emptyIllustration.isInstalled }
    }

    func showState(title: String?, sub: String?, showRetry: Bool, loading: Bool, emptyActionTitle: String? = nil, illustration: BearyIllustration? = nil, onEmptyAction: (() -> Void)? = nil) {
        // 8-6：非错误态一律藏起错误 wrap（stack arranged subview，隐藏即塌掉）。
        errorStateWrap.isHidden = true
        errorStateWrap.alpha = 1
        let wasStateHidden = stateWrap.isHidden
        showingResults = false
        retainedSearchDisplayOwner = nil
        resultsStack.isHidden = true
        setSearchFooter(failed: false)
        // Q9：最近搜索只属于初始态，其他状态一律隐藏（初始态由 showInitialState 重亮）。
        recentWrap.isHidden = true
        clearResultRows()
        stateWrap.isHidden = false
        stateTitleLabel.text = title
        stateTitleLabel.isHidden = (title == nil)
        stateSubLabel.text = sub
        stateSubLabel.isHidden = (sub == nil)
        // 无副文时标题直达按钮：标题后距 24（有副文时 8 接副文），
        // 与 BearyStateView／BearyEmptyStateView 同口径。
        stateStack.setCustomSpacing(sub == nil ? BearySpace.xxl : BearySpace.sm, after: stateTitleLabel)
        retryButton.isHidden = !showRetry
        stateIconView.isHidden = loading
        stateRingView.isHidden = !loading
        // 无结果空态：CTA 在时藏起 56 圆，使用原空态槽和 CTA；
        // 其余态 CTA 与空态图恒藏。
        let isNoneState = emptyActionTitle != nil
        setNoneStateCentered(isNoneState)
        stateCircle.isHidden = isNoneState
        stateEmptyIconWrap.isHidden = !isNoneState
        if isNoneState {
            setEmptyIllustration(illustration)
            startEmptyDecorAnimation()
        } else {
            stopEmptyDecorAnimation()
        }
        emptyActionButton.isHidden = !isNoneState
        if let emptyActionTitle = emptyActionTitle {
            emptyActionButton.setTitle(emptyActionTitle, for: .normal)
        }
        self.emptyActionHandler = onEmptyAction
        if loading {
            BearyIconMotion.startSpin(on: stateRingView, duration: BearyIconMotion.spinDuration, key: "bearyStateSpin")
        } else {
            BearyIconMotion.stopSpin(on: stateRingView, key: "bearyStateSpin")
        }
        // 新规矩 (b)：状态区首次出现淡入（同态内文案更换不重播；减动效直显）。
        if wasStateHidden && !UIAccessibility.isReduceMotionEnabled {
            stateWrap.alpha = 0
            UIView.animate(withDuration: BearyMotion.micro, animations: {
                self.stateWrap.alpha = 1
            })
        } else {
            stateWrap.alpha = 1
        }
    }

    /// 搜索保留已定版小物件和构图，只按共享空态规范错相位漂浮。
    /// 中心图标不呼吸、物件透明度恒定；同态重复渲染不重启。
    func startEmptyDecorAnimation() {
        guard !emptyIllustration.isInstalled, stateEmptyDecorPageActive, viewIfLoaded?.window != nil,
              !stateWrap.isHidden, !stateEmptyIconWrap.isHidden,
              UIApplication.shared.applicationState == .active,
              BearyMotion.allowsPersistentAnimation else {
            stopEmptyDecorAnimation()
            return
        }
        var ancestor: UIView? = stateEmptyIconWrap
        while let current = ancestor {
            guard !current.isHidden else {
                stopEmptyDecorAnimation()
                return
            }
            ancestor = current.superview
        }
        guard !stateEmptyDecorAnimating else { return }
        stateEmptyDecorAnimating = true
        for (index, decor) in stateEmptyDecorViews.enumerated() {
            let base = stateEmptyDecorBaseTransforms[index]
            let spec = BearyStateView.emptyDecorMotion(at: index)
            decor.alpha = spec.alpha
            decor.transform = base
            UIView.animate(withDuration: spec.duration, delay: spec.delay,
                           options: [.curveEaseInOut, .autoreverse, .repeat, .allowUserInteraction],
                           animations: {
                decor.transform = base.concatenating(
                    CGAffineTransform(translationX: spec.driftX, y: -3))
            })
        }
    }

    func stopEmptyDecorAnimation() {
        stateEmptyDecorAnimating = false
        for (index, decor) in stateEmptyDecorViews.enumerated() {
            decor.layer.removeAllAnimations()
            decor.alpha = BearyStateView.emptyDecorMotion(at: index).alpha
            decor.transform = stateEmptyDecorBaseTransforms[index]
        }
    }

    /// 常驻动画系统门翻转或回到前台：清掉旧动画，仅在当前空态重启。
    @objc func handleEmptyDecorForeground() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.handleEmptyDecorForeground() }
            return
        }
        _ = discardInvalidMineSearchSource()
        _ = refreshInvalidMineSearchIfNeeded()
        stopEmptyDecorAnimation()
        startEmptyDecorAnimation()
    }

    @objc func handleEmptyDecorSuspended() {
        stopEmptyDecorAnimation()
    }

    @objc func emptyActionTapped() {
        self.emptyActionHandler?()
    }

    func showInitialState() {
        retainedMineSearchSource = nil
        // D8 范围说明一句：初始态副文说清搜什么、不搜什么（评论不进
        // 索引）；登录与否同显，不再只给登录用户（03-08 残留一并收）。
        showState(title: nil, sub: NSLocalizedString("search.scope_hint", comment: ""), showRetry: false, loading: false)
        // Q9：初始态补最近搜索（无记录时整区隐藏）。
        renderRecentSearches()
        // 开发者模式强制态（仅内存）：初始态即按强制态渲染。
        if BearyDevPreviewState.forcedSearch != .none {
            applyDevForcedSearch()
        }
    }

    /// Legacy cache rows are not a current source receipt. Restore only the
    /// prior query, then use the normal current-source search when this page
    /// owns the active presentation; never display an unproven cached Entry.
    func loadLatestSearchSnapshot() {
        guard BearySnapshotFlags.isDiskSnapshotEnabled else { return }
        guard (searchField.text ?? "").trimmed.isEmpty, showingResults == false,
              let publication = BearyPeoplePublicationFence.shared.current(),
              let bucket = BearyLocalBucket.confirmedBucket() else { return }
        let seq = searchSeq
        let snapshotOwner = currentSearchPresentationOwner()
        let indexGeneration = BearyMineSearchIndex.shared.currentSearchGeneration()
        let trashSequence = BearyTrashSyncStore.currentWriteSequence()
        let tombstoneRevision = BearyTombstoneStore.currentPeopleExposureRevision()
        BearySearchCache.loadLatestQuery(bucket: bucket) { [weak self] query in
            guard let self, BearySnapshotFlags.isDiskSnapshotEnabled,
                  seq == self.searchSeq,
                  snapshotOwner == self.currentSearchPresentationOwner(),
                  BearyPeoplePublicationFence.shared.current() == publication,
                  BearyTrashSyncStore.currentWriteSequence() == trashSequence,
                  BearyTombstoneStore.currentPeopleExposureRevision() == tombstoneRevision,
                  (self.searchField.text ?? "").trimmed.isEmpty, !self.showingResults,
                  let query, !query.trimmed.isEmpty else { return }
            self.searchField.text = query
            self.updateClearButtonVisibility()
            self.lastQuery = query.trimmed
            self.needsMineSourceRefresh = true
            self.mineSourceRefreshLease = indexGeneration
            // Do not seize another scene's generation. Hidden pages keep
            // only the query; explicit return uses the same owned search.
            _ = self.refreshInvalidMineSearchIfNeeded()
        }
    }

    /// C-P1-6：快照标注横幅——当前结果来自磁盘快照时在 resultsStack 首位
    /// 亮「上次数据·X 前」（13pt 灰字，同本地横幅样式）；新搜索 / 切号 /
    /// 清结果时摘掉。renderResults 与 showFailedStateKeepingResults 末尾
    /// 随三横幅一并刷新。
    func updateSnapshotStaleBanner() {
        guard showingResults, showingSearchSnapshot,
              let savedAt = searchSnapshotSavedAt else {
            removeSnapshotStaleBanner()
            return
        }
        let ms = Int(savedAt.timeIntervalSince1970 * 1000)
        guard let relative = BearyVisibilityText.publishedRelativeString(publishedAtMs: ms) else {
            removeSnapshotStaleBanner()
            return
        }
        let format = NSLocalizedString("snapshot.stale_data", comment: "")
        let text = String(format: format, relative)
        if let banner = snapshotStaleBanner, banner.superview == resultsStack,
           let label = banner.subviews.first as? UILabel {
            label.text = text
            return
        }
        removeSnapshotStaleBanner()
        let wrap = UIView()
        wrap.translatesAutoresizingMaskIntoConstraints = false
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = BearyDynamicType.secondaryFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.gray
        label.numberOfLines = 0
        label.text = text
        wrap.addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: wrap.topAnchor, constant: 12),
            label.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: BearySpace.tightGap),
            label.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -BearySpace.tightGap),
            label.bottomAnchor.constraint(equalTo: wrap.bottomAnchor, constant: -4),
        ])
        snapshotStaleBanner = wrap
        resultsStack.insertArrangedSubview(wrap, at: 0)
    }

    func removeSnapshotStaleBanner() {
        guard let banner = snapshotStaleBanner else { return }
        snapshotStaleBanner = nil
        resultsStack.removeArrangedSubview(banner)
        banner.removeFromSuperview()
    }

    /// 开发者模式变化：强制态切换直接置态渲染；清除后回初始态。
    @objc func handleDevModeChanged(_ note: Notification) {
        let kind = (note.userInfo?["kind"] as? String) ?? ""
        guard kind == "forcedSearch" || kind == "account" else { return }
        if kind == "account" {
            clearRetainedSearchDisplayIfOwnerChanged()
            // 账号切换：用缓存数据重渲染搜索行（只改显示）。
            if showingResults, retainedSearchDisplayOwner == currentSearchPresentationOwner(),
               let data = lastRenderedData, let query = lastRenderedQuery {
                renderResults(data: data, query: query)
            }
            return
        }
        applyDevForcedSearch()
    }

    /// 开发者模式搜索强制态（仅内存）：error / empty / loading 直接渲染，不发请求。
    func applyDevForcedSearch() {
        switch BearyDevPreviewState.forcedSearch {
        case .none:
            showInitialState()
        case .error:
            showFailedState()
        case .empty:
            showState(title: NSLocalizedString("search.empty.no_results.title", comment: ""), sub: NSLocalizedString("search.empty.no_results.subtitle", comment: ""), showRetry: false, loading: false, emptyActionTitle: NSLocalizedString("search.empty.action", comment: ""), onEmptyAction: { [weak self] in self?.onCompose?() })
        case .loading:
            showLoadingState()
        }
    }
}
