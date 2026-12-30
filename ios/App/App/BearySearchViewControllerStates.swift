import UIKit

// O-2 拆分：加载骨架＋失败／空态＋结果横幅＋分页脚部（自 BearySearchViewController.swift 纯搬移，零行为变化）

extension BearySearchViewController {

    func showLoadingState() {
        retainedMineSearchSource = nil
        // 首次搜索改结果行骨架：状态区圆内转圈＋副文案撤掉，3 行骨架进结果区
        // （与日记行同几何：meta 条＋标题条＋正文条＋44 缩略图块，扫光同款
        // BearySkeletonShimmerView）；翻页仍走尾行、失败仍走失败态，不动。
        // 登录态那句副文案只属于初始态，骨架行无文字、不冒充内容。
        errorStateWrap.isHidden = true
        errorStateWrap.alpha = 1
        showingResults = false
        retainedSearchDisplayOwner = nil
        setNoneStateCentered(false)
        stateWrap.isHidden = true
        stopEmptyDecorAnimation()
        stateRingView.isHidden = true
        BearyIconMotion.stopSpin(on: stateRingView, key: "bearyStateSpin")
        setSearchFooter(failed: false)
        recentWrap.isHidden = true
        let wasResultsHidden = resultsStack.isHidden
        clearResultRows()
        // 本地搜索不需要加载态（Li 2026-12-16）：不出骨架行，
        // 结果回来直接画；等待期结果区留空。
        searchSkeletonRows = []
        // 硬蹦补：骨架整区由隐藏变可见时淡入一次（已可见同态不重播，
        // 与结果行错峰不叠加；减动效/未进窗口直达终值）。
        if wasResultsHidden {
            BearyMotion.setHidden(false, on: resultsStack, duration: BearyMotion.normal)
        } else {
            resultsStack.isHidden = false
            resultsStack.alpha = 1
        }
    }

