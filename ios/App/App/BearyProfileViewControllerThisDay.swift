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
        BearySystemSheet.presentPageSheet(sheet, from: self)
        return true
    }

    // MARK: 批 D —— 那年今日

    @objc func thisDayContentTapped() {
        guard let entry = thisDayMainEntry else { return }
        onOpenEntry?(entry)
    }

    @objc func thisDayExpandTapped() {
        thisDayExpanded.toggle()
        BearyMotion.setHidden(!thisDayExpanded, on: thisDayExpandStack)
        thisDayExpandButton.setTitle(thisDayExpanded ? NSLocalizedString("memory.collapse", comment: "") : thisDayExpandCollapsedTitle, for: .normal)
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
        // 语料为 0 时整卡隐藏；往年今天没写整卡隐藏（2026-12-17 定版），
        // 今天写了才以同外壳留独立留话行，不编造、不拿别的日子顶替。
        guard !visible.isEmpty else {
            BearyMotion.setHidden(true, on: thisDayCard)
            thisDayMainEntry = nil
            pastSelfAnchorEntryId = nil
            pastSelfAnchorIsTodayEntry = false
            return
        }
        // 开发者模式时间旅行（仅内存）：标题月日与历史查询都跟假日；
        // 写路径（留话 createdAtMs）保持真实，不读这里。
        let fakeToday = BearyDevPreviewState.fakeTodayDate()
        // r25-43：用调用方传入的 today/calendar（北京时间），不用 Calendar.current；
        // 开发者模式假日仍优先，只改时区口径、不改假日语义。
        let effectiveToday = fakeToday ?? today
        let todayParts = calendar.dateComponents([.month, .day], from: effectiveToday)
        guard let month = todayParts.month, let day = todayParts.day else {
            BearyMotion.setHidden(true, on: thisDayCard)
            pastSelfAnchorEntryId = nil
            pastSelfAnchorIsTodayEntry = false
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
        BearyMotion.setHidden(true, on: thisDayExpandButton)
        guard let history = history, let main = history.entries.first else {
            thisDayMainEntry = nil
            // 往年今天无日记整卡隐藏（Li 2026-12-17 定版：空态卡与「查看
            // 各年」随卡藏，不再占位）。留话剥离为独立行：同外壳只留留话区，
            // 锚今天写的最新一篇（明年今天它即那年今日主显，原流程零改动）；
            // 今天也没写则整行不渲染——留话须有原篇（chainId=原篇 id，
            // 服务端校验原篇存在），无锚不硬造流程。语料未到齐不断言
            // 「往年没有」，卡与行都不渲染，防先显行后变卡跳位；开发者
            // 假日/假篇同样不锚（留话写真实存储，不能挂假日上）。
            pastSelfAnchorEntryId = nil
            pastSelfAnchorIsTodayEntry = false
            if modulesCorpusComplete, fakeToday == nil, isOwnProfile,
               let store = pastSelfStore(),
               let anchor = pastSelfTodayAnchor(visible: visible, today: effectiveToday, calendar: calendar, store: store) {
                pastSelfAnchorEntryId = anchor.id
                pastSelfAnchorIsTodayEntry = true
                setThisDayShell(rowMode: true)
                BearyMotion.setHidden(false, on: thisDayCard)
            } else {
                BearyMotion.setHidden(true, on: thisDayCard)
            }
            return
        }
        thisDayMainEntry = main
        pastSelfAnchorEntryId = main.id
        pastSelfAnchorIsTodayEntry = false
        setThisDayShell(rowMode: false)
        BearyMotion.setHidden(false, on: thisDayCard)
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
        // 右侧 72×72 缩略图（与记忆回访同款）：首图，无图隐藏不占位。
        if let firstKey = main.images?.first, !firstKey.isEmpty {
            thisDayThumbView.isHidden = false
            thisDayThumbView.bearySetImage(url: BearyImageURLs.imageURL(key: firstKey, thumb: true), placeholder: nil, downsampleToWidth: 72 * UIScreen.main.scale)
        } else {
            thisDayThumbView.isHidden = true
            thisDayThumbView.bearySetImage(url: nil)
        }
        refreshModuleTagsRow(scrollView: thisDayTagsScrollView, stack: thisDayTagsStack, heightConstraint: thisDayTagsHeightConstraint, tags: main.tags)
        // 展开态按年列出：有记录的年份先标年份、其下再列当年篇；无记录的
        // 年份单行说明——语料到齐标「这一年没有」，未到齐标「尚未检查完」。
        // 单篇单年且无其他往年时不展开（与旧口径同：无可展开内容不露钮）。
        let totalCount = grouped.reduce(0) { $0 + $1.entries.count }
        let hasYearNotes = yearsToShow.contains { groupedByYear[$0] == nil }
        if totalCount > 1 || hasYearNotes {
            thisDayExpandCollapsedTitle = totalCount > 1 ? NSString.localizedStringWithFormat(NSLocalizedString("profile.this_day.expand_years", comment: "") as NSString, totalCount) as String : NSLocalizedString("profile.this_day.view_years", comment: "")
            BearyMotion.setHidden(false, on: thisDayExpandButton)
            thisDayExpandButton.setTitle(thisDayExpanded ? NSLocalizedString("memory.collapse", comment: "") : thisDayExpandCollapsedTitle, for: .normal)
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
                    rowButton.setAttributedTitle(personalTitleAttributed(entry: entry, font: BearyDynamicType.buttonRegularFont()), for: .normal)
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
            BearyMotion.setHidden(!thisDayExpanded, on: thisDayExpandStack)
        }
    }

    /// 那年今日外壳两形态：卡形态（标题/内容/展开/留话区全在，展开与标签
    /// 的显隐由本函数后续渲染再定）；独立留话行形态（往年无篇、锚今天篇）
    /// 只留留话区，其余全藏——同外壳同 section，不搬家，焦点/草稿不断。
    func setThisDayShell(rowMode: Bool) {
        for arrangedView in thisDayCard.contentStack.arrangedSubviews {
            arrangedView.isHidden = rowMode && arrangedView !== pastSelfThisDaySection
        }
        if pastSelfEntryRowHeightConstraint == nil {
            pastSelfEntryRowHeightConstraint = pastSelfEntryRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 24)
        }
        pastSelfEntryRowHeightConstraint?.isActive = rowMode
    }

    /// 独立留话行锚点：今天写的篇（各篇自身时区年月日=今天，与那年今日
    /// 同口径）；优先已有留话链的篇（防晚间新篇易主、等待态消失），
    /// 无链取最新一篇。无 id/dev- 假篇不锚。
    func pastSelfTodayAnchor(visible: [Entry], today: Date, calendar: Calendar, store: PastSelfStore) -> Entry? {
        let todayParts = calendar.dateComponents([.year, .month, .day], from: today)
        let candidates = visible.filter { entry in
            guard let entryId = entry.id, !entryId.isEmpty, !entryId.hasPrefix("dev-"),
                  let createdAt = entry.createdAt else { return false }
            let parts = entry.diaryCalendar.dateComponents([.year, .month, .day], from: Date(millisecondsSince1970: createdAt))
            return parts.year == todayParts.year && parts.month == todayParts.month && parts.day == todayParts.day
        }.sorted { ($0.createdAt ?? 0) > ($1.createdAt ?? 0) }
        guard !candidates.isEmpty else { return nil }
        let chainIds = Set(store.loadAll().filter { $0.revokedAtMs == nil }.map(\.chainId))
        return candidates.first { chainIds.contains($0.id ?? "") } ?? candidates.first
    }

    /// 那年今日展开态的年份行（caption 灰字，与卡片 meta 同款）：
    /// 有记录的年份只标年份（其下再列当年篇）；无记录的年份单行说明——
    /// 语料到齐标「这一年没有」，未到齐标「尚未检查完」。
    func thisDayYearRowLabel(year: Int, hasEntries: Bool) -> UILabel {
        let label = BearyProfilePersonalModulesCard.metaLabel()
        if hasEntries {
            label.text = String(format: NSLocalizedString("profile.year_label", comment: ""), year)
        } else {
            label.text = modulesCorpusComplete ? String(format: NSLocalizedString("pastself.year_empty_format", comment: ""), year) : String(format: NSLocalizedString("pastself.year_not_loaded_format", comment: ""), year)
        }
        return label
    }
}
