import UIKit

// O-2 拆分：结果行搭建＋行点击＋高亮文本＋日期（自 BearySearchViewController.swift 纯搬移，零行为变化）

final class BearySearchBookmarkRow: UIButton {
    /// 字号档/粗体字切换时重建标题/摘要富文本（建行时登记，弱引用标签）。
    var onRichTextTraitsChanged: (() -> Void)?
    let bookmarkMarker = BearyBookmarkMarkerView(frame: .zero)
    weak var thumbnail: UIImageView?
    weak var thumbnailRetry: BearyFeedRetryButton?
    var thumbnailBinding: BearySearchThumbnail.Binding?

    func retireThumbnail() {
        guard let binding = thumbnailBinding else { return }
        binding.invalidate()
        thumbnailBinding = nil
        thumbnailRetry?.isHidden = true
        thumbnail?.bearySetImageWithBlurUp(url: nil)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard BearyDynamicType.richTextTraitsChanged(previous: previousTraitCollection,
                                                    current: traitCollection) else { return }
        onRichTextTraitsChanged?()
        setNeedsLayout()
    }

    override func willMove(toSuperview newSuperview: UIView?) {
        if newSuperview == nil { retireThumbnail() }
        super.willMove(toSuperview: newSuperview)
    }
}

extension BearySearchViewController {
    func bindFreshSearchBookmarkMarkers(entries: [Entry]) {
        guard BearyDevPreviewState.forcedSearch == .none else { return }
        for entry in entries {
            guard let id = entry.id, let row = entryRowById[id] as? BearySearchBookmarkRow else { continue }
            if let projection = bookmarkPresentationProjection,
               projection.owner == searchBookmarkDataOwner,
               projection.owner == BearyBookmarkStore.currentOwner() {
                row.bookmarkMarker.bind(entryId: id, projection: projection)
            } else {
                row.bookmarkMarker.clearBinding()
            }
            row.bookmarkMarker.updateAccessibilityValue(on: row)
        }
    }

    func refreshSearchBookmarkMarkers(_ projection: BearyBookmarkProjection) {
        bookmarkPresentationProjection = projection
        for case let row as BearySearchBookmarkRow in entryRowById.values {
            row.bookmarkMarker.refresh(projection)
            row.bookmarkMarker.updateAccessibilityValue(on: row)
        }
    }



