import UIKit

// O-2 拆分：行/卡片搭建＋buildLayout＋各分区搭建＋同步状态行（自 BearySettingsViewController.swift 纯搬移，零行为变化）

extension BearySettingsViewController {

    // MARK: - 布局

    /// F3：行图标容器（网页 row-icon 口径：36 圆角 12、底色取页面 bg、内 18 灰 svg）。
    /// 图标一律走 BearyIconImages（官方 sprite 渲染的黑色描边 PNG + alwaysTemplate），
    /// 不用 SF Symbol；iconName 为 nil 的行（网页本身无图标的 Plus/ID 卡行）不补图标。
    func makeRowIcon(_ iconName: String) -> UIView {
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.backgroundColor = BearyColors.bg
        container.layer.cornerRadius = BearyCorners.single
        container.clipsToBounds = true
        let imageViewValue = UIImageView()
        imageViewValue.translatesAutoresizingMaskIntoConstraints = false
        imageViewValue.image = BearyIconImages.image(named: iconName, pointSize: 18)
        imageViewValue.tintColor = BearyColors.gray
        imageViewValue.contentMode = .scaleAspectFit
        container.addSubview(imageViewValue)
        NSLayoutConstraint.activate([
            container.widthAnchor.constraint(equalToConstant: 36),
            container.heightAnchor.constraint(equalToConstant: 36),
            imageViewValue.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            imageViewValue.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            imageViewValue.widthAnchor.constraint(equalToConstant: 18),
            imageViewValue.heightAnchor.constraint(equalToConstant: 18),
        ])
        return container
    }

    // 第十轮审计文案 a：可点行删「查看」二字——行标题＋行尾箭头已表达可进入。
    // detailLabel 传 nil 时不占位；showChevron 时行尾补官方右箭头（与 Plus
    // 入口行同款：spacer 吸剩余宽度、箭头顶到行尾）。
    func makeRow(title: String, detailLabel: UILabel? = nil, iconName: String? = nil, showChevron: Bool = false) -> UIStackView {
        let titleLabelValue = BearySettingsUI.makeLabel(font: BearyDynamicType.smallBodyFont(), color: BearyColors.ink)
        titleLabelValue.text = title
        // P1-7：行正文标题与行尾辅助文案均可多行，行高由栈自动撑开。
        titleLabelValue.numberOfLines = 0
        if let detailLabel = detailLabel {
            detailLabel.numberOfLines = 0
            detailLabel.textAlignment = .right
        }
        titleLabelValue.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        var parts: [UIView] = []
        if let icon = iconName {
            parts.append(makeRowIcon(icon))
        }
        parts.append(titleLabelValue)
        if let detailLabel = detailLabel {
            parts.append(detailLabel)
        }
        if showChevron {
            parts.append(makeRowSpacer())
            parts.append(makeRowChevron())
        }
        let row = UIStackView(arrangedSubviews: parts)
        row.translatesAutoresizingMaskIntoConstraints = false
        row.axis = .horizontal
        row.spacing = BearySpace.md
        row.alignment = .center
        return row
    }

    func makeCardView() -> UIView {
        let card = UIView()
        card.translatesAutoresizingMaskIntoConstraints = false
        // 卡片底色走 surface1（页上卡片层；2026-11-07 微明度定版：1px 外框已去掉）。
        card.backgroundColor = BearyColors.surface1
        card.layer.borderWidth = 0
        card.layer.cornerRadius = BearyCorners.single
        card.clipsToBounds = true
        return card
    }

