import UIKit

// O-2 拆分：configure（首页／个人主页）（自 BearyDiaryCardCell.swift 纯搬移，零行为变化）

extension BearyDiaryCardCell {

    // MARK: - configure（首页模式）

    func configure(with entry: Entry) {
        BearyBatchOperations.invalidateRowPresentation(self)
        stopWeatherLottie()
        // 换篇时回应提交器硬复位（旧篇在途回包凭代次丢弃）；同篇重配时只在
        // 空闲时同步确认态，在途意图不动。
        let previousEntryId = cellEntryId
        cellEntryId = entry.id
        if BearyDiaryLock.isLockedUnrevealed(entry: entry) {
            configureSealedCard(entry.cardCallbackBinding, hasMedia: entry.hasSealedMediaSlot)
            return
        }
        currentEntry = entry
        lockBlurView.bind(entry.cardCallbackBinding, host: contentView, fading: [entryTitleLabel, bodyStack])
        contentLabel.isHidden = false
        emoteFlowView.isHidden = false
        lockIconView.isAccessibilityElement = false
        if previousEntryId != entry.id {
            emoteSubmitter.reset(baseline: entry.emotes ?? [])
            emoteStagedRemovals.removeAll()
            emoteDeferredFailure = nil
        } else {
            emoteSubmitter.sync(baseline: entry.emotes ?? [])
        }
        if let entryIdValue = entry.id {
            isExpanded = BearyDiaryCardCell.expandedEntryIds.contains(entryIdValue)
        } else {
            isExpanded = false
        }

        // 2026-12-10 昵称行清理：feed（日记本/标签列表）无头像昵称行——
        // 不加载头像、不装作者点按、不写首字母；头像/名字已在 build 期藏掉。
        // （作者点按手势 authorTapped 与 authorTapInstalled 随之停用，留作死代码不动。）

        // iCity @ 标签：有 mentionedName 即显“@名”（替代旧“写给 X”文案），无则隐藏。
        if !isLockFoamActive, let mentioned = entry.mentionedName, !mentioned.isEmpty {
            recipientRow.isHidden = false
            // 32 注销口径：被 @ 者已注销时显“@已注销用户”（后端原名，原样显示）。
            recipientLabel.text = "@" + (bearyDeletedAuthorDisplayName(mentioned) ?? mentioned)
        } else {
            recipientRow.isHidden = true
            recipientLabel.text = nil
        }

        // 2026-12-10 昵称行清理：feed 无作者名行（见 build 期隐藏），
        // 此处不再写 nameLabel。

        // F3：日记时间（2026-12-10 昵称行清理：feed 时间改绝对，与个人页同款
        // diaryAbsoluteTimeString，见 BearyVisibilityText）。
        // 有效公开且有 publishedAt 时按发布时间，其余按创建时间。
        // 日记时区（2026-11-21 v20 §二）：绝对日期按篇时区显示。
        if entry.isPublic == true, let absolute = BearyVisibilityText.diaryAbsoluteTimeString(publishedAtMs: entry.publishedAt, timeZone: entry.diaryTimeZone) {
            timeLabel.text = absolute
        } else {
            timeLabel.text = BearyVisibilityText.diaryAbsoluteTimeString(publishedAtMs: entry.createdAt, timeZone: entry.diaryTimeZone) ?? BearyDiaryCardCell.feedTimeString(ms: entry.createdAt ?? 0, timeZone: entry.diaryTimeZone)
        }
        refreshMoreAccessibility()

        // F10：天气图标 15px（icon_wx_<weatherKey>，取不到图时隐藏、不留空）。
        // 上锁未揭示天气不赋文本不加载图标（refreshLocationRow 再统一藏底行）。
        if BearyDiaryLock.isLockedUnrevealed(entry: entry) {
            weatherImageView.image = nil
            weatherImageView.isHidden = true
            weatherWrapLabel.isHidden = true
            weatherNameLabel.text = nil
            weatherNameLabel.isHidden = true
            weatherTempLabel.text = nil
            weatherTempLabel.isHidden = true
            recipientRow.isHidden = true
            recipientLabel.text = nil
        } else if let weatherKey = entry.weather, !weatherKey.isEmpty {
            if let weatherImage = BearyWeatherLottie.image(BearyText.weatherArtwork(weatherKey, createdAt: entry.createdAt, timeZone: entry.diaryTimeZone), pointSize: 15) {
                weatherImageView.image = weatherImage
                weatherImageView.isHidden = false
                weatherWrapLabel.isHidden = false
            } else {
                weatherImageView.image = nil
                weatherImageView.isHidden = true
                weatherWrapLabel.isHidden = true
            }
        } else {
            weatherImageView.image = nil
            weatherImageView.isHidden = true
            weatherWrapLabel.isHidden = true
        }
        // 中文天气名（BearyText.weatherNames）：有映射才显，无 key 或查不到
        // 映射时隐藏、不留空位。
        if !BearyDiaryLock.isLockedUnrevealed(entry: entry),
           let weatherKey = entry.weather, !weatherKey.isEmpty, let weatherName = BearyText.weatherNames[BearyText.weatherStaticKey(for: weatherKey)] {
            weatherNameLabel.text = weatherName
            weatherNameLabel.isHidden = false
        } else {
            weatherNameLabel.text = nil
            weatherNameLabel.isHidden = true
        }
        // 天气图标改动态 Lottie（落点行 playWeatherLottie 同款；无天气时其内守卫停播）。
        if !isLockFoamActive { playWeatherLottie() }
        // 气温跟天气图标走同一处：有值显“18°”，无值隐藏、不留空位。
        if !BearyDiaryLock.isLockedUnrevealed(entry: entry),
           let temp = BearyText.validatedTemperatureC(entry.temperatureC) {
            weatherTempLabel.text = String(temp) + "°"
            weatherTempLabel.isHidden = false
        } else {
            weatherTempLabel.text = nil
            weatherTempLabel.isHidden = true
        }
        // 底行显隐跟图标／中文名／气温走：三者全无时整行隐藏、不占位
        // （地址行随后 refreshLocationRow 再结算一次）。
        updateBottomRowVisibility()

        // 置顶标识行（卡片最上方；两模式同款）。
        refreshPinRow(entry: entry)

        // R4 App：日记标题在作者行（titleStack）与正文之间，空标题不占位。
        updateEntryTitle(entry.title)

        // F6：正文折叠。
        updateContentAndFold()

        // F11：引用 lite 卡（见 configureQuoteFeed）。上锁未揭示引用不渲染。
        if BearyDiaryLock.isLockedUnrevealed(entry: entry) {
            quoteView.clear()
            quoteView.isHidden = true
        } else {
            configureQuoteFeed(for: entry)
        }

        // F5：图片条 216 高、按宽高比定宽、圆角 12、间距 8、横向滚动（94 包槽位复用）。
        renderImages(keys: entry.images ?? [], dims: entry.imgDims, liveVideos: entry.liveVideos)
        // 视频日记：第一媒体位（图片条之前），见 renderVideo。
        renderVideo(entry: entry)
        // 录音日记：视频之后、图片条之前（多选态点按只点选不播放）。
        bearyRenderVoice(entry: entry, into: voicePlayerView)
        if !voicePlayerView.isHidden {
            voicePlayerView.shouldPlay = { !BearyBatchSelectController.isAnyActive }
        }
        // 批 E：位置行（图片条之后、回应行之前）。
        refreshLocationRow(entry: entry)
        // 标签完整版（2026-11-18）：标签行（位置行之后、回应行之前）。
        refreshTagsRow(entry: entry)

        refreshMoreRow()
        refreshSeparator()
        // 回应行：行上边距 10（见 updateDiaryStackSpacing）。
        renderEmotes()
        updateDiaryStackSpacing()
        // 日记上锁（2026-12-11）：遮罩＋锁图标＋VoiceOver 同步锁态。
        applyLockAppearance(entry: entry)
    }

