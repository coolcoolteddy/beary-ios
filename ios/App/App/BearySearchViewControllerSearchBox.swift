import UIKit

// O-2 拆分：搜索框外观＋输入／清除／重试＋加载更多＋textField 代理（自 BearySearchViewController.swift 纯搬移，零行为变化）

extension BearySearchViewController {

    /// CGColor 不跟随深浅模式自动变：边框色一律这里集中刷新。
    /// 2026-11-07 微明度定版：搜索框聚焦不再画蓝边，改走聚焦阴影（见
    /// updateSearchBoxShadow）；搜索框边框恒为 0，此处不再给它赋边框色。
    func updateBorderColors() {
        retryButton.layer.bearyDynamicBorderColor = BearyColors.line
        updateSearchBoxShadow()
    }

    /// 搜索框阴影（网页 .srch-box）：常态 hairline；聚焦时改走聚焦阴影
    /// （2026-11-07 微明度定版：不再画蓝边）；边框恒为 0；
    /// path 随 bounds 更新见 viewDidLayoutSubviews。
    func updateSearchBoxShadow() {
        let bounds = searchBoxView.bounds
        guard bounds.width > 0 && bounds.height > 0 else { return }
        searchBoxView.layer.borderWidth = 0
        if searchBoxFocused {
            BearyShadow.applyFocused(to: searchBoxView.layer, trait: traitCollection)
        } else {
            BearyShadow.applyHairline(to: searchBoxView.layer, trait: traitCollection)
        }
        // shadowPath 圆角读可见圆角本身（Build 里定 22），不另硬编码。
        searchBoxView.layer.shadowPath = UIBezierPath(
            roundedRect: bounds,
            cornerRadius: searchBoxView.layer.cornerRadius
        ).cgPath
    }

    // MARK: - 输入与搜索

    /// 清空钮显隐与输入框右缘约束同步切换。
    func updateClearButtonVisibility() {
        let showClear = !(searchField.text ?? "").trimmed.isEmpty
        BearyMotion.setHidden(!showClear, on: clearButton)
        searchFieldToBoxTrailing?.isActive = !showClear
        searchFieldToClearLeading?.isActive = showClear
    }

    @objc func searchFieldChanged() {
        // A keyboard/IME callback from a page that just left is not a new
        // search intent. In particular, clearing via the explicit button
        // ends editing and routes back through the container.
        guard stateEmptyDecorPageActive, !view.isHidden else { return }
        clearRetainedSearchDisplayIfOwnerChanged()
        updateClearButtonVisibility()
        searchDebouncer.cancel()
        // 敲键即失效旧请求：序号 +1 使在途搜索回包凭序号丢弃（防抖等待
        // 期内返回的旧词回包也一样，不写回列表、不写最近搜索）；防抖只决定
        // 新请求何时发起，不再是旧请求失效的时机。
        searchSeq += 1
        // 同时作废索引侧旧轮（2026-12-21 搜索卡死）：排队中的旧轮
        // 不再跑零命中直扫/全量指纹，防抖到期只跑最新一轮。
        cancelOwnedSearchIndexLease()
        searchPresentationIntent.reset()
        searchPaginationIntent.reset()
        isLoadingMore = false
        updateSearchFooter()
        resetBoxSearchIcon()
        // 中文组词未提交时不发查询：markedTextRange 非空说明输入法正在
        // 组词，当前文本只是中间态；提交后 editingChanged 会再触发，届时
        // markedTextRange 已空、防抖计时重新开始，才真正发起搜索。
        if searchField.markedTextRange != nil { return }
        let query = (searchField.text ?? "").trimmed
        // Keyboard deletion stays on this page. No query or new index lease is needed.
        guard !query.isEmpty else {
            resetDiscardedSearchDisplay()
            return
        }
        let ticket = searchPresentationIntent.begin(
            owner: currentSearchPresentationOwner(), query: query, sequence: searchSeq)
        // 网页 input 监听口径：250ms 防抖后执行（计时走共用防抖器）。
        searchDebouncer.schedule { [weak self] in
            guard let self = self else { return }
            // 二次守卫：计时到期时若仍在组词，跳过本次、不发中间态查询；
            // 组词提交后的 editingChanged 会重新排期。
            let owner = self.currentSearchPresentationOwner()
            let query = (self.searchField.text ?? "").trimmed
            switch self.searchPresentationIntent.validateDebounce(
                ticket, owner: owner, sequence: self.searchSeq,
                currentQuery: query, composing: self.searchField.markedTextRange != nil) {
            case .accepted:
                self.runSearch(query: ticket.query)
            case .discarded:
                self.discardOwnedSearchPresentation(sequence: ticket.sequence)
            case .invalidated, .obsolete:
                break
            }
        }
    }