    /// 搜索结果行骨架：与 makeEntryRow 同几何——meta 行（日期条＋pill 条）、
    /// 标题条、正文两条＋右侧 44×44 缩略图块；行内边距 14/16/14、底部分隔线。
    /// 三行按 index 错开条宽与有无缩略图，不与真实行高差太多。
    func makeSearchSkeletonRow(index: Int) -> UIView {
        let row = UIView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.backgroundColor = BearyColors.bg
        // 骨架行不进读屏：无文字内容，VoiceOver 直接跳过（DM 行骨架同款）。
        row.isAccessibilityElement = false
        row.accessibilityElementsHidden = true

        let metaBar = BearySkeletonShimmerView.bar(width: 72, height: 12)
        let pillBar = BearySkeletonShimmerView.bar(width: 44, height: 18)
        // bar() 不设 translatesAutoresizingMaskIntoConstraints（DM 骨架同款，
        // 调用方逐个设），这里五个条都要设，否则锚点与 autoresizing 约束打架。
        metaBar.translatesAutoresizingMaskIntoConstraints = false
        pillBar.translatesAutoresizingMaskIntoConstraints = false
        // meta 行用普通容器（不用横向栈）：两条都是定宽，栈的 fill 会同时钉
        // 首尾、与定宽约束打架。
        let metaRow = UIView()
        metaRow.translatesAutoresizingMaskIntoConstraints = false
        metaRow.addSubview(metaBar)
        metaRow.addSubview(pillBar)

        let titleBar = BearySkeletonShimmerView.bar(height: 16)
        let bodyBar1 = BearySkeletonShimmerView.bar(height: 12)
        let bodyBar2 = BearySkeletonShimmerView.bar(height: 12)
        titleBar.translatesAutoresizingMaskIntoConstraints = false
        bodyBar1.translatesAutoresizingMaskIntoConstraints = false
        bodyBar2.translatesAutoresizingMaskIntoConstraints = false
        // 正文列用普通容器（不用 UIStackView）：条 2 要按条 1 宽度取比例，
        // 放进纵向栈会与栈的 fill 宽度约束打架。
        let bodyColumn = UIView()
        bodyColumn.translatesAutoresizingMaskIntoConstraints = false
        bodyColumn.addSubview(bodyBar1)
        bodyColumn.addSubview(bodyBar2)

        let bodyRow = UIStackView(arrangedSubviews: [bodyColumn])
        bodyRow.translatesAutoresizingMaskIntoConstraints = false
        bodyRow.axis = .horizontal
        bodyRow.spacing = 10 // beary-lint: allow
        bodyRow.alignment = .top

        var shimmerBlocks: [UIView] = [metaBar, pillBar, titleBar, bodyBar1, bodyBar2]
        // 第 0、2 行带缩略图块（真实行有图才拼图，三行里两行有图、错开即可）。
        var thumbBlock: UIView?
        if index != 1 {
            let thumb = UIView()
            thumb.backgroundColor = BearySkeletonShimmerView.baseColor()
            thumb.layer.cornerRadius = BearyCorners.single
            thumb.translatesAutoresizingMaskIntoConstraints = false
            bodyRow.addArrangedSubview(thumb)
            thumbBlock = thumb
            shimmerBlocks.append(thumb)
        }

        let separator = BearyDividerView.make()

        let shimmerView = BearySkeletonShimmerView(blocks: shimmerBlocks)
        shimmerView.translatesAutoresizingMaskIntoConstraints = false

        row.addSubview(metaRow)
        row.addSubview(titleBar)
        row.addSubview(bodyRow)
        row.addSubview(separator)
        row.addSubview(shimmerView)
        // 三行错开条宽：标题 100%／75%／85%，正文第二条 55%／70%／45%。
        let titleWidthFactor: CGFloat = index == 1 ? 0.75 : (index == 2 ? 0.85 : 1.0)
        let body2WidthFactor: CGFloat = index == 1 ? 0.7 : (index == 2 ? 0.45 : 0.55)
        var constraints: [NSLayoutConstraint] = [
            metaRow.topAnchor.constraint(equalTo: row.topAnchor, constant: BearySpace.cardInset),
            metaRow.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 16),
            metaRow.heightAnchor.constraint(equalToConstant: 18),
            metaBar.centerYAnchor.constraint(equalTo: metaRow.centerYAnchor),
            metaBar.leadingAnchor.constraint(equalTo: metaRow.leadingAnchor),
            pillBar.topAnchor.constraint(equalTo: metaRow.topAnchor),
            pillBar.leadingAnchor.constraint(equalTo: metaBar.trailingAnchor, constant: 7),
            pillBar.trailingAnchor.constraint(equalTo: metaRow.trailingAnchor),
            titleBar.topAnchor.constraint(equalTo: metaRow.bottomAnchor, constant: 12),
            titleBar.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 16),
            bodyRow.topAnchor.constraint(equalTo: titleBar.bottomAnchor, constant: BearySpace.tightGap),
            bodyRow.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 16),
            bodyRow.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -16),
            bodyRow.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -BearySpace.cardInset),
            bodyBar1.topAnchor.constraint(equalTo: bodyColumn.topAnchor),
            bodyBar1.leadingAnchor.constraint(equalTo: bodyColumn.leadingAnchor),
            bodyBar1.trailingAnchor.constraint(equalTo: bodyColumn.trailingAnchor),
            bodyBar2.topAnchor.constraint(equalTo: bodyBar1.bottomAnchor, constant: BearySpace.tightGap),
            bodyBar2.leadingAnchor.constraint(equalTo: bodyColumn.leadingAnchor),
            bodyBar2.widthAnchor.constraint(equalTo: bodyBar1.widthAnchor, multiplier: body2WidthFactor),
            bodyBar2.bottomAnchor.constraint(equalTo: bodyColumn.bottomAnchor),
            separator.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: row.bottomAnchor),
            shimmerView.topAnchor.constraint(equalTo: row.topAnchor),
            shimmerView.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            shimmerView.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            shimmerView.bottomAnchor.constraint(equalTo: row.bottomAnchor),
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ]
        if titleWidthFactor < 1.0 {
            constraints.append(titleBar.widthAnchor.constraint(equalTo: row.widthAnchor, multiplier: titleWidthFactor, constant: -32))
        } else {
            constraints.append(titleBar.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -16))
        }
        if let thumb = thumbBlock {
            constraints.append(thumb.widthAnchor.constraint(equalToConstant: 44))
            constraints.append(thumb.heightAnchor.constraint(equalToConstant: 44))
        }
        NSLayoutConstraint.activate(constraints)
        return row
    }

    /// 只摘骨架行（离页收尾用；结果行不动）。
    func removeSearchSkeletonRows() {
        for row in searchSkeletonRows {
            resultsStack.removeArrangedSubview(row)
            row.removeFromSuperview()
        }
        searchSkeletonRows = []
    }

    func showFailedState() {
        retainedMineSearchSource = nil
        // 8-6：无旧结果的失败态改走统一 BearyStateView（文案与重试动作不变，
        // 仍是标题“搜索失败”+ 副文案“检查网络后重试”+ 重试钮走 retryTapped）；
        // 有旧结果的失败仍走结果区尾行重试（showFailedStateKeepingResults），不动。
        let wasErrorHidden = errorStateWrap.isHidden
        showingResults = false
        retainedSearchDisplayOwner = nil
        resultsStack.isHidden = true
        setSearchFooter(failed: false)
        recentWrap.isHidden = true
        clearResultRows()
        setNoneStateCentered(false)
        stateWrap.isHidden = true
        stopEmptyDecorAnimation()
        errorStateWrap.isHidden = false
        // 新规矩 (b) 同口径：错误态首次出现淡入（同态内不重播；减动效直显）。
        if wasErrorHidden && !UIAccessibility.isReduceMotionEnabled {
            errorStateWrap.alpha = 0
            UIView.animate(withDuration: BearyMotion.micro, animations: {
                self.errorStateWrap.alpha = 1
            })
        } else {
            errorStateWrap.alpha = 1
        }
    }

    /// S7：有旧结果时的失败处理——不调 showState（它会清结果区），
    /// 旧结果行原样保留，失败重试改走结果区尾行。
    /// 样式与动作复用失败态 retryButton（工厂紧凑描边 pill：标题“重试”/
    /// 36 高/圆角 18/14 semibold/surface1 底/1 line 边框，点按走同一 retryTapped 立即重跑
    /// lastQuery，不走防抖。成功/清状态时尾行隐藏。
    /// B2：旧结果属于上一词时，列表头亮横幅写清出处（见 updateStaleResultsBanner），
    /// 不让上一词的结果被误读成当前词的结果。
    func showFailedStateKeepingResults() {
        showingResults = true
        setNoneStateCentered(false)
        stateWrap.isHidden = true
        stopEmptyDecorAnimation()
        // 8-6 不变量：错误 wrap 只在 showFailedState 可见，其余路径一律藏起。
        errorStateWrap.isHidden = true
        // 结果出现时最近搜索区隐藏（只属于初始态）。
        recentWrap.isHidden = true
        resultsStack.isHidden = false
        // 88 包 M13：失败重试改走结果区尾行（原行内重试行已并入尾行）。
        setSearchFooter(failed: true)
        updateStaleResultsBanner()
        updatePartialArchiveBanner()
        updateLocalOnlyBanner()
        updateSnapshotStaleBanner()
    }

    /// 当前应亮的一条状态文案；无则 nil（横幅摘掉）。
    func resultStatusText() -> String? {
        guard showingResults else { return nil }
        // 旧结果：换词搜索失败、旧结果仍在屏时，列表头写清旧结果所属的词。
        if let rendered = lastRenderedQuery, !rendered.isEmpty, rendered != lastQuery {
            return String(format: NSLocalizedString("search.stale_results_format", comment: ""), rendered)
        }
        // 本地：当前结果只来自本设备 FTS。
        if searchMineLocalOnly {
            return NSLocalizedString("search.local_only", comment: "")
        }
        // 部分归档：断网兜底只渲本地「我的」组、且本地归档只是部分可读时。
        if partialArchiveNotice {
            return NSLocalizedString("search.partial_archive", comment: "")
        }
        return nil
    }

    func updateResultStatusBanner() {
        guard let text = resultStatusText() else {
            removeResultStatusBanner(preserveAnchor: !resultsStack.isHidden)
            return
        }
        if let banner = resultStatusBanner, banner.superview == resultsStack,
           let label = banner.subviews.first as? UILabel {
            // 同横幅只换文案：高度可能随词长/字号变化，按差量补偏移。
            let oldHeight = banner.frame.height
            BearyLabelFade.setText(text, on: label, duration: BearyMotion.micro)
            view.layoutIfNeeded()
            adjustContentOffsetForBannerHeightDelta(banner.frame.height - oldHeight)
            return
        }
        let oldHeight = resultStatusBanner?.frame.height ?? 0
        removeResultStatusBanner()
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
            label.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 16),
            label.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -16),
            label.bottomAnchor.constraint(equalTo: wrap.bottomAnchor, constant: -4),
        ])
        resultStatusBanner = wrap
        resultsStack.insertArrangedSubview(wrap, at: 0)
        BearyLabelFade.fadeIn(wrap, duration: BearyMotion.micro)
        // 横幅插在栈首位会把其下所有结果行整体顶下去：按新旧横幅高度差
        // 同步修正偏移，让当前可见结果行停在原屏幕位置。
        view.layoutIfNeeded()
        adjustContentOffsetForBannerHeightDelta(wrap.frame.height - oldHeight)
    }

    func removeResultStatusBanner(preserveAnchor: Bool = false) {
        guard let banner = resultStatusBanner else { return }
        let height = banner.frame.height
        resultStatusBanner = nil
        resultsStack.removeArrangedSubview(banner)
        banner.removeFromSuperview()
        guard preserveAnchor else { return }
        view.layoutIfNeeded()
        adjustContentOffsetForBannerHeightDelta(-height)
    }

    /// 横幅高度变化量反向修正滚动偏移：插条/换文案变高时多滚差量，
    /// 摘条时少滚差量，可见结果行屏幕位置不变。偏移钳制在合法范围，
    /// 内容短到滚不动时无法全额补偿（原地顶移不可避免）。
    /// 调用方须先 layoutIfNeeded 再量高度、再算 contentSize 上限。
    func adjustContentOffsetForBannerHeightDelta(_ delta: CGFloat) {
        guard delta != 0 else { return }
        let minY = -scrollView.contentInset.top
        let maxY = max(minY, scrollView.contentSize.height - scrollView.bounds.height + scrollView.contentInset.bottom)
        scrollView.contentOffset.y = min(max(scrollView.contentOffset.y + delta, minY), maxY)
    }

    /// 旧入口转发：三条横幅已合并为一条状态行，调用点只刷新共享横幅。
    func updateStaleResultsBanner() { updateResultStatusBanner() }
    func removeStaleResultsBanner(preserveAnchor: Bool = false) { removeResultStatusBanner(preserveAnchor: preserveAnchor) }
    func updateLocalOnlyBanner() { updateResultStatusBanner() }
    func removeLocalOnlyBanner() { removeResultStatusBanner() }
    func updatePartialArchiveBanner() { updateResultStatusBanner() }
    func removePartialArchiveBanner() { removeResultStatusBanner() }


    /// 尾行四态（共享 BearyLoadMoreFooterView，与广场/时间线同形态；
    /// 搜索进行时不显示尾行，只转框内圈）：未出结果时隐藏；出结果后：
    /// 翻页进行中 → 三点；翻页失败 → “加载失败，重试”（走 loadMore 再试）；
    /// 整搜失败保结果 → “加载失败，重试”（走整搜重跑，见
    /// searchFooterRetryIsLoadMore）；还有下一批 → 隐藏（滑到底自动拉）；
    /// 本组取尽 → “没有更多了”。
    func updateSearchFooter() {
        // 脚部只属于搜索翻页：加载中三点、到底“没有更多了”、失败重试；
        // 手动“加载更多”按钮已由滑到底自动预加载取代（见 scrollViewDidScroll）。
        // 有更多未在加载时脚部隐藏（自动加载在滑到底时触发，见下预取）。
        let hasMore = searchMineLocalHasMore
        let footerState: BearyLoadMoreFooterView.State = {
            guard showingResults else { return .hidden }
            if isLoadingMore { return .loading }
            if loadMoreFailed { return .failed }
            if !hasMore { return .end }
            return .hidden
        }()
        searchLoadMoreFooterView.setState(footerState)
        BearyMotion.setHidden(footerState == .hidden, on: searchFooterRow)
        // 内容不满一屏时滑不到底：渲染完即预取下一页，免得有更多却拉不动；
        // loadMore 自带 isLoadingMore/hasMore 守卫，不会重入。
        if footerState == .hidden, hasMore, !isLoadingMore, !loadMoreFailed, showingResults,
           scrollView.contentSize.height <= scrollView.bounds.height {
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.view.window != nil, self.showingResults,
                      !self.isLoadingMore, !self.loadMoreFailed else { return }
                self.loadMore()
            }
        }
    }

    /// 旧调用点兼容：failed 只改整搜失败尾行（重试走整搜重跑），不碰翻页态；
    /// 翻页态一律由 updateSearchFooter 按 isLoadingMore/loadMoreFailed/hasMore 算。
    func setSearchFooter(failed: Bool) {
        if failed {
            loadMoreFailed = true
            searchFooterRetryIsLoadMore = false
        } else if !searchFooterRetryIsLoadMore {
            loadMoreFailed = false
        }
        updateSearchFooter()
    }

    /// 新一轮搜索 / 清空时复位翻页态（本地 FTS 偏移与 hasMore 只属于当批关键词）。
    func resetSearchPagination() {
        isLoadingMore = false
        searchPaginationIntent.reset()
        loadMoreFailed = false
        searchFooterRetryIsLoadMore = false
        searchLocalMineEntries = []
        searchMineLocalOffset = 0
        searchMineLocalHasMore = false
        searchMineLocalOnly = false
        ftsMineEntryIds = []
        removeLocalOnlyBanner()
        // C-P1-6：新一轮搜索 / 切号先清快照态（快照标注随之摘掉）。
        showingSearchSnapshot = false
        searchSnapshotSavedAt = nil
        removeSnapshotStaleBanner()
    }


    func showNoneState(query: String) {
        // 网页 none 态：标题“没有找到「q」”+ 副文案“换个词试试”。
        // 审查 G16：搜索空态同款统一（放大镜＋标题＋「去写一篇」CTA，走 onCompose 开编辑器）。
        showState(title: String(format: NSLocalizedString("search.empty.no_results_query.title", comment: ""), query), sub: NSLocalizedString("search.empty.no_results.subtitle", comment: ""), showRetry: false, loading: false, emptyActionTitle: NSLocalizedString("search.empty.action", comment: ""), illustration: BearyIllustration.searchResult(for: query), onEmptyAction: { [weak self] in self?.onCompose?() })
    }

    // MARK: - 结果渲染

    func clearResultRows() {
        for view in resultsStack.arrangedSubviews {
            resultsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        // 首次搜索骨架行随结果区一并摘掉（视图已在上循环里移除，这里只清表）。
        searchSkeletonRows = []
        // G3-S4：三条横幅已合并为一条状态行，随结果区一并摘掉（视图已在上循环里移除）。
        resultStatusBanner = nil
        mineSectionHeader = nil
        entryButtons = []
        rowEntryIds = []
        entryRowById = [:]
        // 内联 GIF：结果区失效时覆盖层整批清掉（停播、摘图层），登记清空。
        for holder in entryGIFRows {
            holder.body.clear()
            holder.title.clear()
        }
        entryGIFRows = []
        lastGIFVisibleRefreshOffsetY = nil
        // 审计三轮 06：内容签名与行映射同步清空。
        entryRowContentSignatures = [:]
        // 88 包 M13：尾行不属于结果区；成功重渲末尾尾行由 updateSearchFooter 按翻页态重算。
        setSearchFooter(failed: false)
    }

    /// “我的”组收录口径（离线搜索第 3 项）：私密照旧；
    /// 本地 FTS 命中的本人日记（含已公开篇）同样收——离线搜自己已公开的
    /// 日记不能被 isPublic 过滤挡掉。本地来源按 entry id 认
    /// （ftsMineEntryIds，见 runSearch）；已过期篇不进本组。
    func isMineSearchEntry(_ entry: Entry) -> Bool {
        if let entryId = entry.id, ftsMineEntryIds.contains(entryId) { return true }
        return entry.isPublic == false
    }
}
