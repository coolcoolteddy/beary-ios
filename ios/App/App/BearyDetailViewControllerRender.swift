import UIKit

// O-2 拆分：renderAll＋各渲染＋阅读锚点（自 BearyDetailViewController.swift 纯搬移，零行为变化）

extension BearyDetailViewController {

    func renderAll() {
        setContentVisible(true)
        renderHeaderMeta()
        refreshVisibilityViews()
        separatorView.isHidden = false
        refreshAuthorActions()

        // 审计 P2-12：标题行（卡片同款，空标题不占位；详情全文页放开换行，
        // 首页单行截断是唯一偏离，见文件头）。
        let trimmedTitle = (entry.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        // 标题行距 pitch = 行高 ×1.36（正文同款口径，2026-12-10 Li 定）；段落须自带换行模式，否则默认换行会盖掉 label 的按字换行。
        let titleParagraph = NSMutableParagraphStyle()
        titleParagraph.lineSpacing = BearyDynamicType.cardTitleFont().lineHeight * 0.36
        titleParagraph.lineBreakMode = .byCharWrapping
        titleLabel.attributedText = trimmedTitle.isEmpty ? nil : BearyText.inlineAttributedText(from: trimmedTitle, font: BearyDynamicType.cardTitleFont(), color: BearyColors.ink, paragraphStyle: titleParagraph, dark: traitCollection.userInterfaceStyle == .dark, gifImageKeys: entry.images)
        titleLabel.isHidden = trimmedTitle.isEmpty

        // 正文 17pt（diaryBodyFont 即 scaled 17），行距 lineHeight×0.36（时间线同款，2026-12-10 Li 定；行 pitch 约 26pt）。
        // 正文仅表情放大（2026-11-18 Li 定）：1–3 个纯表情时字号 ×2（见 detailBodyAttributedText）。
        // 旧心情改位：心情缀正文末尾（见 detailBodyAttributedText）。
        bodyLabel.attributedText = detailBodyAttributedText(entry.content ?? "", fontSize: 17)
        bodyLabel.isHidden = (entry.content ?? "").isEmpty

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
    }

    /// 正文 attributed 串：内联 [mood:]/[gif:] 记号转图。
    /// 旧日记心情改位：心情不再单独贴在作者行，改跟在正文最后一个字
    /// 后面——用静态熊图附件直接缀在正文 attributed 串末尾（紧贴末字、
    /// 无空格）；无心情时原样返回；正文为空且有心情时只显附件。
    /// 深浅变体按当前 trait 取，主题切换时由 trait handler 重建正文。
    func detailBodyAttributedText(_ content: String, fontSize: CGFloat = 17) -> NSAttributedString {
        // 正文仅表情放大：1–3 个表情（含 [mood:]/[gif:] 记号）时字号 ×2（与写日记页 #1964、卡片同口径）；
        // 行间距 font.lineHeight × 0.36 跟字号走（行 pitch 与 1.36 倍同值，首行顶不垫空白）。
        let font = BearyText.effectiveBodyFont(BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: fontSize)), for: content)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = font.lineHeight * 0.36
        paragraph.lineBreakMode = .byCharWrapping
        // 内联心情：正文里的记号先转回熊脸附件（与编辑器同一中间层）。
        // 内联 GIF 同款：记号按 entry.images 解析，动画走覆盖层播（见 refreshGIFOverlays）。
        return BearyText.inlineAttributedText(from: content, font: font, color: BearyColors.ink, paragraphStyle: paragraph, dark: traitCollection.userInterfaceStyle == .dark, gifImageKeys: entry.images)
    }

    /// 内联 GIF 覆盖层刷新：正文/标题各配一个，label 宽变或文本重建后
    /// 跟帧刷新；长按回 fullKey（按 rand 在 entry.images 里找回）。
    func refreshGIFOverlays() {
        let keys = entry.images ?? []
        bodyGIFOverlay.attach(
            to: bodyLabel,
            gifKeys: keys,
            onLongPressGIF: { [weak self] rand in
                guard let self = self,
                      let fullKey = BearyGIF.fullKey(for: rand, in: self.entry.images ?? []) else { return }
                BearyGIFAddPresenter.presentAddGIF(from: self.view, fullKey: fullKey)
            }
        )
        titleGIFOverlay.attach(
            to: titleLabel,
            gifKeys: keys,
            onLongPressGIF: { [weak self] rand in
                guard let self = self,
                      let fullKey = BearyGIF.fullKey(for: rand, in: self.entry.images ?? []) else { return }
                BearyGIFAddPresenter.presentAddGIF(from: self.view, fullKey: fullKey)
            }
        )
    }

    /// @ 行无障碍口径（审计 ①-P2）：与跳转守卫同口径——仅有效 ID 时为
    /// button 元素（VoiceOver 双击走 accessibilityActivate，与点按同调
    /// openMentionedUser）；无有效 ID 时仅作静态文本呈现，不宣称可点，
    /// 手势亦关闭（有名无 ID 时行可见但点按静默 no-op 的缺口一并收敛）。
    /// 已注销者仍显“@已注销用户”，ID 在时仍可点（不在审计范围内，不动）。
    func setRecipientRowAccessibility(tappable: Bool) {
        recipientRow.isAccessibilityElement = tappable
        recipientRow.accessibilityTraits = tappable ? .button : []
        recipientRow.accessibilityLabel = tappable ? recipientLabel.text : nil
        recipientRow.isUserInteractionEnabled = tappable
    }

    func renderHeaderMeta() {
        if let createdAt = entry.createdAt {
            // 冲突清单第 4 条：公开内容显示「编辑于 X」（编辑过才显；私密不显）。
            // 详情页时间（2026-11-25 Li 定）：日期＋时刻（11/25 14:20；英文跟系统
            // 12/24 小时制），见 BearyLocalizedDate.slashDateTimeString；时分只在详情页显示。
            // 日记时区（2026-11-21 v20 §二）：创建时间与编辑时间均按本篇时区显示。
            let createdText = BearyLocalizedDate.slashDateTimeString(from: Date(timeIntervalSince1970: TimeInterval(createdAt) / 1000.0), timeZone: entry.diaryTimeZone)
            if entry.isPublic == true,
               let updatedAt = entry.updatedAt, updatedAt > createdAt {
                let editedText = BearyLocalizedDate.slashDateTimeString(from: Date(timeIntervalSince1970: TimeInterval(updatedAt) / 1000.0), timeZone: entry.diaryTimeZone)
                timeLabel.text = "\(createdText) · 编辑于 \(editedText)"
            } else {
                timeLabel.text = createdText
            }
        } else {
            timeLabel.text = nil
        }
        if let mentioned = entry.mentionedName, !mentioned.isEmpty {
            recipientRow.isHidden = false
            // 32 注销口径：被 @ 者已注销时显“@已注销用户”。
            recipientLabel.text = "@" + (bearyDeletedAuthorDisplayName(mentioned) ?? mentioned)
            setRecipientRowAccessibility(tappable: hasValidMentionedUserId)
        } else {
            recipientRow.isHidden = true
            recipientLabel.text = nil
            setRecipientRowAccessibility(tappable: false)
        }
        renderWeatherTemp()
    }

    /// 天气动态图标：底层静态图作 fallback（卡片落点行 playWeatherLottie 同款）。
    func playWeatherLottie() {
        BearyWeatherLottie.play(weatherKey: entry.weather, iconView: weatherImageView, overlay: &weatherEmoteView)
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
           let weatherImage = BearyFeedIconCache.image(named: "icon_wx_" + BearyText.weatherStaticKey(for: weatherKey), pointSize: 15) {
            weatherImageView.image = weatherImage
            weatherImageView.isHidden = false
            weatherWrapLabel.isHidden = false
            // 天气图标改动态 Lottie（卡片落点行同款）。
            playWeatherLottie()
        } else {
            weatherImageView.image = nil
            weatherImageView.isHidden = true
            weatherWrapLabel.isHidden = true
        }
        // 中文天气名（BearyText.weatherNames）：有映射才显，无 key 或查不到
        // 映射时隐藏、不留空位。
        if let weatherKey = entry.weather, !weatherKey.isEmpty, let weatherName = BearyText.weatherNames[weatherKey] {
            weatherNameLabel.text = weatherName
            weatherNameLabel.isHidden = false
        } else {
            weatherNameLabel.text = nil
            weatherNameLabel.isHidden = true
        }
        // 气温跟天气图标走同一处（卡片同款门：有气温且有天气类型才显）。
        // #427 的气温显示保留。
        if let temp = entry.temperatureC, entry.weather != nil, !entry.weather!.isEmpty {
            weatherTempLabel.text = String(temp) + "°"
            weatherTempLabel.isHidden = false
        } else {
            weatherTempLabel.text = nil
            weatherTempLabel.isHidden = true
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
        UIView.animate(withDuration: BearyMotion.localStateDuration, delay: 0, options: [.curveEaseOut, .beginFromCurrentState], animations: {
            label.alpha = 1
        })
    }

    func fadeView(_ view: UIView) {
        guard !UIAccessibility.isReduceMotionEnabled, view.window != nil else {
            view.alpha = 1
            return
        }
        view.alpha = 0
        UIView.animate(withDuration: BearyMotion.localStateDuration, delay: 0, options: [.curveEaseOut, .beginFromCurrentState], animations: {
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
