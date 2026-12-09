import UIKit

// O-2 拆分：滚动代理＋GIF 可见刷新（自 BearySearchViewController.swift 纯搬移，零行为变化）

extension BearySearchViewController {

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === self.scrollView else { return }
        updateStickyBoxPosition()
        // 内联 GIF 可见性：滚动露出新行时开播、滚出时停播；偏移不足一行
        // 不重测（同 72pt 步长）；停稳时见下方两个回调强制重测。
        if !entryGIFRows.isEmpty {
            let offsetY = scrollView.contentOffset.y
            if lastGIFVisibleRefreshOffsetY == nil || abs(offsetY - (lastGIFVisibleRefreshOffsetY ?? 0)) >= gifVisibleRefreshMinScrollDelta {
                lastGIFVisibleRefreshOffsetY = offsetY
                updateVisibleEntryGIFs()
            }
        }
        // 加载三件套·加载更多：滑到离底部一屏时预加载下一页（复用现有
        // loadMore，本地 FTS 续取；loading/失败/无更多时守卫拦住）。
        if showingResults, !isLoadingMore, !loadMoreFailed, searchMineLocalHasMore {
            let y = scrollView.contentOffset.y
            let remaining = scrollView.contentSize.height - (y + scrollView.bounds.height - scrollView.adjustedContentInset.bottom)
            if remaining <= scrollView.bounds.height {
                loadMore()
            }
        }
        updateCustomPullIndicator()
    }


    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        // 内联 GIF：停稳时强制重测一次，停稳态可见行开播、离屏行停播。
        if !entryGIFRows.isEmpty {
            lastGIFVisibleRefreshOffsetY = scrollView.contentOffset.y
            updateVisibleEntryGIFs()
        }
        // 自定义下拉触发：手指原始行程满 140pt 松手才刷新。
        let panTranslation = scrollView.panGestureRecognizer.translation(in: scrollView).y
        let fingerRaw = max(0, panTranslation - (pullEngageTranslation ?? panTranslation))
        pullEngageTranslation = nil
        if fingerRaw >= 140 && !isCustomPullRefreshing && !lastQuery.isEmpty {
            // 自定义下拉触发（满 140pt 松手）给一次轻触觉；程序触发的刷新不走这里。
            BearyHaptics.press()
            beginCustomPullRefresh()
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        // 内联 GIF：停稳时强制重测一次，停稳态可见行开播、离屏行停播。
        if !entryGIFRows.isEmpty {
            lastGIFVisibleRefreshOffsetY = scrollView.contentOffset.y
            updateVisibleEntryGIFs()
        }
    }

    // MARK: - 搜索行内联 GIF（卡片同款）

    /// 内联 GIF 可见性全量刷新：布局落位后贴图＋按视口开关。渲染完成、
    /// 回页、详情返回时调（行宽此时已定，update 才能算出附件矩形）。
    func refreshVisibleEntryGIFs() {
        guard !entryGIFRows.isEmpty else { return }
        scrollView.layoutIfNeeded()
        updateVisibleEntryGIFs()
    }

    /// 内联 GIF 可见性轻量刷新（滚动时调，不触发布局）：视口内的行
    /// update 贴图＋开播（update 按文本／宽度签名短路，未变不重算；
    /// 离屏行的 GIF 不加载、不解帧），滚出视口的行停在首帧。
    /// 只播可见行、离开即停，不让搜索长列表一直烧电。
    func updateVisibleEntryGIFs() {
        guard !entryGIFRows.isEmpty else { return }
        let visible = scrollView.bounds
        for holder in entryGIFRows {
            guard let row = holder.row, row.superview != nil else { continue }
            let isVisible = visible.intersects(row.convert(row.bounds, to: scrollView))
            if isVisible {
                holder.body.update()
                holder.title.update()
                holder.body.setVisible(true)
                holder.title.setVisible(true)
            } else {
                holder.body.setVisible(false)
                holder.title.setVisible(false)
            }
        }
    }

    /// 全部停播（切 tab／详情盖住时调）：覆盖层切首帧，回来由
    /// refreshVisibleEntryGIFs 按视口重开。
    func stopAllEntryGIFs() {
        for holder in entryGIFRows {
            holder.body.setVisible(false)
            holder.title.setVisible(false)
        }
    }

    /// 复用重渲后剪掉已离栈的行：覆盖层清掉（停播、摘图层），登记摘掉；
    /// 复用命中的行保留，覆盖层随行继续用。
    func pruneDetachedEntryGIFRows() {
        entryGIFRows.removeAll { holder in
            guard let row = holder.row, row.superview != nil else {
                holder.body.clear()
                holder.title.clear()
                return true
            }
            return false
        }
    }
}
