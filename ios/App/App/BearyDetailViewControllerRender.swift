import UIKit

// O-2 拆分：renderAll＋各渲染＋阅读锚点（自 BearyDetailViewController.swift 纯搬移，零行为变化）

extension BearyDetailViewController {

    func renderAll() {
        setContentVisible(true)
        renderHeaderMeta()
        refreshVisibilityViews()
        refreshAuthorActions()

        // 审计 P2-12：标题行（空标题不占位；详情全文页放开换行，
        // 首页单行截断是唯一偏离，见文件头）。
        let trimmedTitle = (entry.title ?? "").trimmed
        // 阅读标题行高为字号的 1.45 倍；段落须自带换行模式，否则默认换行会盖掉 label 的按字换行。
        let titleParagraph = NSMutableParagraphStyle()
        let readingTitle = BearyDynamicType.detailReadingTitleFont()
        titleParagraph.lineSpacing = max(0, readingTitle.pointSize * 1.45 - readingTitle.lineHeight)
        titleParagraph.lineBreakMode = .byWordWrapping // polish-p2-1
        titleLabel.attributedText = trimmedTitle.isEmpty ? nil : BearyText.inlineAttributedText(from: trimmedTitle, font: readingTitle, color: BearyColors.ink, paragraphStyle: titleParagraph, dark: traitCollection.userInterfaceStyle == .dark, gifImageKeys: entry.images)
        titleLabel.isHidden = trimmedTitle.isEmpty

        // 阅读正文 18pt，行高为字号的 1.72 倍。
        // 正文仅表情放大（2026-11-18 Li 定）：1–3 个纯表情时字号 ×2（见 detailBodyAttributedText）。
        // 旧心情改位：心情缀正文末尾（见 detailBodyAttributedText）。
        refreshBodyAnnotations()
        renderSmartCalc()

        renderImages()
        renderAttachments()
        // 视频日记：第一媒体位（图片条之前），见 renderVideo。
        renderVideo()
        // 语音日记：视频区之后，见 renderVoice。
        renderVoice()
        renderLocation()
        renderTags()
        renderQuote()
        renderEmotes()
        updateCommentsSection()
        updateDiaryStackSpacing()
        refreshBookPaperStyle()
    }

    /// 字号档/粗体字运行中切换：重建标题/正文富文本（新字号/字重在
    /// 建字时定档），滚动位按重建前 contentOffset 占内容高比例恢复，
    /// 钳进新可滚范围；顶部（比例 0）恒停顶部。
    func rebuildRichTextPreservingScroll() {
        let oldHeight = scrollView.contentSize.height
        let ratio = oldHeight > 0 ? scrollView.contentOffset.y / oldHeight : 0
        let trimmedTitle = (entry.title ?? "").trimmed
        let titleParagraph = NSMutableParagraphStyle()
        let readingTitle = BearyDynamicType.detailReadingTitleFont()
        titleParagraph.lineSpacing = max(0, readingTitle.pointSize * 1.45 - readingTitle.lineHeight)
        titleParagraph.lineBreakMode = .byWordWrapping
        titleLabel.font = readingTitle
        titleLabel.attributedText = trimmedTitle.isEmpty ? nil : BearyText.inlineAttributedText(from: trimmedTitle, font: readingTitle, color: BearyColors.ink, paragraphStyle: titleParagraph, dark: traitCollection.userInterfaceStyle == .dark, gifImageKeys: entry.images)
        titleLabel.isHidden = trimmedTitle.isEmpty
        refreshBodyAnnotations()
        refreshGIFOverlays()
        view.layoutIfNeeded()
        let newHeight = scrollView.contentSize.height
        guard newHeight > 0, ratio > 0 else { return }
        let minY = -scrollView.adjustedContentInset.top
        let maxY = max(minY, newHeight - scrollView.bounds.height
            + scrollView.adjustedContentInset.bottom)
        scrollView.contentOffset.y = min(max(ratio * newHeight, minY), maxY)
    }