    @objc func clearTapped() {
        // 流程册 §六：明确点清空才回时间线；键盘逐字删空仍留在搜索页。
        guard stateEmptyDecorPageActive, !view.isHidden,
              !(searchField.text ?? "").trimmed.isEmpty else { return }
        // Settle IME first, then retire its final editingChanged/debounce
        // along with first-page and pagination work owned by this page.
        view.endEditing(true)
        searchDebouncer.cancel()
        searchSeq += 1
        cancelOwnedSearchIndexLease()
        searchPresentationIntent.reset()
        searchPaginationIntent.reset()
        // A delayed first-entry focus (or snapshot reload on return) must
        // not restore the just-cleared search.
        searchFieldFocusedOnce = true
        // Same route as the back button; the container immediately hides
        // search before starting timeline's fade. Clear the display behind
        // that transition, rather than flashing initial state on exit.
        backTapped()
        UIView.performWithoutAnimation {
            searchField.text = ""
            updateClearButtonVisibility()
            resetDiscardedSearchDisplay()
        }
    }

    @objc func retryTapped() {
        // sweep32-2：尾行翻页失败的重试只重跑翻页（loadMore 再试），不重跑整搜；
        // 其余失败态仍按网页口径立即重跑上一次关键词，不走防抖。
        if loadMoreFailed && searchFooterRetryIsLoadMore {
            loadMore(retryFailedOnly: true)
            return
        }
        runSearch(query: lastQuery)
    }


    /// sweep32-2 搜索翻页：滑到底自动拉下一批（见 scrollViewDidScroll），
    /// 脚部只亮状态，不再有手动“加载更多”钮。
    /// 本地优先：只翻本地 FTS（BearyMineSearchIndex），后台算、回主线程合并；
    /// 本地查询不可用时保留已验证的同源结果及偏移，尾行提供重试。
    /// 新搜索会使 searchSeq 变化，旧翻页回包凭序号丢弃，不碰 UI。
    /// Resume only the retained same-owner result. Container hide and UIKit
    /// disappearance may both arrive; consume the interruption just once.
    func resumeSearchPaginationIfNeeded() {
        guard stateEmptyDecorPageActive, viewIfLoaded?.window != nil, !view.isHidden else { return }
        clearRetainedSearchDisplayIfOwnerChanged()
        let owner = currentSearchPresentationOwner()
        if let result = searchPaginationIntent.result, result.owner != owner {
            discardOwnedSearchPresentation(sequence: searchSeq)
            return
        }
        let query = (searchField.text ?? "").trimmed
        if showingResults, retainedSearchDisplayOwner == owner,
           searchField.markedTextRange == nil {
            searchPaginationIntent.renewAfterReturn(owner: owner, query: query) {
                BearyMineSearchIndex.shared.beginSearch()
            }
            if searchPaginationIntent.consumeInterrupted(owner: owner, query: query) {
                loadMore()
            }
        }
    }