    // MARK: - configure（个人主页模式）

    func configure(entry: Entry, isExpanded: Bool, interactionDisabled: Bool) {
        BearyBatchOperations.invalidateRowPresentation(self)
        stopWeatherLottie()
        // 回应提交器：换篇硬复位（旧篇在途回包凭代次丢弃），同篇重配只在空闲时同步确认态。
        let previousEntryId = cellEntryId
        cellEntryId = entry.id
        profileDisabled = interactionDisabled
        self.isExpanded = isExpanded
        if BearyDiaryLock.isLockedUnrevealed(entry: entry) {
            configureSealedCard(entry.cardCallbackBinding, hasMedia: entry.hasSealedMediaSlot)
            return
        }
        currentEntry = entry
        lockBlurView.bind(entry.cardCallbackBinding, host: contentView, fading: [entryTitleLabel, bodyStack])
        contentLabel.isHidden = false
        emoteFlowView.isHidden = false
        lockIconView.isAccessibilityElement = false
        if previousEntryId != entry.id {
            emoteSubmitter.reset(baseline: entry.emotes ?? [])
            emoteStagedRemovals.removeAll()
            emoteDeferredFailure = nil
        } else {
            emoteSubmitter.sync(baseline: entry.emotes ?? [])
        }
        // 作者行删整行（第 12 项）：profile 也不写作者名、不加载头像
        // （build 期已藏头像与名字、头行左缘钉 16）；只留时间行。
        // 我的页时间走绝对口径（2026-11-30 Li 定：一律“/”绝对日期；
        // 有效公开取发布时间，否则取创建时间；见 BearyVisibilityText.diaryAbsoluteTimeString）。
        // 日记时区（2026-11-21 v20 §二）：绝对日期按篇时区显示。
        if entry.isPublic == true, let absolute = BearyVisibilityText.diaryAbsoluteTimeString(publishedAtMs: entry.publishedAt, timeZone: entry.diaryTimeZone) {
            timeLabel.text = absolute
        } else if let absolute = BearyVisibilityText.diaryAbsoluteTimeString(publishedAtMs: entry.createdAt, timeZone: entry.diaryTimeZone) {
            timeLabel.text = absolute
        } else {
            timeLabel.text = nil
        }
        refreshMoreAccessibility()
        // iCity @ 标签：有 mentionedName 即显“@名”，无则隐藏。
        if !isLockFoamActive, let mentioned = entry.mentionedName, !mentioned.isEmpty {
            recipientRow.isHidden = false
            // 32 注销口径：被 @ 者已注销时显“@已注销用户”（后端原名，原样显示）。
            recipientLabel.text = "@" + (bearyDeletedAuthorDisplayName(mentioned) ?? mentioned)
        } else {
            recipientRow.isHidden = true
            recipientLabel.text = nil
        }
        // 天气图标（icon_wx_<key>，取不到图时隐藏、不留空）。
        if !isLockFoamActive, let weatherKey = entry.weather, !weatherKey.isEmpty, let weatherImage = BearyWeatherLottie.image(BearyText.weatherArtwork(weatherKey, createdAt: entry.createdAt, timeZone: entry.diaryTimeZone), pointSize: 15) {
            weatherImageView.image = weatherImage
            weatherImageView.isHidden = false
            weatherWrapLabel.isHidden = false
        } else {
            weatherImageView.image = nil
            weatherImageView.isHidden = true
            weatherWrapLabel.isHidden = true
        }
        // 中文天气名（BearyText.weatherNames）：有映射才显，无 key 或查不到
        // 映射时隐藏、不留空位。
        if !isLockFoamActive, let weatherKey = entry.weather, !weatherKey.isEmpty, let weatherName = BearyText.weatherNames[BearyText.weatherStaticKey(for: weatherKey)] {
            weatherNameLabel.text = weatherName
            weatherNameLabel.isHidden = false
        } else {
            weatherNameLabel.text = nil
            weatherNameLabel.isHidden = true
        }
        // 天气图标改动态 Lottie（落点行 playWeatherLottie 同款；无天气时其内守卫停播）。
        if !isLockFoamActive { playWeatherLottie() }
        // #427 的气温显示保留。
        if !isLockFoamActive, let temp = BearyText.validatedTemperatureC(entry.temperatureC) {
            weatherTempLabel.text = String(temp) + "°"
            weatherTempLabel.isHidden = false
        } else {
            weatherTempLabel.text = nil
            weatherTempLabel.isHidden = true
        }
        // 底行显隐跟图标／中文名／气温走：三者全无时整行隐藏、不占位
        // （地址行随后 refreshLocationRow 再结算一次）。
        updateBottomRowVisibility()
        // 置顶标识行（卡片最上方；两模式同款）。
        refreshPinRow(entry: entry)
        // R4 App：日记标题在作者行（titleStack）与正文之间，空标题不占位。
        updateEntryTitle(entry.title)
        // 正文折叠只按行数判定（展示审计 G4-07：300 字前置门槛已去掉，
        // 与首页同口径——超 6 行才折叠＋展开全文；宽度未落位时用列宽估算，
        // 与 updateContentAndFold 同款回落）。
        let bodyText = entry.content ?? ""
        contentLabel.attributedText = attributedBody(bodyText, fontSize: currentBodyFontSize)
        let foldWidth = contentLabel.bounds.width > 0 ? contentLabel.bounds.width : bodyColumnWidthEstimate()
        foldApplies = measuredFoldOverflow(contentWidth: foldWidth)
        foldButton.isHidden = !foldApplies
        if foldApplies {
            setFoldDisplay(expanded: isExpanded, animated: false)
        } else {
            contentLabel.numberOfLines = 0
        }
        configureQuoteProfile(entry: entry)
        // 图片条 216 高、按宽高比定宽（原 stripW 口径；94 包槽位复用 + 合并后补重试）。
        renderImages(keys: entry.images ?? [], dims: entry.imgDims, liveVideos: entry.liveVideos)
        // 视频／录音日记：个人页此前两区都没接（与 feed 同序补齐）。
        renderVideo(entry: entry)
        bearyRenderVoice(entry: entry, into: voicePlayerView)
        if !voicePlayerView.isHidden {
            voicePlayerView.shouldPlay = { !BearyBatchSelectController.isAnyActive }
        }
        // 批 E：位置行（个人页模式同款，图片条之后、回应行之前）。
        refreshLocationRow(entry: entry)
        // 标签完整版（2026-11-18）：标签行（位置行之后、回应行之前）。
        refreshTagsRow(entry: entry)
        // 2026-10-29 100 包反馈第 4 项根因 A：个人页 configure 此前从未调
        // refreshMoreRow，而 prepareForReuse 把 moreButton 藏起，导致本人
        // 卡在个人页上根本没有地球切换钮。此处补上，与 feed configure 同款。
        refreshMoreRow()
        renderEmotes()
        // 展示审计 G1-07：游客提示整行已删，游客展开态也不再藏回应行——
        // 各操作点按本身走 onRequireLogin 弹登录门，行保持可见；非展开、登录态行为不动。
        // Feed 的 configure(with:) 不走本分支，行为不动。
        refreshSeparator()
        updateDiaryStackSpacing()
        // 日记上锁（2026-12-11）：遮罩＋锁图标＋VoiceOver 同步锁态。
        applyLockAppearance(entry: entry)
    }

