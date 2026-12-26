import UIKit

// O-2 拆分：文案与样式 helpers（自 BearyDiaryCardCell.swift 纯搬移，零行为变化）

extension BearyDiaryCardCell {

    /// 内联 GIF 覆盖层刷新：正文/标题各配一个，label 宽变或文本重建后
    /// 跟帧刷新；长按回 fullKey（按 rand 在 entry.images 里找回）。
    func refreshGIFOverlays() {
        if let entry = currentEntry, BearyDiaryLock.isLockedUnrevealed(entry: entry) {
            bodyGIFOverlay.clear()
            titleGIFOverlay.clear()
            bodyMoodOverlay.clear()
            titleMoodOverlay.clear()
            return
        }
        let keys = currentEntry?.images ?? []
        bodyGIFOverlay.attach(
            to: contentLabel,
            gifKeys: keys
        )
        titleGIFOverlay.attach(
            to: entryTitleLabel,
            gifKeys: keys
        )
        let dark = traitCollection.userInterfaceStyle == .dark
        bodyMoodOverlay.attach(to: contentLabel, dark: dark)
        titleMoodOverlay.attach(to: entryTitleLabel, dark: dark)
    }

    // MARK: - 文案与样式 helpers

    /// F3：日记时间回落（2026-11-25 Li 定）：“/”绝对日期（同年只写月日、
    /// 跨年带年，月日顺序跟地区走），不带时分；时区默认设备时区（日记时区由 #2094 接线）。
    /// 共用绝对时间回落（diaryTimeString 无效 ms 时的兜底）。
    static func feedTimeString(ms: Int, timeZone: TimeZone? = nil) -> String {
        let date = Date(millisecondsSince1970: ms)
        return BearyLocalizedDate.slashDateString(from: date, timeZone: timeZone)
    }

