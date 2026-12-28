import UIKit

// O-2 拆分：渲染结果＋复用同步＋锚点（自 BearySearchViewController.swift 纯搬移，零行为变化）

extension BearySearchViewController {

    func renderResults(data: SearchResult, query: String, allowEmptyState: Bool = true, bindThumbnails: Bool = true) {
        // 开发者模式强制态：在途搜索回包不接受，按强制态渲染。
        if BearyDevPreviewState.forcedSearch != .none {
            applyDevForcedSearch()
            return
        }
        lastRenderedData = data
        lastRenderedQuery = query
        // 补缺 P3-40：我的组只取确认为私密篇（is_public == false）；缺失字段（nil）不进私密组
        //（服务端对 mine 下发 is_public，未下发时不按私密误标；原 != true 把缺失也划进私密组）。
        var mineEntries: [Entry] = []
        // 搜索去重（issue 7）：FTS 首批含重复 id 时全量重建会给同一篇
        // 建多行（截图同篇连出 8 行）。此处按 id 去重（首个为准），
        // 与 syncResultRowsReuse／appendResultRows 同口径。
        var seenMineIds = Set<String>()
        if let mine = data.mine {
            for entry in mine {
                // 我的组收私密篇。
                // 离线搜索第 3 项：本地 FTS 命中的本人日记（含已公开篇）同样
                // 收，见 isMineSearchEntry。
                if isMineSearchEntry(entry) {
                    if let id = entry.id, seenMineIds.contains(id) { continue }
                    if let id = entry.id { seenMineIds.insert(id) }
                    mineEntries.append(entry)
                }
            }
        }
        if mineEntries.isEmpty {
            // 搜索审计第 3 条：空态只在本地 FTS 回完且「我的」组空时才亮；
            // FTS 还在路上时保持加载态（框内圈继续转），不先亮「没有找到」。
            guard allowEmptyState else { return }
            showNoneState(query: query)
            return
        }
        showingResults = true
        setNoneStateCentered(false)
        stateWrap.isHidden = true
        stopEmptyDecorAnimation()
        // 8-6 不变量：成功渲染时错误 wrap 必藏（它与 stateWrap 分属两个 arranged subview）。
        errorStateWrap.isHidden = true
        // 结果出现时最近搜索区隐藏（只属于初始态）。
        recentWrap.isHidden = true
        // 64 包回归修：成功路径必须把 resultsStack 改回可见——showState（加载/失败/
        // 无结果/初始）把它藏起后，旧代码只藏 stateWrap、从不恢复 resultsStack，
        // 结果行加进隐藏的栈，全程不可见。
        resultsStack.isHidden = false
        stateRingView.isHidden = true
        BearyIconMotion.stopSpin(on: stateRingView, key: "bearyStateSpin")
        // 同关键词重渲按 key 复用行节点，不整体重建；
        // 换关键词时行内高亮文案随 query 走，必须重建（见 syncResultRowsReuse）。
        // 第七轮 02：同关键词重渲才保位——FTS 晚到会把「我的」组行插到
        // 当前视口上方；换关键词是全新一批，不保旧锚点。
        var reuseAnchor: SearchResultAnchor? = nil
        if lastResultQuery == query {
            reuseAnchor = captureFirstVisibleResultAnchor()
            syncResultRowsReuse(mineEntries: mineEntries, query: query)
        } else {
            clearResultRows()
            // G13：先建行、行数 >0 时再加分区头，避免全部行被跳过时空挂分区头。
            // 只有「我的日记」一组。
            var mineRows: [UIView] = []
            for entry in mineEntries {
                if let row = makeEntryRow(entry: entry, query: query) {
                    mineRows.append(row)
                } else {
                    // 5-20 nil 同步：makeEntryRow 在 id 缺失时返回 nil，且返回前未向
                    // entryButtons / rowEntryIds / entryRowById 追加任何表项（追加只在
                    // 成功末尾原子进行），故三表同步、无需插视觉占位行（插占位行会
                    // 破坏 G13“全部行被跳过时不挂空分区头”）；animateResultRows 按 key
                    // 查表，nil 行天然不在动画表中，不会错位到旧行。
                }
            }
            if !mineRows.isEmpty {
                let header = makeSectionHeader(title: NSLocalizedString("search.my_diaries", comment: ""))
                mineSectionHeader = header
                resultsStack.addArrangedSubview(header)
                for row in mineRows {
                    resultsStack.addArrangedSubview(row)
                }
            }
        }
        if bindThumbnails { bindSearchThumbnails(mineEntries) }
        // B2：同关键词重渲时，旧结果提示横幅须重新亮起
        // （clearResultRows / syncResultRowsReuse 已摘旧横幅；新词成功渲染时
        // 本调用自行摘横幅）。放行入场动画之前，横幅先占位、行在其下入场。
        // 部分归档横幅同此刷新（只在断网本地兜底渲染时 partialArchiveNotice 为真）。
        updateStaleResultsBanner()
        updatePartialArchiveBanner()
        updateLocalOnlyBanner()
        updateSnapshotStaleBanner()
        // 第七轮 02：横幅也可能插在结果上方，恢复放在横幅落位之后、
        // 入场动画之前，一次把锚点行顶回原视口位置。
        restoreResultAnchor(reuseAnchor)
        // M11：结果区首次出现/换批时行错峰滑入；同一批仅内容变化的行淡入。
        animateResultRows(query: query)
        // 内联 GIF：布局落位后按视口贴图＋开播（行宽此时已定）。
        refreshVisibleEntryGIFs()
        // 尾行由 updateSearchFooter 按翻页态算。
        updateSearchFooter()
    }

