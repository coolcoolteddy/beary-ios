import UIKit
import MapKit

// O-2 拆分：模块卡搭建／语料／渲染／重试（自 BearyProfileViewController.swift 纯搬移，零行为变化）

extension BearyProfileViewController {
    private func bookmarkMetaRow(label: UILabel, marker: BearyBookmarkMarkerView,
                                 trailingLabel: UILabel? = nil) -> UIStackView {
        let spacer = UIView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        var items: [UIView] = [label, spacer]
        if let trailingLabel { items.append(trailingLabel) }
        items.append(marker)
        let row = UIStackView(arrangedSubviews: items)
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = BearySpace.sm
        return row
    }

    func refreshReviewBookmarkMarkers(_ projection: BearyBookmarkProjection) {
        bookmarkPresentationProjection = projection
        reviewMoment.marker.refresh(projection)
        reviewMoment.marker.updateAccessibilityValue(on: reviewMoment.read)
        if thisDayMainEntry == nil { thisDayBookmarkMarker.clearBinding() }
        else { thisDayBookmarkMarker.refresh(projection) }
        thisDayBookmarkMarker.updateAccessibilityValue(on: thisDayContentStack)
        if currentWalkEntry == nil { randomBookmarkMarker.clearBinding() }
        else { randomBookmarkMarker.refresh(projection) }
        randomBookmarkMarker.updateAccessibilityValue(on: randomContentStack)
    }

    func bindReviewBookmarkMarker(_ marker: BearyBookmarkMarkerView, entryId: String?,
                                  sourceOwner: BearyBookmarkProjection.Owner?, row: UIView) {
        if let sourceOwner, let projection = bookmarkPresentationProjection,
           projection.owner == sourceOwner,
           sourceOwner == BearyBookmarkStore.currentOwner() {
            marker.bind(entryId: entryId, projection: projection)
        } else {
            marker.clearBinding()
        }
        marker.updateAccessibilityValue(on: row)
    }



    /// 头像加载（含失败回退）：起手先藏重试图标 + 藏首字母（与旧行为一致，
    /// 加载中只露 surface2 底）；bearySetImage 成功时无回调，图标保持隐藏即
    /// “成功后图标消失”；失败时 onFailure 显式恢复首字母并出重试图标。
    /// 层级注意：本文件先加头像视图后加首字母 label，失败时必须显式把
    /// label.isHidden 置回 false，否则 label 仍被加载前的隐藏态盖住。


    /// 邮箱行：1:1 复刻后本人主页也不显示邮箱行（网页个人主页无邮箱行），
    /// 他人同样不显示。统计行恒贴 handle 下 13，不再被邮箱行下推。


    // MARK: - 批 D：个性化模块（签名 / 月历 / 统计 / 那年今日 / 随机漫步 / 年度回顾）
    //
    // 语料策略（防「半截语料撒谎」）：模块不用日记 tab 已加载的分页（那只是前 50 篇），
    // 而是独立走作者 scope 全量分页（limit 50 游标递进，与日记 tab 同游标口径），
    // 全部页到齐才置 modulesCorpusComplete 并渲染；未到齐前模块容器整体隐藏
    // （不画「空白 = 没写那天」这种假空白），失败则保留旧语料。
    // 刷新触发点：scheduleModulesRefresh（首屏／重试／账号切换／
    // 可见性翻转）；点赞 / 回应不改日记语料，不触发。
    // 切账号 / 换目标：modulesProfileId 变化时语料、随机上一次 id、月历月份、展开态全复位。