    func loadMore(retryFailedOnly: Bool = false) {
        clearRetainedSearchDisplayIfOwnerChanged()
        guard showingResults, !isLoadingMore, stateEmptyDecorPageActive,
              viewIfLoaded?.window != nil, !view.isHidden,
              searchPresentationIntent.pending == nil,
              searchField.markedTextRange == nil else { return }
        let owner = currentSearchPresentationOwner()
        guard let result = searchPaginationIntent.result else { return }
        guard result.owner == owner, retainedSearchDisplayOwner == owner else {
            discardOwnedSearchPresentation(sequence: searchSeq)
            return
        }
        guard let query = lastRenderedQuery, !query.isEmpty,
              query == (searchField.text ?? "").trimmed, lastRenderedData != nil,
              searchMineLocalHasMore else { return }
        // Explicit retry is for the failed continuation only. Automatic
        // scroll triggers do not repeatedly re-enter the failing page.
        guard retryFailedOnly ? (loadMoreFailed && searchFooterRetryIsLoadMore) : !loadMoreFailed else { return }
        guard retainedMineSearchSource?.isCurrentForPresentation() == true else {
            resetSearchPagination()
            showFailedState()
            return
        }
        let generation = BearyMineSearchIndex.shared.currentSearchGeneration()
        // A different global index owner is not a continuation of these rows.
        guard searchPaginationIntent.indexLease == generation else { return }
        guard let ticket = searchPaginationIntent.begin(owner: owner, query: query,
            sequence: searchSeq, indexGeneration: generation, offset: searchMineLocalOffset) else { return }
        isLoadingMore = true
        loadMoreFailed = false
        searchFooterRetryIsLoadMore = false
        updateSearchFooter()
        // The page ticket owns query, account, generation and offset. The
        // read-only bookmark projection keeps its independent source proof.
        let bookmarkPageOwner = BearyBookmarkStore.currentOwner()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let pageResult = BearyMineSearchIndex.shared.searchMine(query: ticket.result.query,
                accountId: ticket.result.owner.accountId ?? SessionManager.localAccountId,
                sessionGeneration: ticket.result.owner.sessionGeneration,
                authEpoch: ticket.result.owner.authEpoch, offset: ticket.offset, generation: ticket.indexGeneration)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.stateEmptyDecorPageActive, self.viewIfLoaded?.window != nil,
                      !self.view.isHidden else { return }
                switch self.searchPaginationIntent.finish(ticket, owner: self.currentSearchPresentationOwner(),
                    query: (self.searchField.text ?? "").trimmed, sequence: self.searchSeq,
                    indexGeneration: BearyMineSearchIndex.shared.currentSearchGeneration(),
                    offset: self.searchMineLocalOffset) {
                case .obsolete:
                    return
                case .ownerChanged:
                    self.discardOwnedSearchPresentation(sequence: ticket.sequence)
                    return
                case .invalidated:
                    self.isLoadingMore = false
                    self.updateSearchFooter()
                    return
                case .accepted:
                    break
                }
                // Merge into current result, not the old mutable snapshot
                // captured before an edit/deletion changed existing rows.
                guard self.showingResults, self.retainedSearchDisplayOwner == ticket.result.owner,
                      self.lastRenderedQuery == ticket.result.query, var merged = self.lastRenderedData else {
                    self.isLoadingMore = false
                    self.updateSearchFooter()
                    return
                }
                // A new page must continue the same verified source. If
                // privacy/source changed, old rows cannot be retained.
                guard let retainedSource = self.retainedMineSearchSource,
                      retainedSource.isCurrentForPresentation() else {
                    self.resetSearchPagination()
                    self.showFailedState()
                    return
                }
                guard pageResult.isAvailableForPresentation, let pageSource = pageResult.source else {
                    self.isLoadingMore = false
                    self.loadMoreFailed = true
                    self.searchFooterRetryIsLoadMore = true
                    self.updateSearchFooter()
                    return
                }
                guard pageSource == retainedSource else {
                    self.resetSearchPagination()
                    self.showFailedState()
                    return
                }
                let page = pageResult.entries
                if self.searchBookmarkDataOwner != bookmarkPageOwner || bookmarkPageOwner != BearyBookmarkStore.currentOwner() {
                    self.searchBookmarkDataOwner = nil
                }
                self.searchMineLocalHasMore = BearyPagination.hasMoreByPage(count: page.count, pageSize: 20)
                self.searchMineLocalOffset += page.count
                var freshLocalIds = self.ftsMineEntryIds
                let newLocalEntries = page.filter { entry in
                    guard let id = entry.id else { return true }
                    guard !freshLocalIds.contains(id) else { return false }
                    freshLocalIds.insert(id)
                    return true
                }
                self.ftsMineEntryIds = freshLocalIds
                self.searchLocalMineEntries.append(contentsOf: newLocalEntries)
                var seenMineEntryIds = Set<String>(self.rowEntryIds)
                seenMineEntryIds.formUnion(merged.mine?.compactMap { $0.id } ?? [])
                let fresh = newLocalEntries.filter { entry in
                    guard let id = entry.id, !seenMineEntryIds.contains(id) else { return false }
                    seenMineEntryIds.insert(id)
                    return true
                }
                if !fresh.isEmpty {
                    if merged.mine == nil {
                        merged.mine = fresh
                    } else {
                        merged.mine?.append(contentsOf: fresh)
                    }
                    self.appendResultRows(data: merged, mine: fresh, query: ticket.result.query)
                }
                self.isLoadingMore = false
                self.loadMoreFailed = false
                self.searchFooterRetryIsLoadMore = false
                self.updateSearchFooter()
            }
        }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        guard textField === searchField, stateEmptyDecorPageActive, !view.isHidden,
              textField.markedTextRange == nil else { return false }
        // A Return on a programmatically cleared field (or an IME commit
        // without editingChanged) must still retire the old accepted display.
        let query = (textField.text ?? "").trimmed
        if query.isEmpty {
            searchFieldChanged()
        } else {
            searchDebouncer.cancel()
            // 键盘「搜索」提交的才是最终用词：记一次最近搜索。
            recordRecentSearch(query)
            runSearch(query: query)
        }
        textField.resignFirstResponder()
        return true
    }

    func textFieldDidBeginEditing(_ textField: UITextField) {
        searchBoxFocused = true
        updateBorderColors()
    }

    func textFieldDidEndEditing(_ textField: UITextField) {
        searchBoxFocused = false
        updateBorderColors()
    }
}
