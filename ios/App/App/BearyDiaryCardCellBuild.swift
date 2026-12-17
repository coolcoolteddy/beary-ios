import UIKit

// O-2 拆分：视图搭建 build()（自 BearyDiaryCardCell.swift 纯搬移，零行为变化）

extension BearyDiaryCardCell {

    func build() {
        selectionStyle = .none
        backgroundColor = BearyColors.bg
        contentView.backgroundColor = BearyColors.bg
        // @ 行字号各保各的：首页 12 粗体、个人主页 13 常规；文案由 configure 按 mentionedName 写“@名”。
        // 113：底数不动，只加 scaledFont + adjusts（#322/#324 时间线 @ 行同款做法）。
        recipientLabel.font = cardMode == .feed ? BearyDynamicType.smallBoldFont() : BearyDynamicType.secondaryFont()
        recipientLabel.adjustsFontForContentSizeCategory = true
        recipientLabel.text = nil
        // 展示审计 G1-19：首页皇冠投影已去掉（原网页 drop-shadow 0 1px 1px 黑 30%，
        // 是卡片上唯一的投影效果、视觉上跳；其余元素一律扁平，皇冠与之对齐）。
        // 引用卡点按分流：首页 gone/locked 不动作、加载失败重试、公开/未公开分流；
        // 个人主页 gone 卡也透传（allowGoneTap），控制器弹提示。
        quoteView.allowGoneTap = (cardMode == .profile)
        quoteView.onTapped = { [weak self] in self?.quoteViewTapped() }
        quoteView.onRetryTapped = { [weak self] in self?.retryQuoteFetch() }
        quoteView.onExpansionChanged = { [weak self] in self?.notifyQuoteExpanded() }
        avatarContainer.addSubview(avatarInitialLabel)
        avatarContainer.addSubview(avatarImageView)
        avatarContainer.addSubview(animatedAvatarView)
        avatarContainer.addSubview(avatarRetryButton)
        contentView.addSubview(avatarContainer)
        contentView.addSubview(headerStack)
        contentView.addSubview(bodyStack)
        // 日记上锁遮罩：挂 contentView、盖标题／正文区（约束见下；••• 另由
        // layoutSubviews 提到最前，不被遮罩拦截）。
        lockBlurView.translatesAutoresizingMaskIntoConstraints = false
        lockBlurView.isHidden = true
        contentView.addSubview(lockBlurView)
        // 日记上锁标识：进标题行、时间字之后、垫片之前（与名字／时间同行）。
        titleStack.insertArrangedSubview(lockIconView, at: 3)
        let lockIconWidth = lockIconView.widthAnchor.constraint(equalToConstant: 13)
        lockIconWidth.priority = UILayoutPriority(999)
        let lockIconHeight = lockIconView.heightAnchor.constraint(equalToConstant: 13)
        lockIconHeight.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([lockIconWidth, lockIconHeight])
        imagesScrollView.addSubview(imagesStack)
        contentView.addSubview(separatorView)
        // 2026-10-31：长按上下文菜单已归并进右上角 ⋯ 菜单（时间线风格），本行不再挂
        // UIContextMenuInteraction；长按不再弹菜单，管理类操作一律走 ⋯。
        // ⋯ 挂 contentView 右上角（对齐标题行），标题行末 titleMoreSpacer 给它留位。
        contentView.addSubview(moreButton)
        titleStack.addArrangedSubview(titleMoreSpacer)
        NSLayoutConstraint.activate([
            moreButton.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            moreButton.centerYAnchor.constraint(equalTo: titleStack.centerYAnchor),
        ])
        makeImageSlots()
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        timeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        titleSpacerLabel.setContentHuggingPriority(UILayoutPriority(1), for: .horizontal)
        titleSpacerLabel.setContentCompressionResistancePriority(UILayoutPriority(1), for: .horizontal)
        crownView.setContentCompressionResistancePriority(.required, for: .horizontal)
        crownWrapView.setContentCompressionResistancePriority(.required, for: .horizontal)
        // 皇冠在等高容器内居中（容器底边钉基线，中心即 cap 中心）。
        crownWrapView.addSubview(crownView)
        // 置顶图钉固定 15×15（两模式同款，不靠 stack 固有尺寸浮动；可隐藏行内
        // 固定尺寸用 999，免与 stack 的零尺寸约束冲突出警告——同 recipientIconView
        // 首页分支口径，此前漏成 required，顶着 feed 下恒藏 pinRow 的压扁）。
        let pinIconWidth = pinIconView.widthAnchor.constraint(equalToConstant: 15)
        pinIconWidth.priority = UILayoutPriority(999)
        let pinIconHeight = pinIconView.heightAnchor.constraint(equalToConstant: 15)
        pinIconHeight.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([pinIconWidth, pinIconHeight])
        NSLayoutConstraint.activate([
            crownView.centerXAnchor.constraint(equalTo: crownWrapView.centerXAnchor),
            crownView.centerYAnchor.constraint(equalTo: crownWrapView.centerYAnchor),
        ])
        // 天气图标在包内居中（15×15 盒固定，图标在盒内居中；盒不再与
        // timeLabel 等高，天气行高由气温标签字号定）。
        weatherWrapLabel.addSubview(weatherImageView)
        NSLayoutConstraint.activate([
            weatherImageView.centerXAnchor.constraint(equalTo: weatherWrapLabel.centerXAnchor),
            weatherImageView.centerYAnchor.constraint(equalTo: weatherWrapLabel.centerYAnchor),
            weatherImageView.widthAnchor.constraint(equalToConstant: 15),
            weatherImageView.heightAnchor.constraint(equalToConstant: 15),
        ])
        weatherWrapLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        let imageHeight = imagesScrollView.heightAnchor.constraint(equalToConstant: 0)
        imageHeightConstraint = imageHeight
        let emoteHeight = emoteFlowView.heightAnchor.constraint(equalToConstant: 0)
        emoteRowHeightConstraint = emoteHeight
        let headerTop = headerStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 16)
        headerStackTopConstraint = headerTop
        // 110：头像顶约束显式持有，首卡与头行同值跟移（见 updateDiaryStackSpacing）。
        let avatarTop = avatarContainer.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 16)
        avatarTopConstraint = avatarTop
        // 作者行顶对齐约束：初始不激活，只在两行都藏时启用（见 updateDiaryStackSpacing）。
        // 建在此处：titleStack 与 avatarContainer 此时已同属 contentView 层级。
        authorRowTopConstraint = titleStack.topAnchor.constraint(equalTo: avatarContainer.topAnchor)
        // 展示审计 G4-10：标题顶对齐约束（标题在头行栈内且可见时钉标题顶）与
        // 标题零高约束（标题藏时压 0 高，#1443 同款），初始均不激活。
        titleTopConstraint = entryTitleLabel.topAnchor.constraint(equalTo: avatarContainer.topAnchor)
        titleZeroHeightConstraint = entryTitleLabel.heightAnchor.constraint(equalToConstant: 0)
        // 两行零高约束：初始不激活，只在对应行藏时启用（见 updateDiaryStackSpacing）。
        pinRowZeroHeightConstraint = pinRow.heightAnchor.constraint(equalToConstant: 0)
        recipientRowZeroHeightConstraint = recipientRow.heightAnchor.constraint(equalToConstant: 0)
        var extraConstraints: [NSLayoutConstraint] = []
        if cardMode == .profile {
            // 个人主页口径（原 required 约束）。
            extraConstraints.append(recipientIconView.widthAnchor.constraint(equalToConstant: 13))
            extraConstraints.append(recipientIconView.heightAnchor.constraint(equalToConstant: 13))
            extraConstraints.append(crownView.widthAnchor.constraint(equalToConstant: 19))
            extraConstraints.append(crownView.heightAnchor.constraint(equalToConstant: 19))
            extraConstraints.append(crownWrapView.widthAnchor.constraint(equalToConstant: 19))
            extraConstraints.append(crownWrapView.heightAnchor.constraint(equalTo: nameLabel.heightAnchor))
            extraConstraints.append(weatherWrapLabel.widthAnchor.constraint(equalToConstant: 15))
            extraConstraints.append(weatherWrapLabel.heightAnchor.constraint(equalToConstant: 15))
        } else {
            // fixall-cell 8-12：首页收藏与个人页同款 21×21 尺寸约束，
            // 原 2pt 内边距依赖删除（内边距 + 无约束曾使图标框随内容浮动）。
            // 标题行内可隐藏子视图的固定尺寸用 999 优先级，避免与 stack 的
            // 零尺寸约束冲突出警告。
            let recipientIconHeight = recipientIconView.heightAnchor.constraint(equalToConstant: 13)
            recipientIconHeight.priority = UILayoutPriority(999)
            let crownWidth = crownView.widthAnchor.constraint(equalToConstant: 19)
            crownWidth.priority = UILayoutPriority(999)
            let crownWrapWidth = crownWrapView.widthAnchor.constraint(equalToConstant: 19)
            crownWrapWidth.priority = UILayoutPriority(999)
            let crownWrapHeight = crownWrapView.heightAnchor.constraint(equalTo: nameLabel.heightAnchor)
            crownWrapHeight.priority = UILayoutPriority(999)
            extraConstraints.append(crownWrapWidth)
            extraConstraints.append(crownWrapHeight)
            let weatherWidth = weatherWrapLabel.widthAnchor.constraint(equalToConstant: 15)
            weatherWidth.priority = UILayoutPriority(999)
            extraConstraints.append(recipientIconView.widthAnchor.constraint(equalToConstant: 13))
            extraConstraints.append(recipientIconHeight)
            extraConstraints.append(crownWidth)
            extraConstraints.append(crownView.heightAnchor.constraint(equalToConstant: 19))
            extraConstraints.append(weatherWidth)
            let weatherWrapHeight = weatherWrapLabel.heightAnchor.constraint(equalToConstant: 15)
            weatherWrapHeight.priority = UILayoutPriority(999)
            extraConstraints.append(weatherWrapHeight)
        }
        // 批 E 位置行图钉：与详情/时间线同款 13×13。之前没钉尺寸，.fill 行里
        // 图钉框（hugging 250）比文案（251）先吸满多余宽度，scaleAspectFit 把
        // 针居中在拉宽的框里，针落列中、地址贴右缘。位置行按篇目隐藏，固定尺寸
        // 用 999 优先级，免与 stack 的零尺寸约束冲突出警告（同 recipientIconView
        // 首页分支口径）。
        let locationIconWidth = locationIconView.widthAnchor.constraint(equalToConstant: 13)
        locationIconWidth.priority = UILayoutPriority(999)
        let locationIconHeight = locationIconView.heightAnchor.constraint(equalToConstant: 13)
        locationIconHeight.priority = UILayoutPriority(999)
        extraConstraints.append(locationIconWidth)
        extraConstraints.append(locationIconHeight)
        // 地址与天气的间隔固定 4 宽（与栈间距合计 12pt）；隐藏时栈自动压零。
        let locationWeatherSpacerWidth = locationWeatherSpacer.widthAnchor.constraint(equalToConstant: 4)
        locationWeatherSpacerWidth.priority = UILayoutPriority(999)
        extraConstraints.append(locationWeatherSpacerWidth)
        if headerStackTrailingConstraint == nil {
            headerStackTrailingConstraint = headerStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16)
        }
        // 2026-12-10 昵称行清理：feed（日记本/标签列表）无头像昵称行——
        // 头像、作者名、皇冠一次藏掉（cardMode 实例内不变，build 期一次定死即可）；
        // 头行左缘改钉内容左缘 16，正文栈随头行左缘同移；profile 一字不动。
        // 约束按既有口径做 nil 守卫（build 只在 init 走一次，防重复建）。
        if cardMode == .feed {
            avatarContainer.isHidden = true
            nameLabel.isHidden = true
            crownWrapView.isHidden = true
        }
        if headerStackLeadingAvatarConstraint == nil {
            headerStackLeadingAvatarConstraint = headerStack.leadingAnchor.constraint(equalTo: avatarContainer.trailingAnchor, constant: 12)
        }
        if headerStackLeadingNoAvatarConstraint == nil {
            headerStackLeadingNoAvatarConstraint = headerStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16)
        }
        headerStackLeadingAvatarConstraint?.isActive = (cardMode != .feed)
        headerStackLeadingNoAvatarConstraint?.isActive = (cardMode == .feed)
        // 正文栈顶（2026-11-05 日记布局统一）：取头像底与头行底较大者 + 间距。
        // 初始间距按无标题 14 取，configure 经 updateDiaryStackSpacing 按标题显隐重定；
        // 两条 required ≥ 定下限，999 的 = 把栈顶拉回头行底 + 间距（头像更高时该条自动断开）。
        let bodyTopFromAvatar = bodyStack.topAnchor.constraint(greaterThanOrEqualTo: avatarContainer.bottomAnchor, constant: BearySpace.cardInset)
        bodyStackTopFromAvatarConstraint = bodyTopFromAvatar
        let bodyTopFromHeader = bodyStack.topAnchor.constraint(greaterThanOrEqualTo: headerStack.bottomAnchor, constant: 8)
        bodyStackTopFromHeaderConstraint = bodyTopFromHeader
        let bodyTopPin = bodyStack.topAnchor.constraint(equalTo: headerStack.bottomAnchor, constant: 8)
        bodyTopPin.priority = UILayoutPriority(999)
        bodyStackTopPinConstraint = bodyTopPin
        if separatorHeightConstraint == nil {
            separatorHeightConstraint = separatorView.heightAnchor.constraint(equalToConstant: 0.5)
        }
        NSLayoutConstraint.activate([
            avatarTop,
            avatarContainer.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            avatarContainer.widthAnchor.constraint(equalToConstant: 40),
            avatarContainer.heightAnchor.constraint(equalToConstant: 40),
            avatarInitialLabel.centerXAnchor.constraint(equalTo: avatarContainer.centerXAnchor),
            avatarInitialLabel.centerYAnchor.constraint(equalTo: avatarContainer.centerYAnchor),
            avatarImageView.topAnchor.constraint(equalTo: avatarContainer.topAnchor),
            avatarImageView.leadingAnchor.constraint(equalTo: avatarContainer.leadingAnchor),
            avatarImageView.trailingAnchor.constraint(equalTo: avatarContainer.trailingAnchor),
            avatarImageView.bottomAnchor.constraint(equalTo: avatarContainer.bottomAnchor),
            animatedAvatarView.topAnchor.constraint(equalTo: avatarContainer.topAnchor),
            animatedAvatarView.leadingAnchor.constraint(equalTo: avatarContainer.leadingAnchor),
            animatedAvatarView.trailingAnchor.constraint(equalTo: avatarContainer.trailingAnchor),
            animatedAvatarView.bottomAnchor.constraint(equalTo: avatarContainer.bottomAnchor),
            avatarRetryButton.centerXAnchor.constraint(equalTo: avatarContainer.centerXAnchor),
            avatarRetryButton.centerYAnchor.constraint(equalTo: avatarContainer.centerYAnchor),
            avatarRetryButton.widthAnchor.constraint(equalToConstant: 44),
            avatarRetryButton.heightAnchor.constraint(equalToConstant: 44),
            headerTop,
            headerStackTrailingConstraint!,
            // 2026-11-08 正文栈左缘对齐名字列：旧版取 16（与头像同左缘），正文/位置/
            // 操作行全落在头像列下方；改走 headerStack 左缘（头像右 + 12），头像列下方不再有文字。
            // 正文栈内图片、引用、回应行随栈同移，保持一列。
            // 2026-12-10：feed 头行左缘即 16，正文栈随之取 16。
            bodyStack.leadingAnchor.constraint(equalTo: headerStack.leadingAnchor),
            bodyStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            // 日记上锁遮罩：盖标题至正文栈底；四边外扩到内容留白里，圆角只切
            // 空白、不露笔画尖（下扩 8 在底线 17pt 间距内，不糊底线）。
            lockBlurView.topAnchor.constraint(equalTo: entryTitleLabel.topAnchor, constant: -BearySpace.tightGap),
            lockBlurView.leadingAnchor.constraint(equalTo: bodyStack.leadingAnchor, constant: -BearySpace.compactInset),
            lockBlurView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -BearySpace.tightGap),
            lockBlurView.bottomAnchor.constraint(equalTo: bodyStack.bottomAnchor, constant: 8),
            bodyTopFromAvatar,
            bodyTopFromHeader,
            bodyTopPin,
            imageHeight,
            emoteHeight,
            imagesStack.topAnchor.constraint(equalTo: imagesScrollView.contentLayoutGuide.topAnchor),
            imagesStack.bottomAnchor.constraint(equalTo: imagesScrollView.contentLayoutGuide.bottomAnchor),
            imagesStack.leadingAnchor.constraint(equalTo: imagesScrollView.contentLayoutGuide.leadingAnchor),
            imagesStack.trailingAnchor.constraint(equalTo: imagesScrollView.contentLayoutGuide.trailingAnchor),
            imagesStack.heightAnchor.constraint(equalTo: imagesScrollView.frameLayoutGuide.heightAnchor),
            separatorView.topAnchor.constraint(equalTo: bodyStack.bottomAnchor, constant: separatorTopGap),
            separatorView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            separatorView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            separatorHeightConstraint!,
            separatorView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        ] + extraConstraints)
        // imagesScrollView 的高度只由 imageHeightConstraint 驱动（216 有图 / 0 无图）。
        imageHeight.isActive = true
        // 揭示态退后台清账后在屏卡重新糊上（selector 观察者随 dealloc 自动摘）。
        NotificationCenter.default.addObserver(
            self, selector: #selector(lockRevealCleared),
            name: BearyDiaryLock.revealClearedNotification, object: nil)
    }
}