    /// 日记上锁（2026-12-11）：遮罩＋锁图标＋VoiceOver 同步锁态。遮罩盖住标题／
    /// 正文区（自标题顶至正文栈底）；作者行（名字／时间／小锁）与 ••• 露在外面。
    /// 模糊只是视觉：锁住的标题／正文同时对 VoiceOver 隐藏。
    /// 泡沫是否正盖着：已上锁且未揭示。揭示期内卡片原地露出，
    /// 进详情／灯箱免验（退后台清揭示态后重新糊上）。
    @objc func lockRevealCleared() {
        guard let entry = currentEntry, entry.isFaceLocked, !lockBlurView.isSealed(entry) else { return }
        // 已揭示的卡可能持有原图和正文。重新走锁态分支，不能只盖回半透层。
        if cardMode == .feed {
            configure(with: entry)
        } else {
            configure(entry: entry, isExpanded: isExpanded, interactionDisabled: profileDisabled)
        }
        BearyLockRowUpdate.scheduleRelockLayout(for: self)
        refreshGIFOverlays()
    }

    var isLockFoamActive: Bool {
        guard let entry = currentEntry else { return false }
        return entry.isFaceLocked && !BearyDiaryLock.isRevealed(entry: entry)
    }

    /// ••• 同名多钮：标签拼日期上下文，语音控制留短名。
    func refreshMoreAccessibility() {
        let moreName = NSLocalizedString("detail.more_actions", comment: "")
        moreButton.accessibilityLabel = (timeLabel.text?.isEmpty == false)
            ? moreName + ", " + (timeLabel.text ?? "") : moreName
        moreButton.accessibilityUserInputLabels = [moreName]
    }