    /// F2：正文 17pt（首页）、行距 pitch = 字号×1.41（段落样式实现，非默认行高）。
    /// 正文仅表情放大（2026-11-18 Li 定）：1–3 个纯表情时字号 ×2，
    /// 显示与量算（折叠判断、行高估算）都走 currentBodyFontSize，行间距按统一口径跟字号走。
    func attributedBody(_ text: String, fontSize: CGFloat) -> NSAttributedString {
        // C8 + R8 卡片内部分：正文字号一律走 scaledFont（两模式统一
        // diaryBodyFont 17，默认档点数不变）；contentLabel 侧
        // 已置 adjustsFontForContentSizeCategory，但富文本字号不随它自动重解，
        // 由 trait handler 在字号档变化时重建（审计第 27 项；离屏卡下次
        // configure 同样按新档重解）；装饰性小字不动。
        let bodyFont = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: fontSize))
        let paragraph = NSMutableParagraphStyle()
        // lineSpacing 代替 lineHeightMultiple：行 pitch = 字号×1.41
        // （17pt 约 24pt），但只加行间距离、
        // 不垫首行顶——倍数会把首行字形顶下去约 15pt，是作者行到正文
        // 空一截的根因；纯表情 ×2 时 bodyFont 已含放大，行距跟着走。
        paragraph.lineSpacing = BearyDynamicType.bodyLineSpacing(for: bodyFont)
        // P3-3：富文本段落样式会覆盖 label 的 lineBreakMode，此处同步按字符断行（字号行高不动）。
        paragraph.lineBreakMode = .byCharWrapping
        // 2026-12-05 三套审查 L-02：标点避头尾——段落样式会覆盖 label 的
        // lineBreakStrategy，此处同步置 .pushOut（label 侧同改，见 contentLabel）。
        paragraph.lineBreakStrategy = .pushOut
        // 内联心情：正文里的记号转回熊脸附件（与编辑器同一中间层），
        // 附件字号跟随正文字号。
        // 内联 GIF 同款：记号按 entry.images 解析，动画走覆盖层播（见 refreshGIFOverlays）。
        return BearyText.inlineAttributedText(from: text, font: bodyFont, color: BearyColors.ink, paragraphStyle: paragraph, dark: traitCollection.userInterfaceStyle == .dark, gifImageKeys: currentEntry?.images)
    }


    /// R4 App：日记标题渲染（两路 configure 共用，模型 Entry.title 由 A4-App
    /// 已透传，本处只做渲染、不加模型字段）。空白/缺失标题时 text 清空且
    /// isHidden，stack 不留空行、不预留高度；卡片高度随内容。
    func updateEntryTitle(_ rawTitle: String?) {
        let trimmed = rawTitle?.trimmed ?? ""
        // 上锁未揭示：标题不赋原文，只留空白行撑高，泡泡替代。
        if let entry = currentEntry, BearyDiaryLock.isLockedUnrevealed(entry: entry) {
            if trimmed.isEmpty {
                entryTitleLabel.attributedText = nil
                entryTitleLabel.isHidden = true
            } else {
                let titleParagraph = NSMutableParagraphStyle()
                titleParagraph.lineSpacing = BearyDynamicType.cardTitleFont().lineHeight * 0.24
                entryTitleLabel.attributedText = NSAttributedString(
                    string: BearyDiaryLock.blankLines(1),
                    attributes: [.font: BearyDynamicType.cardTitleFont(), .paragraphStyle: titleParagraph])
                entryTitleLabel.isHidden = false
            }
            return
        }
        if trimmed.isEmpty {
            entryTitleLabel.attributedText = nil
            entryTitleLabel.isHidden = true
        } else {
            // 标题里的记号同样转回熊脸附件（卡片标题 18 粗体）；GIF 同款按
            // entry.images 解析，动画走覆盖层播（见 refreshGIFOverlays）。
            // 标题行距 pitch = 行高 ×1.36（正文同款口径，2026-12-10 Li 定）；段落须自带截断模式，否则默认换行会盖掉 label 的截尾。
            let titleParagraph = NSMutableParagraphStyle()
            titleParagraph.lineSpacing = BearyDynamicType.cardTitleFont().lineHeight * 0.24
            titleParagraph.lineBreakMode = .byTruncatingTail
            entryTitleLabel.attributedText = BearyText.inlineAttributedText(from: trimmed, font: BearyDynamicType.cardTitleFont(), color: BearyColors.ink, paragraphStyle: titleParagraph, dark: traitCollection.userInterfaceStyle == .dark, gifImageKeys: currentEntry?.images)
            entryTitleLabel.isHidden = false
        }
    }

    /// 空名回退一律为“beary 用户”（不再以 Li 的 handle "teddy" 充当他人名，避免错归属）。
    func displayAuthorName(_ rawName: String?) -> String {
        // 32 注销口径：后端 author_name 下发“已注销用户”，卡片与引用卡统一显“已注销用户”
        // （原样返回，下行非空即返回原名）。
        if let rawName = rawName?.trimmed, !rawName.isEmpty {
            return rawName
        }
        return NSLocalizedString("emote.posters.fallback_display_name", comment: "")
    }

    /// 图到后按实测尺寸纠槽宽（见 bearyStripWidth 注释：imgDims 恒 nil，
    /// 初宽恒 280，竖图会被 aspectFill 裁掉近半）。只改宽约束 constant，
    /// 高 216 与行高一字不动，不触发行高重算、不跳动；差值 ≤0.5pt 不动，
    /// 小图／原图两次回调收敛在同一值。复用守卫：槽位须仍属本 key，
    /// 换篇／换图后的迟到回调直接丢弃。
    func applyStripWidthCorrection(imageIndex: Int, imageKey: String, image: UIImage) {
        // 轮播档不按图宽纠槽宽（槽恒为整页宽，图到后也不改）。
        guard !imageCarousel.isActive else { return }
        guard imageIndex >= 0, imageIndex < currentImageKeys.count,
              currentImageKeys[imageIndex] == imageKey,
              imageIndex < imageSlotWidthConstraints.count else { return }
        let target = bearyStripWidth(forImageSize: image.size, height: BearyImageStrip.height)
        let constraint = imageSlotWidthConstraints[imageIndex]
        guard abs(target - constraint.constant) > 0.5 else { return }
        constraint.constant = target
    }

    /// fixall-cell 2-2：两模式共用一张对照表。收敛前差异逐项核查结果：
    /// - 写给行后：feed 3 / profile 4，无网页口径引文 → 统一为 4。
    /// - 正文后：feed 为折叠显 6 / 隐 14，profile 恒 6；但 profile 折叠隐藏时
    ///   实际落点是基底 spacing 14，与 feed 隐 14 一致 → 统一为折叠显 6 / 隐 14。
    /// - 折叠后：feed 显式 14，profile 落点基底 14 → 统一显式 14。
    /// - 引用/图片/操作行后：两模式实际均为 12 → 统一显式 12。
    /// - 顶距：feed 16（写给行可见 17）/ profile 16（2026-11-05 ChatGPT 间距
    ///   跟进统一；个人页首卡 30 是例外，保留为唯一模式差异）。
    func updateDiaryStackSpacing() {
        // 作者行顶部统一 16（2026-11-05 ChatGPT 间距跟进）：@ 行显隐的 1pt
        // 差值保留（16／17），只改基线不改相对行为；个人页首卡 30 与置顶 +25
        // 是例外，一字不动。
        // 名字行偏下（129 真机实测：名字比头像顶低约 10pt，时间约 11pt，
        // 天气图标同行跟走——整行 titleStack 被往下顶）：#1145 的字体行高
        // 算顶距没修动；#1288 的钉中心也没修住——20pt 的行钉在 40pt 头像
        // 中心上，用户名顶仍比头像顶低 (40−20)/2 ≈ 10pt，居中从来不是顶对齐。
        // #1443 改钉顶部：两行都藏时作者行顶 == 头像顶，但 132 真机实测详情仍低
        // 约 16pt——钉顶约束钉的是栈内子视图，栈内它上方的隐藏行仍占约 12pt 高，
        // 栈内链把作者行往下顶，外部钉顶约束被栈内部约束顶掉。本次三处一致钉死：
        // 两行都藏时头行顶约束保持激活（16／首卡 30，不再停用）＋ 两行 required
        // 零高压零 ＋ 作者行钉顶保留；有行在作者行之上时恢复顶约束、保持顶对齐不动。
        // 展示审计 G4-10：标题移到作者行上方后，头像顶对齐改钉“最上方文本行”——
        // 标题在头行栈内且可见时钉标题顶，否则钉作者行顶（原行为）；有行在作者行
        // 之上（置顶／@ 行显）时两钉顶约束均停用、头像改走 pinOffset 下移（原行为）。
        // 标题藏时零高压 0（#1443 同款），标题在气泡内时不归头行栈管。
        let titleInHeader = !entryTitleLabel.isHidden
        if pinRow.isHidden && recipientRow.isHidden {
            headerStackTopConstraint?.isActive = true
            headerStackTopConstraint?.constant = cardMode == .feed ? 16 : (profileFirstRow ? 30 : 16)
            titleTopConstraint?.isActive = titleInHeader
            authorRowTopConstraint?.isActive = !titleInHeader
        } else {
            titleTopConstraint?.isActive = false
            authorRowTopConstraint?.isActive = false
            headerStackTopConstraint?.isActive = true
            headerStackTopConstraint?.constant = cardMode == .feed ? (recipientRow.isHidden ? 16 : 17) : (profileFirstRow ? 30 : 16)
        }
        pinRowZeroHeightConstraint?.isActive = pinRow.isHidden
        recipientRowZeroHeightConstraint?.isActive = recipientRow.isHidden
        titleZeroHeightConstraint?.isActive = entryTitleLabel.isHidden
        // 110：头像顶与头行顶同值（个人页首卡 30、其余 16；首页恒 16）——
        // 有行在作者行之上时头像顶与作者行顶对齐；两行都藏时作者行改为与
        // 头像顶对齐（见上），头像顶不动。
        // 置顶时头像同步下移置顶行高（15）＋行间距（10）＝ 25，使头像仍与作者行对齐、
        // 置顶行落在卡片最上方（预览口径：标识在作者行之上）；未置顶时一字不动。
        let pinOffset: CGFloat = pinRow.isHidden ? 0 : 25
        avatarTopConstraint?.constant = (cardMode == .feed ? 16 : (profileFirstRow ? 30 : 16)) + pinOffset
        headerStack.setCustomSpacing(pinRow.isHidden ? 0 : 10, after: pinRow)
        headerStack.setCustomSpacing(recipientRow.isHidden ? 0 : 4, after: recipientRow)
        // 展示审计 G4-10：标题→作者行 6（标题在头行栈内时才设，气泡态下标题
        // 不在头行栈内；标题藏时置 0）。
        if entryTitleLabel.superview == headerStack {
            headerStack.setCustomSpacing(titleInHeader ? 6 : 0, after: entryTitleLabel)
        }
        // 正文紧贴用户名下方：头行→正文栈间距取规范标题→正文档 12（原 16 有标题／
        // 14 无标题，见规范 §3；该槽位改动须走规范同步）。
        // 头像底约束停用——#1184 后正文栈左缘在名字列（头像右 +12）、头像列下方
        // 无文字，头像底不再是正文顶的下限；正文顶即头行底 + 间距。
        let headerBodyGap: CGFloat = BearySpace.sm
        bodyStackTopFromAvatarConstraint?.isActive = false
        bodyStackTopFromHeaderConstraint?.constant = headerBodyGap
        bodyStackTopPinConstraint?.constant = headerBodyGap
        // 展示审计 G4-10：标题已移出正文栈（标题→作者行 6 走头行栈，见上）。
        // 正文→下行 14（折叠隐藏时）／6（折叠钮显时，正文→展开全文仍为 6），不动。
        bodyStack.setCustomSpacing(foldButton.isHidden ? 14 : 6, after: contentLabel)
        bodyStack.setCustomSpacing(14, after: foldButton)
        // 视频→图片条 12（与图片条→定位行同款；视频隐藏时 stack 自动忽略该间距，不留空隙）。
        bodyStack.setCustomSpacing(12, after: videoPlayerView)
        // 录音→图片条 12（隐藏时 stack 自动忽略，不留空隙）。
        bodyStack.setCustomSpacing(12, after: voicePlayerView)
        // 图片→定位 12（ChatGPT 间距跟进）：图片条与定位行中间隔着引用卡，
        // 两段相邻间距（图片→引用、引用→定位）各取 12（天气已并进定位行）；
        // 九宫格档时内联网格占图片条的位置，图片区→引用卡同样取 12。
        // 轮播档：图片条→圆点行 8、圆点行→引用卡 12；其余档图片条→引用卡仍 12。
        bodyStack.setCustomSpacing(imageCarousel.isActive ? BearyImageCarousel.dotsTopSpacing : BearySpace.md, after: imagesScrollView)
        bodyStack.setCustomSpacing(BearySpace.md, after: carouselDotsView)
        bodyStack.setCustomSpacing(12, after: inlineGridView)
        bodyStack.setCustomSpacing(12, after: quoteView)
        // 批 E：位置行→标签行 12；标签行→回应行 14（标签完整版 2026-11-18）；
        // 任一行隐藏时 stack 自动忽略该间距，不留空隙。
        bodyStack.setCustomSpacing(12, after: locationStack)
        bodyStack.setCustomSpacing(14, after: tagsScrollView)
    }

    /// 正文列内容宽：左右各 16，共 32（2026-11-05 日记布局统一后标题/正文/
    /// 回应行一律全宽；旧右列宽屏宽 −84 已作废）。
    func bodyColumnWidthEstimate() -> CGFloat {
        let cellWidth = bounds.width > 0 ? bounds.width : bearyFallbackWidth(for: self)
        return max(0, cellWidth - 32)
    }

    /// 批 E 卡片位置行刷新：文案与脱敏全走 BearyLocationDisplay.display（展示层实时判定，
    /// 不读服务端截断值）；公开翻私密/删除/恢复时调用方重 configure 即同步，无需本行另存状态。
    /// 口径（2026-11-10 Li 定）：公开篇作者本人也只看区级，不再附提示行；
    /// 非公开篇作者本人看精确名；他人只到区级、无区级不显示。
    /// display 返回 nil 时整组隐藏（无位置、他人视角无区级、公开篇无区级），不留空行。
    func refreshLocationRow(entry: Entry) {
        // 上锁未揭示：地址天气不赋文本，留空白行撑高，泡泡短截替代。
        if BearyDiaryLock.isLockedUnrevealed(entry: entry) {
            let hasMeta = !(entry.locationName ?? "").isEmpty
                || !(entry.locationDistrict ?? "").isEmpty
                || !(entry.tags ?? []).isEmpty
                || !(entry.weather ?? "").isEmpty
            locationLabel.text = hasMeta ? " " : nil
            locationIconView.isHidden = true
            weatherWrapLabel.isHidden = true
            weatherNameLabel.text = nil
            weatherNameLabel.isHidden = true
            weatherTempLabel.text = nil
            weatherTempLabel.isHidden = true
            weatherImageView.image = nil
            weatherImageView.isHidden = true
            locationStack.isHidden = !hasMeta
            return
        }
        guard BearyBottomRow.refreshLocationRow(entry: entry, locationLabel: locationLabel, updateVisibility: { self.updateBottomRowVisibility() }) else { return }
        // 2026-11-14 存经纬度：有坐标时按当前语言重取地名；失败／无坐标时保留原存文本行。
        // 复用守卫以 cellEntryId 为准（configure 已先赋值；复用后旧回调凭 id 不符丢弃）。
        let entryId = entry.id
        let binding = lockBlurView.bindingGeneration
        BearyLocationDisplayNames.displayLine(for: entry) { [weak self] resolved in
            guard let self, self.cellEntryId == entryId, !self.isLockFoamActive else { return }
            guard self.lockBlurView.bindingGeneration == binding else { return }
            guard let resolved = resolved else {
                BearyBottomRow.retainLocationPlaceholder(locationLabel: self.locationLabel, updateVisibility: { self.updateBottomRowVisibility() })
                return
            }
            BearyBottomRow.applyResolvedLine(resolved, locationLabel: self.locationLabel, locationLineRow: self.locationLineRow, updateVisibility: { self.updateBottomRowVisibility() }, animateTransition: !entry.isFaceLocked)
        }
    }

    /// 标签完整版（2026-11-18）：标签 chips 行刷新。无标签（nil 或空组）时
    /// 整行隐藏、不占位；有标签时每枚 chip 显示“#标签”，点按走 onTagTapped。
    /// chip 视觉 28 高、圆角 14、surface2 底；走 BearyHit44Button 把命中
    /// 扩到 44（上下各 8 由 BearyTimelineTagsScrollView 透传），视觉不变。
    func refreshTagsRow(entry: Entry) {
        // 上锁未揭示：标签不赋文本，整行藏起（泡泡在地址小片一并暗示）。
        if BearyDiaryLock.isLockedUnrevealed(entry: entry) {
            for view in tagsStack.arrangedSubviews {
                tagsStack.removeArrangedSubview(view)
                view.removeFromSuperview()
            }
            tagsScrollView.isHidden = true
            tagsScrollViewHeightConstraint.isActive = false
            return
        }
        for view in tagsStack.arrangedSubviews {
            tagsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        guard let tags = entry.tags?.normalizedTags, !tags.isEmpty else {
            tagsScrollView.isHidden = true
            tagsScrollViewHeightConstraint.isActive = false
            return
        }
        for tag in tags {
            let chip = BearyTagChip.make(
                tag: tag,
                cornerRadius: 14, // beary-lint: allow
                contentInsets: UIEdgeInsets(top: 0, left: 10, bottom: 0, right: 10), // beary-lint: allow
                target: self,
                action: #selector(tagChipTapped(_:)),
                makeButton: { BearyHit44Button(type: .system) }
            )
            chip.heightAnchor.constraint(greaterThanOrEqualToConstant: 28).isActive = true
            chip.accessibilityLabel = String(format: NSLocalizedString("diary_card.tag_accessibility", comment: ""), tag)
            tagsStack.addArrangedSubview(chip)
        }
        tagsScrollView.isHidden = false
        tagsScrollViewHeightConstraint.isActive = true
    }

    @objc func tagChipTapped(_ sender: UIButton) {
        guard let title = sender.title(for: .normal) else { return }
        let tag = title.hasPrefix("#") ? String(title.dropFirst()) : title
        onTagTapped?(tag)
    }

    /// 底行（地址＋天气）显隐：地址与天气任一有内容即显，全无即整行隐藏、
    /// 不占位；无地址时地址组与间隔同藏，天气顶到左边缘。
    func updateBottomRowVisibility() {
        BearyBottomRow.updateVisibility(locationLabel: locationLabel, locationIconView: locationIconView, weatherSpacer: locationWeatherSpacer, locationStack: locationStack, weatherWrapLabel: weatherWrapLabel, weatherNameLabel: weatherNameLabel, weatherTempLabel: weatherTempLabel)
    }

    /// 置顶标识行刷新：只认 entry.isPinned（显式 1）；隐藏后 stack 自动压为 0，不留空行。
    /// 2026-12-07 头全撤：个人页已撤，置顶标识随置顶篇走（时间线／搜索／标签／日记本均画）。
    /// 计数与内容同时渲染：本行只随 configure 走，不单独播动效。
    func refreshPinRow(entry: Entry) {
        pinRow.isHidden = !entry.isPinned
    }

    /// E3：天气 key → Lottie 资源 key（编辑器选择器同款映射，唯 night 对应 moon）。
    static func weatherLottieKey(for weatherKey: String) -> String {
        weatherKey == "night" ? "moon" : weatherKey
    }

    /// E3：gotoEntry 落点行天气标播 Lottie。仅落点控制器在定位落定后调用；
    /// 其他行从不调用，天气标保持底层 wx 静态图。覆盖层贴在 weatherImageView
    /// 上（编辑器选择器同款 BearyEmoteView + LottieWeather 资源；深浅切换与
    /// 减动效静态帧均由播放器内部口径处理，解析中/失败时回退 wx 静态图）。
    /// 已有同 key 覆盖层时只重播，不重建，避免落点重复调用时从头闪一下。
    func playWeatherLottie() {
        if let entry = currentEntry, BearyDiaryLock.isLockedUnrevealed(entry: entry) {
            stopWeatherLottie()
            return
        }
        BearyWeatherLottie.play(weatherKey: currentEntry?.weather, iconView: weatherImageView, overlay: &weatherEmoteView)
    }

    /// E3：停播落点天气 Lottie 并摘掉覆盖层，底层 wx 静态图即恢复。
    /// 复用、重配、滑出可视区（播放器离窗自停 + 复用/重配摘层）与新落点
    /// 盖掉旧落点时均走此路，不留错播与空转。
    func stopWeatherLottie() {
        BearyWeatherLottie.stop(overlay: &weatherEmoteView)
    }

    @objc func authorTapped() {
        onAuthorTapped?()
    }
}