    /// 正文 attributed 串：内联 [mood:]/[gif:] 记号转图。
    /// 旧日记心情改位：心情不再单独贴在作者行，改跟在正文最后一个字
    /// 后面——用静态熊图附件直接缀在正文 attributed 串末尾（紧贴末字、
    /// 无空格）；无心情时原样返回；正文为空且有心情时只显附件。
    /// 深浅变体按当前 trait 取，主题切换时由 trait handler 重建正文。
    func detailBodyAttributedText(_ content: String, fontSize: CGFloat = 18) -> NSAttributedString {
        // 正文仅表情放大：1–3 个表情（含 [mood:]/[gif:] 记号）时字号 ×2（与写日记页 #1964、卡片同口径）；
        // 行间距按统一口径跟字号走（行 pitch = 字号×1.72，首行顶不垫空白）。
        let font = BearyText.effectiveBodyFont(BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: fontSize)), for: content)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = max(0, font.pointSize * 1.72 - font.lineHeight)
        paragraph.lineBreakMode = .byWordWrapping // polish-p2-1
        // 内联心情：正文里的记号先转回熊脸附件（与编辑器同一中间层）。
        // 内联 GIF 同款：记号按 entry.images 解析，动画走覆盖层播（见 refreshGIFOverlays）。
        let styled = NSMutableAttributedString(attributedString: BearyText.inlineAttributedText(from: content, font: font, color: BearyColors.ink, paragraphStyle: paragraph, dark: traitCollection.userInterfaceStyle == .dark, gifImageKeys: entry.images))
        BearyEditorPrefs.applyFirstLineIndent(styled, font: font)
        return styled
    }

    /// 内联 GIF 覆盖层刷新：正文/标题各配一个，label 宽变或文本重建后
    /// 跟帧刷新；长按回 fullKey（按 rand 在 entry.images 里找回）。
    func refreshGIFOverlays() {
        let keys = entry.images ?? []
        bodyGIFOverlay.attach(
            to: bodyLabel,
            gifKeys: keys
        )
        titleGIFOverlay.attach(
            to: titleLabel,
            gifKeys: keys
        )
        let dark = traitCollection.userInterfaceStyle == .dark
        bodyMoodOverlay.attach(to: bodyLabel, dark: dark)
        titleMoodOverlay.attach(to: titleLabel, dark: dark)
    }

    func renderSmartCalc() {
        guard BearyEditorPrefs.smartCalc else {
            smartCalcLabel.isHidden = true
            return
        }
        let items = BearySmartCalc.summarize(entry.content ?? "")
        guard !items.isEmpty else {
            smartCalcLabel.isHidden = true
            return
        }
        smartCalcLabel.text = items.map { $0.summary }.joined(separator: " · ")
        smartCalcLabel.isHidden = false
    }

    func renderReadingMood() {
        readingMood.attributedText = nil
        if let key = BearyText.firstMoodKey(in: entry.content ?? ""),
           let token = BearyText.inlineMoodToken(for: key) {
            readingMood.attributedText = BearyText.inlineAttributedText(
                from: token, font: BearyDynamicType.secondaryFont(), color: BearyColors.gray,
                paragraphStyle: nil, dark: traitCollection.userInterfaceStyle == .dark)
        }
        // VoiceOver reads the localized attachment name in the selectable body.
        readingMood.isAccessibilityElement = false
        readingMood.isHidden = readingMood.attributedText == nil
        updateReadingMetaVisibility()
    }

    func renderHeaderMeta() {
        // 页标题位常驻日期含星期（2026-12-17 Li 定）：日期走
        // 统一 formatter（中文 12月15日 星期二，跨年带年）；无日期不显。
        // 正文顶部不再重复日期行。公开篇编辑于只进无障碍文案。
        readingTime.text = nil
        if let createdAt = entry.createdAt {
            let createdDate = Date(millisecondsSince1970: createdAt)
            let dateText = BearyLocalizedDate.slashDateWeekdayString(from: createdDate, timeZone: entry.diaryTimeZone)
            readingTime.text = BearyLocalizedDate.timeStringPadded(from: createdDate, timeZone: entry.diaryTimeZone)
            topCenterLabel.text = dateText
            topCenterLabel.isHidden = false
            topCenterLabel.isAccessibilityElement = true
            if entry.isPublic == true,
               let updatedAt = entry.updatedAt, updatedAt > createdAt {
                let editedText = BearyLocalizedDate.slashDateTimeString(from: Date(millisecondsSince1970: updatedAt), timeZone: entry.diaryTimeZone)
                topCenterLabel.accessibilityLabel = String(format: NSLocalizedString("detail.edited_at", comment: ""), dateText, editedText)
            } else {
                topCenterLabel.accessibilityLabel = dateText
            }
        } else {
            topCenterLabel.text = nil
            topCenterLabel.isHidden = true
            topCenterLabel.isAccessibilityElement = false
            topCenterLabel.accessibilityLabel = nil
        }
        renderReadingMood()
        if let mentioned = entry.mentionedName, !mentioned.isEmpty {
            BearyMotion.setHidden(false, on: recipientRow)
            // 32 注销口径：被 @ 者已注销时显“@已注销用户”。
            recipientLabel.text = "@" + (bearyDeletedAuthorDisplayName(mentioned) ?? mentioned)
        } else {
            BearyMotion.setHidden(true, on: recipientRow)
            recipientLabel.text = nil
        }
        renderWeatherTemp()
    }

    /// 天气动态图标：底层静态图作 fallback（卡片落点行 playWeatherLottie 同款）。
    func playWeatherLottie() {
        BearyWeatherLottie.play(weatherKey: entry.weather.map { BearyText.weatherArtwork($0, createdAt: entry.createdAt, timeZone: entry.diaryTimeZone) }, iconView: weatherImageView, overlay: &weatherEmoteView)
    }

    func stopWeatherLottie() {
        BearyWeatherLottie.stop(overlay: &weatherEmoteView)
    }

    /// 天气图标 + 气温标签（renderHeaderMeta 的一部分，审计 4/11 抽出）：
    /// 只变天气/气温时，后台补齐路径只调这里，不重走整段头部。
    func renderWeatherTemp() {
        // 复用／重刷先停旧播放器（卡片 configure 同款），再按新天气重建。
        stopWeatherLottie()
        if let weatherKey = entry.weather, !weatherKey.isEmpty,
           let weatherImage = BearyWeatherLottie.image(BearyText.weatherArtwork(weatherKey, createdAt: entry.createdAt, timeZone: entry.diaryTimeZone), pointSize: 15) {
            weatherImageView.image = weatherImage
            BearyMotion.setHidden(false, on: weatherImageView)
            BearyMotion.setHidden(false, on: weatherWrapLabel)
            // 天气图标改动态 Lottie（卡片落点行同款）。
            playWeatherLottie()
        } else {
            weatherImageView.image = nil
            BearyMotion.setHidden(true, on: weatherImageView)
            BearyMotion.setHidden(true, on: weatherWrapLabel)
        }
        // 中文天气名（BearyText.weatherNames）：有映射才显，无 key 或查不到
        // 映射时隐藏、不留空位。
        if let weatherKey = entry.weather, !weatherKey.isEmpty, let weatherName = BearyText.weatherNames[BearyText.weatherStaticKey(for: weatherKey)] {
            weatherNameLabel.text = weatherName
            BearyMotion.setHidden(false, on: weatherNameLabel)
        } else {
            weatherNameLabel.text = nil
            BearyMotion.setHidden(true, on: weatherNameLabel)
        }
        // 气温跟天气图标走同一处（卡片同款门：有气温且有天气类型才显）。
        // #427 的气温显示保留。
        if let temp = BearyText.validatedTemperatureC(entry.temperatureC) {
            weatherTempLabel.text = String(temp) + "°"
            BearyMotion.setHidden(false, on: weatherTempLabel)
        } else {
            weatherTempLabel.text = nil
            BearyMotion.setHidden(true, on: weatherTempLabel)
        }
        // 底行显隐跟图标／中文名／气温走：三者全无时整行隐藏、不占位
        // （地址行随后 renderLocation 再结算一次）。
        updateDetailBottomRowVisibility()
    }


    /// 2026-10-29 第 17 项：后台补齐入口——卡片点按即时呈现后，后台 fetch 回包调它。
    /// 只更新变化处（字段级比对，变了才刷对应区），不重建栈、不重播已有元素的
    /// 动效、不闪 skeleton；弱网/失败时不调本函数，改走 showFetchFailed（保留旧内容＋轻提示）。
    /// 审计三轮第二批 10：按字段合并，不再整体覆盖——在途乐观互动的字段
    /// （回应 emotes、可见性 isPublic/publishedAt）保留本地值，模型不再被回包
    /// 冲掉；第二条刷新路径（互动成功回包、onInteractionChanged 同步等）读到的
    /// 仍是先行态，而非已被覆盖的服务端旧值。字段级比对以合并后模型为准，
    /// 在途字段天然与旧值相等、不会误刷对应区；私密占位切换（内容→占位）
    /// 不受在途保护限制，隐私优先。id 不符的回包直接忽略（防御）。
    /// 116 数据填入动效：后台补齐导致文案变化时只淡入该元素本身
    /// （alpha 0→1、0.18s，不动 transform／布局、不重建节点、不缩放
    /// 弹一下）；减动效或未进窗口时直设终值。本函数只在 update(with:)
    /// 的变化分支里调用——初始 renderAll（首帧）不走这里，避免首帧延迟。
    func fadeLabel(_ label: UILabel?) {
        guard let label = label else { return }
        guard !UIAccessibility.isReduceMotionEnabled, label.window != nil else {
            label.alpha = 1
            return
        }
        label.alpha = 0
        UIView.animate(withDuration: BearyMotion.micro, delay: 0, options: [.curveEaseOut, .beginFromCurrentState], animations: {
            label.alpha = 1
        })
    }

    func fadeView(_ view: UIView) {
        guard !UIAccessibility.isReduceMotionEnabled, view.window != nil else {
            view.alpha = 1
            return
        }
        view.alpha = 0
        UIView.animate(withDuration: BearyMotion.micro, delay: 0, options: [.curveEaseOut, .beginFromCurrentState], animations: {
            view.alpha = 1
        })
    }

    /// 发补拉前调用，记下各互动字段当前值（见 SupplementBaseline）。
    func captureSupplementBaseline() -> SupplementBaseline {
        SupplementBaseline(
            emotesSignature: BearyEmoteOrder.signature(entry.emotes),
            isPublic: entry.isPublic,
            visibility: entry.visibility,
            publishedAt: entry.publishedAt
        )
    }

    /// 阅读顺序的锚点候选：标题、正文、首张可见图、引用卡。
    func readingAnchorCandidates() -> [(view: UIView, key: String?)] {
        var candidates: [(view: UIView, key: String?)] = []
        if !titleLabel.isHidden { candidates.append((titleLabel, nil)) }
        if !bodyLabel.isHidden { candidates.append((bodyLabel, nil)) }
        if let imageSlot = firstVisibleImageSlot() { candidates.append(imageSlot) }
        if !quoteView.isHidden { candidates.append((quoteView, nil)) }
        return candidates
    }

    /// 首张可见图片槽位及其 key（横向条内可见的第一格；无图时为 nil）。
    func firstVisibleImageSlot() -> (view: UIView, key: String?)? {
        guard !imagesScrollView.isHidden else { return nil }
        for (index, slot) in imageSlots.enumerated() {
            guard !slot.isHidden else { continue }
            let frameInStrip = slot.convert(slot.bounds, to: imagesScrollView)
            guard frameInStrip.maxX > 0, frameInStrip.minX < imagesScrollView.bounds.width else { continue }
            let key = index < imageKeys.count ? imageKeys[index] : nil
            return (slot, key)
        }
        return nil
    }

    /// 更新前记住屏上最靠上的可见块及其相对视口顶的偏移；未进窗口、
    /// 正在拖动／减速中、或无可见块时不锚（手势拥有 offset）。
    func captureReadingAnchor() -> ReadingAnchor? {
        guard isViewLoaded, view.window != nil,
              !scrollView.isDragging, !scrollView.isDecelerating else { return nil }
        view.layoutIfNeeded()
        let visibleTop = scrollView.contentOffset.y
        let visibleBottom = visibleTop + scrollView.bounds.height
        for candidate in readingAnchorCandidates() {
            let frame = candidate.view.convert(candidate.view.bounds, to: contentColumnView)
            guard frame.maxY > visibleTop, frame.minY < visibleBottom else { continue }
            return ReadingAnchor(view: candidate.view, key: candidate.key, offsetFromVisibleTop: frame.minY - visibleTop)
        }
        return nil
    }

    /// 布局落定后把锚点放回同一屏上位置（只改 offset）；图片锚点按 key
    /// 找现槽位，图被撤时退回整条图片区、再无则不动。
    func restoreReadingAnchor(_ anchor: ReadingAnchor?) {
        guard let anchor = anchor else { return }
        guard isViewLoaded, view.window != nil,
              !scrollView.isDragging, !scrollView.isDecelerating else { return }
        view.layoutIfNeeded()
        let target: UIView?
        if let key = anchor.key {
            if let slotIndex = imageKeys.firstIndex(of: key), slotIndex < imageSlots.count {
                target = imageSlots[slotIndex]
            } else {
                target = imagesScrollView.isHidden ? nil : imagesScrollView
            }
        } else {
            target = anchor.view
        }
        guard let targetView = target, !targetView.isHidden else { return }
        let frame = targetView.convert(targetView.bounds, to: contentColumnView)
        let maxOffset = max(0, scrollView.contentSize.height - scrollView.bounds.height)
        scrollView.contentOffset.y = min(max(0, frame.minY - anchor.offsetFromVisibleTop), maxOffset)
    }
}
