import UIKit

// O-2 拆分：模块卡搭建／语料／渲染／重试（自 BearyProfileViewController.swift 纯搬移，零行为变化）

extension BearyProfileViewController {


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
        // —— 写作统计（2026-12-14 Li 定删减+加项）：2×2 surface2 小块
        // （总篇数／总字数／本月篇数／当前连续）+ 最近四周节奏行；
        // 词汇指纹／最常写时段／最久一段／心情天气行已删。
        func makeStatTile(valueLabel: UILabel, keyText: String) -> UIView {
            let tile = UIView()
            tile.translatesAutoresizingMaskIntoConstraints = false
            tile.backgroundColor = BearyColors.surface2
            tile.layer.cornerRadius = BearyCorners.single
            tile.clipsToBounds = true
            let stack = UIStackView(arrangedSubviews: [valueLabel, BearyProfilePersonalModulesCard.statKeyLabel(text: keyText)])
            stack.translatesAutoresizingMaskIntoConstraints = false
            stack.axis = .vertical
            stack.spacing = 2 // beary-lint: allow
            tile.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.topAnchor.constraint(equalTo: tile.topAnchor, constant: 12),
                stack.leadingAnchor.constraint(equalTo: tile.leadingAnchor, constant: 12),
                stack.trailingAnchor.constraint(equalTo: tile.trailingAnchor, constant: -12),
                stack.bottomAnchor.constraint(equalTo: tile.bottomAnchor, constant: -12),
            ])
            return tile
        }
        let statsRowTop = UIStackView(arrangedSubviews: [
            makeStatTile(valueLabel: statsTotalValueLabel, keyText: NSLocalizedString("profile.stats.total_entries", comment: "")),
            makeStatTile(valueLabel: statsCharsValueLabel, keyText: NSLocalizedString("profile.stats.total_characters", comment: "")),
        ])
        statsRowTop.axis = .horizontal
        statsRowTop.distribution = .fillEqually
        statsRowTop.spacing = BearySpace.sm
        statsGridRowTop = statsRowTop
        let statsRowBottom = UIStackView(arrangedSubviews: [
            makeStatTile(valueLabel: statsMonthValueLabel, keyText: NSLocalizedString("profile.stats.this_month", comment: "")),
            makeStatTile(valueLabel: statsStreakValueLabel, keyText: NSLocalizedString("profile.stats.current_streak", comment: "")),
        ])
        statsRowBottom.axis = .horizontal
        statsRowBottom.distribution = .fillEqually
        statsRowBottom.spacing = BearySpace.sm
        statsGridRowBottom = statsRowBottom
        let statsGridStack = UIStackView(arrangedSubviews: [statsRowTop, statsRowBottom])
        statsGridStack.axis = .vertical
        statsGridStack.spacing = BearySpace.sm
        statsGridStack.translatesAutoresizingMaskIntoConstraints = false
        statsCard.contentStack.addArrangedSubview(statsGridStack)
        // —— 最近四周的节奏：网格下方单独一行（标签左、数值右）；
        // 超大字号下仍保持横向（标签可换行，数值不换行）。
        let statsRhythmKeyLabel = BearyProfilePersonalModulesCard.statKeyLabel(text: NSLocalizedString("profile.stats.rhythm", comment: ""))
        statsRhythmKeyLabel.numberOfLines = 0
        statsRhythmKeyLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        statsRhythmValueLabel.setContentHuggingPriority(.required, for: .horizontal)
        let statsRhythmRow = UIStackView(arrangedSubviews: [statsRhythmKeyLabel, statsRhythmValueLabel])
        statsRhythmRow.axis = .horizontal
        statsRhythmRow.spacing = BearySpace.sm
        statsCard.contentStack.addArrangedSubview(statsRhythmRow)
        updateStatsGridLayout()

        // —— 写作热力图：格子 + 月份名/星期名/图例/提示都在视图内；点某天走 onOpenTimelineDay 到时间线该日。
        heatmapView.onSelectDay = { [weak self] dayKey in self?.onOpenTimelineDay?(dayKey) }

        // —— 那年今日：内容栈（点按进主显篇）+ 展开钮 + 同年多篇列表（展开钮在内容栈外，
        // 避免手势与按钮双触发）。
        thisDayContentStack.addArrangedSubview(thisDayMetaLabel)
        thisDayContentStack.addArrangedSubview(thisDayTitleLabel)
        thisDayContentStack.addArrangedSubview(thisDayBodyLabel)
        let thisDayTap = UITapGestureRecognizer(target: self, action: #selector(thisDayContentTapped))
        thisDayContentStack.addGestureRecognizer(thisDayTap)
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
        let thisDayRow = UIStackView(arrangedSubviews: [thisDayContentStack, thisDayThumbView])
        thisDayRow.axis = .horizontal
        thisDayRow.spacing = BearySpace.md
        thisDayRow.alignment = .top
        NSLayoutConstraint.activate([
            thisDayThumbView.widthAnchor.constraint(equalToConstant: 72),
            thisDayThumbView.heightAnchor.constraint(equalToConstant: 72).bearyPriority998(),
        ])
        let thisDayThumbTap = UITapGestureRecognizer(target: self, action: #selector(thisDayContentTapped))
        thisDayThumbView.isUserInteractionEnabled = true
        thisDayThumbView.addGestureRecognizer(thisDayThumbTap)
        thisDayCard.contentStack.addArrangedSubview(thisDayRow)
        thisDayCard.contentStack.addArrangedSubview(thisDayTagsScrollView)
        thisDayCard.contentStack.addArrangedSubview(thisDayExpandButton)
        thisDayCard.contentStack.addArrangedSubview(thisDayExpandStack)
        // —— 过去的自己对话（卡内留话区；仅本人渲染，见 renderPastSelf）：
        // 入口行 + 输入区 + 已留话态 + 送达提示，四态互斥，由 renderPastSelf 开关。
        pastSelfEntryRow.addArrangedSubview(pastSelfEntryIconView)
        pastSelfEntryRow.addArrangedSubview(pastSelfEntryButton)
        // 独立留话行形态（无往年篇、锚今天篇）行尾 chevron；卡内形态隐藏，
        // 由 renderPastSelfThisDay 按语境开关。入口钮横向 hugging low 撑满
        // 剩余行宽把 chevron 推到行尾，整行可点（旧 spacer 占宽时只有
        // 文字宽可点、高约 20，点不进去）；行高最小 44 满足热区。
        pastSelfEntryButton.setContentHuggingPriority(.defaultLow, for: .horizontal)
        pastSelfEntryRow.addArrangedSubview(pastSelfEntryChevronView)
        pastSelfEntryRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).bearyPriority998().isActive = true
        pastSelfComposeButtonsRow.addArrangedSubview(pastSelfComposeSubmitButton)
        pastSelfComposeButtonsRow.addArrangedSubview(pastSelfComposeCancelButton)
        pastSelfComposeSection.addArrangedSubview(pastSelfComposeView)
        pastSelfComposeSection.addArrangedSubview(pastSelfComposeHintLabel)
        pastSelfComposeSection.addArrangedSubview(pastSelfComposeButtonsRow)
        pastSelfWaitingStatusRow.addArrangedSubview(pastSelfWaitingStatusIconView)
        pastSelfWaitingStatusRow.addArrangedSubview(pastSelfWaitingStatusLabel)
        pastSelfWaitingSection.addArrangedSubview(pastSelfWaitingStatusRow)
        pastSelfWaitingSection.addArrangedSubview(pastSelfSyncPendingLabel)
        pastSelfWaitingSection.addArrangedSubview(pastSelfSyncRetryButton)
        pastSelfWaitingSection.addArrangedSubview(pastSelfWaitingBodyLabel)
        pastSelfWaitingSection.addArrangedSubview(pastSelfRevokeButton)
        pastSelfThisDaySection.addArrangedSubview(pastSelfEntryRow)
        pastSelfThisDaySection.addArrangedSubview(pastSelfComposeSection)
        pastSelfThisDaySection.addArrangedSubview(pastSelfWaitingSection)
        pastSelfThisDaySection.addArrangedSubview(pastSelfDueNoteLabel)
        thisDayCard.contentStack.addArrangedSubview(pastSelfThisDaySection)
        // UI 审查二轮 A10：固定 44 改最小 44＋竖向内边距，大字号随字长高；
        // 默认 intrinsic 小于 44，视觉不变。
        pastSelfComposeSubmitButton.contentEdgeInsets = UIEdgeInsets(top: BearySpace.sm, left: 0, bottom: BearySpace.sm, right: 0)
        pastSelfComposeCancelButton.contentEdgeInsets = UIEdgeInsets(top: BearySpace.sm, left: 0, bottom: BearySpace.sm, right: 0)
        pastSelfRevokeButton.contentEdgeInsets = UIEdgeInsets(top: BearySpace.sm, left: 0, bottom: BearySpace.sm, right: 0)
        NSLayoutConstraint.activate([
            pastSelfComposeSubmitButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).bearyPriority998(),
            pastSelfComposeCancelButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).bearyPriority998(),
            pastSelfRevokeButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).bearyPriority998(),
        ])
        pastSelfComposeView.onTextChange = { [weak self] text in
            self?.pastSelfThisDayDraft = text
        }

        // —— 过去的自己对话（送达卡；模块栈顶，见 renderPastSelfDelivery）。
        pastSelfDeliveryCard.contentStack.addArrangedSubview(pastSelfDeliveryStack)
        NSLayoutConstraint.activate([
            thisDayExpandButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 32).bearyPriority998(),
        ])

        // —— 记忆回访：内容栈（点按进抽到的篇）+ 右侧缩略图 + 换一篇按钮（只换卡片不跳转）。
        randomContentStack.addArrangedSubview(randomMetaLabel)
        randomContentStack.addArrangedSubview(randomTitleLabel)
        randomContentStack.addArrangedSubview(randomBodyLabel)
        let randomTap = UITapGestureRecognizer(target: self, action: #selector(randomContentTapped))
        randomContentStack.addGestureRecognizer(randomTap)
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
        let randomRow = UIStackView(arrangedSubviews: [randomContentStack, randomThumbView])
        randomRow.axis = .horizontal
        randomRow.spacing = BearySpace.md
        randomRow.alignment = .top
        NSLayoutConstraint.activate([
            randomThumbView.widthAnchor.constraint(equalToConstant: 72),
            randomThumbView.heightAnchor.constraint(equalToConstant: 72).bearyPriority998(),
        ])
        let randomThumbTap = UITapGestureRecognizer(target: self, action: #selector(randomContentTapped))
        randomThumbView.isUserInteractionEnabled = true
        randomThumbView.addGestureRecognizer(randomThumbTap)
        randomCard.contentStack.addArrangedSubview(randomRow)
        randomCard.contentStack.addArrangedSubview(randomTagsScrollView)
        randomCard.contentStack.addArrangedSubview(randomShuffleButton)
        NSLayoutConstraint.activate([
            randomShuffleButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).bearyPriority998(),
        ])

        // —— 年度回顾入口：当年累计行 + 进入年报最小版的钮。
        yearCard.contentStack.addArrangedSubview(yearSummaryLabel)
        yearCard.contentStack.addArrangedSubview(yearOpenButton)
        NSLayoutConstraint.activate([
            yearOpenButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).bearyPriority998(),
        ])

        modulesStack.addArrangedSubview(pastSelfDeliveryCard)
        modulesStack.addArrangedSubview(heatmapView)
        modulesStack.addArrangedSubview(statsCard)
        modulesStack.addArrangedSubview(thisDayCard)
        modulesStack.addArrangedSubview(randomCard)
        modulesStack.addArrangedSubview(yearCard)
        modulesStack.addArrangedSubview(modulesRetryRow)

        // 全卡统一 surface1 底（Li 2026-12-17 定版，推翻 12-16 奇偶暖灰
        // 微差：暖档写死在卡上，藏卡后相邻还会撞色）；只留整卡轻按压。
        for card in [pastSelfDeliveryCard, statsCard, thisDayCard, randomCard, yearCard] {
            card.bearyAddCardPressFeedback()
        }
        heatmapView.bearyAddCardPressFeedback()
        mapEntryRow.bearyAddCardPressFeedback()
    }

    /// 模块入场只播一次：可见卡错峰 40ms、淡入上移 4pt、0.25s 落定；
    /// 热力连线随其卡延迟描一次。减动效直达终值。返回是否本轮播了。
    @discardableResult
    func playModulesEntranceIfNeeded() -> Bool {
        guard !modulesEntrancePlayed, modulesCorpusComplete, !modulesCorpus.isEmpty,
              !modulesContainer.isHidden, view.window != nil else { return false }
        let cards: [UIView] = [pastSelfDeliveryCard, heatmapView, statsCard, thisDayCard, randomCard, yearCard]
            .filter { !$0.isHidden }
        guard !cards.isEmpty else { return false }
        modulesEntrancePlayed = true
        guard BearyMotion.animated(true) else {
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
            if card === heatmapView {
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
    func updateStatsGridLayout() {
        guard let top = statsGridRowTop, let bottom = statsGridRowBottom else { return }
        let singleColumn = traitCollection.preferredContentSizeCategory >= .accessibilityMedium
        for row in [top, bottom] {
            row.axis = singleColumn ? .vertical : .horizontal
            // 纵向时不用 fillEqually：各格按内容定高，字大换行不被等高裁掉。
            row.distribution = singleColumn ? .fill : .fillEqually
        }
        // 单列时竖线无意义（格子上下排布），隐藏；横线仍隔开上下两组。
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
            pastSelfAnchorEntryId = nil
            pastSelfAnchorIsTodayEntry = false
            mapEntryHasLocatedEntries = false
            thisDayExpanded = false
            pastSelfComposingThisDay = false
            pastSelfThisDayDraft = ""
            pastSelfReplyingChainId = nil
            pastSelfReplyDrafts = [:]
            pastSelfKnownDeliveredIds = []
            pastSelfDeliveredChainIds = []
            renderModules()
        }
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
    /// pastSelf 同步与语料分页解耦：本地两路都独立触发
    /// pastSelfSyncFromServer（其内自带云路线门），停分页
    /// 不误停 pastSelf。
    func loadLocalModulesCorpus(generation: Int, profileId: Int) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let completeEntries = BearyEntrySyncStore.loadAllEntries(accountId: profileId)
            let local = completeEntries
                ?? BearyEntrySyncStore.loadReadableEntries(
                    accountId: profileId, requireCompletionMarker: false) ?? []
            let localComplete = completeEntries != nil
            DispatchQueue.main.async { [weak self] in
                guard let strongSelf = self,
                      generation == strongSelf.modulesGeneration,
                      profileId == strongSelf.modulesProfileId else { return }
                strongSelf.modulesLocalCorpus = local
                BearyDiaryPin.noteEntries(local)
                if strongSelf.isGuestProfile {
                    // 游客语料只有本地源：读完即到齐（空桶亦然，全卡隐藏、
                    // 只剩地图行），不置失败／部分态、不给重试行。
                    strongSelf.modulesServerCorpus = []
                    strongSelf.mergeModulesCorpus()
                    strongSelf.modulesCorpusComplete = true
                    strongSelf.modulesCorpusPartial = false
                    strongSelf.modulesLoadFailed = false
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
                    strongSelf.pastSelfSyncFromServer(generation: generation)
                    return
                }
                guard BearySyncRouter.allowsBearyServerSync(accountId: profileId) else {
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
                    strongSelf.pastSelfSyncFromServer(generation: generation)
                    return
                }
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

    func loadModulesPage(before: Int?, beforeId: String?, accumulated: [Entry], seenIds: Set<String>, generation: Int) {
        guard let profileId = modulesProfileId, generation == modulesGeneration else { return }
        BearyAPI.shared.fetchEntries(scope: .author(profileId), limit: 50, before: before, beforeId: beforeId) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self,
                      generation == strongSelf.modulesGeneration,
                      profileId == strongSelf.modulesProfileId else { return }
                switch result {
                case .success(let listValue):
                    let fresh = listValue.entries ?? []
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
                        strongSelf.pastSelfSyncFromServer(generation: generation)
                    } else if let last = fresh.last, let lastCreatedAt = last.createdAt, let lastId = last.id {
                        strongSelf.loadModulesPage(before: lastCreatedAt, beforeId: lastId, accumulated: merged, seenIds: seenIds, generation: generation)
                    } else {
                        // 新一轮 06：末页游标缺失——不再静默标“已完整”：已加载
                        // 的页只是“部分语料”，置部分态、渲染已有卡＋重试行明示
                        // 未完整（文案沿用 #923「只加载了部分日记，请重试」），
                        // 不冒充全量聚合；游标缺失本身仍是服务端异常形态。
                        strongSelf.modulesServerCorpus = merged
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
                        strongSelf.pastSelfSyncFromServer(generation: generation)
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
        // 地图行显隐（Li 2026-12-17 定版：无带地点日记隐藏）：谓词与地图页
        // 聚合唯一同源（groups(modulesCorpus)，非 placeholder＋hasLocation），
        // 不另用 visible 集以免行藏页有图。结果缓存供 frame 布局读，
        // 布局本身不重算聚合；未到齐分支由 layoutModuleLayer 守卫不露行。
        mapEntryHasLocatedEntries = !BearyLocationMap.groups(entries: modulesCorpus, viewerIsAuthor: isOwnProfile).isEmpty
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
                if !showingCachedStats {
                    for card in [pastSelfDeliveryCard, heatmapView, statsCard, thisDayCard, randomCard, yearCard] {
                        BearyMotion.setHidden(true, on: card)
                    }
                }
            } else {
                showingCachedStats = false
                cachedStatsSnapshot = nil
                let visible = BearyProfilePersonalLogic.visibleEntries(modulesCorpus, isOwn: isOwnProfile, isMutualFriend: isMutualFriend)
                let countable = BearyProfilePersonalLogic.countableEntries(modulesCorpus, isOwn: isOwnProfile, isMutualFriend: isMutualFriend)
                renderHeatmap(visible: countable)
                renderStats(visible: countable)
                renderThisDay(visible: visible)
                renderPastSelf(visible: visible)
                renderRandom(visible: visible)
                renderYear(visible: countable)
            }
            updateModulesRetryRow()
            BearyMotion.setHidden(false, on: modulesRetryRow)
            // 失败态容器恒显：有语料时装各卡 + 重试行，无语料时只装重试行。
            let modulesWasHidden = modulesContainer.isHidden
            BearyMotion.setHidden(false, on: modulesContainer)
            modulesHeightConstraint.isActive = false
            if headerWidthValue > 0 {
                layoutHeaderForced(widthValue: headerWidthValue)
            }
            refreshFooter()
            // 淡入须在 refreshFooter 把容器接进脚部之后（此前容器未进窗口，
            // window 守卫会直接置终值、播不出动画）。
            fadeInViewIfAppearing(modulesContainer, wasHidden: modulesWasHidden)
            return
        }
        BearyMotion.setHidden(true, on: modulesRetryRow)
        guard modulesCorpusComplete else {
            modulesEmptyStateView.isHidden = true
            // 14：首次加载先显容器＋加载行，不整组隐藏；各卡无数据仍藏，
            // 只留加载行占位。半截统计不画——数字只在语料到齐后填。
            // 模块组无独立组标题行，各卡标题随数据到齐一起出现，不画空卡。
            for card in [pastSelfDeliveryCard, heatmapView, statsCard, thisDayCard, randomCard, yearCard] {
                BearyMotion.setHidden(true, on: card)
            }
            updateModulesRetryRow()
            BearyMotion.setHidden(false, on: modulesRetryRow)
            let modulesWasHidden = modulesContainer.isHidden
            BearyMotion.setHidden(false, on: modulesContainer)
            modulesHeightConstraint.isActive = false
            if headerWidthValue > 0 {
                layoutHeaderForced(widthValue: headerWidthValue)
            }
            refreshFooter()
            fadeInViewIfAppearing(modulesContainer, wasHidden: modulesWasHidden)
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
        renderPastSelf(visible: visible)
        renderRandom(visible: visible)
        renderYear(visible: countable)
        let anyVisible = [pastSelfDeliveryCard, heatmapView, statsCard, thisDayCard, randomCard, yearCard].contains { !$0.isHidden }
        // 整页空态按真日记判定：只有示例／暗格／占位也算没有日记，整页只显空态
        // （2026-12-19 Li 定）；上锁篇是真日记，计入不空。
        let showEmptyState = countable.isEmpty
        modulesEmptyStateView.isHidden = !showEmptyState
        let modulesWasHidden = modulesContainer.isHidden
        BearyMotion.setHidden(showEmptyState || !anyVisible, on: modulesContainer)
        modulesHeightConstraint.isActive = !anyVisible
        if headerWidthValue > 0 {
            layoutHeaderForced(widthValue: headerWidthValue)
        }
        // 模块组住在脚部（不在 header）：显隐变化时脚部也要重算，
        // 否则语料到齐后模块仍不出现在表格行下方。refreshFooter
        // 不回调 renderModules，无递归。
        refreshFooter()
        if showEmptyState {
            modulesEmptyStateView.replayMoodAnimationIfNeeded()
        } else if !playModulesEntranceIfNeeded() {
            // 入场已播过时容器再出现仍走原淡入；内容变化不重播错峰。
            fadeInViewIfAppearing(modulesContainer, wasHidden: modulesWasHidden)
        }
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
