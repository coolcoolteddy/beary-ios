import UIKit

// O-2 拆分：那年今日＋年度回顾入口（自 BearyProfileViewController.swift 纯搬移，零行为变化）

extension BearyProfileViewController {

    // MARK: 年度回顾入口（只本人可见）

    @discardableResult
    func openYearReview() -> Bool {
        let visible = BearyProfilePersonalLogic.visibleEntries(modulesCorpus, isOwn: isOwnProfile, isMutualFriend: isMutualFriend)
        guard !visible.isEmpty else { return false }
        let currentYear = BearyBeijingDay.deviceCalendar.component(.year, from: Date())
        let availableYears = BearyProfilePersonalLogic.availableYears(entries: visible, isOwn: isOwnProfile, calendar: BearyBeijingDay.deviceCalendar)
        guard let resolvedYear = availableYears.contains(currentYear) ? currentYear : availableYears.first else { return false }
        guard presentedViewController == nil else { return false }
        let sheet = BearyYearReviewFancyViewController(year: resolvedYear, allEntries: visible, isOwn: isOwnProfile)
        sheet.onOpenEntry = { [weak self] entry in self?.onOpenEntry?(entry) }
        sheet.modalPresentationStyle = .pageSheet
        present(sheet, animated: BearyMotion.animated(true), completion: nil)
        return true
    }

    // MARK: 年度报告入口（只本人可见；无 Plus 门）

    @discardableResult
    func openAnnualReport() -> Bool {
        let visible = BearyProfilePersonalLogic.visibleEntries(modulesCorpus, isOwn: isOwnProfile, isMutualFriend: isMutualFriend)
        let currentYear = BearyBeijingDay.deviceCalendar.component(.year, from: Date())
        let yearEntries = BearyProfilePersonalLogic.yearEntries(entries: visible, year: currentYear, calendar: BearyBeijingDay.deviceCalendar)
        guard !yearEntries.isEmpty else { return false }
        guard presentedViewController == nil else { return false }
        let accountKey: String
        if let authorId = visible.compactMap({ $0.authorId }).first {
            accountKey = "author:\(authorId)"
        } else {
            accountKey = "own:unknown"
        }
        let data = AnnualReportData(entries: visible, year: currentYear)
        let report = BearyAnnualReportViewController(data: data, entries: visible, accountKey: accountKey)
        report.modalPresentationStyle = .fullScreen
        present(report, animated: BearyMotion.animated(true), completion: nil)
        return true
    }

    // MARK: 批 D —— 那年今日

    @objc func thisDayContentTapped() {
        guard let entry = thisDayMainEntry else { return }
        onOpenEntry?(entry)
    }

    @objc func thisDayExpandTapped() {
        thisDayExpanded.toggle()
        thisDayExpandStack.isHidden = !thisDayExpanded
        thisDayExpandButton.setTitle(thisDayExpanded ? "收起" : thisDayExpandCollapsedTitle, for: .normal)
        thisDayExpandButton.setImage(BearyIconImages.image(named: thisDayExpanded ? "icon_chevron_up" : "icon_chevron_down", pointSize: 14), for: .normal)
        // 01：展开 / 收起改的是脚部容器内的卡片高度，只调 layoutHeaderForced
        // （只重算表头）脚部高度钉住旧值——走 pastSelfRefreshLayout 一并
        // 重算表头与脚部（内含输入焦点保护）。
        pastSelfRefreshLayout()
    }

    @objc func thisDayEntryTapped(_ sender: UIButton) {
        guard let entryId = sender.accessibilityIdentifier, !entryId.isEmpty else { return }
        // r17-C7：语料未到齐时展开行指向快照条目，回落快照里找。
        guard let entry = modulesCorpus.first(where: { $0.id == entryId })
            ?? cachedStatsSnapshot?.thisDayEntries.first(where: { $0.id == entryId }) else { return }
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
        renderThisDayWithEntries(visible: visible, today: Date(), calendar: BearyBeijingDay.deviceCalendar)
    }