    /// 日记行：网页 .srch-entry——padding 14/16（Q1 行内边距统一）、底边 1 line；meta 行 gap 7（作者 14 bold、
    /// 日期 13 gray）；正文行高走统一口径（字号×1.41）、最多 3 行；首图 44×44 圆角 12 居右。
    /// 私密组 meta 为“日期 + 私密 pill”（2-3：只留 pill，“· 未公开”文字已删）；
    /// 公开组 meta 为“作者 + 日期 + · 我的（本人时）”。
    func makeEntryRow(entry: Entry, query: String) -> UIButton? {
        guard let entryId = entry.id else { return nil }
        let row = BearySearchBookmarkRow(type: .custom)
        BearyPaperFace.install(in: row, id: entryId)
        row.translatesAutoresizingMaskIntoConstraints = false

        let metaStack = UIStackView()
        metaStack.translatesAutoresizingMaskIntoConstraints = false
        metaStack.axis = .horizontal
        metaStack.spacing = 7 // beary-lint: allow
        metaStack.alignment = .center

        let dateLabel = UILabel()
        dateLabel.translatesAutoresizingMaskIntoConstraints = false
        dateLabel.font = BearyDynamicType.secondaryFont()
        dateLabel.adjustsFontForContentSizeCategory = true
        dateLabel.textColor = BearyColors.gray
        if let created = entry.createdAt {
            dateLabel.text = searchDateString(ms: created, timeZone: entry.diaryTimeZone)
        }

        // T3：摘要优先命中词附近的句子——服务端下发 snippet 时直接用，
        // 未下发（现行接口只给全文）时由 BearySearchSnippet 就地算；
        // 行仍只占 3 行，命中词高亮口径不变。
        // 正文原文直传摘要（2026-12-21 搜索卡死）：不再先全文折叠
        // 空白再让摘要折叠一遍，摘要只对命中附近窗口算。
        let snippetText: String
        if let serverSnippet = entry.snippet, !serverSnippet.trimmed.isEmpty {
            snippetText = collapsedWhitespace(serverSnippet)
        } else {
            snippetText = BearySearchSnippet.snippet(for: entry.content ?? "", query: query)
        }
        let contentLabel = BearyRoundedMarkLabel()
        contentLabel.translatesAutoresizingMaskIntoConstraints = false
        contentLabel.adjustsFontForContentSizeCategory = true
        contentLabel.numberOfLines = 3
        contentLabel.lineBreakMode = .byCharWrapping
        contentLabel.clipsToBounds = true
        // 横向栈内正文先让位：固定 44 宽缩略图不被挤，正文换行承接剩余宽度。
        contentLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // 正文仅表情放大（2026-11-18 Li 定）：摘要为 1–3 个纯表情时字号 ×2，与卡片/详情同口径。
        contentLabel.attributedText = highlightedMoodText(snippetText, query: query, font: BearyText.effectiveBodyFont(BearyDynamicType.diaryBodyFont(), for: snippetText), color: BearyColors.ink, lineHeightMultiple: BearyDynamicType.bodyLineHeightMultiple, lineBreakMode: .byCharWrapping, gifImageKeys: entry.images)

        // 第十三轮第 2 项：搜索结果行加标题（作者·日期 → 标题 → 正文 → 图片）。
        // 标题用卡片同款 18 粗体（cardTitleFont）、最多两行截尾；命中词走
        // highlightedText，与正文同款高亮；无标题时隐藏，stack 不留空行。
        let trimmedTitle = entry.title?.trimmed ?? ""
        let titleLabel = BearyRoundedMarkLabel()
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = BearyDynamicType.cardTitleFont()
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.ink
        titleLabel.numberOfLines = 2
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.clipsToBounds = true
        if trimmedTitle.isEmpty {
            titleLabel.isHidden = true
        } else {
            titleLabel.attributedText = highlightedMoodText(trimmedTitle, query: query, font: BearyDynamicType.cardTitleFont(), color: BearyColors.ink, lineHeightMultiple: 1.24, lineBreakMode: .byTruncatingTail, gifImageKeys: entry.images)
        }

        let bodyRow = UIStackView()
        bodyRow.translatesAutoresizingMaskIntoConstraints = false
        bodyRow.axis = .horizontal
        bodyRow.spacing = 10 // beary-lint: allow
        bodyRow.alignment = .top
        bodyRow.addArrangedSubview(contentLabel)

        var thumbWrapView: UIView?
        // sweep32-6：私密组行也拼首图，与公开组同口径（44×44 圆角 12 居右、
        // 图失败重试图标同款）；无图时仍不拼图，行版式不变。
        // 首图包进 44×44 容器：图铺满容器，重试图标（与头像同款纯图标）
        // 44×44 居中压在图上；UIStackView 只排容器，图标不参与横排、不挤正文。
        // 行高随之调整：bodyRow 高度取正文与 44 缩略图之大（原私密行只有正文高）。
        if let images = entry.images, let firstKey = images.first, !firstKey.isEmpty {
            let thumb = UIImageView()
            thumb.translatesAutoresizingMaskIntoConstraints = false
            thumb.contentMode = .scaleAspectFill
            thumb.clipsToBounds = true
            thumb.layer.cornerRadius = BearyCorners.single
            thumb.accessibilityIgnoresInvertColors = true
            thumb.layer.masksToBounds = true
            // Keep the original retry icon and 44 pt hit area.
            let thumbRetryButton = BearyFeedRetryButton(type: .custom)
            thumbRetryButton.translatesAutoresizingMaskIntoConstraints = false
            thumbRetryButton.setImage(BearyIconImages.image(named: "icon_refresh", pointSize: 24), for: .normal)
            thumbRetryButton.tintColor = BearyColors.ink
            thumbRetryButton.isHidden = true
            thumbRetryButton.accessibilityLabel = NSLocalizedString("common.retry", comment: "")
            thumbRetryButton.accessibilityHint = NSLocalizedString("search.thumb_retry_hint", comment: "")
            thumbRetryButton.addAction(UIAction { [weak self, weak row] _ in
                guard let row else { return }
                guard let self, self.entryRowById[entryId] === row,
                      let current = self.entryForRowId(entryId) else {
                    row.retireThumbnail()
                    return
                }
                self.bindSearchThumbnail(current, to: row, retry: true)
            }, for: .touchUpInside)
            thumbRetryButton.bearyAddPressFeedback()
            let thumbWrap = UIView()
            thumbWrap.translatesAutoresizingMaskIntoConstraints = false
            thumbWrap.addSubview(thumb)
            thumbWrap.addSubview(thumbRetryButton)
            NSLayoutConstraint.activate([
                thumb.topAnchor.constraint(equalTo: thumbWrap.topAnchor),
                thumb.leadingAnchor.constraint(equalTo: thumbWrap.leadingAnchor),
                thumb.trailingAnchor.constraint(equalTo: thumbWrap.trailingAnchor),
                thumb.bottomAnchor.constraint(equalTo: thumbWrap.bottomAnchor),
                thumbRetryButton.centerXAnchor.constraint(equalTo: thumbWrap.centerXAnchor),
                thumbRetryButton.centerYAnchor.constraint(equalTo: thumbWrap.centerYAnchor),
                thumbRetryButton.widthAnchor.constraint(equalToConstant: 44),
                thumbRetryButton.heightAnchor.constraint(equalToConstant: 44),
            ])
            row.thumbnail = thumb
            row.thumbnailRetry = thumbRetryButton
            row.registerForTraitChanges([UITraitDisplayScale.self]) { [weak self] (row: BearySearchBookmarkRow, _: UITraitCollection) in
                guard row.thumbnailBinding != nil else { return }
                guard let self, self.entryRowById[entryId] === row,
                      let current = self.entryForRowId(entryId) else {
                    row.retireThumbnail()
                    return
                }
                self.bindSearchThumbnail(current, to: row)
            }
            thumbWrapView = thumbWrap
            bodyRow.addArrangedSubview(thumbWrap)
        }

        // 标签行（卡片同款：chip 高 28、圆角 14、gray 字色、无底、13pt 字）：
        // 有标签时拼在正文行之后（与卡片同序）；无标签时整行不拼、不占位。
        // 行是每次重建的，不走复用复位。
        let tags = entry.tags?.normalizedTags ?? []
        var tagsScrollView: UIScrollView?
        if !tags.isEmpty {
            let tagsStack = UIStackView()
            tagsStack.translatesAutoresizingMaskIntoConstraints = false
            tagsStack.axis = .horizontal
            tagsStack.spacing = BearySpace.sm
            tagsStack.alignment = .center
            let chipHeight: CGFloat = 28
            for tag in tags {
                let chip = BearyTagChip.make(
                    tag: tag,
                    cornerRadius: 14, // beary-lint: allow
                    contentInsets: UIEdgeInsets(top: 0, left: 10, bottom: 0, right: 10), // beary-lint: allow
                    target: self,
                    action: #selector(searchTagChipTapped(_:)),
                    makeButton: { BearyHit44Button(type: .system) }
                )
                chip.heightAnchor.constraint(greaterThanOrEqualToConstant: chipHeight).isActive = true
                chip.accessibilityLabel = String(format: NSLocalizedString("tag.chip.accessibility_label", comment: ""), tag)
                tagsStack.addArrangedSubview(chip)
            }
            let scrollView = UIScrollView()
            scrollView.translatesAutoresizingMaskIntoConstraints = false
            scrollView.showsHorizontalScrollIndicator = false
            scrollView.addSubview(tagsStack)
            NSLayoutConstraint.activate([
                tagsStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
                tagsStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
                tagsStack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
                tagsStack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
                tagsStack.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
                scrollView.heightAnchor.constraint(equalTo: tagsStack.heightAnchor).withPriority(.defaultHigh),
            ])
            scrollView.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            tagsScrollView = scrollView
        }

        let separator = BearyDividerView.make()

        metaStack.addArrangedSubview(dateLabel)
        let bookmarkSpacer = UIView()
        bookmarkSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        metaStack.addArrangedSubview(bookmarkSpacer)
        metaStack.addArrangedSubview(row.bookmarkMarker)
        if let projection = bookmarkPresentationProjection,
           projection.owner == searchBookmarkDataOwner,
           projection.owner == BearyBookmarkStore.currentOwner() {
            row.bookmarkMarker.bind(entryId: entryId, projection: projection)
        }

        var columnViews: [UIView] = [metaStack, titleLabel, bodyRow]
        if let tagsScrollView = tagsScrollView {
            columnViews.append(tagsScrollView)
        }
        let column = UIStackView(arrangedSubviews: columnViews)
        column.translatesAutoresizingMaskIntoConstraints = false
        column.axis = .vertical
        column.spacing = 5 // beary-lint: allow
        if !titleLabel.isHidden {
            // meta→标题 12（时间线行同款）、标题→正文 12（卡片／时间线同款）；
            // 无标题时不设，沿用栈间距 5（meta→正文不变）。
            column.setCustomSpacing(12, after: metaStack)
            column.setCustomSpacing(12, after: titleLabel)
        }
        if tagsScrollView != nil {
            // 标签热区 44、chip 视觉 28 居中（上下各空 8）：栈间距 12→4，
            // chip 视觉位置与正文→标签 12 间距不变。
            column.setCustomSpacing(BearySpace.xs, after: bodyRow)
        }
        row.addSubview(column)
        row.addSubview(separator)
        var constraints: [NSLayoutConstraint] = [
            column.topAnchor.constraint(equalTo: row.topAnchor, constant: BearySpace.cardInset),
            column.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 16),
            column.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -16),
            column.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: tagsScrollView == nil ? -14 : -6),
            separator.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 49),
            separator.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: row.bottomAnchor),
        ]
        if let thumbWrap = thumbWrapView {
            constraints.append(thumbWrap.widthAnchor.constraint(equalToConstant: BearySearchThumbnail.points))
            constraints.append(thumbWrap.heightAnchor.constraint(equalToConstant: BearySearchThumbnail.points))
        }
        // 8-15：日记行最小 44 高约束（现行行高远超 44，视觉不变，只保热区下限）。
        constraints.append(row.heightAnchor.constraint(greaterThanOrEqualToConstant: 44))
        NSLayoutConstraint.activate(constraints)

        // 内联 GIF 覆盖层（卡片／详情／时间线同款）：[gif:] 动图只靠它逐帧
        // 换附件播，不接就只剩首帧静态图；标题＋正文各配一个。建行时只登记
        // （此时行宽为 0、内部 update 直接短路），布局落位后由
        // refreshVisibleEntryGIFs 按视口逐行贴图＋开关；长按与卡片同款，
        // 弹“添加表情”。行摘掉时随 entryGIFRows 剪掉（见 prune）。
        let gifHolder = BearySearchEntryGIFRow(row: row)
        entryGIFRows.append(gifHolder)
        gifHolder.body.attach(to: contentLabel, gifKeys: entry.images ?? [])
        gifHolder.title.attach(to: titleLabel, gifKeys: entry.images ?? [])

        // 字号档/粗体字运行中切换：标题/摘要富文本按新档重建（同建行口径）。
        row.onRichTextTraitsChanged = { [weak self, weak contentLabel, weak titleLabel] in
            guard let self, let contentLabel, let titleLabel else { return }
            contentLabel.attributedText = self.highlightedMoodText(snippetText, query: query, font: BearyText.effectiveBodyFont(BearyDynamicType.diaryBodyFont(), for: snippetText), color: BearyColors.ink, lineHeightMultiple: BearyDynamicType.bodyLineHeightMultiple, lineBreakMode: .byCharWrapping, gifImageKeys: entry.images)
            titleLabel.font = BearyDynamicType.cardTitleFont()
            if !trimmedTitle.isEmpty {
                titleLabel.attributedText = self.highlightedMoodText(trimmedTitle, query: query, font: BearyDynamicType.cardTitleFont(), color: BearyColors.ink, lineHeightMultiple: 1.24, lineBreakMode: .byTruncatingTail, gifImageKeys: entry.images)
            }
        }
        entryRowById[entryId] = row
        // 审计三轮 06：记下本行内容签名，供同关键词重渲比对复用。
        entryRowContentSignatures[entryId] = entryRowContentSignature(entry: entry)
        row.addTarget(self, action: #selector(entryRowTapped(_:)), for: .touchUpInside)
        row.bearyAddRowPressFeedback()
        // 读屏串只拼实际存在的信息——日记，标题，日期，正文摘要，图片数量；
        // 正文截断为摘要，不把全文塞进 label。作者与可见范围是社交残留，不再朗读。
        var entryA11yParts: [String] = [NSLocalizedString("search.result.diary", comment: "")]
        if let title = entry.title?.trimmed, !title.isEmpty {
            // 读屏不读 [mood:]/[gif:] 记号原文：心情换名、动图去掉。
            let spokenTitle = BearyText.accessibilityPlainText(title)
            if !spokenTitle.isEmpty {
                entryA11yParts.append(String(format: NSLocalizedString("search.result.title_format", comment: ""), spokenTitle))
            }
        }
        if let created = entry.createdAt {
            entryA11yParts.append(searchDateString(ms: created, timeZone: entry.diaryTimeZone))
        }
        // 读屏摘要只折叠正文头部窗口，不再为它全文折叠（同上）。
        // 先净化记号再截摘要，截断口不留半个记号（尾部半截由净化一并去掉）。
        let a11yBody = collapsedWhitespace(BearyText.accessibilityPlainText(String((entry.content ?? "").prefix(400))))
        if !a11yBody.isEmpty {
            let summary = String(a11yBody.prefix(100))
            entryA11yParts.append(String(format: NSLocalizedString("search.result.body_format", comment: ""), summary + (a11yBody.count > 100 ? "…" : "")))
        }
        if let imageCount = entry.images?.count, imageCount > 0 {
            entryA11yParts.append(NSString.localizedStringWithFormat(NSLocalizedString("search.result.image_count", comment: "") as NSString, imageCount) as String)
        }
        if !tags.isEmpty {
            entryA11yParts.append(String(format: NSLocalizedString("tag.chip.accessibility_label", comment: ""), tags.joined(separator: "、")))
        }
        row.accessibilityLabel = entryA11yParts.joined(separator: "，")
        row.bookmarkMarker.updateAccessibilityValue(on: row)
        batchSelect?.installAccessibilityEntry(on: row, entryID: entryId)
        entryButtons.append(row)
        rowEntryIds.append(entryId)
        return row
    }

    /// The initial render commits the owner and page stamp after laying out
    /// the rows. Only a committed page may start a request or use cached pixels.
    func bindSearchThumbnails(_ entries: [Entry]) {
        var seen = Set<String>()
        for entry in entries {
            guard isMineSearchEntry(entry), let id = entry.id, seen.insert(id).inserted,
                  let row = entryRowById[id] as? BearySearchBookmarkRow else { continue }
            bindSearchThumbnail(entry, to: row)
        }
    }

    private func bindSearchThumbnail(_ entry: Entry, to row: BearySearchBookmarkRow, retry: Bool = false) {
        guard let thumb = row.thumbnail, let button = row.thumbnailRetry else { return }
        guard entry.isContentVisible, let id = entry.id, let key = entry.images?.first, !key.isEmpty,
              showingResults, entryRowById[id] === row,
              let owner = retainedSearchDisplayOwner, owner == currentSearchPresentationOwner(),
              let source = retainedMineSearchSource,
              source.accountId == (owner.accountId ?? SessionManager.localAccountId),
              source.isCurrentForPresentation() else {
            row.retireThumbnail()
            return
        }
        let scale = row.window == nil ? traitCollection.displayScale : row.traitCollection.displayScale
        let variant = BearySearchThumbnail(owner: owner, displayScale: scale)
        if !retry, row.thumbnailBinding?.matches(variant: variant, entryId: id, key: key) == true { return }
        row.retireThumbnail()
        let binding = BearySearchThumbnail.Binding(variant: variant, entryId: id, key: key) { [weak self, weak row] in
            guard let self, let row else { return false }
            return self.showingResults && self.entryRowById[id] === row
                && self.retainedSearchDisplayOwner == owner && self.currentSearchPresentationOwner() == owner
                && self.retainedMineSearchSource == source && source.isCurrentForPresentation()
        }
        row.thumbnailBinding = binding
        if let sample = BearySampleDiaries.bundledImage(forKey: key) {
            if binding.isCurrent { thumb.image = sample }
            return
        }
        let url = BearyImageURLs.imageURL(key: key, thumb: true)
        thumb.bearySetImageWithBlurUp(url: url, downsampleToWidth: CGFloat(variant.pixels), onFailure: { [weak button] _ in
            button?.isHidden = false
        }, search: binding)
    }

    // MARK: - 行点按（只回调，容器接线）


    /// 审计：账号切换——清空搜索结果、关注态与私密行（mine 组随结果区同清），
    /// 不自动用旧关键词给新号重搜；旧回包凭 searchSeq 序号门控丢弃
    /// （切换期间在途请求不写回新号界面）。
    // MARK: - 账号切换

    @objc func handleUserChanged() {
        needsMineSourceRefresh = false
        mineSourceRefreshLease = nil
        awaitingMineIndexSequence = nil
        awaitingMineIndexGeneration = nil
        mineIndexCatchUpCompletion = nil
        retainedSearchDisplayOwner = nil
        searchBookmarkDataOwner = nil
        searchDebouncer.cancel()
        cancelOwnedSearchIndexLease()
        searchPresentationIntent.reset()
        resetBoxSearchIcon()
        searchSeq += 1
        resetSearchPagination()
        clearResultRows()
        lastRenderedData = nil
        lastRenderedQuery = nil
        lastResultQuery = nil
        lastResultRowKeys = []
        showingResults = false
        savedResultsOffsetY = nil
        showInitialState()
        // C-P1-6：切号后按新桶再读一次快照（框内有旧词时守卫会拦住，不错显）。
        loadLatestSearchSnapshot()
    }

    /// 行点按取整条 Entry：只在「我的」组里按 id 查（与 applyEditedEntry 同口径）；
    /// 行已不在结果里时返回 nil（调用方不跳页）。
    func entryForRowId(_ entryId: String) -> Entry? {
        guard retainedSearchDisplayOwner == currentSearchPresentationOwner(),
              retainedMineSearchSource?.isCurrentForPresentation() == true,
              let data = lastRenderedData else { return nil }
        return data.mine?.first(where: { $0.id == entryId })
    }

    @objc func entryRowTapped(_ sender: UIButton) {
        clearRetainedSearchDisplayIfOwnerChanged()
        if discardInvalidMineSearchSource() {
            _ = refreshInvalidMineSearchIfNeeded(allowNewOwner: true)
            return
        }
        if batchSelect?.isActive == true { return }
        for index in 0..<entryButtons.count {
            if index < rowEntryIds.count && entryButtons[index] == sender {
                // 导航节流 0.8s（广场同款），防连点叠页。
                guard navigationThrottle.tryFire(interval: 0.8) else { return }
                let entryId = rowEntryIds[index]
                // 点开结果行才记最终用词：本次搜索词即 lastQuery。
                recordRecentSearch(lastQuery)
                // 缓存优先：行里已有整条 Entry，直接传 Entry 即时开页，
                // 不再只传 id 走 fetch-first；行已不在结果里时不跳页。
                if let entry = entryForRowId(entryId) {
                    onOpenEntryHandler(entry)
                }
                return
            }
        }
    }

    @objc func searchTagChipTapped(_ sender: UIButton) {
        guard let title = sender.title(for: .normal) else { return }
        let tag = title.hasPrefix("#") ? String(title.dropFirst()) : title
        onOpenTag?(tag)
    }

    // MARK: - 文本工具

    /// 网页 hlKw 同口径：大小写不敏感、不重叠匹配，命中段橙底 mark。
    /// 网页 mark 样式：橙 24% 底、圆角 3、左右 padding 1；NSAttributedString 的
    /// .backgroundColor 画不出圆角，故命中段改记自定义属性，由
    /// BearyRoundedMarkLabel 在 drawText 里按段画圆角 3 底（见文件末尾）。
    func highlightedText(_ text: String, query: String, font: UIFont, color: UIColor, lineHeightMultiple: CGFloat = 0, lineBreakMode: NSLineBreakMode = .byWordWrapping) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = lineBreakMode
        if lineHeightMultiple > 0 {
            paragraph.lineHeightMultiple = lineHeightMultiple
        }
        let baseAttributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraph,
        ]
        let result = NSMutableAttributedString(string: text, attributes: baseAttributes)
        let trimmedQuery = query.trimmed
        if trimmedQuery.isEmpty || text.isEmpty {
            return result
        }
        let markAttributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraph,
            BearyRoundedMarkLabel.markColorKey: BearyColors.orange.withAlphaComponent(0.24),
        ]
        var searchStart = text.startIndex
        while searchStart < text.endIndex {
            guard let range = text.range(of: trimmedQuery, options: [.caseInsensitive], range: searchStart..<text.endIndex) else {
                break
            }
            let nsRange = NSRange(range, in: text)
            result.setAttributes(markAttributes, range: nsRange)
            searchStart = range.upperBound
        }
        return result
    }

    /// 正文/标题：先走卡片同款 mood 渲染（[mood:]/[gif:] 记号转附件），
    /// 再叠加搜索词高亮。命中在渲染后的串上按字符找——附件在串里占 1 格
    /// U+FFFC，命中词不可能含它，命中区不会盖到附件上；两层不互相顶掉。
    func highlightedMoodText(_ text: String, query: String, font: UIFont, color: UIColor, lineHeightMultiple: CGFloat = 0, lineBreakMode: NSLineBreakMode = .byWordWrapping, gifImageKeys: [String]? = nil) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = lineBreakMode
        if lineHeightMultiple > 0 {
            paragraph.lineHeightMultiple = lineHeightMultiple
        }
        let base = BearyText.inlineAttributedText(from: text, font: font, color: color, paragraphStyle: paragraph, dark: traitCollection.userInterfaceStyle == .dark, gifImageKeys: gifImageKeys)
        let trimmedQuery = query.trimmed
        guard !trimmedQuery.isEmpty, !text.isEmpty else { return base }
        let result = NSMutableAttributedString(attributedString: base)
        let markAttributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraph,
            BearyRoundedMarkLabel.markColorKey: BearyColors.orange.withAlphaComponent(0.24),
        ]
        let plain = result.string
        var searchStart = plain.startIndex
        while searchStart < plain.endIndex {
            guard let range = plain.range(of: trimmedQuery, options: [.caseInsensitive], range: searchStart..<plain.endIndex) else {
                break
            }
            result.setAttributes(markAttributes, range: NSRange(range, in: plain))
            searchStart = range.upperBound
        }
        return result
    }

    /// 网页正文展示口径：连续空白折成单个空格后再渲染。
    func collapsedWhitespace(_ text: String) -> String {
        let parts = text.components(separatedBy: CharacterSet.whitespacesAndNewlines).filter({ !$0.isEmpty })
        return parts.joined(separator: " ")
    }

    /// 搜索结果日记行日期（2026-11-30 Li 定，广场外一律绝对）：一律“/”绝对日期（同年只写月日，
    /// 跨年带年；月日顺序跟地区走），不带时分。见 BearyVisibilityText.diaryAbsoluteTimeString。
    /// 日记时区（2026-11-21 v20 §二）：绝对日期按篇时区显示。
    func searchDateString(ms: Int, timeZone: TimeZone) -> String {
        BearyVisibilityText.diaryAbsoluteTimeString(publishedAtMs: ms, timeZone: timeZone) ?? BearyDiaryCardCell.feedTimeString(ms: ms, timeZone: timeZone)
    }

}