    func buildPersonalModuleCards() {
        thisDayCard.setReviewGlyph(.anniversary)
        randomCard.setReviewGlyph(.memory)
        yearCard.setReviewGlyph(.year)
        // 热力与统计同组，先读日期，再读两个原口径的统计值。
        func makeStatBlock(valueLabel: UILabel, keyText: String) -> UIView {
            let key = BearyProfilePersonalModulesCard.statKeyLabel(text: keyText)
            key.numberOfLines = 1
            key.setContentCompressionResistancePriority(.required, for: .horizontal)
            valueLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
            key.font = BearyDynamicType.captionFont()
            key.textColor = BearyColors.gray
            key.setContentHuggingPriority(.required, for: .horizontal)
            let stack = UIStackView(arrangedSubviews: [key, valueLabel])
            stack.setContentHuggingPriority(.required, for: .horizontal)
            stack.setContentCompressionResistancePriority(.required, for: .horizontal)
            stack.axis = .horizontal
            stack.spacing = BearySpace.xs
            stack.alignment = .firstBaseline
            return stack
        }
        let statsRow = UIStackView(arrangedSubviews: [
            makeStatBlock(valueLabel: statsTotalValueLabel, keyText: NSLocalizedString("profile.stats.paper_total", comment: "")),
            makeStatBlock(valueLabel: statsStreakValueLabel, keyText: NSLocalizedString("profile.stats.paper_streak", comment: "")),
        ])
        statsRow.axis = .horizontal
        statsRow.distribution = .fill
        statsRow.alignment = .bottom
        statsRow.spacing = BearySpace.md
        statsGridRowTop = statsRow
        statsCard.hideReviewHeading()
        heatmapView.setEmbeddedInCard()
        heatmapView.onSelectDay = { [weak self] dayKey in self?.onOpenTimelineDay?(dayKey) }
        // 本月/全年切换改卡高：脚部 frame 高度须重算（与那年今日展开同款），
        // 不重算则下方模块被盖住、点按落到错层。
        heatmapView.onScopeChange = { [weak self] _ in
            self?.refreshModulesLayoutPreservingInputFocus()
        }
        // 建模改到后台后，卡高在模型落地时才更新，脚部须按新高重算。
        heatmapView.onPreparedModelApplied = { [weak self] in
            self?.refreshModulesLayoutPreservingInputFocus()
        }
        #if DEBUG
        if BearyScreenshotSeed.isHeatmapTraceProbe {
            let args = ProcessInfo.processInfo.arguments
            if args.contains("-BearyHeatmapTraceRefresh") || args.contains("-BearyHeatmapTraceRevoke")
                || args.contains("-BearyHeatmapTraceOptimisticOnly") {
                heatmapView.onHeatmapTraceProbeAction = { [weak self] in
                    guard let self, self.isOwnProfile,
                          SessionManager.shared.currentUser?.id == BearyScreenshotSeed.seedUserId,
                          self.modulesCorpus.allSatisfy({ $0.id?.hasPrefix("seed-heatmap-") == true })
                    else { return false }
                    if args.contains("-BearyHeatmapTraceRevoke") || args.contains("-BearyHeatmapTraceOptimisticOnly") {
                        guard var row = self.modulesCorpus.first(where: { $0.id == "seed-heatmap-day-1" }),
                              row.authorId == BearyScreenshotSeed.seedUserId,
                              let ms = row.createdAt,
                              let day = BearyBeijingDay.dayKey(ofMs: ms, tzName: row.tzName)
                        else { return false }
                        row.faceLocked = 1
                        // Real optimistic edit route followed by real dated
                        // primary-store write, not a mock authority toggle.
                        self.applyEditedEntry(row)
                        // Separate replay: intentionally never publish the
                        // durable change (models a pending/failed write). The
                        // original presentation row stamp remains current.
                        if args.contains("-BearyHeatmapTraceOptimisticOnly") { return true }
                        return BearyEntrySyncStore.saveDay(accountId: BearyScreenshotSeed.seedUserId,
                                                           dayKey: day, entries: [row])
                    }
                    // Re-submit the exact currently presented, countable corpus
                    // through the existing Profile render + background model path.
                    let countable = BearyProfilePersonalLogic.countableEntries(
                        self.modulesCorpus, isOwn: self.isOwnProfile, isMutualFriend: self.isMutualFriend)
                    self.renderHeatmap(visible: countable)
                    return true
                }
            }
        }
        #endif
        statsCard.contentStack.insertArrangedSubview(heatmapView, at: 0)
        statsCard.contentStack.setCustomSpacing(BearySpace.sm, after: heatmapView)
        let legend = heatmapView.takePaperLegend()
        legend.setContentCompressionResistancePriority(.required, for: .horizontal)
        let spacer = UIView()
        let collapse = spacer.widthAnchor.constraint(equalToConstant: 0)
        collapse.priority = .defaultLow
        collapse.isActive = true
        let footer = UIStackView(arrangedSubviews: [statsRow, spacer, legend])
        footer.spacing = BearySpace.sm
        footer.alignment = .center
        statsCard.contentStack.addArrangedSubview(footer)
        updateStatsGridLayout()

        // —— 那年今日：内容栈（点按进主显篇）+ 展开钮 + 同年多篇列表（展开钮在内容栈外，
        // 避免手势与按钮双触发）。
        thisDayContentStack.addArrangedSubview(thisDayTitleLabel)
        thisDayContentStack.addArrangedSubview(thisDayBodyLabel)
        // 整卡点按（含标题/内边距）：按钮与标签横滚区由 delegate 放行不触发。
        let thisDayTap = UITapGestureRecognizer(target: self, action: #selector(thisDayContentTapped))
        thisDayTap.delegate = self
        thisDayCard.addGestureRecognizer(thisDayTap)
        // 读屏：内容栈整组一个按钮元素，双击与点按同路；名称由
        // renderThisDay 随主显篇赋值，空态切 staticText。
        thisDayContentStack.isAccessibilityElement = true
        thisDayContentStack.accessibilityTraits = .button
        thisDayContentStack.accessibilityActivateHandler = { [weak self] in
            guard let self = self, self.thisDayMainEntry != nil else { return false }
            self.thisDayContentTapped()
            return true
        }
        thisDayContentStack.bearyAddRowPressFeedback()
        // A: a single full content-column photograph, then the existing ink
        // date and real year; no tilted thumbnail or second photograph.
        reviewSlip.axis = .vertical
        reviewSlip.alignment = .fill
        reviewSlip.spacing = BearySpace.md
        reviewSlip.addArrangedSubview(thisDayThumbView)
        reviewSlipDate.setContentCompressionResistancePriority(.required, for: .horizontal)
        thisDayMetaLabel.numberOfLines = 0
        let dateRow = bookmarkMetaRow(label: thisDayMetaLabel, marker: thisDayBookmarkMarker)
        dateRow.insertArrangedSubview(reviewSlipDate, at: 0)
        dateRow.spacing = BearySpace.sm
        // Keep the nonempty date inside the original accessible reading
        // target, including image-only or untitled entries.
        thisDayContentStack.insertArrangedSubview(dateRow, at: 0)
        reviewSlip.addArrangedSubview(thisDayContentStack)
        NSLayoutConstraint.activate([
            thisDayThumbView.heightAnchor.constraint(equalTo: thisDayThumbView.widthAnchor, multiplier: 0.64).bearyPriority998(),
        ])
        thisDayCard.configureAnniversaryHeader(years: reviewYears, dateRow: dateRow)
        thisDayCard.contentStack.addArrangedSubview(reviewSlip)
        thisDayCard.contentStack.addArrangedSubview(thisDayTagsScrollView)
        thisDayCard.contentStack.addArrangedSubview(thisDayExpandButton)
        thisDayCard.contentStack.addArrangedSubview(thisDayExpandStack)
        NSLayoutConstraint.activate([
            thisDayExpandButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).bearyPriority998(),
        ])

        // —— 记忆回访：内容栈（点按进抽到的篇）+ 右侧缩略图 + 换一篇按钮（只换卡片不跳转）。
        randomContentStack.addArrangedSubview(bookmarkMetaRow(label: randomMetaLabel, marker: randomBookmarkMarker,
                                                             trailingLabel: randomPersonMemoryLabel))
        randomContentStack.addArrangedSubview(randomTitleLabel)
        randomContentStack.addArrangedSubview(randomBodyLabel)
        let randomTap = UITapGestureRecognizer(target: self, action: #selector(randomContentTapped))
        randomTap.delegate = self
        randomCard.addGestureRecognizer(randomTap)
        // 读屏：同那年今日，整组按钮元素；名称由 applyRandomEntryContent
        // 随当前篇赋值，换一篇后名称同步更新。
        randomContentStack.isAccessibilityElement = true
        randomContentStack.accessibilityTraits = .button
        randomContentStack.accessibilityActivateHandler = { [weak self] in
            guard let self = self, self.currentWalkEntry != nil else { return false }
            self.randomContentTapped()
            return true
        }
        randomContentStack.bearyAddRowPressFeedback()
        reviewFragment.spacing = BearySpace.md
        reviewFragment.alignment = .center
        randomBodyLabel.numberOfLines = 5
        reviewFragment.addArrangedSubview(randomContentStack)
        reviewFragment.addArrangedSubview(memoryPrintsHost)
        let thumbHeight = memoryPrintsHost.heightAnchor.constraint(
            equalToConstant: BearyMemoryPhotoLayout.placeholderHeight).bearyPriority998()
        randomThumbHeightConstraint = thumbHeight
        memoryPrintsCompactWidth = memoryPrintsHost.widthAnchor.constraint(equalTo: reviewFragment.widthAnchor, multiplier: 0.30).bearyPriority998()
        memoryPrintsWideWidth = memoryPrintsHost.widthAnchor.constraint(equalTo: reviewFragment.widthAnchor).bearyPriority998()
        memoryPrintsCompactWidth?.isActive = true
        thumbHeight.isActive = true
        randomThumbView.backgroundColor = .clear
        randomCard.contentStack.addArrangedSubview(reviewFragment)
        randomCard.contentStack.addArrangedSubview(randomTagsScrollView)
        randomCard.setHeaderAction(randomShuffleButton)
        NSLayoutConstraint.activate([
            randomShuffleButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).bearyPriority998(),
            randomShuffleButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).bearyPriority998(),
        ])