    func makeCard(_ inner: UIStackView) -> UIView {
        let card = makeCardView()
        inner.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.topAnchor.constraint(equalTo: card.topAnchor, constant: 16),
            inner.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            inner.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            inner.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16),
        ])
        return card
    }

    func makeDisclosureCard(title: String, rows: [UIView]) -> SettingsDisclosure {
        let card = makeCardView()
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 0
        stack.alignment = .fill
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.topAnchor),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor),
        ])
        // 标题行：组标题 + 吸宽 spacer + 下箭头，可点区域盖满整行留白。
        let titleLabelValue = BearySettingsUI.makeSectionTitle(title)
        titleLabelValue.translatesAutoresizingMaskIntoConstraints = false
        let chevron = UIImageView(image: BearyIconImages.image(named: "icon_chevron_down", pointSize: 16))
        chevron.translatesAutoresizingMaskIntoConstraints = false
        chevron.tintColor = BearyColors.gray
        chevron.contentMode = .scaleAspectFit
        NSLayoutConstraint.activate([
            chevron.widthAnchor.constraint(equalToConstant: 16),
            chevron.heightAnchor.constraint(equalToConstant: 16),
        ])
        let headerContent = UIStackView(arrangedSubviews: [titleLabelValue, makeRowSpacer(), chevron])
        headerContent.translatesAutoresizingMaskIntoConstraints = false
        headerContent.axis = .horizontal
        headerContent.spacing = BearySpace.md
        headerContent.alignment = .center
        let headerWrap = UIView()
        headerWrap.translatesAutoresizingMaskIntoConstraints = false
        headerWrap.addSubview(headerContent)
        let headerButton = UIButton(type: .custom)
        headerButton.translatesAutoresizingMaskIntoConstraints = false
        headerButton.accessibilityLabel = title
        headerButton.accessibilityValue = "已收起"
        headerWrap.addSubview(headerButton)
        headerWrap.bearyAddRowPressFeedback()
        NSLayoutConstraint.activate([
            headerContent.topAnchor.constraint(equalTo: headerWrap.topAnchor, constant: 14),
            headerContent.leadingAnchor.constraint(equalTo: headerWrap.leadingAnchor, constant: 16),
            headerContent.trailingAnchor.constraint(equalTo: headerWrap.trailingAnchor, constant: -16),
            headerContent.bottomAnchor.constraint(equalTo: headerWrap.bottomAnchor, constant: -14),
            headerButton.topAnchor.constraint(equalTo: headerWrap.topAnchor),
            headerButton.leadingAnchor.constraint(equalTo: headerWrap.leadingAnchor),
            headerButton.trailingAnchor.constraint(equalTo: headerWrap.trailingAnchor),
            headerButton.bottomAnchor.constraint(equalTo: headerWrap.bottomAnchor),
        ])
        stack.addArrangedSubview(headerWrap)
        // 体：首位是标题行与体之间的分隔线，随体一并显隐，收起时不留 stray 线。
        let bodyStack = UIStackView()
        bodyStack.translatesAutoresizingMaskIntoConstraints = false
        bodyStack.axis = .vertical
        bodyStack.spacing = 0
        bodyStack.alignment = .fill
        bodyStack.isHidden = true
        let headerSeparator = UIView()
        headerSeparator.translatesAutoresizingMaskIntoConstraints = false
        headerSeparator.backgroundColor = BearyColors.line
        NSLayoutConstraint.activate([
            headerSeparator.heightAnchor.constraint(equalToConstant: 0.5),
        ])
        bodyStack.addArrangedSubview(headerSeparator)
        var wrappers: [UIView] = []
        var separators: [UIView] = []
        for (index, row) in rows.enumerated() {
            if index > 0 {
                let separator = UIView()
                separator.translatesAutoresizingMaskIntoConstraints = false
                separator.backgroundColor = BearyColors.line
                NSLayoutConstraint.activate([
                    separator.heightAnchor.constraint(equalToConstant: 0.5),
                ])
                bodyStack.addArrangedSubview(separator)
                separators.append(separator)
            }
            let wrap = UIView()
            wrap.translatesAutoresizingMaskIntoConstraints = false
            row.translatesAutoresizingMaskIntoConstraints = false
            wrap.addSubview(row)
            NSLayoutConstraint.activate([
                row.topAnchor.constraint(equalTo: wrap.topAnchor, constant: 14),
                row.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 16),
                row.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -16),
                row.bottomAnchor.constraint(equalTo: wrap.bottomAnchor, constant: -14),
            ])
            // 与 makeGroupCard 同款：整行覆盖钮改钉包容器四边。
            let coverButtons = row.subviews.compactMap { $0 as? UIButton }.filter { button in
                let edgeAttrs: [NSLayoutConstraint.Attribute] = [.top, .leading, .trailing, .bottom]
                return edgeAttrs.allSatisfy { attr in
                    row.constraints.contains { c in
                        (c.firstItem as? UIButton) === button && c.firstAttribute == attr
                            && (c.secondItem as? UIView) === row && c.constant == 0
                    }
                }
            }
            if coverButtons.count == 1, let button = coverButtons.first {
                NSLayoutConstraint.deactivate(row.constraints.filter { ($0.firstItem as? UIButton) === button || ($0.secondItem as? UIButton) === button })
                wrap.addSubview(button)
                NSLayoutConstraint.activate([
                    button.topAnchor.constraint(equalTo: wrap.topAnchor),
                    button.leadingAnchor.constraint(equalTo: wrap.leadingAnchor),
                    button.trailingAnchor.constraint(equalTo: wrap.trailingAnchor),
                    button.bottomAnchor.constraint(equalTo: wrap.bottomAnchor),
                ])
            }
            bodyStack.addArrangedSubview(wrap)
            wrappers.append(wrap)
        }
        stack.addArrangedSubview(bodyStack)
        return SettingsDisclosure(card: card, headerButton: headerButton, bodyStack: bodyStack, bodyWrappers: wrappers, bodySeparators: separators, chevron: chevron)
    }

    /// 视觉批：折叠翻转——体显隐 + 箭头旋转 π（通知卡 setChevronExpanded
    /// 同款）同在局部状态 0.18s 内完成；减动效时直落终态（BearyMotion 门控）。
    func setDisclosureExpanded(_ disclosure: SettingsDisclosure, _ expanded: Bool, animated: Bool) {
        disclosure.isExpanded = expanded
        disclosure.headerButton.accessibilityValue = expanded ? "已展开" : "已收起"
        let apply = {
            disclosure.bodyStack.isHidden = !expanded
            disclosure.chevron.transform = expanded ? CGAffineTransform(rotationAngle: CGFloat.pi) : CGAffineTransform.identity
        }
        guard animated, BearyMotion.animated(true) else {
            apply()
            view.layoutIfNeeded()
            return
        }
        UIView.animate(withDuration: BearyMotion.localStateDuration, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction], animations: {
            apply()
            self.view.layoutIfNeeded()
        })
    }

    @objc func diagDisclosureTapped() {
        guard let disclosure = diagDisclosure else { return }
        setDisclosureExpanded(disclosure, !disclosure.isExpanded, animated: true)
    }

    @objc func accountDisclosureTapped() {
        guard let disclosure = accountDisclosure else { return }
        setDisclosureExpanded(disclosure, !disclosure.isExpanded, animated: true)
    }

    func buildLayout() {
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.setTitle(nil, for: .normal)
        closeButton.setImage(BearyIconImages.image(named: "icon_back", pointSize: 24), for: .normal)
        closeButton.tintColor = BearyColors.ink
        closeButton.accessibilityLabel = "返回"
        closeButton.addTarget(self, action: #selector(closeButtonTapped), for: .touchUpInside)
        closeButton.bearyAddPressFeedback()
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = BearyDynamicType.pageTitleFont()
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.ink
        titleLabel.textAlignment = .center
        titleLabel.text = "设置"

        let topBar = UIView()
        topBar.translatesAutoresizingMaskIntoConstraints = false
        topBar.addSubview(closeButton)
        topBar.addSubview(titleLabel)
        // 顶栏高内容等式（标题高 + 上下各 6pt，750 优先级）：常规字号
        // 标题约 20pt → 等式要 32pt，下界 44 接管，栏高 44；最大无障碍
        // 字号标题约 51pt → 栏高约 63pt，标题不裁切。旧 [44, 88] 自由
        // 区间无锚：竖向链里 scrollView 没有固有高度，solver 把区间解到
        // 上界 88（r7 13-settings.png 实测标题中心 106pt、首卡 162pt）。
        // 88 上界保留作兜底（115 守卫原意），常规与最大档都碰不到它。
        let topBarContentHeight = topBar.heightAnchor.constraint(equalTo: titleLabel.heightAnchor, constant: 12)
        topBarContentHeight.priority = .defaultHigh
        NSLayoutConstraint.activate([
            topBar.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            topBarContentHeight,
            topBar.heightAnchor.constraint(lessThanOrEqualToConstant: 88),
            closeButton.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 0),
            closeButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            // 返回钮帧 44×44（图标保持 24 居中，与 BearyTopBar 同规格；
            // 此前只靠 BearyHit44Button 扩触摸、帧只有 24，VoiceOver
            // 焦点框也只有 24）。顶栏下界 44 恰好容下，不再给钮加上下
            // 6pt 不等式，否则顶栏会被撑到 56。
            closeButton.widthAnchor.constraint(equalToConstant: 44),
            closeButton.heightAnchor.constraint(equalToConstant: 44),
            titleLabel.centerXAnchor.constraint(equalTo: topBar.centerXAnchor),
            titleLabel.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            titleLabel.topAnchor.constraint(greaterThanOrEqualTo: topBar.topAnchor, constant: 6),
            titleLabel.bottomAnchor.constraint(lessThanOrEqualTo: topBar.bottomAnchor, constant: -6),
        ])

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        // 116 后扫查：与广场/个人页同口径——关掉 delaysContentTouches，滚动容器里的点按立即响应，不等滚动判定。
        scrollView.delaysContentTouches = false
        // 设置页底补画面（2026-11-29）：滚动容器贴边到底，不留安全区黑带——
        // contentInsetAdjustmentBehavior = .never，否则系统会自动在底部补 34pt
        // 安全区 inset，内容滚到底仍停在安全区顶、黑带还在。顶部不受影响：
        // 容器顶接在顶栏底下，本就不在顶部安全区里。
        scrollView.contentInsetAdjustmentBehavior = .never
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.axis = .vertical
        contentStack.spacing = BearySpace.xl
        contentStack.alignment = .fill
        view.addSubview(topBar)
        view.addSubview(scrollView)
        scrollView.addSubview(contentStack)
        // 审计第 1 项：主页顶栏与内容列同宽居中，宽度由 updateColumnWidth
        // 经 columnWidth(forViewWidth:) 统一算出（≥821pt 时 600、其余屏宽 −32），
        // 不再用 view − 40（priority 750）+ ≤600（必需）两约束协商——后者在
        // 641…820pt 区间会把顶栏卡在 600pt、与正文列错开。左右 ≥16 不等式保留作兜底
        // （与 w−32 居中时边距 16 一致，不再冲突）。
        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            topBar.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            topBar.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 16),
            topBar.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -16),
            scrollView.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            // 设置页底补画面（2026-11-29）：容器底接 superview 底（edge-to-edge），
            // 内容可以滑到小横条下面；任何滚动位置卡片都铺到屏底边。
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            contentStack.topAnchor.constraint(equalTo: scrollView.topAnchor, constant: 12),
            contentStack.centerXAnchor.constraint(equalTo: scrollView.frameLayoutGuide.centerXAnchor),
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: scrollView.leadingAnchor, constant: 16),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: scrollView.trailingAnchor, constant: -16),
            // 底内边距 20→12：滚到底时脚注 wrap 底边落在 874−12＝862pt，链接行
            // 再减自身 8pt 底边距、底边在 854pt，小横条（861–866pt）上方 7pt。
            contentStack.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: -12),
        ])
        contentColumnWidth = contentStack.widthAnchor.constraint(equalToConstant: 0)
        contentColumnWidth?.isActive = true
        topBarColumnWidth = topBar.widthAnchor.constraint(equalToConstant: 0)
        topBarColumnWidth?.isActive = true
        updateColumnWidth()

        loadingView.translatesAutoresizingMaskIntoConstraints = false
        // 栈内固有尺寸与旧 medium 圈一致（20pt 图）。
        loadingView.image = BearyIconImages.image(named: "icon_refresh", pointSize: 20)
        // P1-7：失败辅助文案走统一状态视图（回收站失败态同款组件；无图标行，
        // 标题＋紧凑描边重试钮，动作复用 retryButtonTapped = loadAll）。
        failureStateView.translatesAutoresizingMaskIntoConstraints = false
        failureStateView.configure(kind: .error, title: "加载失败", subtitle: nil, iconName: nil, actionTitle: "重试", onAction: { [weak self] in self?.retryButtonTapped() })
        failureStateView.isHidden = true

        // P1-7：登录提示辅助文案走动态字体。
        loginHintLabel.font = BearyDynamicType.buttonRegularFont()
        loginHintLabel.adjustsFontForContentSizeCategory = true
        loginHintLabel.textColor = BearyColors.gray
        loginHintLabel.numberOfLines = 0
        loginHintLabel.textAlignment = .center
        loginHintLabel.text = BearyRepeatedCopy.loginRequired
        loginButton.setTitle("去登录", for: .normal)
        loginButton.setTitleColor(BearyColors.ink, for: .normal)
        loginButton.titleLabel?.font = BearyDynamicType.smallActionFont()
        loginButton.titleLabel?.adjustsFontForContentSizeCategory = true
        loginButton.addTarget(self, action: #selector(loginButtonTapped), for: .touchUpInside)
        loginButton.bearyAddPressFeedback()
        loginWrap.translatesAutoresizingMaskIntoConstraints = false
        loginWrap.axis = .vertical
        loginWrap.spacing = BearySpace.md
        loginWrap.alignment = .center
        loginWrap.addArrangedSubview(loginHintLabel)
        loginWrap.addArrangedSubview(loginButton)
        loginWrap.isHidden = true


        // 2026-11-19 七组版（从上往下）：通用 → 个性化 → 存储与数据 →
        // Plus 会员 → 隐私与安全 → 反馈与建议 → 账号；页脚版本号＋隐私／协议链接。

        generalNotifyWrap.translatesAutoresizingMaskIntoConstraints = false
        generalNotifyWrap.axis = .vertical
        generalNotifyWrap.spacing = BearySpace.xl
        generalNotifyWrap.alignment = .fill
        buildGeneralSection()

        personalizeWrap.translatesAutoresizingMaskIntoConstraints = false
        personalizeWrap.axis = .vertical
        personalizeWrap.spacing = BearySpace.xl
        personalizeWrap.alignment = .fill
        buildPersonalizeSection()

        storageDataWrap.translatesAutoresizingMaskIntoConstraints = false
        storageDataWrap.axis = .vertical
        storageDataWrap.spacing = BearySpace.xl
        storageDataWrap.alignment = .fill
        buildStorageDataSection()

        plusWrap.translatesAutoresizingMaskIntoConstraints = false
        plusWrap.axis = .vertical
        plusWrap.spacing = BearySpace.xl
        plusWrap.alignment = .fill
        plusWrap.isHidden = true
        buildPlusSection()

        accountSecurityWrap.translatesAutoresizingMaskIntoConstraints = false
        accountSecurityWrap.axis = .vertical
        accountSecurityWrap.spacing = BearySpace.xl
        accountSecurityWrap.alignment = .fill
        accountSecurityWrap.isHidden = true
        buildPrivacySecuritySection()

        dataFeedbackWrap.translatesAutoresizingMaskIntoConstraints = false
        dataFeedbackWrap.axis = .vertical
        dataFeedbackWrap.spacing = BearySpace.xl
        dataFeedbackWrap.alignment = .fill
        buildDataFeedbackSection()

        aboutWrap.translatesAutoresizingMaskIntoConstraints = false
        aboutWrap.axis = .vertical
        aboutWrap.spacing = BearySpace.xl
        aboutWrap.alignment = .fill
        buildAboutSection()

        buildAccountActionSection()
        buildVersionFooter()

        contentStack.addArrangedSubview(loadingView)
        contentStack.addArrangedSubview(failureStateView)
        // Plus 入口在设置页最顶部（2026-12-11 Li 定）：一行「Plus」带皇冠。
        contentStack.addArrangedSubview(plusWrap)
        contentStack.addArrangedSubview(loginWrap)
        contentStack.addArrangedSubview(generalNotifyWrap)
        contentStack.addArrangedSubview(personalizeWrap)
        contentStack.addArrangedSubview(storageDataWrap)
        contentStack.addArrangedSubview(accountSecurityWrap)
        contentStack.addArrangedSubview(dataFeedbackWrap)
        contentStack.addArrangedSubview(accountActionWrap)
        contentStack.addArrangedSubview(aboutWrap)
        contentStack.addArrangedSubview(versionFooterWrap)
        // 2026-10-29 第 10 项：版本只留页底脚注一处（通用组版本行已删，
        // 见 buildGeneralSection；同值同格式，避免同一页出现两个版本号）。

        // toast 已委托 B 批统一 BearyToast（见 showToast），此处不再建常驻容器。
    }

    /// 2026-11-19 七组版：Plus 会员卡只留入口行一行；点入口进 Plus 页，
    /// 页内是来源明细（见 BearyPlusPageViewController）。当前状态行、
    /// 专属会员行、Plus 更多折叠全删。
    func buildPlusSection() {
        // P1-7：Plus 组行尾辅助文案走动态字体。
        plusEntryLabel.font = BearyDynamicType.buttonRegularFont()
        plusEntryLabel.adjustsFontForContentSizeCategory = true
        plusEntryLabel.textColor = BearyColors.gray
        plusEntryLabel.numberOfLines = 0
        plusEntryLabel.textAlignment = .right
        // Plus 页入口行：标题“Plus”＋行尾状态（未开通／到期日／
        // 永久有效），点按进 Plus 展示页；到期日只留 Plus 组（全修 3-2）。
        let plusEntryTitle = BearySettingsUI.makeLabel(font: BearyDynamicType.smallBodyFont(), color: BearyColors.ink)
        plusEntryTitle.text = "Plus"
        plusEntryTitle.numberOfLines = 0
        plusEntryTitle.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        let plusCrown = UIImageView(image: UIImage(named: "crown"))
        plusCrown.translatesAutoresizingMaskIntoConstraints = false
        plusCrown.contentMode = .scaleAspectFit
        plusCrown.isAccessibilityElement = false
        NSLayoutConstraint.activate([
            plusCrown.widthAnchor.constraint(equalToConstant: 20),
            plusCrown.heightAnchor.constraint(equalToConstant: 20),
        ])
        let plusEntryContent = UIStackView(arrangedSubviews: [plusCrown, plusEntryTitle, makeRowSpacer(), plusEntryLabel, makeRowChevron()])
        plusEntryContent.translatesAutoresizingMaskIntoConstraints = false
        plusEntryContent.axis = .horizontal
        plusEntryContent.spacing = BearySpace.md
        plusEntryContent.alignment = .center
        let plusEntryButton = UIButton(type: .custom)
        plusEntryButton.accessibilityLabel = "Plus 会员"
        plusEntryButton.accessibilityValue = plusEntryLabel.text
        plusEntryRowButton = plusEntryButton
        plusEntryButton.addTarget(self, action: #selector(openPlusPage), for: .touchUpInside)
        let plusEntryRow = makeSettingsTappableRow(content: plusEntryContent, button: plusEntryButton)
        // F4：标题入卡内（网页 Plus 会员 group-title 口径）；Plus 组网页行本身无图标，不补。
        let plusGroup = BearySettingsUI.makeGroupCard(title: nil, rows: [plusEntryRow])
        plusWrap.addArrangedSubview(plusGroup.card)
    }

    /// 2026-11-19 七组版：存储与数据卡——管理存储／数据用量，各点进新页面。
    /// 管理存储页顶部“已使用 / 总容量”＋彩色存储条＋图例，下面带真实大小的
    /// 四行＋红色“清除缓存”；数据用量页是上传画质／自动播放实况。
    func buildStorageDataSection() {
        let storageContent = makeRow(title: "管理存储", iconName: "icon_device", showChevron: true)
        let storageButton = UIButton(type: .custom)
        storageButton.accessibilityLabel = "管理存储"
        storageButton.addTarget(self, action: #selector(openStorageSettingsPage), for: .touchUpInside)
        let dataUsageContent = makeRow(title: "数据用量", iconName: "icon_chart", showChevron: true)
        let dataUsageButton = UIButton(type: .custom)
        dataUsageButton.accessibilityLabel = "数据用量"
        dataUsageButton.addTarget(self, action: #selector(openDataUsageSettingsPage), for: .touchUpInside)
        // 同步行：同步状态＋局域网同步合成一行（2026-12-11 Li 定），行尾实时
        // 同步状态，点按进同步子页（同步状态／局域网同步两个入口；WebDAV 入口
        // 由 #3216 跟进支补）；重试走数据状态详情页里的“重新同步”钮，本行不另做重试。
        syncStatusDetailLabel.font = BearyDynamicType.buttonRegularFont()
        syncStatusDetailLabel.adjustsFontForContentSizeCategory = true
        syncStatusDetailLabel.textColor = BearyColors.gray
        syncStatusDetailLabel.numberOfLines = 0
        syncStatusDetailLabel.textAlignment = .right
        let syncContent = makeRow(title: NSLocalizedString("settings.sync.title", comment: ""), detailLabel: syncStatusDetailLabel, iconName: "icon_refresh", showChevron: true)
        let syncButton = UIButton(type: .custom)
        syncButton.accessibilityLabel = NSLocalizedString("settings.sync.title", comment: "")
        syncRowButton = syncButton
        syncButton.addTarget(self, action: #selector(openSyncSettingsPage), for: .touchUpInside)
        // WebDAV 同步：同步行之下（图标走官方包现成的 icon_cloud）。
        let webdavContent = makeRow(title: NSLocalizedString("settings.webdav_sync.title", comment: ""), iconName: "icon_cloud", showChevron: true)
        let webdavButton = UIButton(type: .custom)
        webdavButton.accessibilityLabel = NSLocalizedString("settings.webdav_sync.title", comment: "")
        webdavButton.addTarget(self, action: #selector(openWebDAVSettingsPage), for: .touchUpInside)
        // Markdown 导出：只读本地日记打包 zip 分享，不走登录、不走服务端；
        // 与 JSON 导出（账号更多里）不同，本行在恒可见的存储与数据组。
        markdownExportDetailLabel.font = BearyDynamicType.buttonRegularFont()
        markdownExportDetailLabel.adjustsFontForContentSizeCategory = true
        markdownExportDetailLabel.textColor = BearyColors.gray
        markdownExportDetailLabel.numberOfLines = 0
        markdownExportDetailLabel.textAlignment = .right
        let markdownExportContent = makeRow(title: NSLocalizedString("settings.markdown_export.title", comment: ""), detailLabel: markdownExportDetailLabel, iconName: "icon_download")
        markdownExportButton.accessibilityLabel = NSLocalizedString("settings.markdown_export.title", comment: "")
        markdownExportButton.addTarget(self, action: #selector(exportMarkdownButtonTapped), for: .touchUpInside)
        // 日记导入：Markdown 导出行之下，图标走官方包现成的 icon_upload。
        diaryImportDetailLabel.font = BearyDynamicType.buttonRegularFont()
        diaryImportDetailLabel.adjustsFontForContentSizeCategory = true
        diaryImportDetailLabel.textColor = BearyColors.gray
        diaryImportDetailLabel.numberOfLines = 0
        diaryImportDetailLabel.textAlignment = .right
        let diaryImportContent = makeRow(title: NSLocalizedString("settings.import.title", comment: ""), detailLabel: diaryImportDetailLabel, iconName: "icon_upload")
        diaryImportButton.accessibilityLabel = NSLocalizedString("settings.import.title", comment: "")
        diaryImportButton.addTarget(self, action: #selector(importDiaryButtonTapped), for: .touchUpInside)
        // 修复数据：数据组最后一行（2026-12-12 Li 定，预览
        // settings-repair-data-preview-1212.png）；标题下副文案说明用途，
        // 图标走官方包现成的 icon_file_check；点按直接进修复页开始，
        // 不弹确认，修复中不可重复点（见 openRepairDataPage）。
        let repairTitleLabel = BearySettingsUI.makeLabel(font: BearyDynamicType.smallBodyFont(), color: BearyColors.ink, lines: 0)
        repairTitleLabel.text = NSLocalizedString("settings.repair.title", comment: "")
        let repairSubtitleLabel = BearySettingsUI.makeLabel(font: BearyDynamicType.captionFont(), color: BearyColors.gray, lines: 0)
        repairSubtitleLabel.text = NSLocalizedString("settings.repair.subtitle", comment: "")
        let repairTextStack = UIStackView(arrangedSubviews: [repairTitleLabel, repairSubtitleLabel])
        repairTextStack.translatesAutoresizingMaskIntoConstraints = false
        repairTextStack.axis = .vertical
        repairTextStack.spacing = BearySpace.xs
        repairTextStack.alignment = .fill
        let repairContent = UIStackView(arrangedSubviews: [makeRowIcon("icon_file_check"), repairTextStack, makeRowSpacer(), makeRowChevron()])
        repairContent.translatesAutoresizingMaskIntoConstraints = false
        repairContent.axis = .horizontal
        repairContent.spacing = BearySpace.md
        repairContent.alignment = .center
        repairDataButton.accessibilityLabel = NSLocalizedString("settings.repair.title", comment: "")
        repairDataButton.addTarget(self, action: #selector(openRepairDataPage), for: .touchUpInside)
        let group = BearySettingsUI.makeGroupCard(title: "存储与数据", rows: [
            makeSettingsTappableRow(content: storageContent, button: storageButton),
            makeSettingsTappableRow(content: dataUsageContent, button: dataUsageButton),
            makeSettingsTappableRow(content: syncContent, button: syncButton),
            makeSettingsTappableRow(content: webdavContent, button: webdavButton),
            makeSettingsTappableRow(content: markdownExportContent, button: markdownExportButton),
            makeSettingsTappableRow(content: diaryImportContent, button: diaryImportButton),
            makeSettingsTappableRow(content: repairContent, button: repairDataButton),
        ])
        storageDataWrap.addArrangedSubview(group.card)
    }

    @objc func openStorageSettingsPage() {
        let vc = BearyStorageSettingsViewController()
        vc.modalPresentationStyle = .fullScreen
        vc.transitioningDelegate = SceneDelegate.chrome?.fadeRiseTransitionDelegate
        presentSettingsPage(vc)
    }

    @objc func openDataUsageSettingsPage() {
        let vc = BearyDataUsageSettingsViewController()
        vc.modalPresentationStyle = .fullScreen
        vc.transitioningDelegate = SceneDelegate.chrome?.fadeRiseTransitionDelegate
        presentSettingsPage(vc)
    }

    /// 同步行点按：进同步子页（BearySyncSettingsViewController，同步状态／
    /// 局域网同步两个入口；WebDAV 入口由 #3216 跟进支补）。
    @objc func openSyncSettingsPage() {
        let vc = BearySyncSettingsViewController()
        vc.modalPresentationStyle = .fullScreen
        vc.transitioningDelegate = SceneDelegate.chrome?.fadeRiseTransitionDelegate
        presentSettingsPage(vc)
    }

    @objc func openWebDAVSettingsPage() {
        let vc = BearyWebDAVSyncViewController()
        presentSettingsPage(vc)
    }

    /// 修复数据行点按：直接进修复页开始（不弹确认）；修复在途时
    /// 不接重复点按，修完（onFinished）才解锁——修复页中途返回
    /// 设置页，行仍保持禁用直到修完。
    @objc func openRepairDataPage() {
        guard !isRepairingData else { return }
        isRepairingData = true
        repairDataButton.isEnabled = false
        let vc = BearyRepairDataViewController()
        vc.onFinished = { [weak self] in
            self?.isRepairingData = false
            self?.repairDataButton.isEnabled = true
        }
        presentSettingsPage(vc)
    }

    /// 同步状态行刷新（存储与数据组）：行尾只显当前同步状态，不撒谎——
    /// 同步中显“正在同步…”，失败显失败腿（日记／回收站），已同步显
    /// “已同步 · iCloud · 上次同步 …”（有路名时插路名；上次时间后台读盘，
    /// 读不到只显状态＋路名）；从未同步过显“使用本地内容”。有发布后补拉
    /// 待办的天数时后缀“N 天待同步”（pendingRefetchDayKeys，本启动的日记
    /// 同步待办）。触发：进页（viewWillAppear）、状态变迁广播、待办变迁
    /// 广播、切号。
    func refreshSyncStatusRow() {
        let sync = BearyEntrySync.shared
        let state = sync.currentSyncState
        if state != .synced {
            syncStatusLastSyncDate = nil
        }
        syncStatusDetailLabel.text = syncStatusText(state: state, lastSync: syncStatusLastSyncDate, pendingDays: sync.pendingRefetchDayKeys.count, failedLegs: sync.currentFailedLegTitles, road: sync.currentRoadKind)
        syncRowButton?.accessibilityValue = syncStatusDetailLabel.text
        guard state == .synced, syncStatusLastSyncDate == nil else { return }
        sync.lastCombinedSyncDate { [weak self] lastSync in
            guard let self = self, let lastSync = lastSync else { return }
            // 旧回包守卫：回包时已离开已同步态即丢弃，不覆盖失败／同步中。
            guard BearyEntrySync.shared.currentSyncState == .synced else { return }
            self.syncStatusLastSyncDate = lastSync
            self.syncStatusDetailLabel.text = self.syncStatusText(state: .synced, lastSync: lastSync, pendingDays: BearyEntrySync.shared.pendingRefetchDayKeys.count, failedLegs: BearyEntrySync.shared.currentFailedLegTitles, road: BearyEntrySync.shared.currentRoadKind)
            self.syncRowButton?.accessibilityValue = self.syncStatusDetailLabel.text
        }
    }

    /// 同步状态行尾文案（纯组合，不读盘）：状态文案＋（已同步时）路名＋
    /// 上次同步时间＋（有待办天数时）待同步天数。失败腿为空时只显状态，
    /// 不拼空腿名；本地路／云端路无路名（只显状态）。
    func syncStatusText(state: BearySyncState, lastSync: Date?, pendingDays: Int, failedLegs: [String], road: BearySyncTransportKind) -> String {
        let base: String
        switch state {
        case .syncing:
            base = NSLocalizedString("settings.sync_status.syncing", comment: "")
        case .failed:
            let legs = failedLegs.joined(separator: "、")
            if legs.isEmpty {
                base = state.displayText
            } else {
                base = String(format: NSLocalizedString("settings.sync_status.failed", comment: ""), legs)
            }
        case .synced:
            let roadName: String? = {
                switch road {
                case .webdav: return NSLocalizedString("settings.sync_status.road_webdav", comment: "")
                case .iCloud: return NSLocalizedString("settings.sync_status.road_icloud", comment: "")
                case .lan: return NSLocalizedString("settings.sync_status.road_lan", comment: "")
                default: return nil
                }
            }()
            if let lastSync = lastSync {
                let time = BearyText.monthDayHourMinuteFormatter.string(from: lastSync)
                if let roadName {
                    base = String(format: NSLocalizedString("settings.data_status.diary_last_sync_with_road", comment: ""), state.displayText, roadName, time)
                } else {
                    base = String(format: NSLocalizedString("settings.data_status.diary_last_sync", comment: ""), state.displayText, time)
                }
            } else if let roadName {
                base = state.displayText + " · " + roadName
            } else {
                base = state.displayText
            }
        case .usingLocal:
            base = state.displayText
        }
        guard pendingDays > 0 else { return base }
        return base + " · " + String(format: NSLocalizedString("settings.sync_status.pending_days", comment: ""), pendingDays)
    }

    /// 同步状态变迁／待办变迁广播：行尾状态实时跟进（失败不弹提示，
    /// 只改行尾文案；重试由点按触发）。
    @objc func handleSyncStateChanged(_ notification: Notification) {
        refreshSyncStatusRow()
    }

    /// 2026-11-19 七组版：隐私与安全（账号与安全＋隐私合并，组名就叫隐私与安全）。
    /// 卡里两行“隐私”和“安全”，各点进新页面（见 BearyPrivacySettingsViewController /
    /// BearySecuritySettingsViewController）。旧安全组内行（邮箱验证码登录、
    /// 登录设备、生物识别锁、隐私遮罩、退出其他设备）全移到子页；
    /// 导出行改在账号卡内建（见 buildAccountActionSection）。
    func buildPrivacySecuritySection() {
        let privacyContent = makeRow(title: "隐私", iconName: "icon_shield", showChevron: true)
        let privacyButton = UIButton(type: .custom)
        privacyButton.accessibilityLabel = "隐私"
        privacyButton.addTarget(self, action: #selector(openPrivacySettingsPage), for: .touchUpInside)
        let securityContent = makeRow(title: "安全", iconName: "icon_key", showChevron: true)
        let securityButton = UIButton(type: .custom)
        securityButton.accessibilityLabel = "安全"
        securityButton.addTarget(self, action: #selector(openSecuritySettingsPage), for: .touchUpInside)
        let group = BearySettingsUI.makeGroupCard(title: "隐私与安全", rows: [
            makeSettingsTappableRow(content: privacyContent, button: privacyButton),
            makeSettingsTappableRow(content: securityContent, button: securityButton),
        ])
        accountSecurityWrap.addArrangedSubview(group.card)
    }

    /// 关于：只留「致谢」一行，点进致谢页（见 BearyAcknowledgementsViewController）。
    func buildAboutSection() {
        let acknowledgementsContent = makeRow(title: NSLocalizedString("settings.acknowledgements.title", comment: ""), iconName: "icon_info", showChevron: true)
        let acknowledgementsButton = UIButton(type: .custom)
        acknowledgementsButton.accessibilityLabel = NSLocalizedString("settings.acknowledgements.title", comment: "")
        acknowledgementsButton.addTarget(self, action: #selector(acknowledgementsRowTapped), for: .touchUpInside)
        let group = BearySettingsUI.makeGroupCard(title: NSLocalizedString("settings.about.title", comment: ""), rows: [
            makeSettingsTappableRow(content: acknowledgementsContent, button: acknowledgementsButton),
        ])
        aboutWrap.addArrangedSubview(group.card)
    }

    @objc func acknowledgementsRowTapped() {
        let vc = BearyAcknowledgementsViewController()
        vc.modalPresentationStyle = .fullScreen
        vc.transitioningDelegate = SceneDelegate.chrome?.fadeRiseTransitionDelegate
        presentSettingsPage(vc)
    }

    /// 隐私子页：隐私遮罩、自动获取定位、自动获取天气。
    @objc func openPrivacySettingsPage() {
        let vc = BearyPrivacySettingsViewController()
        vc.modalPresentationStyle = .fullScreen
        vc.transitioningDelegate = SceneDelegate.chrome?.fadeRiseTransitionDelegate
        presentSettingsPage(vc)
    }

    /// 安全子页：邮箱验证码登录、登录设备、生物识别锁。
    /// 登录设备不在设置页打开时预拉、回包不落盘：进安全页才经共享
    /// 加载拉取（2026-12-11 死 UI 三档）；设备页内退出其他设备成功后
    /// 经 onSessionsChanged 调 loadSessions(force:) 重拉。
    @objc func openSecuritySettingsPage() {
        let vc = BearySecuritySettingsViewController()
        vc.sessions = accountSessions.isEmpty ? nil : accountSessions
        vc.sessionsFailed = sessionsLoadFailed
        vc.sessionsCountText = deviceCountLabel.text
        vc.sessionsLoad = accountSessionsLoad
        vc.onSessionsChanged = { [weak self] in self?.loadSessions(force: true) }
        vc.modalPresentationStyle = .fullScreen
        vc.transitioningDelegate = SceneDelegate.chrome?.fadeRiseTransitionDelegate
        presentSettingsPage(vc)
    }
}
