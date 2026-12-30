import UIKit

// O-2 拆分：那年今日＋年度回顾入口（自 BearyProfileViewController.swift 纯搬移，零行为变化）

extension BearyProfileViewController {

    // MARK: 年度回顾入口（只本人可见）

    @discardableResult
    func openYearReview() -> Bool {
        guard yearReviewPageActive, isViewLoaded, !view.isHidden else { return false }
        guard !yearCard.isHidden, let entrance = renderedYearEntrance,
              let owner = yearReviewCurrentSourceOwner(), renderedYearEntranceOwner == owner,
              isOwnProfile, let account = viewerUserIdValue, presentedViewController == nil else {
            refreshYearEntranceForCurrentDate()
            return false
        }
        guard modulesCorpusComplete, !modulesCorpusPartial, !modulesLoadFailed,
              let original = photoSource, photoSourceIsCurrent, original.owner == owner else {
            annualSourceUnknown()
            return false
        }
        let opening = original.ticketOnly
        annualReadRequest &+= 1
        let request = annualReadRequest
        let generation = modulesGeneration
        let expected = modulesCorpus
        let localOnly = isGuestProfile || !BearySyncRouter.allowsBearyServerSync(accountId: account)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            // A complete marker is required for synced accounts. Never use the recoverable
            // or server payload as report content, including when it carries an equal ID.
            let complete = localOnly || BearyEntrySyncStore.loadAllEntries(accountId: account, requireComplete: true) != nil
            let strict = complete ? opening.readingAnnual(for: account) : nil
            let expectedIDs = Set(expected.lazy.filter(\.isCountable).compactMap(\.id))
            let verified = strict?.proof?.annualRows.map { Set($0.compactMap(\.id)) == expectedIDs } ?? false
            DispatchQueue.main.async { [weak self] in
                guard let self, request == self.annualReadRequest, self.yearReviewPageActive,
                      self.presentedViewController == nil, self.viewIfLoaded?.isHidden == false,
                      UIApplication.shared.applicationState == .active else { return }
                guard verified, generation == self.modulesGeneration, self.photoSource === original,
                      self.photoSourceIsCurrent, self.yearReviewCurrentSourceOwner() == owner,
                      let ticket = strict, ticket.isCurrent, ticket.owner == owner,
                      let countable = ticket.proof?.annualRows,
                      self.renderedYearEntrance == entrance, self.renderedYearEntranceOwner == owner,
                      BearyProfilePersonalLogic.yearReviewEntrance(countable: countable, isOwn: true) == entrance
                else { self.annualSourceUnknown(); return }
                let sheet = BearyYearReviewFancyViewController(year: entrance.year, allEntries: countable, isOwn: true)
                sheet.bindReviewSource(ticket)
                sheet.onOpenEntry = { [weak self] entry in
                    guard let self, let id = entry.id, ticket.isCurrent,
                          self.yearReviewCurrentSourceOwner() == owner, self.photoSourceIsCurrent,
                          let current = ticket.proof?.annualRows?.first(where: { $0.id == id && $0.isContentExposable }),
                          ticket.isCurrent else { return }
                    self.onOpenEntry?(current)
                }
                guard ticket.isCurrent else { return }
                BearySystemSheet.presentPageSheet(sheet, from: self)
            }
        }
        return true
    }

    private func annualSourceUnknown() {
        refreshYearEntranceForCurrentDate()
        BearyToast.show(in: view, message: NSLocalizedString("profile.modules.load_failed_retry", comment: ""))
        if !photoSourceIsCurrent { photoAuthorityChanged() }
    }

    // MARK: 批 D —— 那年今日

    @objc func thisDayContentTapped() {
        guard !thisDayCard.isHidden, let entry = liveReviewEntry(thisDayMainEntry?.id) else { return }
        onOpenEntry?(entry)
    }

    @objc func thisDayExpandTapped() {
        thisDayExpanded.toggle()
        BearyMotion.setHidden(!thisDayExpanded, on: thisDayExpandStack)
        thisDayExpandButton.setTitle(thisDayExpanded ? NSLocalizedString("memory.collapse", comment: "") : thisDayExpandCollapsedTitle, for: .normal)
        thisDayExpandButton.setImage(BearyIconImages.image(named: thisDayExpanded ? "icon_chevron_up" : "icon_chevron_down", pointSize: 14), for: .normal)
        // 01：展开 / 收起改的是脚部容器内的卡片高度，只调 layoutHeaderForced
        // （只重算表头）脚部高度钉住旧值——走 refreshModulesLayoutPreservingInputFocus 一并
        // 重算表头与脚部（内含输入焦点保护）。
        refreshModulesLayoutPreservingInputFocus()
    }

    @objc func thisDayEntryTapped(_ sender: UIButton) {
        guard let entryId = sender.accessibilityIdentifier, !entryId.isEmpty else { return }
        guard !thisDayCard.isHidden, !thisDayExpandStack.isHidden,
              sender.isDescendant(of: thisDayExpandStack), let entry = liveReviewEntry(entryId) else { return }
        onOpenEntry?(entry)
    }

    /// 那年今日展开列表行内联 GIF 布局后刷新：建行时行宽为 0、attach
    /// 内部 update 直接短路；展开只改显隐不重建行，故每次布局落位后
    /// 在此逐行 update 贴图（签名未变时内部短路，不重算；无 GIF 的行
    /// 是空操作；栈收起时行宽为 0，update 内部清掉、不贴图）。
    func refreshThisDayRowGIFs() {
        guard !thisDayRowGIFOverlays.isEmpty else { return }
        for overlay in thisDayRowGIFOverlays.values { overlay.update() }
    }

    func renderThisDay(visible: [Entry]) {
        // 日记时区（2026-11-21 v20 §二）：“今天”按查看设备时区，条目月日按各篇自身时区。
        renderThisDayWithEntries(visible: visible, today: Date(), calendar: BearyBeijingDay.deviceCalendar, bookmarkSourceOwner: reviewBookmarkCorpusOwner)
    }

    /// 那年今天渲染体：today/calendar 由调用方定——新语料与快照都走查看设备时区。
    /// allowsExpand=false 只用于旧快照子集降级（11-N2）：主显照常，
    /// 展开钮与展开栈不露，子集篇数不冒充全量计数。
    func renderThisDayWithEntries(visible candidates: [Entry], today: Date, calendar: Calendar, bookmarkSourceOwner: BearyBookmarkProjection.Owner? = nil, allowsExpand: Bool = true) {
        // 语料为 0 时整卡隐藏；往年今天没写整卡隐藏（2026-12-17 定版），
        // 不编造、不拿别的日子顶替。
        let visible = reviewLeafRows(candidates)
        guard !visible.isEmpty else {
            BearyMotion.setHidden(true, on: thisDayCard)
            thisDayMainEntry = nil
            return
        }
        // 开发者模式时间旅行（仅内存）：标题月日与历史查询都跟假日。
        let fakeToday = BearyDevPreviewState.fakeTodayDate()
        // r25-43：用调用方传入的 today/calendar（北京时间），不用 Calendar.current；
        // 开发者模式假日仍优先，只改时区口径、不改假日语义。
        let effectiveToday = fakeToday ?? today
        let todayParts = calendar.dateComponents([.month, .day], from: effectiveToday)
        guard let month = todayParts.month, let day = todayParts.day else {
            BearyMotion.setHidden(true, on: thisDayCard)
            return
        }
        // 年份解释：同月同日往年全量按年分组（旧口径只取最近一年、
        // 更早年份算出后即丢，见 thisDayHistoryByYear）；主显仍取最近一年
        // 首篇，展开态按年列出各年份。时区跟本函数既有三处同口径走 calendar
        // 形参（#1794 已合，合入变基时一并换过）。
        // r25-43：today 用调用方传入的 effectiveToday（北京时间假日优先），不用 Date() 现时。
        var grouped = BearyProfilePersonalLogic.thisDayHistoryByYear(entries: visible, today: effectiveToday, calendar: calendar)
        // 开发者模式假数据预览（仅内存）：往年今天无日记时也亮一张假卡；
        // 假篇 id 带 dev- 前缀，点按进详情会被拦截。
        // 假卡同样进分组，展开行与年份解释与真卡同口径。
        if grouped.isEmpty && BearyDevPreviewState.pastDayPreview {
            let fakeYear = (calendar.component(.year, from: effectiveToday)) - 1
            let fakeEntry = BearyDeveloperMode.shared.makeFakePastDayEntry(fakeYear: fakeYear, month: month, day: day)
            grouped = [BearyProfilePersonalLogic.ThisDayHistory(year: fakeYear, entries: [fakeEntry])]
        }
        let history = grouped.first(where: { $0.year == reviewPastYear }) ?? grouped.first
        reviewPastYear = history?.year
        reviewYears.set(years: allowsExpand ? grouped.map(\.year) : [], selected: history?.year)
        // 只列同月同日真有日记的年份（grouped 本身）：往年有任意日记
        // 但这一天没写的年份不出现入口、不占高度、无空文案（空模块
        // 直接隐藏）。语料未到齐时 grouped 只是已加载部分，展开入口
        // 按已加载真篇数判定，到齐后重渲染自然补齐，不误藏真数据。
        for arrangedView in thisDayExpandStack.arrangedSubviews {
            thisDayExpandStack.removeArrangedSubview(arrangedView)
            arrangedView.removeFromSuperview()
        }
        // 内联 GIF：展开栈重建时旧行连同 overlay 一起清掉（停播、摘图层），
        // 登记清空；新行建行时再登记。
        for overlay in thisDayRowGIFOverlays.values { overlay.clear() }
        thisDayRowGIFOverlays = [:]
        thisDayExpandStack.isHidden = true
        BearyMotion.setHidden(true, on: thisDayExpandButton)
        guard let history = history, let main = history.entries.first,
              let createdAt = main.createdAt else {
            thisDayMainEntry = nil
            // 往年今天无日记整卡隐藏（Li 2026-12-17 定版）。
            BearyMotion.setHidden(true, on: thisDayCard)
            return
        }
        thisDayMainEntry = main
        BearyMotion.setHidden(false, on: thisDayCard)
        thisDayMetaLabel.isHidden = false
        thisDayTitleLabel.isHidden = false
        thisDayBodyLabel.isHidden = false
        thisDayBodyLabel.textAlignment = .left
        thisDayBodyLabel.textColor = BearyColors.ink
        // 查询「今天」只用于匹配；展示始终以实际选中的日记日期为准。
        // 非闰年 2/28 回访历史 2/29 时，不把原篇日期改成 2/28。
        // 与分组共用这篇日记的日历，跨时区的原始日界也不被设备时区改写。
        let metaDate = Date(millisecondsSince1970: createdAt)
        let meta = BearyLocalizedDate.yearMonthDayString(from: metaDate, timeZone: main.diaryCalendar.timeZone)
        thisDayMetaLabel.text = String(format: NSLocalizedString("profile.year_label", comment: ""),
                                       main.diaryCalendar.component(.year, from: metaDate))
        thisDayMetaLabel.accessibilityLabel = meta
        bindReviewBookmarkMarker(thisDayBookmarkMarker, entryId: main.id, sourceOwner: bookmarkSourceOwner, row: thisDayContentStack)
        // 标题行已去掉口径：空标题时整行标题不渲染（不再用 personalTitle 的正文
        // 摘要回退充当标题、与下方正文摘要重复）；有标题的旧日记照常显示。
        // 展开列表行仍用 personalTitleAttributed 作行文案（见该函数注释）。
        let thisDayTitle = (main.title ?? "").trimmed
        // 标题行距 pitch = 行高 ×1.36（与本页 personalExcerptAttributed 同款 lineHeightMultiple 机制，2026-12-10 Li 定）。
        let titleParagraph = NSMutableParagraphStyle()
        titleParagraph.lineHeightMultiple = 1.36
        thisDayTitleLabel.attributedText = thisDayTitle.isEmpty ? nil : BearyText.inlineAttributedText(from: thisDayTitle, font: thisDayTitleLabel.font, color: BearyColors.ink, paragraphStyle: titleParagraph, dark: traitCollection.userInterfaceStyle == .dark, gifImageKeys: main.images)
        thisDayTitleLabel.isHidden = thisDayTitle.isEmpty
        if thisDayTitle.isEmpty {
            thisDayTitleGIFOverlay.clear()
        } else {
            thisDayTitleGIFOverlay.attach(to: thisDayTitleLabel, gifKeys: main.images ?? [])
        }
        let body = personalExcerptAttributed(entry: main, limit: 120, font: thisDayBodyLabel.font)
        thisDayBodyLabel.attributedText = body
        // 读屏整组名称：卡名＋日期＋标题＋正文摘要（空标题/空正文不拼
        // 空段）；整组已是按钮元素，三行 label 不再单独朗读。
        thisDayContentStack.accessibilityTraits = .button
        thisDayContentStack.accessibilityLabel = String(format: NSLocalizedString("profile.this_day.accessibility_label", comment: ""), [meta, thisDayTitle, body.string].filter { $0.isEmpty == false }.joined(separator: "，"))
        thisDayBodyLabel.isHidden = body.length == 0
        thisDayBodyGIFOverlay.attach(to: thisDayBodyLabel, gifKeys: main.images ?? [])
        let parts = main.diaryCalendar.dateComponents([.month, .day], from: metaDate)
        if let month = parts.month, let day = parts.day {
            reviewSlipDate.text = String(format: "%02d.%02d", month, day)
        } else {
            reviewSlipDate.text = ""
        }
        bindReviewPrint(pastPrint, entry: main)
        refreshModuleTagsRow(scrollView: thisDayTagsScrollView, stack: thisDayTagsStack, heightConstraint: thisDayTagsHeightConstraint, tags: main.tags)
        // 展开态按年列出有记录的年份：先标年份、其下再列当年篇。
        // 总篇数不超过 1 时主显已是全部，不露展开钮。
        let totalCount = grouped.reduce(0) { $0 + $1.entries.count }
        if allowsExpand && totalCount > 1 {
            thisDayExpandCollapsedTitle = NSString.localizedStringWithFormat(NSLocalizedString("profile.this_day.expand_years", comment: "") as NSString, totalCount) as String
            BearyMotion.setHidden(false, on: thisDayExpandButton)
            thisDayExpandButton.setTitle(thisDayExpanded ? NSLocalizedString("memory.collapse", comment: "") : thisDayExpandCollapsedTitle, for: .normal)
            thisDayExpandButton.setImage(BearyIconImages.image(named: thisDayExpanded ? "icon_chevron_up" : "icon_chevron_down", pointSize: 14), for: .normal)
            for group in grouped {
                thisDayExpandStack.addArrangedSubview(thisDayYearRowLabel(year: group.year))
                for entry in group.entries {
                    guard let entryId = entry.id else { continue }
                    // Independent reading targets, including image-only entries.
                    let rowButton = BearyHit44Button(type: .system)
                    rowButton.translatesAutoresizingMaskIntoConstraints = false
                    let label = personalTitleAttributed(entry: entry, font: BearyDynamicType.buttonRegularFont())
                    if label.length > 0 {
                        rowButton.setAttributedTitle(label, for: .normal)
                    } else if let time = entry.createdAt {
                        rowButton.setTitle(BearyLocalizedDate.timeStringPadded(
                            from: Date(millisecondsSince1970: time), timeZone: entry.diaryCalendar.timeZone), for: .normal)
                    }
                    rowButton.setTitleColor(BearyColors.ink, for: .normal)
                    rowButton.titleLabel?.font = BearyDynamicType.buttonRegularFont()
                    rowButton.titleLabel?.adjustsFontForContentSizeCategory = true
                    rowButton.titleLabel?.numberOfLines = 1
                    rowButton.contentHorizontalAlignment = .leading
                    rowButton.accessibilityIdentifier = entryId
                    rowButton.addTarget(self, action: #selector(thisDayEntryTapped(_:)), for: .touchUpInside)
                    rowButton.bearyAddPressFeedback()
                    // 内联 GIF 覆盖层：标题里的 [gif:] 只靠它逐帧播，不接
                    // 就只剩首帧静态图；接在 titleLabel 上（不是 button
                    // 本身）。建行时行宽为 0，attach 内部 update 直接短路，
                    // 布局落位后由 refreshThisDayRowGIFs 再刷一次。个人页
                    // 无加表情上下文，长按回调传 nil（空操作）。
                    if let titleLabel = rowButton.titleLabel {
                        let gifOverlay = BearyInlineGIFOverlay()
                        gifOverlay.attach(to: titleLabel, gifKeys: entry.images ?? [])
                        thisDayRowGIFOverlays[entryId] = gifOverlay
                    }
                    thisDayExpandStack.addArrangedSubview(rowButton)
                    NSLayoutConstraint.activate([
                        rowButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
                    ])
                }
            }
            BearyMotion.setHidden(!thisDayExpanded, on: thisDayExpandStack)
        }
    }

    /// 那年今日展开态的年份行（caption 灰字，与卡片 meta 同款）：
    /// 只为有记录的年份生成，其下再列当年篇；无记录年份不生成行。
    func thisDayYearRowLabel(year: Int) -> UILabel {
        let label = BearyProfilePersonalModulesCard.metaLabel()
        label.text = String(format: NSLocalizedString("profile.year_label", comment: ""), year)
        return label
    }
}