    /// 审计三轮 06：行内容签名——同关键词重渲复用旧行前先比对签名，内容
    /// 未变才原地保留（图片加载态与入场态不丢）；签名变了说明行上可见
    /// 内容变了，重建该行。签名覆盖行上全部可见字段（正文、日期、首图、
    /// 作者/·我的、可见性 pill）；query 不变故高亮
    /// 不在签名内（换关键词走全量重建）。行内子视图是建行时局部变量、
    /// 无现成句柄可原地改字段，故内容变了走重建——重建只发生在内容真
    /// 变的行上，未变行仍原地保留、不重播入场。
    func entryRowContentSignature(entry: Entry) -> String {
        // 签名用正文原文（2026-12-21 搜索卡死）：逐行全文折叠空白
        // 只为比签名太重；原文变了即重建行，空白-only 变化多重建
        // 一次无害，漏判（旧行不更新）不会发生。
        let content = entry.content ?? ""
        let firstImage = entry.images?.first ?? ""
        let isSelf = entry.isMine == true || entry.authorId == SessionManager.localAccountId
        return [
            "mine",
            content,
            entry.title ?? "",
            entry.createdAt.map(String.init) ?? "",
            firstImage,
            entry.authorName ?? "",
            isSelf ? "self" : "",
            entry.isPublic == true ? "public" : "",
            // 标签行：标签变化即判为变化，否则同内容签名的行复用会保留旧标签。
            (entry.tags ?? []).joined(separator: ","),
        ].joined(separator: "\u{1F}")
    }


    /// 同关键词重渲：按 key 复用已有行节点，不整体重建——
    /// 仍在的行原地不动（图片加载态与入场态不丢），消失的行摘除，新增的行新建；
    /// 顺序变化时先摘后按新顺序重挂（视图对象不变）。换关键词不走这里
    /// （行内高亮文案随 query 走，必须重建），见 renderResults 分支。
    func syncResultRowsReuse(mineEntries: [Entry], query: String) {
        let oldEntryRows = entryRowById
        var reusedEntryIds = Set<String>()
        var mineRows: [UIButton] = []
        var mineRowIds: [String] = []
        for entry in mineEntries {
            if let entryId = entry.id, reusedEntryIds.contains(entryId) == false, let row = oldEntryRows[entryId],
               entryRowContentSignatures[entryId] == entryRowContentSignature(entry: entry) {
                // 审计三轮 06：内容未变才复用旧行；签名变了（正文/首图/状态变了）
                // 走下面的 makeEntryRow 重建该行，旧行随 keep 集摘除。
                BearyBatchOperations.invalidateRowPresentation(row)
                reusedEntryIds.insert(entryId)
                mineRows.append(row)
                mineRowIds.append(entryId)
            } else if let entryId = entry.id, reusedEntryIds.contains(entryId) == false, let row = makeEntryRow(entry: entry, query: query) {
                reusedEntryIds.insert(entryId)
                mineRows.append(row)
                mineRowIds.append(entryId)
            }
        }
        var target: [UIView] = []
        if mineRows.isEmpty {
            mineSectionHeader = nil
        } else {
            let header = mineSectionHeader ?? makeSectionHeader(title: NSLocalizedString("search.my_diaries", comment: ""))
            mineSectionHeader = header
            target.reserveCapacity(mineRows.count + 1)
            target.append(header)
            for row in mineRows { target.append(row) }
        }

        let current = resultsStack.arrangedSubviews
        if !current.elementsEqual(target, by: { $0 === $1 }) {
            // 同 ID 换签名也要换视图。按旧序降序摘、新序升序插，移动的行留在父视图内。
            let targetIDs = target.map(ObjectIdentifier.init)
            let keep = Set(targetIDs)
            for change in targetIDs.difference(from: current.map(ObjectIdentifier.init)) {
                switch change {
                case let .remove(offset, identity, _):
                    let view = current[offset]
                    resultsStack.removeArrangedSubview(view)
                    if !keep.contains(identity) { view.removeFromSuperview() }
                case let .insert(offset, _, _):
                    resultsStack.insertArrangedSubview(target[offset], at: offset)
                }
            }
        }
        // 并行表按最终顺序重建（行点按按下标配对 id，必须与展示顺序一致）。
        entryButtons = mineRows
        rowEntryIds = mineRowIds
        entryRowById = [:]
        for (entryId, row) in zip(rowEntryIds, entryButtons) {
            entryRowById[entryId] = row
            batchSelect?.installAccessibilityEntry(on: row, entryID: entryId)
        }
        // 内联 GIF：复用重渲后剪掉已离栈的行（覆盖层清掉、登记摘掉）。
        pruneDetachedEntryGIFRows()
    }

