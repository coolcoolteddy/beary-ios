import UIKit

// O-2 拆分：configure（首页／个人主页）（自 BearyDiaryCardCell.swift 纯搬移，零行为变化）

extension BearyDiaryCardCell {

    // MARK: - configure（首页模式）

    func configure(with entry: Entry) {
        stopWeatherLottie()
        // 换篇时回应提交器硬复位（旧篇在途回包凭代次丢弃）；同篇重配时只在
        // 空闲时同步确认态，在途意图不动。
        let previousEntryId = cellEntryId
        currentEntry = entry
        cellEntryId = entry.id
        if previousEntryId != entry.id {
            emoteSubmitter.reset(baseline: entry.emotes ?? [])
            emoteStagedRemovals.removeAll()
            emoteDeferredFailure = nil
        } else {
            emoteSubmitter.sync(baseline: entry.emotes ?? [])
        }
        // 快连点确认态初值：configure 的 entry 来自服务端数据，即确认态。
        likeState.adopt(BearyLikeState(liked: entry.likedByMe ?? false, count: entry.likeCount ?? 0))
        if let entryIdValue = entry.id {
            isExpanded = BearyDiaryCardCell.expandedEntryIds.contains(entryIdValue)
        } else {
            isExpanded = false
        }

        // F4：头像。无 URL 时 imageView 为空、背后首字母圆透出；有 URL 时照片盖住首字母。
        // 失败时 avatarRetryButton 亮重试图标（无 URL 不算失败，不亮）。
        let authorNameValue = displayAuthorName(entry.authorName)
        avatarInitialLabel.text = String(authorNameValue.prefix(1)).uppercased()
        if !authorTapInstalled {
            authorTapInstalled = true
            avatarImageView.isUserInteractionEnabled = true
            nameLabel.isUserInteractionEnabled = true
            avatarImageView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(authorTapped)))
            nameLabel.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(authorTapped)))
        }
        bearyFeedLoadImage(into: avatarImageView, url: BearyImageURLs.avatarURL(entry.authorAvatar), retryButton: avatarRetryButton, downsampleToWidth: 40 * UIScreen.main.scale)

        // iCity @ 标签：有 mentionedName 即显“@名”（替代旧“写给 X”文案），无则隐藏。
        if let mentioned = entry.mentionedName, !mentioned.isEmpty {
            recipientRow.isHidden = false
            // 32 注销口径：被 @ 者已注销时显“@已注销用户”（后端原名，原样显示）。
            recipientLabel.text = "@" + (bearyDeletedAuthorDisplayName(mentioned) ?? mentioned)
        } else {
            recipientRow.isHidden = true
            recipientLabel.text = nil
        }

        // F2/F13：名 16.5 粗体。Plus 皇冠按网页复刻：authorPlus==1 时显示。
        // 无残留空位：crownView 是 titleStack 的 arrangedSubview，隐藏后 stack 自动
        // 将其尺寸压为 0，间距只算在可见项之间；19pt 宽约束是 999 优先级，不与压零冲突。
        nameLabel.text = authorNameValue
        setCrownHidden(BearyPlusGate.hidePlusForLaunch || (entry.authorPlus ?? 0) != 1 || !crownView.hasCrown)

        // F3：日记时间（2026-11-25 Li 定）：7 天内相对、7 天外“/”绝对日期，不带时分；
        // 见 BearyVisibilityText.diaryTimeString。广场卡有效公开且有 publishedAt 时
        // 按发布时间，其余按创建时间。
        // 日记时区（2026-11-21 v20 §二）：7 天外绝对回落按篇时区显示。
        if entry.isPublic == true, let relative = BearyVisibilityText.diaryTimeString(publishedAtMs: entry.publishedAt, timeZone: entry.diaryTimeZone) {
            timeLabel.text = relative
        } else {
            timeLabel.text = BearyVisibilityText.diaryTimeString(publishedAtMs: entry.createdAt, timeZone: entry.diaryTimeZone) ?? BearyDiaryCardCell.feedTimeString(ms: entry.createdAt ?? 0, timeZone: entry.diaryTimeZone)
        }

        // F10：天气图标 15px（icon_wx_<weatherKey>，取不到图时隐藏、不留空）。
        if let weatherKey = entry.weather, !weatherKey.isEmpty {
            if let weatherImage = BearyFeedIconCache.image(named: "icon_wx_" + BearyText.weatherStaticKey(for: weatherKey), pointSize: 15) {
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
        if let weatherKey = entry.weather, !weatherKey.isEmpty, let weatherName = BearyText.weatherNames[weatherKey] {
            weatherNameLabel.text = weatherName
            weatherNameLabel.isHidden = false
        } else {
            weatherNameLabel.text = nil
            weatherNameLabel.isHidden = true
        }
        // 天气图标改动态 Lottie（落点行 playWeatherLottie 同款；无天气时其内守卫停播）。
        playWeatherLottie()
        // 气温跟天气图标走同一处：有值显“18°”，无值隐藏、不留空位。
        if let temp = entry.temperatureC, entry.weather != nil, !entry.weather!.isEmpty {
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

        // F11：引用 lite 卡（见 configureQuoteFeed）。
        configureQuoteFeed(for: entry)

        // F5：图片条 216 高、按宽高比定宽、圆角 12、间距 8、横向滚动（94 包槽位复用）。
        renderImages(keys: entry.images ?? [], dims: entry.imgDims, liveVideos: entry.liveVideos)
        // 视频日记：第一媒体位（图片条之前），见 renderVideo。
        renderVideo(entry: entry)
        // 批 E：位置行（图片条之后、操作行之前）。
        refreshLocationRow(entry: entry)
        // 标签完整版（2026-11-18）：标签行（位置行之后、操作行之前）。
        refreshTagsRow(entry: entry)

        // F7/F8：点赞、分享（按钮状态见 updateLikeButton；
        // 互动门控见 updateActionInteractivity，与详情 isPublic == true 一致）。
        updateLikeButton()
        updateActionInteractivity()
        refreshMoreRow()
        refreshSeparator()
        // 回应行：操作行下方、行上边距 10（见 updateDiaryStackSpacing）。
        renderEmotes()
        updateDiaryStackSpacing()
    }

    // MARK: - configure（个人主页模式）

    func configure(entry: Entry, isExpanded: Bool, interactionDisabled: Bool) {
        stopWeatherLottie()
        // 跟手批：记下本卡赞态，供按下预览与取消复原用（configure 是唯一写入点）。
        // 回应提交器：换篇硬复位（旧篇在途回包凭代次丢弃），同篇重配只在空闲时同步确认态。
        let previousEntryId = cellEntryId
        currentEntry = entry
        cellEntryId = entry.id
        if previousEntryId != entry.id {
            emoteSubmitter.reset(baseline: entry.emotes ?? [])
            emoteStagedRemovals.removeAll()
            emoteDeferredFailure = nil
        } else {
            emoteSubmitter.sync(baseline: entry.emotes ?? [])
        }
        cellLikedByMe = entry.likedByMe ?? false
        cellLikeCount = entry.likeCount ?? 0
        profileDisabled = interactionDisabled
        self.isExpanded = isExpanded
        let authorNameValue = bearyDeletedAuthorDisplayName(entry.authorName) ?? NSLocalizedString("emote.posters.fallback_display_name", comment: "")
        nameLabel.text = authorNameValue
        // 我的页时间走绝对口径（2026-11-30 Li 定：广场外一律“/”绝对日期；
        // 有效公开取发布时间，否则取创建时间；见 BearyVisibilityText.diaryAbsoluteTimeString）。
        // 日记时区（2026-11-21 v20 §二）：绝对日期按篇时区显示。
        if entry.isPublic == true, let absolute = BearyVisibilityText.diaryAbsoluteTimeString(publishedAtMs: entry.publishedAt, timeZone: entry.diaryTimeZone) {
            timeLabel.text = absolute
        } else if let absolute = BearyVisibilityText.diaryAbsoluteTimeString(publishedAtMs: entry.createdAt, timeZone: entry.diaryTimeZone) {
            timeLabel.text = absolute
        } else {
            timeLabel.text = nil
        }
        if let avatarPath = entry.authorAvatar, let avatarURLValue = BearyImageURLs.avatarURL(avatarPath) {
            avatarInitialLabel.isHidden = true
            // 合并后补齐：头像失败也有 Feed 口径重试钮（原个人主页只走普通加载，无重试）。
            bearyFeedLoadImage(into: avatarImageView, url: avatarURLValue, retryButton: avatarRetryButton, downsampleToWidth: 40 * UIScreen.main.scale)
        } else {
            avatarImageView.bearySetImage(url: nil)
            avatarRetryButton.isHidden = true
            avatarRetryButton.retryURL = nil
            avatarInitialLabel.isHidden = false
            avatarInitialLabel.text = String(authorNameValue.prefix(1)).uppercased()
        }
        // iCity @ 标签：有 mentionedName 即显“@名”，无则隐藏。
        if let mentioned = entry.mentionedName, !mentioned.isEmpty {
            recipientRow.isHidden = false
            // 32 注销口径：被 @ 者已注销时显“@已注销用户”（后端原名，原样显示）。
            recipientLabel.text = "@" + (bearyDeletedAuthorDisplayName(mentioned) ?? mentioned)
        } else {
            recipientRow.isHidden = true
            recipientLabel.text = nil
        }
        // Plus 皇冠按 authorPlus 显示
        // （1:1 复刻，推翻清单 14；authorPlus 为 Int，0/缺失 = 不显示）。
        rowCrownHiddenUpdate(entry: entry)
        // 天气图标（icon_wx_<key>，取不到图时隐藏、不留空）。
        if let weatherKey = entry.weather, !weatherKey.isEmpty, let weatherImage = BearyFeedIconCache.image(named: "icon_wx_" + BearyText.weatherStaticKey(for: weatherKey), pointSize: 15) {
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
        if let weatherKey = entry.weather, !weatherKey.isEmpty, let weatherName = BearyText.weatherNames[weatherKey] {
            weatherNameLabel.text = weatherName
            weatherNameLabel.isHidden = false
        } else {
            weatherNameLabel.text = nil
            weatherNameLabel.isHidden = true
        }
        // 天气图标改动态 Lottie（落点行 playWeatherLottie 同款；无天气时其内守卫停播）。
        playWeatherLottie()
        // #427 的气温显示保留。
        if let temp = entry.temperatureC, entry.weather != nil, !entry.weather!.isEmpty {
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
        // 批 E：位置行（个人页模式同款，图片条之后、操作行之前）。
        refreshLocationRow(entry: entry)
        // 标签完整版（2026-11-18）：标签行（位置行之后、操作行之前）。
        refreshTagsRow(entry: entry)
        // 点赞 / 分享（已赞为红色；忙时整行互动禁用）。
        // 计数位宽度由显式约束定，不靠按钮固有宽：按钮固有宽不含标题边距，
        // 栈按固有宽给帧时标题框只剩边距差，数字会被裁成左半弧。
        // 0 赞隐藏数字位，只剩爱心；非 0 按实测字宽给足整段标题宽。
        applyLikeButtonState(liked: entry.likedByMe ?? false, count: entry.likeCount ?? 0)
        // 2026-12-06 点赞是给自己的个人标记：自己的私密日记上点赞
        // 与公开篇同款可用（服务端已放行作者本人点自己私密篇），不再禁用＋置灰。
        likeButton.isEnabled = !interactionDisabled
        likeButton.alpha = 1.0
        // 2026-10-29 100 包反馈第 4 项根因 A：个人页 configure 此前从未调
        // refreshMoreRow，而 prepareForReuse 把 moreButton 藏起，导致本人
        // 卡在个人页上根本没有地球切换钮（广场 configure 有此调用，故只坏
        // 个人页一面）。此处补上，与广场 configure 同款。
        refreshMoreRow()
        renderEmotes()
        // 展示审计 G1-07：游客提示整行已删，游客展开态也不再藏操作行与回应行——
        // 各操作点按本身走 onRequireLogin 弹登录门，行保持可见；非展开、登录态行为不动。
        // Feed 的 configure(with:) 不走本分支，行为不动。
        refreshSeparator()
        updateDiaryStackSpacing()
    }

    /// 皇冠显隐唯一入口：容器与皇冠同藏同显，容器留在栈内时不留 19pt 空位。
    func setCrownHidden(_ hidden: Bool) {
        crownWrapView.isHidden = hidden
        crownView.isHidden = hidden
        if hidden { crownView.stop() } else { crownView.start() }
    }

    func rowCrownHiddenUpdate(entry: Entry) {
        // 个人主页原口径：authorPlus==0 即隐藏；合并后补 Feed 的资产缺失守卫
        // （资产缺失时不再留 19pt 空盒，资产在时行为一字不动）。
        setCrownHidden(BearyPlusGate.hidePlusForLaunch || (entry.authorPlus ?? 0) == 0 || !crownView.hasCrown)
    }
}
