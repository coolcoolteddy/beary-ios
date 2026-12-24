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
        updateClearButtonVisibility()
        searchDebouncer.cancel()
        // 敲键即失效旧请求：序号 +1 使在途搜索回包凭序号丢弃（防抖等待
        // 期内返回的旧词回包也一样，不写回列表、不写最近搜索）；防抖只决定
        // 新请求何时发起，不再是旧请求失效的时机。
        searchSeq += 1
        // 同时作废索引侧旧轮（2026-12-21 搜索卡死）：排队中的旧轮
        // 不再跑零命中直扫/全量指纹，防抖到期只跑最新一轮。
        BearyMineSearchIndex.shared.cancelSearches()
        // 中文组词未提交时不发查询：markedTextRange 非空说明输入法正在
        // 组词，当前文本只是中间态；提交后 editingChanged 会再触发，届时
        // markedTextRange 已空、防抖计时重新开始，才真正发起搜索。
        if searchField.markedTextRange != nil { return }
        // 网页 input 监听口径：250ms 防抖后执行（计时走共用防抖器）。
        searchDebouncer.schedule { [weak self] in
            guard let self = self else { return }
            // 二次守卫：计时到期时若仍在组词，跳过本次、不发中间态查询；
            // 组词提交后的 editingChanged 会重新排期。
            if self.searchField.markedTextRange != nil { return }
            self.runSearch(query: self.searchField.text ?? "")
        }
    }

    @objc func clearTapped() {
        searchField.text = ""
        updateClearButtonVisibility()
        searchDebouncer.cancel()
        runSearch(query: "")
        searchField.becomeFirstResponder()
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
    /// 本地腿失败返回 []（与空结果同形）：不计失败，只按取尽处理。
    /// 新搜索会使 searchSeq 变化，旧翻页回包凭序号丢弃，不碰 UI。
    func loadMore(retryFailedOnly: Bool = false) {
        guard showingResults, !isLoadingMore else { return }
        guard let query = lastRenderedQuery, !query.isEmpty else { return }
        guard var merged = lastRenderedData else { return }
        guard searchMineLocalHasMore, !retryFailedOnly else { return }
        isLoadingMore = true
        loadMoreFailed = false
        searchFooterRetryIsLoadMore = false
        updateSearchFooter()
        let seq = searchSeq
        let bookmarkPageOwner = BearyBookmarkStore.currentOwner()
        // 翻页沿用本轮轮次：敲键/新搜索作废轮次时翻页一并停，
        // 翻页自己不 bump 轮次、不作废本轮首批。
        let generation = BearyMineSearchIndex.shared.currentSearchGeneration()
        var mergedChanged = false
        var seenMineEntryIds = Set<String>(rowEntryIds)
        let localOffset = searchMineLocalOffset
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let page = BearyMineSearchIndex.shared.searchMine(query: query, offset: localOffset, generation: generation).entries
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                if seq != self.searchSeq { return }
                // Preserve paging behavior; only the new marker has an owner proof.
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
                var fresh: [Entry] = []
                for entry in page {
                    guard let entryId = entry.id else { continue }
                    if !seenMineEntryIds.contains(entryId) {
                        seenMineEntryIds.insert(entryId)
                        fresh.append(entry)
                    }
                }
                if !fresh.isEmpty {
                    mergedChanged = true
                    if merged.mine == nil {
                        merged.mine = fresh
                    } else {
                        merged.mine?.append(contentsOf: fresh)
                    }
                }
                if mergedChanged {
                    self.appendResultRows(data: merged, mine: fresh, query: query)
                }
                self.isLoadingMore = false
                self.loadMoreFailed = false
                self.searchFooterRetryIsLoadMore = false
                self.updateSearchFooter()
            }
        }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        searchDebouncer.cancel()
        // 键盘「搜索」提交的才是最终用词：记一次最近搜索。
        recordRecentSearch(textField.text ?? "")
        runSearch(query: textField.text ?? "")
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