    func captureFirstVisibleResultAnchor() -> SearchResultAnchor? {
        guard showingResults, resultsStack.isHidden == false else { return nil }
        scrollView.layoutIfNeeded()
        // 行视图按 entryRowById 反查，分区头与旧结果
        // 横幅不在两表里，天然排除。
        var keyByView: [ObjectIdentifier: String] = [:]
        keyByView.reserveCapacity(entryRowById.count)
        for (entryId, row) in entryRowById { keyByView[ObjectIdentifier(row)] = "entry:" + entryId }
        let offsetY = scrollView.contentOffset.y
        let viewportBottom = offsetY + scrollView.bounds.height
        for view in resultsStack.arrangedSubviews {
            guard let key = keyByView[ObjectIdentifier(view)] else { continue }
            let frame = view.convert(view.bounds, to: scrollView)
            guard frame.maxY > offsetY, frame.minY < viewportBottom else { continue }
            return SearchResultAnchor(key: key, oldTop: frame.minY)
        }
        return nil
    }

    func restoreResultAnchor(_ anchor: SearchResultAnchor?) {
        guard let anchor = anchor else { return }
        scrollView.layoutIfNeeded()
        // 锚点行可能被重建（签名变了）：按 key 查现行映射表，不按旧视图。
        let rowView: UIView?
        if anchor.key.hasPrefix("entry:") {
            rowView = entryRowById[String(anchor.key.dropFirst("entry:".count))]
        } else {
            return
        }
        guard let rowView = rowView, rowView.superview != nil else { return }
        let shift = rowView.convert(rowView.bounds, to: scrollView).minY - anchor.oldTop
        guard shift != 0 else { return }
        let minY = -scrollView.adjustedContentInset.top
        let maxY = max(minY, scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.bottom)
        scrollView.contentOffset.y = min(max(scrollView.contentOffset.y + shift, minY), maxY)
    }

