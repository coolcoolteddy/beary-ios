import UIKit

// O-2 拆分：结果行搭建＋行点击＋高亮文本＋日期（自 BearySearchViewController.swift 纯搬移，零行为变化）

extension BearySearchViewController {


    /// 日记行：网页 .srch-entry——padding 14/16（Q1 行内边距统一）、底边 1 line；meta 行 gap 7（作者 14 bold、
    /// 日期 13 gray）；正文 16、行高 1.6、最多 3 行；首图 44×44 圆角 12 居右。
    /// 私密组 meta 为“日期 + 私密 pill”（2-3：只留 pill，“· 未公开”文字已删）；
    /// 公开组 meta 为“作者 + 日期 + · 我的（本人时）”。
    func makeEntryRow(entry: Entry, query: String) -> UIButton? {
        guard let entryId = entry.id else { return nil }
        let row = UIButton(type: .custom)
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

        let contentText = collapsedWhitespace(entry.content ?? "")
        // T3：摘要优先命中词附近的句子——服务端下发 snippet 时直接用，
        // 未下发（现行接口只给全文）时由 BearySearchSnippet 就地算；
        // 行仍只占 3 行，命中词高亮口径不变。
        let snippetText: String
        if let serverSnippet = entry.snippet, !serverSnippet.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            snippetText = collapsedWhitespace(serverSnippet)
        } else {
            snippetText = BearySearchSnippet.snippet(for: contentText, query: query)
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
        contentLabel.attributedText = highlightedMoodText(snippetText, query: query, font: BearyText.effectiveBodyFont(BearyDynamicType.diaryBodyFont(), for: snippetText), color: BearyColors.ink, lineHeightMultiple: 1.6, lineBreakMode: .byCharWrapping, gifImageKeys: entry.images)

        // 第十三轮第 2 项：搜索结果行加标题（作者·日期 → 标题 → 正文 → 图片）。
        // 标题用卡片同款 16.5 粗体（cardTitleFont）、最多两行截尾；命中词走
        // highlightedText，与正文同款高亮；无标题时隐藏，stack 不留空行。
        let trimmedTitle = entry.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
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
            titleLabel.attributedText = highlightedMoodText(trimmedTitle, query: query, font: BearyDynamicType.cardTitleFont(), color: BearyColors.ink, lineBreakMode: .byTruncatingTail, gifImageKeys: entry.images)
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
        if let images = entry.images, let firstKey = images.first, let url = BearyImageURLs.imageURL(key: firstKey, thumb: true) {
            let thumb = UIImageView()
            thumb.translatesAutoresizingMaskIntoConstraints = false
            thumb.contentMode = .scaleAspectFill
            thumb.clipsToBounds = true
            thumb.layer.cornerRadius = BearyCorners.single
            thumb.layer.masksToBounds = true
            // 搜索首图重试走共享 bearyFeedLoadImage（BearyFeedRetryButton 型）：
            // 视觉一字不动——仍是 24pt icon_refresh、ink 色、无底色、无圆角、
            // 44×44 居中压图；不用共享 bearyFeedRetryButton() 工厂（它带 bg 底色
            // 与 gray 色，44 框下会盖住缩略图）。
            let thumbRetryButton = BearyFeedRetryButton(type: .custom)
            thumbRetryButton.translatesAutoresizingMaskIntoConstraints = false
            thumbRetryButton.setImage(BearyIconImages.image(named: "icon_refresh", pointSize: 24), for: .normal)
            thumbRetryButton.tintColor = BearyColors.ink
            thumbRetryButton.isHidden = true
            thumbRetryButton.accessibilityLabel = "重试"
            thumbRetryButton.accessibilityHint = "重新加载图片"
            thumbRetryButton.addTarget(self, action: #selector(thumbRetryTapped(_:)), for: .touchUpInside)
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
            // blurUp: true 与 #2183 改走 BlurUp 后的 load() 同口径；重试由
            // bearyFeedPerformRetry（forceRetry）接管，代次守卫不再需要
            // （见文件末尾注释）。
            bearyFeedLoadImage(into: thumb, url: url, retryButton: thumbRetryButton, blurUp: true)
            thumbWrapView = thumbWrap
            bodyRow.addArrangedSubview(thumbWrap)
        }

        // 标签行（卡片同款：chip 高 28、圆角 14、gray 字色、无底、13pt 字）：
        // 有标签时拼在正文行之后（与卡片同序）；无标签时整行不拼、不占位。
        // 行是每次重建的，不走复用复位。
        let tags = entry.tags?.filter { !$0.isEmpty } ?? []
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
                    action: #selector(searchTagChipTapped(_:))
                )
                chip.heightAnchor.constraint(equalToConstant: chipHeight).isActive = true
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
                tagsStack.heightAnchor.constraint(equalToConstant: chipHeight),
            ])
            tagsScrollView = scrollView
        }

        let separator = UIView()
        separator.translatesAutoresizingMaskIntoConstraints = false
        separator.backgroundColor = BearyColors.line

        metaStack.addArrangedSubview(dateLabel)

        // iCity 已举报态：搜索是刻意搜索例外，行保留（不删除），标“· 已举报”；
        // 行仍可点进详情重新查看，不置灰（R13 (a) 定版）。
        if BearyReportedStore.isReported(entryId: entryId) {
            let reportedLabel = UILabel()
            reportedLabel.translatesAutoresizingMaskIntoConstraints = false
            reportedLabel.font = BearyDynamicType.secondaryFont()
            reportedLabel.adjustsFontForContentSizeCategory = true
            reportedLabel.textColor = BearyColors.gray
            reportedLabel.text = NSLocalizedString("search.reported", comment: "")
            metaStack.addArrangedSubview(reportedLabel)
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
            // meta→标题 12（时间线行同款）、标题→正文 6（卡片／时间线同款）；
            // 无标题时不设，沿用栈间距 5（meta→正文不变）。
            column.setCustomSpacing(12, after: metaStack)
            column.setCustomSpacing(6, after: titleLabel)
        }
        if tagsScrollView != nil {
            // 正文→标签 12（卡片位置行→标签行同款）。
            column.setCustomSpacing(12, after: bodyRow)
        }
        row.addSubview(column)
        row.addSubview(separator)
        var constraints: [NSLayoutConstraint] = [
            column.topAnchor.constraint(equalTo: row.topAnchor, constant: 14),
            column.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 16),
            column.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -16),
            column.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -14),
            separator.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: row.bottomAnchor),
            separator.heightAnchor.constraint(equalToConstant: 0.5),
        ]
        if let thumbWrap = thumbWrapView {
            constraints.append(thumbWrap.widthAnchor.constraint(equalToConstant: 44))
            constraints.append(thumbWrap.heightAnchor.constraint(equalToConstant: 44))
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
        gifHolder.body.attach(to: contentLabel, gifKeys: entry.images ?? [], onLongPressGIF: { [weak self] rand in
            guard let self = self,
                  let fullKey = BearyGIF.fullKey(for: rand, in: entry.images ?? []) else { return }
            BearyGIFAddPresenter.presentAddGIF(from: self.view, fullKey: fullKey)
        })
        gifHolder.title.attach(to: titleLabel, gifKeys: entry.images ?? [], onLongPressGIF: { [weak self] rand in
            guard let self = self,
                  let fullKey = BearyGIF.fullKey(for: rand, in: entry.images ?? []) else { return }
            BearyGIFAddPresenter.presentAddGIF(from: self.view, fullKey: fullKey)
        })

        entryRowById[entryId] = row
        // 审计三轮 06：记下本行内容签名，供同关键词重渲比对复用。
        entryRowContentSignatures[entryId] = entryRowContentSignature(entry: entry)
        row.addTarget(self, action: #selector(entryRowTapped(_:)), for: .touchUpInside)
        row.bearyAddRowPressFeedback()
        // r13-3：读屏串只拼实际存在的信息——日记，标题，作者，日期，可见范围，
        // 正文摘要，图片数量；正文截断为摘要，不把全文塞进 label。
        // 可见范围与行内 pill 同口径：私密（我的组）／公开。
        var entryA11yParts: [String] = ["日记"]
        if let title = entry.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            entryA11yParts.append("标题：" + title)
        }
        if let author = entry.authorName, !author.isEmpty {
            entryA11yParts.append("作者：" + author)
        }
        if let created = entry.createdAt {
            entryA11yParts.append(searchDateString(ms: created, timeZone: entry.diaryTimeZone))
        }
        if entry.isPublic == true {
            entryA11yParts.append("公开")
        } else {
            entryA11yParts.append("私密")
        }
        if !contentText.isEmpty {
            let summary = String(contentText.prefix(100))
            entryA11yParts.append("正文：" + summary + (contentText.count > 100 ? "…" : ""))
        }
        if let imageCount = entry.images?.count, imageCount > 0 {
            entryA11yParts.append("\(imageCount) 张图片")
        }
        if !tags.isEmpty {
            entryA11yParts.append(String(format: NSLocalizedString("tag.chip.accessibility_label", comment: ""), tags.joined(separator: "、")))
        }
        row.accessibilityLabel = entryA11yParts.joined(separator: "，")
        entryButtons.append(row)
        rowEntryIds.append(entryId)
        return row
    }

    /// 首图重试（卡片 cell feedRetryTapped 同款）：共享入口接管重载与显隐。
    @objc func thumbRetryTapped(_ sender: BearyFeedRetryButton) {
        bearyFeedPerformRetry(sender)
    }

    // MARK: - 行点按（只回调，容器接线）


    /// 审计：账号切换——清空搜索结果、关注态与私密行（mine 组随结果区同清），
    /// 不自动用旧关键词给新号重搜；旧回包凭 searchSeq 序号门控丢弃
    /// （切换期间在途请求不写回新号界面）。
    // MARK: - 账号切换

    @objc func handleUserChanged() {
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
        guard let data = lastRenderedData else { return nil }
        return data.mine?.first(where: { $0.id == entryId })
    }

    @objc func entryRowTapped(_ sender: UIButton) {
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
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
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
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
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