    func applyLockAppearance(entry: Entry) {
        let locked = entry.isFaceLocked && !BearyDiaryLock.isRevealed(entry: entry)
        lockIconView.isHidden = !entry.isFaceLocked
        let visible = window != nil && !locked
        bodyGIFOverlay.setVisible(visible)
        titleGIFOverlay.setVisible(visible)
        bodyMoodOverlay.setVisible(visible)
        titleMoodOverlay.setVisible(visible)
        if locked {
            contentView.bringSubviewToFront(moreButton)
            setNeedsLayout()
        }
        // 泡沫盖着时图片条不横滑、视频不点播、展开钮不展开
        // （内容在泡沫下动／展开漏轮廓），揭示后恢复。
        if locked { stripPinch.cancelForBlockedPresentation(slots: imageSlots, stack: imagesStack, normalizeRow: !imageCarousel.isActive) }
        imageCarousel.setInteractionBlocked(locked)
        if !imageCarousel.isActive { imagesScrollView.isScrollEnabled = !locked && !stripPinch.isTracking }
        videoPlayerView.isUserInteractionEnabled = !locked
        voicePlayerView.isUserInteractionEnabled = !locked
        foldButton.isUserInteractionEnabled = !locked
        entryTitleLabel.accessibilityElementsHidden = locked
        bodyStack.accessibilityElementsHidden = locked
        // VoiceOver 合并（与时间线卡同口径）：时间＋天气＋标题＋正文合成
        // 一个停靠，不再一段一停；名字、⋯、图片、标签、位置、回应仍是
        // 各自的停靠。上锁时清掉合并文案（标题／正文已随上面隐藏，
        // 不漏读），时间／天气恢复各自停靠（露在泡沫外，与视觉一致）。
        if locked {
            timeLabel.isAccessibilityElement = true
            timeLabel.accessibilityElementsHidden = false
            timeLabel.accessibilityTraits = .button
            timeLabel.accessibilityLabel = [timeLabel.text, NSLocalizedString("diary.locked.accessibility_label", comment: "")].compactMap { $0 }.joined(separator: "，")
            timeLabel.onActivate = { [weak self] in self?.timeLabel.bearyActivateEnclosingRow() ?? false }
        } else {
            let titleText = (entry.title ?? "").trimmed
            let bodyText = (entry.content ?? "").trimmed
            var parts: [String] = []
            if let timeText = timeLabel.text, !timeText.isEmpty { parts.append(timeText) }
            if !weatherNameLabel.isHidden, let weatherText = weatherNameLabel.text, !weatherText.isEmpty {
                parts.append(weatherText)
            }
            if !weatherTempLabel.isHidden, let tempText = weatherTempLabel.text, !tempText.isEmpty {
                parts.append(tempText)
            }
            // 合并朗读不读 [mood:]/[gif:] 记号原文：心情换名、动图去掉。
            let spokenTitle = BearyText.accessibilityPlainText(titleText)
            let spokenBody = BearyText.accessibilityPlainText(bodyText)
            if !spokenTitle.isEmpty { parts.append(spokenTitle) }
            if !spokenBody.isEmpty { parts.append(spokenBody) }
            let combined = parts.joined(separator: "，")
            // 宿主选可见的正文／标题；纯图篇两者皆空时落时间（恒可见），
            // 不把合并文案挂到隐藏 label 上（隐藏视图 VoiceOver 不停靠）。
            let host: BearyActivateLabel = !bodyText.isEmpty ? contentLabel : (!titleText.isEmpty ? entryTitleLabel : timeLabel)
            for label in [contentLabel, entryTitleLabel, timeLabel] {
                label.isAccessibilityElement = true
                label.accessibilityLabel = label === host && !combined.isEmpty ? combined : nil
                label.accessibilityElementsHidden = label !== host
                label.accessibilityTraits = label === host ? .button : []
                label.accessibilityHint = label === host
                    ? NSLocalizedString("year_review.fancy.open_entry", comment: "") : nil
                label.onActivate = label === host
                    ? { [weak label] in label?.bearyActivateEnclosingRow() ?? false } : nil
            }
            weatherNameLabel.accessibilityElementsHidden = true
            weatherTempLabel.accessibilityElementsHidden = true
        }
    }