    /// 那年今天渲染体：today/calendar 由调用方定——新语料与快照都走查看设备时区。
    func renderThisDayWithEntries(visible: [Entry], today: Date, calendar: Calendar) {
        // 语料为 0 时整卡隐藏；语料非空但往年今天没写时显示解释性空态（预览定版），
        // 不编造、不拿别的日子顶替。
        guard !visible.isEmpty else {
            thisDayCard.isHidden = true
            thisDayMainEntry = nil
            return
        }
        thisDayCard.isHidden = false
        // 开发者模式时间旅行（仅内存）：标题月日与历史查询都跟假日；
        // 写路径（留话 createdAtMs）保持真实，不读这里。
        let fakeToday = BearyDevPreviewState.fakeTodayDate()
        // r25-43：用调用方传入的 today/calendar（北京时间），不用 Calendar.current；
        // 开发者模式假日仍优先，只改时区口径、不改假日语义。
        let effectiveToday = fakeToday ?? today
        let todayParts = calendar.dateComponents([.month, .day], from: effectiveToday)
        guard let month = todayParts.month, let day = todayParts.day else {
            thisDayCard.isHidden = true
            return
        }
        // 年份解释：同月同日往年全量按年分组（旧口径只取最近一年、
        // 更早年份算出后即丢，见 thisDayHistoryByYear）；主显仍取最近一年
        // 首篇，展开态按年列出各年份。时区跟本函数既有三处同口径走 calendar
        // 形参（#1794 已合，合入变基时一并换过）。
        // r25-43：today 用调用方传入的 effectiveToday（北京时间假日优先），不用 Date() 现时。
        var grouped = BearyProfilePersonalLogic.thisDayHistoryByYear(entries: visible, today: effectiveToday, calendar: calendar)
        // 开发者模式假数据预览（仅内存）：往年今天无日记时也亮一张假卡；
        // 假篇 id 带 dev- 前缀，点按进详情会被拦截、留话入口同样拦截。
        // 假卡同样进分组，展开行与年份解释与真卡同口径。
        if grouped.isEmpty && BearyDevPreviewState.pastDayPreview {
            let fakeYear = (calendar.component(.year, from: effectiveToday)) - 1
            let fakeEntry = BearyDeveloperMode.shared.makeFakePastDayEntry(fakeYear: fakeYear, month: month, day: day)
            grouped = [BearyProfilePersonalLogic.ThisDayHistory(year: fakeYear, entries: [fakeEntry])]
        }
        let history = grouped.first
        // 往年（< 今年）有日记的年份：复用 availableYears（年度回顾同源），
        // 只取今年之前的年份；当年不算「往年」。分组里已有的年份一定在
        // 其中（同语料同口径），并集是防御占位符等边缘情形。
        let todayYear = calendar.component(.year, from: fakeToday ?? Date())
        var yearsToShow = BearyProfilePersonalLogic.availableYears(entries: visible, isOwn: isOwnProfile, calendar: calendar).filter { $0 < todayYear }
        for year in grouped.map(\.year) where !yearsToShow.contains(year) {
            yearsToShow.append(year)
        }
        yearsToShow.sort(by: >)
        let groupedByYear = Dictionary(uniqueKeysWithValues: grouped.map { ($0.year, $0.entries) })
        for arrangedView in thisDayExpandStack.arrangedSubviews {
            thisDayExpandStack.removeArrangedSubview(arrangedView)
            arrangedView.removeFromSuperview()
        }
        // 内联 GIF：展开栈重建时旧行连同 overlay 一起清掉（停播、摘图层），
        // 登记清空；新行建行时再登记。
        for overlay in thisDayRowGIFOverlays.values { overlay.clear() }
        thisDayRowGIFOverlays = [:]
        thisDayExpandStack.isHidden = true
        thisDayExpandButton.isHidden = true
        guard let history = history, let main = history.entries.first else {
            thisDayMainEntry = nil
            // 部分语料下的「没有」断言不可信：往年同日篇可能还在未拉到的
            // 页里——半截不画，藏卡（容器级重试行仍明示未完整），不写
            // 「往年今天还没有日记。」；语料到齐才断言没有。
            if !modulesCorpusComplete {
                thisDayCard.isHidden = true
                return
            }
            thisDayMetaLabel.isHidden = true
            thisDayTitleLabel.isHidden = true
            thisDayBodyLabel.isHidden = false
            // 空态无主显篇：内容栈不是按钮，只报空态文案。
            thisDayContentStack.accessibilityTraits = .staticText
            thisDayBodyLabel.textAlignment = .center
            thisDayBodyLabel.textColor = BearyColors.gray
            thisDayBodyLabel.text = "往年今天还没有日记。"
            thisDayContentStack.accessibilityLabel = thisDayBodyLabel.text
            // 空态无主显篇：标签行藏起，不留旧篇标签。
            refreshModuleTagsRow(scrollView: thisDayTagsScrollView, stack: thisDayTagsStack, heightConstraint: thisDayTagsHeightConstraint, tags: nil)
            // 语料到齐：展开态列出已检查过的往年，各标「这一年没有」。
            if !yearsToShow.isEmpty {
                thisDayExpandCollapsedTitle = "查看各年"
                thisDayExpandButton.isHidden = false
                thisDayExpandButton.setTitle(thisDayExpanded ? "收起" : thisDayExpandCollapsedTitle, for: .normal)
                thisDayExpandButton.setImage(BearyIconImages.image(named: thisDayExpanded ? "icon_chevron_up" : "icon_chevron_down", pointSize: 14), for: .normal)
                for year in yearsToShow {
                    thisDayExpandStack.addArrangedSubview(thisDayYearRowLabel(year: year, hasEntries: false))
                }
                thisDayExpandStack.isHidden = !thisDayExpanded
            }
            return
        }
        thisDayMainEntry = main
        thisDayMetaLabel.isHidden = false
        thisDayTitleLabel.isHidden = false
        thisDayBodyLabel.isHidden = false
        thisDayBodyLabel.textAlignment = .left
        thisDayBodyLabel.textColor = BearyColors.ink
        // 2026-11-21 日期完全本地化：走共享 helper（中文 M月d日，与卡片同口径）。
        let metaDate = BearyLocalizedDate.dateFromComponents(year: history.year, month: month, day: day, timeZone: BearyLocalizedDate.gmt8) ?? Date()
        var meta = BearyLocalizedDate.yearMonthDayString(from: metaDate, timeZone: BearyLocalizedDate.gmt8)
        thisDayMetaLabel.text = meta
        // 标题行已去掉口径：空标题时整行标题不渲染（不再用 personalTitle 的正文
        // 摘要回退充当标题、与下方正文摘要重复）；有标题的旧日记照常显示。
        // 展开列表行与去年的对话原篇栏仍用 personalTitleAttributed 作行文案（见该函数注释）。
        let thisDayTitle = (main.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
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
        refreshModuleTagsRow(scrollView: thisDayTagsScrollView, stack: thisDayTagsStack, heightConstraint: thisDayTagsHeightConstraint, tags: main.tags)
        // 展开态按年列出：有记录的年份先标年份、其下再列当年篇；无记录的
        // 年份单行说明——语料到齐标「这一年没有」，未到齐标「尚未检查完」。
        // 单篇单年且无其他往年时不展开（与旧口径同：无可展开内容不露钮）。
        let totalCount = grouped.reduce(0) { $0 + $1.entries.count }
        let hasYearNotes = yearsToShow.contains { groupedByYear[$0] == nil }
        if totalCount > 1 || hasYearNotes {
            thisDayExpandCollapsedTitle = totalCount > 1 ? "展开各年 \(totalCount) 篇" : "查看各年"
            thisDayExpandButton.isHidden = false
            thisDayExpandButton.setTitle(thisDayExpanded ? "收起" : thisDayExpandCollapsedTitle, for: .normal)
            thisDayExpandButton.setImage(BearyIconImages.image(named: thisDayExpanded ? "icon_chevron_up" : "icon_chevron_down", pointSize: 14), for: .normal)
            for year in yearsToShow {
                guard let yearEntries = groupedByYear[year] else {
                    thisDayExpandStack.addArrangedSubview(thisDayYearRowLabel(year: year, hasEntries: false))
                    continue
                }
                thisDayExpandStack.addArrangedSubview(thisDayYearRowLabel(year: year, hasEntries: true))
                for entry in yearEntries {
                    guard let entryId = entry.id else { continue }
                    // Hit44：行高 ≥32、栈间距 8，上下各扩 6 不及间距，不抢邻行热区；视觉不动。
                    let rowButton = BearyHit44Button(type: .system)
                    rowButton.translatesAutoresizingMaskIntoConstraints = false
                    rowButton.setAttributedTitle(personalTitleAttributed(entry: entry, font: UIFont.systemFont(ofSize: 14)), for: .normal) // beary-lint: allow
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
                        rowButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 32),
                    ])
                }
            }
            thisDayExpandStack.isHidden = !thisDayExpanded
        }
    }

    /// 那年今日展开态的年份行（caption 灰字，与卡片 meta 同款）：
    /// 有记录的年份只标年份（其下再列当年篇）；无记录的年份单行说明——
    /// 语料到齐标「这一年没有」，未到齐标「尚未检查完」。
    func thisDayYearRowLabel(year: Int, hasEntries: Bool) -> UILabel {
        let label = BearyProfilePersonalModulesCard.metaLabel()
        if hasEntries {
            label.text = "\(year) 年"
        } else {
            label.text = modulesCorpusComplete ? String(format: NSLocalizedString("pastself.year_empty_format", comment: ""), year) : String(format: NSLocalizedString("pastself.year_not_loaded_format", comment: ""), year)
        }
        return label
    }
}