        // 年度回顾入口只展示篇数，不重复照片模块；详情页不变。
        yearCard.useAnnualPaperEntrance(summary: yearSummaryLabel)
        yearCard.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(yearReviewTapped)))
        yearCard.isAccessibilityElement = true
        yearCard.accessibilityTraits = .button
        yearCard.accessibilityActivateHandler = { [weak self] in
            self?.openYearReview() ?? false
        }

        modulesStack.addArrangedSubview(statsCard)
        modulesStack.addArrangedSubview(thisDayCard)
        modulesStack.addArrangedSubview(randomCard)
        modulesStack.addArrangedSubview(yearCard)
        modulesStack.addArrangedSubview(modulesRetryRow)

        // 全卡统一 surface1 底（Li 2026-12-17 定版，推翻 12-16 奇偶暖灰
        // 微差：暖档写死在卡上，藏卡后相邻还会撞色）；只留整卡轻按压。
        // 统计卡本身不可点（点按只在热力区）：按压反馈只挂热力区，
        // 与外卡不叠双层缩放；其余三卡整卡可点挂整卡。
        for card in [thisDayCard, randomCard, yearCard] {
            card.bearyAddCardPressFeedback()
        }
        mapEntryRow.bearyAddCardPressFeedback()
    }

    /// 模块入场只播一次：可见卡错峰 40ms、淡入上移 4pt、0.25s 落定；
    /// 热力连线随其卡延迟描一次。减动效直达终值。返回是否本轮播了。
    @discardableResult
    func playModulesEntranceIfNeeded() -> Bool {
        guard !modulesEntrancePlayed, modulesCorpusComplete, !modulesCorpus.isEmpty,
              !modulesContainer.isHidden, view.window != nil else { return false }
        // 热力在统计卡内：入场只播外卡一层，不与内层叠淡入/位移。
        let cards: [UIView] = [statsCard, thisDayCard, randomCard, yearCard]
            .filter { !$0.isHidden }
        guard !cards.isEmpty else { return false }
        modulesEntrancePlayed = true
        // 切页交叉淡入窗口内到齐只落终值并消费只播一次旗，模块卡
        // 错峰不与底栏横移淡入叠播。
        guard BearyMotion.animated(true), BearyMotion.isPageSwitchActive == false else {
            cards.forEach { $0.alpha = 1; $0.transform = .identity }
            return true
        }
        for (index, card) in cards.enumerated() {
            card.alpha = 0
            card.transform = CGAffineTransform(translationX: 0, y: 4)
            UIView.animate(withDuration: BearyMotion.normal,
                           delay: Double(index) * BearyMotion.moduleStagger,
                           options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState], animations: {
                card.alpha = 1
                card.transform = .identity
            })
            if card === statsCard {
                DispatchQueue.main.asyncAfter(deadline: .now() + Double(index) * BearyMotion.moduleStagger) { [weak self] in
                    guard let self = self, !self.heatmapView.isHidden else { return }
                    self.heatmapView.playEntranceLineAnimation()
                }
            }
        }
        return true
    }

    /// 超大字号单列：辅助功能字号档（accessibility sizes）下 2×2 网格改单列，
    /// 每格全宽、上下排布；常规字号档恢复两行 fillEqually。信息顺序（总篇数／
    /// 总字符数／本月篇数／当前连续）一字不动。节奏行恒横向（标签左、数值右），
    /// 不参与单列切换。本函数只改两行 stack 的 axis / distribution。
    /// 字号档变化时由 traitCollectionDidChange 复核（见该函数内调用）。
    func updateStatsGridLayout(width: CGFloat? = nil) {
        guard let top = statsGridRowTop,
              let footer = top.superview as? UIStackView, footer.arrangedSubviews.count == 3,
              footer.arrangedSubviews.first === top else { return }
        styleReviewMetrics()
        let expanded = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        let available = width ?? max(0, headerWidthValue - 2 * reviewSectionInset)
        let groups = top.arrangedSubviews.compactMap { $0 as? UIStackView }
        let natural: (UIView) -> CGFloat = { view in
            if let label = view as? UILabel {
                return ceil(label.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude,
                                                     height: CGFloat.greatestFiniteMagnitude)).width)
            }
            return max(0, view.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).width)
        }
        let widths = groups.map { group in
            group.arrangedSubviews.reduce(CGFloat.zero) { $0 + natural($1) }
                + CGFloat(max(0, group.arrangedSubviews.count - 1)) * group.spacing
        }
        let combined = widths.reduce(0, +) + CGFloat(max(0, widths.count - 1)) * top.spacing
        let legend = footer.arrangedSubviews[2]
        let legendWidth = natural(legend)
        let putStatsOnSeparateRows = expanded || (available > 0 && combined > available)
        let putLegendBelow = putStatsOnSeparateRows || (available > 0 && combined + legendWidth + 2 * footer.spacing > available)
        top.axis = putStatsOnSeparateRows ? .vertical : .horizontal
        top.alignment = putStatsOnSeparateRows ? .leading : .firstBaseline
        footer.axis = putLegendBelow ? .vertical : .horizontal
        // On narrow screens let the legend/expand group use the full second
        // line, with its internal spacer keeping the action at the trailing edge.
        footer.alignment = putLegendBelow ? .fill : .center
        footer.arrangedSubviews[1].isHidden = putLegendBelow
        for (group, groupWidth) in zip(groups, widths) {
            let wrap = available > 0 && groupWidth > available
            group.axis = wrap ? .vertical : .horizontal
            group.alignment = wrap ? .leading : .firstBaseline
            for case let label as UILabel in group.arrangedSubviews {
                label.numberOfLines = wrap ? 0 : 1
                label.setContentCompressionResistancePriority(wrap ? .defaultHigh : .required, for: .horizontal)
            }
        }
    }

    /// r17-C7：北京时间日期串（yyyy-MM-dd）——快照存它，跨日失效凭它比对。
    static func beijingDateString(from date: Date) -> String {
        let parts = beijingCalendar.dateComponents([.year, .month, .day], from: date)
        guard let year = parts.year, let month = parts.month, let day = parts.day else { return "" }
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    /// 查看设备时区日期串（yyyy-MM-dd，.current）——那年今日锚点与快照
    /// 失效走它（日记时区 v20 §二）；写作统计与 streak 仍走北京时间串。
    static func deviceDateString(from date: Date) -> String {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        guard let year = parts.year, let month = parts.month, let day = parts.day else { return "" }
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    func scheduleModulesRefresh() {
        // 本页只显本人模块（补审 4 本地先行）：先读本地桶判
        // 完整性，本地完整不打服务器；非云路线本地不完整只
        // 本地部分态；只有 Beary 云路线且本地不完整才走服务
        // 端 author 全量分页补齐。游客只读本地、不发网络。
        guard let profileId = viewerUserIdValue else { return }
        // 14：本轮加载中（含首次加载）置加载旗，加载行据此显“加载中…”；
        // 完成 / 失败时各分支复位。renderModules 未到齐分支据此先显
        // 容器＋加载行，不整组隐藏。
        modulesRetrying = true
        if modulesProfileId != profileId {
            // 切账号 / 换目标：语料两源、随机上一次 id、展开态全复位，
            // 旧目标的随机卡绝不带到新目标首帧。113：失败态一并复位。
            modulesProfileId = profileId
            clearStatsForSourceChange()
            modulesCorpus = []
            modulesServerCorpus = []
            modulesLocalCorpus = []
            modulesCorpusComplete = false
            modulesCorpusPartial = false
            modulesLoadFailed = false
            // 14：新目标加载紧随其后即开始，加载旗保持 true（不复位为 false），
            // 下方 renderModules 的未到齐分支才显“加载中…”而非失败文案。
            modulesRetrying = true
            currentWalkEntry = nil
            lastWalkId = nil
            mapEntryHasLocatedEntries = false
            thisDayExpanded = false
            renderModules()
        }
        // Refresh attempts are not presentation invalidations by themselves.
        // A genuinely retired proof still withdraws every dependent surface.
        if !photoSourceIsCurrent { withdrawProfilePhotos() }
        statsSnapshotWrite?.cancel()
        modulesGeneration += 1
        let generation = modulesGeneration
        // 服务器分页不在此处无条件启动：等本地读完判完整性
        // 后再决定（见 loadLocalModulesCorpus），登录态不再
        // 每次进页全量翻服务器。
        loadLocalModulesCorpus(generation: generation, profileId: profileId)
    }

    /// 本地源＋完整性判定（补审 4，照 #3722 口径）：完整
    /// 存档（loadAllEntries 认完成标记）即本地完整；不完整
    /// 退可读日并集（与 DiaryBookStore.localEntries 同口径，
    /// 此处内联以免全量读两遍）。读盘走后台，代次／目标
    /// 守卫防切账号后旧桶回填。判定后分三路：
    /// 本地完整 → 本地为准到齐，不打服务器；
    /// 非云路线不完整 → 只本地部分态，不打服务器；
    /// 云路线不完整 → 服务端 author 分页补齐（旧口径）。
    // A brand-new archive may have no completion marker yet. Prove that
    // both live and previous locations are absent/empty and no sync state
    // exists. An unreadable directory, stray file or missing expected marker
    // is never evidence of an empty review projection.
    nonisolated private static func reviewArchiveIsPristine(accountId: Int) -> Bool {
        guard !BearyPaths.restoreAdmission.blocked, let live = BearyEntrySyncStore.accountDir(accountId: accountId),
              let previous = BearyEntrySyncStore.backupDir(accountId: accountId),
              let staging = BearyEntrySyncStore.stagingDir(accountId: accountId),
              let state = BearyEntrySyncStore.stateFileURL(accountId: accountId) else { return false }
        func missing(_ error: NSError) -> Bool {
            error.domain == NSCocoaErrorDomain &&
                [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code)
        }
        func absentOrEmpty(_ url: URL) -> Bool {
            do {
                let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
                guard attrs[.type] as? FileAttributeType == .typeDirectory else { return false }
                return try FileManager.default.contentsOfDirectory(atPath: url.path).isEmpty
            } catch { return missing(error as NSError) }
        }
        for url in [state, staging] {
            do {
                _ = try FileManager.default.attributesOfItem(atPath: url.path)
                return false
            } catch {
                guard missing(error as NSError) else { return false }
            }
        }
        return absentOrEmpty(live) && absentOrEmpty(previous)
    }

    func loadLocalModulesCorpus(generation: Int, profileId: Int, localRecovery: Bool = false) {
        let photoTicket = BearyProfilePhotoSource()
        let bookmarkSourceOwner = BearyBookmarkStore.currentOwner()
        let receiveMapCorpus = mapSource.corpusReceiver(accountId: profileId)
        let oldSource = !localRecovery && modulesCorpusComplete && !modulesCorpusPartial
            && !modulesLoadFailed && modulesServerCorpus.isEmpty && photoSourceIsCurrent ? photoSource : nil
        let oldRevision = reviewPhotoRevision
        let oldLocal = oldSource == nil ? [] : modulesLocalCorpus
        let localOnly = isGuestProfile
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let pristineReceipt = localOnly ? BearyEntrySyncStore.RowSnapshot.capture() : nil
            let completeEntries = BearyEntrySyncStore.loadAllEntries(
                accountId: profileId, requireComplete: localOnly)
            let local = completeEntries
                ?? BearyEntrySyncStore.loadReadableEntries(
                    accountId: profileId, requireCompletionMarker: false) ?? []
            let pristineEmpty = localOnly && local.isEmpty && pristineReceipt?.current() == true
                && Self.reviewArchiveIsPristine(accountId: profileId)
            let photoTicketWithProof = photoTicket.readingPrimary(for: profileId)
            // Ordered full-field comparison, including protections and media.
            // Encoding is deliberately off-main; any failure takes the old
            // replacement path instead of treating incomplete evidence as equal.
            let sameLocalCorpus = (completeEntries != nil || pristineEmpty) && oldSource != nil
                && BearyReviewLocalCorpusComparison.matches(oldLocal, local)
            DispatchQueue.main.async { [weak self] in
                guard let strongSelf = self,
                      generation == strongSelf.modulesGeneration,
                      profileId == strongSelf.modulesProfileId else { return }
                let localComplete = completeEntries != nil
                    || (pristineEmpty && pristineReceipt?.current() == true && photoTicket.isCurrent)
                // Bind only the accepted local read, not whichever identity happens to render it.
                if localRecovery {
                    guard photoTicket.isCurrent, !strongSelf.photoSourceIsCurrent, !strongSelf.modulesRetrying,
                          localComplete || strongSelf.isGuestProfile
                            || !BearySyncRouter.allowsBearyServerSync(accountId: profileId) else { return }
                }
                if !localRecovery, localComplete, sameLocalCorpus, let oldSource,
                   strongSelf.photoSource === oldSource, strongSelf.reviewPhotoRevision == oldRevision,
                   strongSelf.modulesCorpusComplete, !strongSelf.modulesCorpusPartial,
                   !strongSelf.modulesLoadFailed, strongSelf.modulesServerCorpus.isEmpty,
                   strongSelf.photoSourceIsCurrent, oldSource.hasSameCurrentRead(as: photoTicketWithProof),
                   bookmarkSourceOwner.accountId == profileId,
                   strongSelf.viewerUserIdValue == profileId,
                   strongSelf.reviewBookmarkCorpusOwner == bookmarkSourceOwner,
                   strongSelf.yearReviewLocalOwner == bookmarkSourceOwner,
                   bookmarkSourceOwner == BearyBookmarkStore.currentOwner() {
                    // Maintain the accepted original source and projection,
                    // while refreshing all existing derived presentation/side effects.
                    receiveMapCorpus(local)
                    BearyDiaryPin.noteEntries(local)
                    strongSelf.modulesRetrying = false
                    strongSelf.modulesAutoRetryUsed = false
                    strongSelf.renderModules()
                    if !strongSelf.isGuestProfile {
                        strongSelf.saveStatsSnapshotIfNeeded(entries: strongSelf.modulesCorpus)
                    }
                    return
                }
                strongSelf.photoSource = photoTicketWithProof
                strongSelf.reviewBookmarkCorpusOwner = bookmarkSourceOwner.accountId == profileId
                    && bookmarkSourceOwner == BearyBookmarkStore.currentOwner() ? bookmarkSourceOwner : nil
                strongSelf.yearReviewLocalOwner = bookmarkSourceOwner.accountId == profileId
                    && bookmarkSourceOwner == BearyBookmarkStore.currentOwner() ? bookmarkSourceOwner : nil
                receiveMapCorpus(local)
                strongSelf.modulesLocalCorpus = local
                BearyDiaryPin.noteEntries(local)
                if strongSelf.isGuestProfile {
                    // Local-only review never starts a server read. A missing
                    // or damaged archive is partial/failure, not confirmed empty.
                    strongSelf.modulesServerCorpus = []
                    strongSelf.mergeModulesCorpus()
                    strongSelf.modulesCorpusComplete = localComplete
                    strongSelf.modulesCorpusPartial = !localComplete && !local.isEmpty
                    strongSelf.modulesLoadFailed = !localComplete && local.isEmpty
                    strongSelf.modulesRetrying = false
                    strongSelf.renderModules()
                    return
                }
                if localComplete {
                    // 本地完整：整表以本地为准（旧服务端语料清掉，
                    // 本地已删／暗格的旧行一并纠正），不发服务器
                    // 请求；快照随本地聚合更新。
                    strongSelf.modulesServerCorpus = []
                    strongSelf.mergeModulesCorpus()
                    strongSelf.modulesCorpusComplete = true
                    strongSelf.modulesCorpusPartial = false
                    strongSelf.modulesLoadFailed = false
                    strongSelf.modulesRetrying = false
                    strongSelf.modulesAutoRetryUsed = false
                    strongSelf.renderModules()
                    strongSelf.saveStatsSnapshotIfNeeded(entries: strongSelf.modulesCorpus)
                    return
                }
                guard !localRecovery, BearySyncRouter.allowsBearyServerSync(accountId: profileId) else {
                    // 非云路线本地不完整：只本地部分态（重试行
                    // 明示未完整，不冒充全量），不向 Beary 服务
                    // 器翻页补旧篇——非云路线的旧篇由同步路带回
                    // 本地桶后再完整。旧服务端语料清掉，只认本地。
                    strongSelf.modulesServerCorpus = []
                    strongSelf.mergeModulesCorpus()
                    strongSelf.modulesCorpusComplete = false
                    strongSelf.modulesCorpusPartial = true
                    strongSelf.modulesLoadFailed = false
                    strongSelf.modulesRetrying = false
                    strongSelf.renderModules()
                    return
                }
                // Mixed legacy server corpus has no single current local source proof.
                strongSelf.reviewBookmarkCorpusOwner = nil
                // 云路线本地不完整：旧口径服务端分页补齐；本地
                // 先到先部分态画本地语料，服务端到齐后并集全量。
                strongSelf.mergeModulesCorpus()
                if !strongSelf.modulesCorpus.isEmpty {
                    strongSelf.modulesCorpusPartial = true
                    strongSelf.renderModules()
                }
                strongSelf.loadModulesPage(before: nil, beforeId: nil, accumulated: [], seenIds: [], generation: generation)
            }
        }
    }

    /// 两源并集：按 id 去重，同篇取 updatedAt 新者、平局取本地版
    /// （保 deviceOnly 等本地标记）；无 id 条目原样保留（visibleEntries
    /// 渲染层会滤）。按 createdAt 倒序、id 倒序决胜，与本地读序一致。
    func mergeModulesCorpus() {
        var byId: [String: Entry] = [:]
        var noId: [Entry] = []
        for entry in modulesServerCorpus {
            if let id = entry.id, !id.isEmpty { byId[id] = entry } else { noId.append(entry) }
        }
        for entry in modulesLocalCorpus {
            guard let id = entry.id, !id.isEmpty else { noId.append(entry); continue }
            if let existing = byId[id], (existing.updatedAt ?? 0) > (entry.updatedAt ?? 0) {
                continue
            }
            byId[id] = entry
        }
        modulesCorpus = (Array(byId.values) + noId).sorted { a, b in
            if a.createdAt != b.createdAt { return (a.createdAt ?? 0) > (b.createdAt ?? 0) }
            return (a.id ?? "") > (b.id ?? "")
        }
    }

    func loadModulesPage(before: Int?, beforeId: String?, accumulated: [Entry], seenIds: Set<String>, generation: Int,
                         sourceOwner: BearyBookmarkProjection.Owner? = nil, yearOwnerProofValid: Bool = true) {
        guard let profileId = modulesProfileId, generation == modulesGeneration else { return }
        let requestOwner = sourceOwner ?? BearyBookmarkStore.currentOwner()
        let receiveMapCorpus = mapSource.corpusReceiver(accountId: profileId)
        let ownerProofValid = yearOwnerProofValid && requestOwner == BearyBookmarkStore.currentOwner()
            && requestOwner.accountId == profileId
        BearyAPI.shared.fetchEntries(scope: .author(profileId), limit: 50, before: before, beforeId: beforeId) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self,
                      generation == strongSelf.modulesGeneration,
                      profileId == strongSelf.modulesProfileId else { return }
                switch result {
                case .success(let listValue):
                    let fresh = listValue.entries ?? []
                    if ownerProofValid && requestOwner == BearyBookmarkStore.currentOwner() {
                        receiveMapCorpus(fresh)
                    }
                    // 11：seenIds 跨页复用，不再每页从头重建全量集合；
                    // 与 accumulated 同步维护（只进新页条目），代次守卫不动。
                    var seenIds = seenIds
                    var merged = accumulated
                    for entry in fresh {
                        if let id = entry.id, !seenIds.contains(id) {
                            seenIds.insert(id)
                            merged.append(entry)
                        }
                    }
                    if fresh.count < 50 {
                        // 末页（不足 50 即无更多）：语料到齐才渲染，半截不画。
                        strongSelf.modulesServerCorpus = merged
                        strongSelf.serverPhotoSource = strongSelf.photoSource?.ticketOnly
                        strongSelf.yearReviewServerOwner = ownerProofValid
                            && requestOwner == BearyBookmarkStore.currentOwner() ? requestOwner : nil
                        BearyDiaryPin.noteEntries(merged)
                        strongSelf.mergeModulesCorpus()
                        strongSelf.modulesCorpusComplete = true
                        strongSelf.modulesCorpusPartial = false
                        strongSelf.modulesLoadFailed = false
                        strongSelf.modulesRetrying = false
                        strongSelf.modulesAutoRetryUsed = false
                        strongSelf.renderModules()
                        // r17-C7：确认到尾才覆盖快照（失败/部分语料分支不调）。
                        strongSelf.saveStatsSnapshotIfNeeded(entries: strongSelf.modulesCorpus)
                    } else if let last = fresh.last, let lastCreatedAt = last.createdAt, let lastId = last.id {
                        strongSelf.loadModulesPage(before: lastCreatedAt, beforeId: lastId, accumulated: merged, seenIds: seenIds, generation: generation, sourceOwner: requestOwner, yearOwnerProofValid: ownerProofValid && requestOwner == BearyBookmarkStore.currentOwner())
                    } else {
                        // 新一轮 06：末页游标缺失——不再静默标“已完整”：已加载
                        // 的页只是“部分语料”，置部分态、渲染已有卡＋重试行明示
                        // 未完整（文案沿用 #923「只加载了部分日记，请重试」），
                        // 不冒充全量聚合；游标缺失本身仍是服务端异常形态。
                        strongSelf.modulesServerCorpus = merged
                        strongSelf.serverPhotoSource = strongSelf.photoSource?.ticketOnly
                        strongSelf.yearReviewServerOwner = ownerProofValid
                            && requestOwner == BearyBookmarkStore.currentOwner() ? requestOwner : nil
                        BearyDiaryPin.noteEntries(merged)
                        strongSelf.mergeModulesCorpus()
                        strongSelf.modulesCorpusComplete = false
                        strongSelf.modulesCorpusPartial = true
                        strongSelf.modulesLoadFailed = false
                        strongSelf.modulesRetrying = false
                        strongSelf.modulesAutoRetryUsed = false
                        strongSelf.renderModules()
                        // r17-C7：本分支是部分语料，不覆盖快照——快照只认上一次
                        // 到齐的聚合（见 saveStatsSnapshotIfNeeded），半截聚合不写回。
                    }
                case .failure(let error):
                    // 113：失败不再静默全灭——本轮已拉到的页进语料（旧全量语料在
                    // accumulated 为空时原样保留），置失败旗并渲染：已有语料照常显
                    // + 重试行，从未拉到页时只显重试行；重试行由 renderModules 管显隐。
                    strongSelf.modulesRetrying = false
                    strongSelf.modulesLoadFailed = true
                    strongSelf.modulesCorpusPartial = false
                    if !accumulated.isEmpty {
                        strongSelf.modulesServerCorpus = accumulated
                        strongSelf.serverPhotoSource = strongSelf.photoSource?.ticketOnly
                        strongSelf.yearReviewServerOwner = ownerProofValid
                            && requestOwner == BearyBookmarkStore.currentOwner() ? requestOwner : nil
                        BearyDiaryPin.noteEntries(accumulated)
                    }
                    // 失败也并本地源：离线时本地语料照常画（重试行明示失败）。
                    strongSelf.mergeModulesCorpus()
                    strongSelf.modulesCorpusComplete = false
                    // 自动重试一次（模块语料）：错误可追试时静默重拉一轮（与点按
                    // 重试同路径）；离线不追试。失败行照常渲染——重试在途时显
                    // “加载中…”、重试钮禁用；再失败则停在失败行等点按。
                    if !strongSelf.modulesAutoRetryUsed, strongSelf.shouldAutoRetryLoad(error: error) {
                        strongSelf.modulesAutoRetryUsed = true
                        strongSelf.scheduleModulesRefresh()
                    }
                    strongSelf.renderModules()
                }
            }
        }
    }

    // MARK: 批 D —— 模块渲染

    func renderModules() {
        updatePhotoSurfaces()
        refreshReviewWeek()
        // Every render replaces the presentation generation, even when no stats card is shown.
        statsRequest += 1
        mapSource.requestIfNeeded()
        refreshMapEntry()
        if modulesLoadFailed || modulesCorpusPartial {
            modulesEmptyStateView.isHidden = true
            // 113 失败态 / 新一轮 06 部分态：已有语料（本轮已拉页、旧全量、
            // 缓存快照、游标缺失截断）照常渲染各卡 + 重试行；从未拉到页时
            // 各卡全藏、只留重试行——不再整组静默消失。部分语料下的统计等
            // 数字是“已加载部分”的聚合，重试行文案明示未完整，不冒充全量
            // （旧“半截不画”是防撒谎，现以明示替代隐藏）。加载中时重试行
            // 显“加载中…”、钮禁用；停稳后显“只加载了部分日记，请重试”。
            // r17-C7：从未拉到页但有快照时快照卡继续显（数字是上次的，文案标明），
            // 不清空；部分语料到齐时新聚合覆盖快照（见下）。
            if modulesCorpus.isEmpty {
                resetRandomPersonMemoryPresentation()
                if !showingCachedStats {
                    // Optimistic removal can empty this page before the disk ticket changes.
                    heatmapView.retirePaperHeatmap()
                    for card in [heatmapView, statsCard, thisDayCard, randomCard] {
                        BearyMotion.setHidden(true, on: card)
                    }
                    renderYearFromSnapshot()
                }
            } else {
                showingCachedStats = false
                cachedStatsSnapshot = nil
                let visible = BearyProfilePersonalLogic.visibleEntries(modulesCorpus, isOwn: isOwnProfile, isMutualFriend: isMutualFriend)
                let countable = BearyProfilePersonalLogic.countableEntries(modulesCorpus, isOwn: isOwnProfile, isMutualFriend: isMutualFriend)
                renderHeatmap(visible: countable)
                renderStats(visible: countable)
                renderThisDay(visible: visible)
                renderRandom(visible: visible)
                renderYear(visible: countable)
            }
            updateModulesRetryRow()
            BearyMotion.setHidden(false, on: modulesRetryRow)
            // 失败态容器恒显：有语料时装各卡 + 重试行，无语料时只装重试行。
            // 容器落终值不淡入，内卡／重试行淡入为唯一一层（防嵌套相乘）。
            BearyMotion.setHidden(false, on: modulesContainer, withAnimation: false)
            modulesHeightConstraint.isActive = false
            refreshFooter()
            return
        }
        BearyMotion.setHidden(true, on: modulesRetryRow)
        guard modulesCorpusComplete else {
            resetRandomPersonMemoryPresentation()
            modulesEmptyStateView.isHidden = true
            // 14：首次加载先显容器＋加载行，不整组隐藏；各卡无数据仍藏，
            // 只留加载行占位。半截统计不画——数字只在语料到齐后填。
            // 模块组无独立组标题行，各卡标题随数据到齐一起出现，不画空卡。
            heatmapView.retirePaperHeatmap()
            for card in [heatmapView, statsCard, thisDayCard, randomCard] {
                BearyMotion.setHidden(true, on: card)
            }
            renderYearFromSnapshot()
            updateModulesRetryRow()
            BearyMotion.setHidden(false, on: modulesRetryRow)
            // 容器落终值不淡入，加载行淡入为唯一一层（防嵌套相乘）。
            BearyMotion.setHidden(false, on: modulesContainer, withAnimation: false)
            modulesHeightConstraint.isActive = false
            refreshFooter()
            return
        }
        // r17-C7：新语料到齐，快照使命结束；记下今日北京时间日期供跨日比对。
        showingCachedStats = false
        cachedStatsSnapshot = nil
        lastBeijingDateRendered = Self.beijingDateString(from: Date())
        lastDeviceDateRendered = Self.deviceDateString(from: Date())
        let visible = BearyProfilePersonalLogic.visibleEntries(modulesCorpus, isOwn: isOwnProfile, isMutualFriend: isMutualFriend)
        let countable = BearyProfilePersonalLogic.countableEntries(modulesCorpus, isOwn: isOwnProfile, isMutualFriend: isMutualFriend)
        renderHeatmap(visible: countable)
        renderStats(visible: countable)
        renderThisDay(visible: visible)
        renderRandom(visible: visible)
        renderYear(visible: countable)
        let anyVisible = [statsCard, thisDayCard, randomCard, yearCard].contains { !$0.isHidden }
        // 整页空态按真日记判定：只有示例／暗格／占位也算没有日记，整页只显空态
        // （2026-12-19 Li 定）；上锁篇是真日记，计入不空。
        let showEmptyState = countable.isEmpty
        modulesEmptyStateView.isHidden = !showEmptyState
        // 容器显只落终值（内卡入场错峰／淡入为唯一一层，防双写与
        // 嵌套相乘）；容器藏保留淡出（无内层动画与之叠）。
        let modulesShouldHide = showEmptyState || !anyVisible
        BearyMotion.setHidden(modulesShouldHide, on: modulesContainer, withAnimation: modulesShouldHide)
        modulesHeightConstraint.isActive = !anyVisible
        // One footer pass installs the final module visibility and geometry.
        // The old header helper is only an alias of refreshFooter.
        refreshFooter()
        if showEmptyState {
            modulesEmptyStateView.replayMoodAnimationIfNeeded()
        } else {
            // 入场已播过时容器再现落终值即可，内容变化不重播错峰、
            // 不再补一层容器淡入。
            playModulesEntranceIfNeeded()
        }
    }

    func refreshMapEntry() {
        let entries = viewerUserIdValue == BearyBookmarkStore.accountId ? mapSource.project(modulesCorpus, includeMissingLocal: true) : []
        mapEntryHasLocatedEntries = BearyLocationMap.hasGroups(entries: entries, viewerIsAuthor: isOwnProfile)
        let mapCoordinates = entries.compactMap { entry -> CLLocationCoordinate2D? in
            guard let lat = entry.locationLatitude, let lng = entry.locationLongitude else { return nil }
            let coordinate = CLLocationCoordinate2D(latitude: lat, longitude: lng)
            return CLLocationCoordinate2DIsValid(coordinate) ? coordinate : nil
        }
        if !renderedMapThumbnailCoordinates.elementsEqual(mapCoordinates, by: {
            $0.latitude == $1.latitude && $0.longitude == $1.longitude
        }) {
            renderedMapThumbnailCoordinates = mapCoordinates
            mapThumbnailView.removeAnnotations(mapThumbnailView.annotations)
            mapThumbnailView.addAnnotations(mapCoordinates.map { coordinate in
                let annotation = MKPointAnnotation()
                annotation.coordinate = coordinate
                return annotation
            })
            if !mapCoordinates.isEmpty {
                mapThumbnailView.showAnnotations(mapThumbnailView.annotations, animated: false)
            } else {
                mapThumbnailView.setVisibleMapRect(.world, animated: false)
            }
        }
        mapEntryRow.isHidden = !mapEntryHasLocatedEntries
        refreshReviewPlaces()
    }

    /// 113 失败重试行文案与钮态：加载中显加载态、钮禁用；失败显重试。
    /// 部分语料文案明示“未完整”，不冒充全量聚合。
    func updateModulesRetryRow() {
        if modulesRetrying {
            modulesRetryLabel.text = BearyRepeatedCopy.loading
            modulesRetryButton.isEnabled = false
        } else if modulesCorpus.isEmpty {
            // r17-C7：有旧结果且刷新失败时标“显示的是上次的数据”，不清空；
            // 无快照时才显加载失败。
            modulesRetryLabel.text = showingCachedStats ? NSLocalizedString("common.showing_previous_content", comment: "") : NSLocalizedString("profile.modules.load_failed_retry", comment: "")
            modulesRetryButton.isEnabled = true
        } else {
            modulesRetryLabel.text = NSLocalizedString("common.partially_loaded", comment: "")
            modulesRetryButton.isEnabled = true
        }
    }

    @objc func modulesRetryTapped() {
        guard !modulesRetrying else { return }
        modulesRetrying = true
        updateModulesRetryRow()
        scheduleModulesRefresh()
    }
}

// 整卡点按放行：触摸落在卡内按钮（展开/换一篇/标签 chip）或标签横滚区时，
// 整卡 tap 不接收，子控件自己的点按/滚动照常。
extension BearyProfileViewController: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldReceive touch: UITouch) -> Bool {
        var current = touch.view
        while let candidate = current, candidate !== gestureRecognizer.view {
            if candidate is UIControl || candidate is UIScrollView {
                return false
            }
            current = candidate.superview
        }
        return true
    }
}
