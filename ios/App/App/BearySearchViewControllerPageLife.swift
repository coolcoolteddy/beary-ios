import UIKit

// O-2 拆分：离场／回场＋详情回跳锚点恢复（自 BearySearchViewController.swift 纯搬移，零行为变化）

extension BearySearchViewController {

    /// 切页生命周期 7 号（最小化）：容器切页只改 isHidden，本回调不触发，
    /// 故容器 showPage 在离页时显式调本钩子，只覆盖序号失效（收键盘已有
    /// showPage 的 view.endEditing，不重复）。
    func pageDidLeave() {
        stateEmptyDecorPageActive = false
        retireMineCatchUpForLeave()
        stopEmptyDecorAnimation()
        // T3：切 tab 离页时记下阅读位置（搜索词在 searchField 里、结果行
        // 在栈里原样保留，不重搜、不清词）；切回由 pageDidReturn 恢复。
        if showingResults {
            savedResultsOffsetY = scrollView.contentOffset.y
        }
        searchDebouncer.cancel()
        searchSeq += 1
        cancelOwnedSearchIndexLease()
        // 翻页在途离页：复位加载态——旧回包凭序号丢弃；若不复位，回来后
        // 尾行转圈卡死、自动翻页再也触发不了；新搜索另有 resetSearchPagination 兜底。
        // 同 viewWillDisappear：记一笔，回来时按原游标续跑。
        searchPaginationIntent.leave()

        isLoadingMore = false
        updateSearchFooter()
        // 审计 26-21：停框内圈与状态区转圈（旧回包被序号守卫丢弃，不会收尾）。
        stopSearchSpinnersForLeave()
        // 内联 GIF：切 tab 离页时全部停播，回来由 pageDidReturn 按视口重开。
        stopAllEntryGIFs()
    }

    /// T3：切回结果页——搜索词（searchField.text）与结果行离页时原样保留，
    /// 这里只把离页时记下的阅读位置恢复回来：离页期间重渲／键盘收起导致
    /// 偏移漂移时才动，±1pt 内不动；无结果时不做任何事、不重搜。
    /// 容器 showPage 在切回搜索页时调（与个人页 pageDidReturn 同口径）。
    func pageDidReturn() {
        stateEmptyDecorPageActive = true
        // 首次打开聚焦延到整页淡入（normal 档）之后：键盘升起不再与
        // 交叉淡入、栏动画同拍抢帧。只首次（与原 viewDidAppear 口径
        // 一致，再开不自动弹键盘）；延后期间已切走（页隐藏）则不聚焦、
        // 不置旗，下次打开仍可聚焦。减动效无淡入，直达聚焦。
        if !searchFieldFocusedOnce {
            // 预热建页时账号桶可能尚未确认、快照被 loadLatest 守卫
            // 挡下且不再重试；首次真正进页补触发一次（已加载时其
            // 框非空/已展示结果守卫自行挡下，不重复渲染）。
            loadLatestSearchSnapshot()
            let delay = UIAccessibility.isReduceMotionEnabled ? 0 : BearyMotion.normal
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self = self, !self.searchFieldFocusedOnce,
                      self.view.window != nil, !self.view.isHidden else { return }
                self.searchFieldFocusedOnce = true
                self.searchField.becomeFirstResponder()
            }
        }
        // 左滑返回收尾兜底：完成分支在切页后复位 transform；若快速反向切回
        // 时复位尚未跑到，进页即复位（此时淡入刚起、视图仍不可见，不闪）。
        edgeSwipeGeneration += 1
        edgeSwipeActive = false
        if view.transform != .identity {
            UIView.performWithoutAnimation { self.view.transform = .identity }
        }
        _ = discardInvalidMineSearchSource()
        // 内联 GIF：回页时按视口重开（离页时已全部停播）。
        refreshVisibleEntryGIFs()
        // 切 tab 离页时正搜首轮：中断旗标由 stopSearchSpinnersForLeave 记下，
        // 切回时按 viewDidAppear 同口径重发（原先只 viewDidAppear 消费旗标，
        // 切 tab 回来不重搜、骨架摘掉后内容区空白）。
        if resumeInterruptedSearchIfNeeded() { return }
        resumeSearchPaginationIfNeeded()
        startEmptyDecorAnimation()
        guard showingResults, let savedY = savedResultsOffsetY else { return }
        scrollView.layoutIfNeeded()
        let minY = -scrollView.contentInset.top
        let maxY = max(minY, scrollView.contentSize.height - scrollView.bounds.height + scrollView.contentInset.bottom)
        let targetY = min(max(savedY, minY), maxY)
        guard abs(targetY - scrollView.contentOffset.y) >= 1 else { return }
        scrollView.contentOffset = CGPoint(x: 0, y: targetY)
    }

    /// T3：详情关闭时把该篇放回打开时的视口位置；已在原位（±1pt）或
    /// 不在列表里时不动（与广场／时间线／个人页同口径）。
    func restoreDetailReturnAnchor(entryId: String, viewportOffset: CGFloat) {
        guard let row = entryRowById[entryId] else { return }
        scrollView.layoutIfNeeded()
        let rowTop = row.convert(CGPoint.zero, to: scrollView).y
        let targetY = rowTop - viewportOffset
        guard abs(targetY - scrollView.contentOffset.y) >= 1 else { return }
        let minY = -scrollView.contentInset.top
        let maxY = max(minY, scrollView.contentSize.height - scrollView.bounds.height + scrollView.contentInset.bottom)
        scrollView.contentOffset = CGPoint(x: 0, y: min(max(targetY, minY), maxY))
    }
}