    private func configureSealedCard(_ entry: Entry, hasMedia: Bool) {
        currentEntry = entry
        // UITableView.reconfigureRows does not call prepareForReuse.
        pinRow.isHidden = true
        recipientLabel.text = nil
        recipientRow.isHidden = true
        nameLabel.text = nil
        locationWeatherSpacer.isHidden = true
        timeLabel.text = BearyVisibilityText.diaryAbsoluteTimeString(publishedAtMs: entry.createdAt, timeZone: entry.diaryTimeZone)
        refreshMoreAccessibility()
        refreshMoreRow()
        refreshSeparator()
        for label in [entryTitleLabel, contentLabel] {
            label.attributedText = nil
            label.text = nil
            label.isHidden = true
            label.accessibilityLabel = nil
            label.accessibilityHint = nil
            label.onActivate = nil
        }
        foldButton.isHidden = true
        foldApplies = false
        foldOverflow = nil
        refreshGIFOverlays()
        quoteAwaitingId = nil
        quoteTapId = nil
        quoteView.clear()
        quoteView.isHidden = true
        refreshLocationRow(entry: entry)
        refreshTagsRow(entry: entry)
        videoPlayerView.clear()
        voicePlayerView.clear()
        voicePlayerView.accessibilityLabel = nil
        voicePlayerView.accessibilityValue = nil
        voicePlayerView.shouldPlay = nil
        resetImageStripPinch()
        imageCarousel.deactivate(scrollView: imagesScrollView)
        currentImageKeys = []
        for (index, slot) in imageSlots.enumerated() {
            slot.bearySetImage(url: nil)
            imageSlotWidthConstraints[index].constant = 280
            imageSlotHeightConstraints[index].constant = BearyImageStrip.height
            slot.accessibilityLabel = nil
            slot.isHidden = true
            imageSlotRetryButtons[index].retryURL = nil
            imageSlotRetryButtons[index].retryOnSuccess = nil
            imageSlotRetryButtons[index].targetImageView = nil
            imageSlotRetryButtons[index].retryBlurUp = false
            imageSlotRetryButtons[index].isHidden = true
            imageSlotLiveViews[index].clear()
        }
        imagesScrollView.isHidden = true
        imageHeightConstraint?.constant = 0
        inlineGridView.configure(imageKeys: [])
        inlineGridView.isHidden = true
        carouselDotsView.configure(count: 0, current: 0)
        carouselDotsView.isHidden = true
        currentEmoteList = []
        cellEmoteSignatureValid = false
        cellEmoteSignature = ""
        emoteSubmitter.reset(baseline: [])
        emoteStagedRemovals.removeAll()
        emoteDeferredFailure = nil
        chipKeys = []
        for chip in emoteChipPoolByKey.values { chip.stopPlayer() }
        emoteChipPoolByKey.removeAll()
        for view in emoteFlowView.subviews { view.removeFromSuperview() }
        emoteFlowView.isHidden = true
        emotePickLocked = false
        emotePickLockedKey = nil
        emoteRowHeightConstraint?.constant = 0
        updateDiaryStackSpacing()
        lockIconView.isAccessibilityElement = false
        lockBlurView.bind(entry, sealedMedia: hasMedia)
        applyLockAppearance(entry: entry)
        timeLabel.accessibilityHint = nil
        lockBlurView.onMedia = { [weak self] in
            self?.guardLockAccessThen { [weak self] in
                guard let self, let current = self.currentEntry else { return }
                let keys = current.sealedViewerKeys
                guard !keys.isEmpty else { _ = self.timeLabel.bearyActivateEnclosingRow(); return }
                let origin = self.imageSlotOrigin(at: 0)
                let frame = origin?.frame
                let image = (origin?.element as? UIImageView)?.image
                if self.cardMode == .feed {
                    self.onImageTapped?(0, frame, image)
                } else {
                    self.onTapImages?(keys, 0, frame, image)
                }
            }
        }
    }


    /// 上锁入口统一门：已上锁未揭示先验 Face ID，通过后泡沫逐行消散、
    /// 卡片同步揭示终值，再执行动作（开灯箱／实况播放）；验失败不动。
    /// 未上锁或已揭示直接执行。复用换篇后旧回调作废，防串篇。
    func guardLockAccessThen(_ action: @escaping () -> Void) {
        guard let entry = currentEntry else { return }
        let binding = lockBlurView.bindingGeneration
        BearyDiaryLock.openAfterVerification(entry: entry, sourceView: lockBlurView) { [weak self] in
            guard let self, self.currentEntry?.id == entry.id,
                  self.currentEntry?.faceLockedAt == entry.faceLockedAt,
                  self.lockBlurView.bindingGeneration == binding else { return }
            action()
        }
    }
}