    /// 扫 bug 第 9 项：翻页增量追加（仅 loadMore 调用）。
    /// 现行 loadMore 完成时调 renderResults，而 renderResults 开头
    /// clearResultRows() 会拆掉全部结果行再按合并后全量重建——页数越多
    /// 每翻一页重建的行越多，已有行的入场态与图片加载态全丢。
    /// 本函数只追加本批新行：已有行原地不动、不重建、不重播入场；
    /// 新行按现行分区顺序落到本组末尾，本组此前无行时才补建分区头。
    /// 不动口径：hasMore/去重仍在 loadMore 数据层（本函数再按
    /// 行 id 挡一道重复行）；过滤口径与 renderResults 逐字一致
    /// （私密组只取 is_public == false；本地 FTS 命中的本人日记
    /// 含已公开篇同样收），避免追加行与全量渲染口径不一致。
    /// 行数减少的场景（新搜索）不走这里，仍走
    /// renderResults（同关键词时按 key 复用已有行、只增删变化的行；
    /// 换关键词时全量重建）——增量追加无法表达“删行”。
    func appendResultRows(data: SearchResult, mine: [Entry], query: String) {
        // 第十一轮 05（短期）：分页追加耗时测量起点——建行＋插栈同步耗时与到
        // 下一轮 runloop（布局完成）总耗时，随行数与常驻内存打日志；100/300/500
        // 条下的耗时与内存对比见 PR 描述（Instruments），迁移 UITableView 前的基线。
        let appendStart = Date()
        lastRenderedData = data
        lastRenderedQuery = query
        // 锚点丢失的防御：栈里有行却分区头全无（理论上只可能
        // 是旧路径残留），退回全量重建，不在无头栈上硬插。
        if resultsStack.arrangedSubviews.isEmpty == false
            && mineSectionHeader == nil {
            renderResults(data: data, query: query)
            return
        }
        showingResults = true
        setNoneStateCentered(false)
        stateWrap.isHidden = true
        stopEmptyDecorAnimation()
        // 8-6 不变量：成功渲染时错误 wrap 必藏（与 renderResults 同口径）。
        errorStateWrap.isHidden = true
        recentWrap.isHidden = true
        resultsStack.isHidden = false
        stateRingView.isHidden = true
        BearyIconMotion.stopSpin(on: stateRingView, key: "bearyStateSpin")
        // 第七轮 01：插行前先记首个可见结果锚点（本组新行可能落
        // 在当前视口上方）；插完按锚点修正偏移，正在看的内容不动。
        let pageAnchor = captureFirstVisibleResultAnchor()
        var mineRows: [UIView] = []
        var newEntryIds: [String] = []
        var inserted: [Entry] = []
        for entry in mine {
            // 与 renderResults 同口径（见 isMineSearchEntry）：私密篇与存活
            // 本地 FTS 命中的本人日记（含已公开篇）同样收；
            // 缺失字段（nil）不进私密组；已过期篇不进。
            guard isMineSearchEntry(entry) else { continue }
            guard let entryId = entry.id, entryRowById[entryId] == nil else { continue }
            if let row = makeEntryRow(entry: entry, query: query) {
                mineRows.append(row)
                newEntryIds.append(entryId)
                inserted.append(entry)
            }
        }
        insertSectionRows(mineRows, section: 0, title: NSLocalizedString("search.my_diaries", comment: ""))
        bindSearchThumbnails(inserted)
        // 第七轮 01：先按锚点修正偏移，再给新行动画——动画只动
        // alpha/位移 transform，不改布局帧，恢复不被动画带偏。
        restoreResultAnchor(pageAnchor)
        // 同关键词追加：animateResultRows 只遍历本批新行 key 错峰滑入，
        // 已有行不动（与 renderResults 末尾同一入口；旧路全量查表见本函数）。
        animateResultRows(query: query, newEntryIds: newEntryIds)
        // 耗时日志：build 为建行＋插栈同步主线程耗时；async 块在下一轮
        // runloop 执行、布局已完成，total 即 build＋整栈布局耗时。
        let newRowCount = mineRows.count
        let buildMs = Date().timeIntervalSince(appendStart) * 1000
        let totalRows = rowEntryIds.count
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            let totalMs = Date().timeIntervalSince(appendStart) * 1000
            BearyLog.debug(tag: "BearySearch", message: "append page: +\(newRowCount) rows, total \(totalRows), build \(String(format: "%.1f", buildMs)) ms, build+layout \(String(format: "%.1f", totalMs)) ms, mem \(String(format: "%.1f", self.searchResidentMemoryMB())) MB")
        }
    }

    /// 把一组新行插到「我的日记」分区末尾（分区头之后）；
    /// 本组此前无行时补建分区头。
    /// 每次落点都现算 firstIndex，不缓存下标，前面分区插行移位不影响。
    func insertSectionRows(_ rows: [UIView], section: Int, title: String) {
        guard rows.isEmpty == false else { return }
        let headers: [UIView?] = [mineSectionHeader]
        if headers[section] == nil {
            var insertAt = resultsStack.arrangedSubviews.count
            for later in (section + 1)..<headers.count {
                if let laterHeader = headers[later],
                   let index = resultsStack.arrangedSubviews.firstIndex(where: { $0 === laterHeader }) {
                    insertAt = index
                    break
                }
            }
            let newHeader = makeSectionHeader(title: title)
            resultsStack.insertArrangedSubview(newHeader, at: insertAt)
            switch section {
            case 0: mineSectionHeader = newHeader
            default: break
            }
        }
        let currentHeaders: [UIView?] = [mineSectionHeader]
        guard let sectionHeader = currentHeaders[section],
              resultsStack.arrangedSubviews.contains(where: { $0 === sectionHeader }) else { return }
        var insertAt = resultsStack.arrangedSubviews.count
        for later in (section + 1)..<currentHeaders.count {
            if let laterHeader = currentHeaders[later],
               let index = resultsStack.arrangedSubviews.firstIndex(where: { $0 === laterHeader }) {
                insertAt = index
                break
            }
        }
        for row in rows {
            resultsStack.insertArrangedSubview(row, at: insertAt)
            insertAt += 1
        }
    }
}
