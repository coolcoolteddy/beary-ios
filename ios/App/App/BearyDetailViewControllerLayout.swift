import UIKit
import QuickLook

// O-2 拆分：布局搭建＋图片/附件/引用/定位/标签/操作行搭建（自 BearyDetailViewController.swift 纯搬移，零行为变化）

/// 附件内容段无障碍激活：整段是一个按钮元素（文件名＋大小进标签），
/// VoiceOver 双击与点按手势走同一预览入口。
private final class BearyDetailAttachmentContentStackView: UIStackView {
    var onActivate: (() -> Void)?

    override func accessibilityActivate() -> Bool {
        guard let onActivate = onActivate else { return false }
        onActivate()
        return true
    }
}

/// 图片槽无障碍元素：与槽内重试钮并列暴露（槽本身作元素会把重试钮
/// 吞掉）；实况子视图不单独进读屏树。激活与点按手势走同一开灯箱入口。
private final class BearyDetailImageAccessibilityElement: UIAccessibilityElement {
    var onActivate: (() -> Void)?

    override func accessibilityActivate() -> Bool {
        guard let onActivate = onActivate else { return false }
        onActivate()
        return true
    }
}

final class BearyDetailImageSlotView: UIImageView {
    private var imageAccessibilityElement: BearyDetailImageAccessibilityElement?

    var onActivate: (() -> Void)? {
        didSet { imageAccessibilityElement?.onActivate = onActivate }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        imageAccessibilityElement?.accessibilityFrameInContainerSpace = bounds
    }

    /// 序号标签＋与重试钮并列的无障碍元素表（重试钮隐藏时系统自动跳过）。
    /// 标签与时间线／卡片同口径带总数（第 N 张照片，共 M 张）；总数在
    /// renderImages 按本篇定格，建槽时先按序号占位。
    func configureAccessibility(index: Int, retryButton: UIView) {
        let element = BearyDetailImageAccessibilityElement(accessibilityContainer: self)
        element.accessibilityTraits = .button
        element.accessibilityHint = NSLocalizedString("diary.image.accessibility_hint_view", comment: "")
        element.onActivate = onActivate
        element.accessibilityFrameInContainerSpace = bounds
        imageAccessibilityElement = element
        accessibilityElements = [element, retryButton]
        updateAccessibility(index: index, total: index + 1)
    }

    func updateAccessibility(index: Int, total: Int) {
        imageAccessibilityElement?.accessibilityLabel = String(
            format: NSLocalizedString("diary.image.accessibility_label_total", comment: ""),
            index + 1, total
        )
    }
}

/// 详情布局具名数值（2026-12-17 UI 视觉审查：41.5 是去线总高守恒定版
/// 留白，不凑 44 网格，只具名不改值）。
private enum BearyDetailLayoutMetrics {
    static let bodyBottomInset: CGFloat = 41.5
    // Detail-R2: 54pt bar; 44pt controls, 5pt top and 12pt side margins.
    static let topBarHeight: CGFloat = 54
    static let topControlInset: CGFloat = 5
    static let topSideInset: CGFloat = 12
}

extension BearyDetailViewController {

    // MARK: - 布局

    func buildLayout() {
        // 顶栏：只剩左上文字“关闭”（15pt 墨字），右侧不放任何图标。
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        // 全屏页左上角统一左箭头：此前是文字“关闭”，现改 icon_back 图标钮
        // （行为仍是 closeTapped 关页）。顶栏高 60（2026-12-17 Li 定与全站
        // BearyTopBar 统一，此前 44 是唯一例外）：玻璃圆 44 栏内居中、上下
        // 各留 8，内容区锚安全区顶 + 60。
        closeButton.setTitle(nil, for: .normal)
        closeButton.setImage(BearyIconImages.image(named: "icon_back", pointSize: 24), for: .normal)
        closeButton.tintColor = BearyColors.ink
        closeButton.accessibilityLabel = NSLocalizedString("topbar.back", comment: "")
        closeButton.adjustsImageWhenHighlighted = false
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        closeButton.bearyAddPressFeedback()
        view.addSubview(closeButton)
        view.addSubview(topCenterLabel)
        // Keep the date centred until doing so would truncate it beside a visible bookmark.
        let titleCenter = topCenterLabel.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor)
        titleCenter.priority = UILayoutPriority(UILayoutPriority.defaultLow.rawValue - 1)
        NSLayoutConstraint.activate([
            titleCenter,
            topCenterLabel.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            topCenterLabel.leadingAnchor.constraint(greaterThanOrEqualTo: closeButton.trailingAnchor, constant: BearySpace.sm),
        ])

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.delegate = self
        scrollView.showsVerticalScrollIndicator = false
        // 116 后扫查：与广场/个人页同口径——关掉 delaysContentTouches，滚动容器里的点按立即响应，不等滚动判定。
        scrollView.delaysContentTouches = false
        view.addSubview(scrollView)

        contentColumnView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(contentColumnView)

        headerStack.translatesAutoresizingMaskIntoConstraints = false
        headerStack.axis = .vertical
        headerStack.spacing = 0
        headerStack.alignment = .fill
        headerStack.distribution = .fill
        contentColumnView.addSubview(headerStack)

        bodyStack.translatesAutoresizingMaskIntoConstraints = false
        bodyStack.axis = .vertical
        bodyStack.spacing = 0
        bodyStack.alignment = .fill
        bodyStack.distribution = .fill
        // 清单 18：中间栈透传回应行扩后热区（只认 emoteFlowView 内钮，其他行不动）。
        bodyStack.passThroughRoot = emoteFlowView
        contentColumnView.addSubview(bodyStack)

        // 详情重做（#213 保留）：单层内容列，一条 required 等式钉死列宽，不用
        // centerX＋≥/≤ 不等式护栏，不用 750 优先级补丁等式。
        // scrollView 本身全宽，不加左右 contentInset；列宽分支：
        // ≤820 安全区宽−32（竖屏横向 inset 为 0，393 宽即 361pt 不变），≥821 宽 600 居中。
        // 窄屏列改锚 view 安全区（此前锚 scrollView frame 边缘，横屏刘海/灵动岛一侧
        // 会侵入正文列左侧 16pt 边距内）：安全区随横竖屏自动变化，无需在
        // viewDidLayoutSubviews 里另算；scrollView 已先 addSubview 到 view，
        // contentColumnView 已先挂进 scrollView，激活时已有共同祖先 view，
        // 不触 #106 式无共同祖先激活崩溃。宽屏 600 居中分支与关闭钮（已用安全区）不动。
        columnNarrowLeading = contentColumnView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 22)
        columnNarrowTrailing = contentColumnView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -22)
        columnWideWidth = contentColumnView.widthAnchor.constraint(equalToConstant: BearyDesktop.columnWidth)
        columnWideCenterX = contentColumnView.centerXAnchor.constraint(equalTo: scrollView.frameLayoutGuide.centerXAnchor)
        columnWideWidth?.isActive = false
        columnWideCenterX?.isActive = false
        // 详情闪退加固（2026-10-30 审计）：本段此前用 4 处强制解包激活约束；
        // 约束确在上一行刚赋值、正常路径不可能为空，但进页链路是全入口共用、
        // 一旦某一路异常即全崩，故改本地常量激活、彻底去掉强制解包，行为不变。
        let narrowLeading = columnNarrowLeading
        let narrowTrailing = columnNarrowTrailing
        // 头行顶：无 @ 行时 16、有 @ 行时 17（见 updateDiaryStackSpacing，
        // @ 行显隐的 1pt 差值保留）。头行左右与内容列齐平：
        // ⋯ 已挪到顶栏（与返回钮平行），头行不再给 ⋯ 留位；
        // 正文栈左右与内容列齐平、右缩进恒 0。
        let headerTop = headerStack.topAnchor.constraint(equalTo: contentColumnView.topAnchor, constant: 14)
        let headerLeading = headerStack.leadingAnchor.constraint(equalTo: contentColumnView.leadingAnchor)
        let headerTrailing = headerStack.trailingAnchor.constraint(equalTo: contentColumnView.trailingAnchor, constant: 0)
        headerStackTopConstraint = headerTop
        // 正文栈顶（2026-11-05 日记布局统一）：头行底 + 间距。
        // 初始间距按无标题 14 取，render 时经 updateDiaryStackSpacing 按标题显隐重定；
        // 一条 required ≥ 定下限，正文顶即头行底 + 间距。
        let bodyTopFromHeader = bodyStack.topAnchor.constraint(greaterThanOrEqualTo: headerStack.bottomAnchor, constant: BearySpace.cardInset)
        bodyStackTopFromHeaderConstraint = bodyTopFromHeader
        guard let narrowLeading = narrowLeading, let narrowTrailing = narrowTrailing else { return }
        NSLayoutConstraint.activate([
            // 玻璃圆左缘与正文列同边距 16（2026-12-16 Li 定：此前
            // leading 6 圆贴边、与正文 16 不对齐；全站顶栏 BearyTopBar
            // 默认亦 lg=16，详情此前是离群值）。
            closeButton.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: BearyDetailLayoutMetrics.topSideInset),
            // 顶栏 54：44pt 热区居中，顶距 5。
            closeButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: BearyDetailLayoutMetrics.topControlInset),
            closeButton.widthAnchor.constraint(equalToConstant: 44),
            closeButton.heightAnchor.constraint(equalToConstant: 44),
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: BearyDetailLayoutMetrics.topBarHeight),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            contentColumnView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            contentColumnView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            narrowLeading,
            narrowTrailing,
            headerTop,
            headerLeading,
            headerTrailing,
            bodyStack.leadingAnchor.constraint(equalTo: contentColumnView.leadingAnchor),
            bodyStack.trailingAnchor.constraint(equalTo: contentColumnView.trailingAnchor),
            bodyTopFromHeader,
            // 正文栈底到内容列底留白 41.5（原底线链 17＋0.5＋24 的总高守恒）：
            // 2026-12-11 Li 定去掉评论区下方那条底线，只删线、留白不变，滚动到底
            // 的空白与原来一致。2026-12-17 UI 视觉审查复核：不凑 44 网格，
            // 改了等于动定版留白，数值保留只具名。
            bodyStack.bottomAnchor.constraint(equalTo: contentColumnView.bottomAnchor, constant: -BearyDetailLayoutMetrics.bodyBottomInset),
        ])

        buildCardHeader()
        buildBody()
        buildImages()
        buildAttachments()
        buildQuote()
        buildLocation()
        buildTags()
        buildEmoteRow()
        buildComments()
        buildPlaceholderState()
        // 2026-10-31：长按上下文菜单已归并进右上角 ⋯ 菜单（时间线风格），不再挂
        // UIContextMenuInteraction；管理类操作一律走 ⋯。
    }

    /// 头行（2026-12-06 Li 定）：@ 行（有 @ 才显）＋时间行＋标题；⋯ 钮不进头行，
    /// 挂顶栏右上角、与返回钮同一中心线（见下）。
    func buildCardHeader() {
        // @ 行：有 mentionedName 才显（见 renderHeaderMeta）；纯文本展示，
        // 不可点（2026-12-11 Li 定：他人主页已删，点按只落占位页）。
        recipientRow.isUserInteractionEnabled = false
        headerStack.addArrangedSubview(recipientRow)

        headerStack.addArrangedSubview(readingMeta)
        headerStack.setCustomSpacing(12, after: readingMeta)
        headerStack.addArrangedSubview(titleLabel)
        titleZeroHeightConstraint = titleLabel.heightAnchor.constraint(equalToConstant: 0)
        // polish-p2-4：天气图标盒随次要字号缩放——盒高不小于天气名/气温
        // 标签行高×(15/行高)，默认字号仍 15；图标填满盒。
        weatherWrapLabel.addSubview(weatherImageView)
        NSLayoutConstraint.activate([
            weatherImageView.centerXAnchor.constraint(equalTo: weatherWrapLabel.centerXAnchor),
            weatherImageView.centerYAnchor.constraint(equalTo: weatherWrapLabel.centerYAnchor),
            weatherImageView.widthAnchor.constraint(equalTo: weatherWrapLabel.widthAnchor),
            weatherImageView.heightAnchor.constraint(equalTo: weatherWrapLabel.heightAnchor),
        ])
        // 天气组是 lazy stack：先触发创建，让 wrap/name/temp 进同一栈，
        // 否则下面跨视图约束激活时两端无共同祖先、进详情即崩（140 实证）。
        _ = weatherGroup
        weatherWrapLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        // 隐藏子视图的固定尺寸用 999 优先级，避免与 stack 压零冲突（首页同款）。
        let recipientIconHeight = recipientIconView.heightAnchor.constraint(equalToConstant: 13)
        recipientIconHeight.priority = UILayoutPriority(999)
        let weatherIconRatio = 15 / BearyDynamicType.secondaryFont().lineHeight
        let weatherWidth = weatherWrapLabel.widthAnchor.constraint(equalToConstant: 15)
        weatherWidth.priority = UILayoutPriority(750)
        let weatherWrapHeight = weatherWrapLabel.heightAnchor.constraint(equalToConstant: 15)
        weatherWrapHeight.priority = UILayoutPriority(750)
        NSLayoutConstraint.activate([
            recipientIconView.widthAnchor.constraint(equalToConstant: 13),
            recipientIconHeight,
            weatherWidth,
            weatherWrapHeight,
            weatherWrapLabel.widthAnchor.constraint(greaterThanOrEqualTo: weatherNameLabel.heightAnchor, multiplier: weatherIconRatio),
            weatherWrapLabel.heightAnchor.constraint(greaterThanOrEqualTo: weatherNameLabel.heightAnchor, multiplier: weatherIconRatio),
            weatherWrapLabel.widthAnchor.constraint(greaterThanOrEqualTo: weatherTempLabel.heightAnchor, multiplier: weatherIconRatio),
            weatherWrapLabel.heightAnchor.constraint(greaterThanOrEqualTo: weatherTempLabel.heightAnchor, multiplier: weatherIconRatio),
        ])
        // 右上角 ⋯ 钮：时间线 moreButton 同款图标，帧 44×44（图标 24 居中），图标恒为三点。
        // 2026-11-12：从作者行挪到顶栏——挂 view（不跟内容滚动），右缘与返回钮
        // 左缘对称（安全区 ±16），中心线与返回钮（closeButton，44 高）对齐。
        moreButton.translatesAutoresizingMaskIntoConstraints = false
        moreButton.setImage(BearyFeedIconCache.image(named: "icon_more", pointSize: 24), for: .normal)
        // 玻璃圆内三点与返回箭头同墨色（裸钮时是灰，套圆后对齐左钮）。
        moreButton.tintColor = BearyColors.ink
        moreButton.adjustsImageWhenHighlighted = false
        moreButton.addTarget(self, action: #selector(moreTapped), for: .touchUpInside)
        moreButton.accessibilityLabel = NSLocalizedString("detail.more_actions", comment: "")
        moreButton.bearyAddPressFeedback()
        view.addSubview(moreButton)
        NSLayoutConstraint.activate([
            // trailing -16 与左返回 leading 16 对称、正文列同边距
            // （2026-12-16 Li 定玻璃圆不对齐正文边距）。
            moreButton.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -BearyDetailLayoutMetrics.topSideInset),
            moreButton.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            topCenterLabel.trailingAnchor.constraint(lessThanOrEqualTo: moreButton.leadingAnchor, constant: -BearySpace.sm),
            moreButton.widthAnchor.constraint(equalToConstant: 44),
            moreButton.heightAnchor.constraint(equalToConstant: 44),
        ])
        // Fixed top-right slot beside the more button, not the response flow.
        bookmarkButton.translatesAutoresizingMaskIntoConstraints = false
        bookmarkButton.setImage(BearyFeedIconCache.image(named: "icon_bookmark_fill", pointSize: 20), for: .normal)
        bookmarkButton.tintColor = BearyColors.bookmarkGold
        bookmarkButton.adjustsImageWhenHighlighted = false
        bookmarkButton.addTarget(self, action: #selector(bookmarkTapped), for: .touchUpInside)
        bookmarkButton.accessibilityLabel = NSLocalizedString("timeline.foot.unbookmark", comment: "")
        bookmarkButton.bearyAddPressFeedback()
        bookmarkButton.isHidden = true
        view.addSubview(bookmarkButton)
        NSLayoutConstraint.activate([
            bookmarkButton.trailingAnchor.constraint(equalTo: moreButton.leadingAnchor),
            bookmarkButton.centerYAnchor.constraint(equalTo: moreButton.centerYAnchor),
            bookmarkButton.widthAnchor.constraint(equalToConstant: 44),
            bookmarkButton.heightAnchor.constraint(equalToConstant: 44),
        ])
        titleBeforeBookmark = topCenterLabel.trailingAnchor.constraint(
            lessThanOrEqualTo: bookmarkButton.leadingAnchor, constant: -BearySpace.sm)
        refreshBookmarkButton()

    }

    func buildBody() {
        bodyLabel.translatesAutoresizingMaskIntoConstraints = false
        bodyLabel.textColor = BearyColors.ink
        bodyLabel.delegate = self
        bodyLabel.clipsToBounds = false
        bodyStack.addArrangedSubview(bodyLabel)
        smartCalcLabel.translatesAutoresizingMaskIntoConstraints = false
        smartCalcLabel.font = BearyDynamicType.secondaryFont()
        smartCalcLabel.adjustsFontForContentSizeCategory = true
        smartCalcLabel.textColor = BearyColors.gray
        bodyStack.addArrangedSubview(smartCalcLabel)
        // 手绘线覆盖层挂正文框内（扩进页边距画线、不挡触摸；随正文
        // 一起隐藏／转场，不留残线）。
        annotationLineOverlay.textView = bodyLabel
        bodyLabel.addSubview(annotationLineOverlay)
    }

    func buildImages() {
        bodyStack.addArrangedSubview(videoPlayerView)
        bodyStack.addArrangedSubview(voicePlayerView)
        bodyStack.addArrangedSubview(transcriptRowView)
        // 轮播撑满屏宽（2026-12-15 Li 定 INS 式边到边；2026-12-16
        // 纠正只轮播档撑满）：占位进 bodyStack 撑高／定间距，图片条
        // 本体挂 contentColumnView、上下钉占位、左右两套约束按档
        // 切换——轮播档屏宽（宽屏 600 列不撑，见
        // updateImageStripBleedConstraints），九宫格／默认横列列宽
        // （单图亦列宽）。正文／地址天气仍原边距不动。
        imageStripPlaceholder.translatesAutoresizingMaskIntoConstraints = false
        imageStripPlaceholder.isUserInteractionEnabled = false
        imageStripPlaceholder.isAccessibilityElement = false
        bodyStack.addArrangedSubview(imageStripPlaceholder)
        bodyStack.addArrangedSubview(carouselDotsView)
        bodyStack.addArrangedSubview(inlineGridView)
        contentColumnView.addSubview(imagesScrollView)
        imagesScrollView.addSubview(imagesStack)
        let imageHeight = imageStripPlaceholder.heightAnchor.constraint(equalToConstant: 0)
        imageHeightConstraint = imageHeight
        imageStripColumnLeading = imagesScrollView.leadingAnchor.constraint(equalTo: contentColumnView.leadingAnchor)
        imageStripColumnTrailing = imagesScrollView.trailingAnchor.constraint(equalTo: contentColumnView.trailingAnchor)
        imageStripBleedLeading = imagesScrollView.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor)
        imageStripBleedTrailing = imagesScrollView.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor)
        NSLayoutConstraint.activate([
            imageHeight,
            imagesScrollView.topAnchor.constraint(equalTo: imageStripPlaceholder.topAnchor),
            imagesScrollView.bottomAnchor.constraint(equalTo: imageStripPlaceholder.bottomAnchor),
            imagesStack.topAnchor.constraint(equalTo: imagesScrollView.contentLayoutGuide.topAnchor),
            imagesStack.bottomAnchor.constraint(equalTo: imagesScrollView.contentLayoutGuide.bottomAnchor),
            imagesStack.leadingAnchor.constraint(equalTo: imagesScrollView.contentLayoutGuide.leadingAnchor),
            imagesStack.trailingAnchor.constraint(equalTo: imagesScrollView.contentLayoutGuide.trailingAnchor),
            imagesStack.heightAnchor.constraint(equalTo: imagesScrollView.frameLayoutGuide.heightAnchor),
        ])
        updateImageStripBleedConstraints()
        makeImageSlots()
    }

    /// 图片条左右约束切换：撑满档且窄屏走屏宽，宽屏（600 列）与
    /// 非撑满档走列宽（列宽即 contentColumnView 宽，宽屏为 600 居中）。
    /// 出血判定按当前 view 宽实时算，不靠 columnIsWide 缓存标记：
    /// 首帧标记还是 false 时 renderImages 先定档，也不会先按屏宽
    /// 撑满再收回。renderImages 定档、宽窄切换时各调一次。
    func updateImageStripBleedConstraints() {
        let bleed = imageStripFullBleed && !BearyDesktop.isWide(view.bounds.width)
        imageStripColumnLeading?.isActive = !bleed
        imageStripColumnTrailing?.isActive = !bleed
        imageStripBleedLeading?.isActive = bleed
        imageStripBleedTrailing?.isActive = bleed
    }

    /// 附件区（图片条之后、引用卡之前；无附件时整区隐藏、不占位，标签行同款口径）：
    /// 标题行「附件」＋每文件一行（图标＋文件名＋大小＋作者可见的移除钮）。
    func buildAttachments() {
        detailAttachmentsTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        detailAttachmentsTitleLabel.text = NSLocalizedString("attachment.title", comment: "")
        detailAttachmentsTitleLabel.font = BearyDynamicType.secondaryFont()
        detailAttachmentsTitleLabel.adjustsFontForContentSizeCategory = true
        detailAttachmentsTitleLabel.textColor = BearyColors.gray
        detailAttachmentsStack.axis = .vertical
        detailAttachmentsStack.spacing = BearySpace.sm
        detailAttachmentsStack.alignment = .fill
        detailAttachmentsStack.translatesAutoresizingMaskIntoConstraints = false
        detailAttachmentsStack.isHidden = true
        detailAttachmentRowsStack.axis = .vertical
        detailAttachmentRowsStack.spacing = BearySpace.sm
        detailAttachmentRowsStack.alignment = .fill
        detailAttachmentRowsStack.translatesAutoresizingMaskIntoConstraints = false
        detailAttachmentsStack.addArrangedSubview(detailAttachmentsTitleLabel)
        detailAttachmentsStack.addArrangedSubview(detailAttachmentRowsStack)
        bodyStack.addArrangedSubview(detailAttachmentsStack)
    }

    /// 附件区刷新（标签行同款）：读日记 sidecar meta.json，只留磁盘上还在
    /// 的文件（文件不在即丢项，不谎称有）；无附件时整区隐藏、不占位。
    func renderAttachments() {
        let admission = BearyPaths.restoreAdmission
        attachmentReadRevision = admission.beginAttachmentRead()
        let read = attachmentReadRevision
        defer { if read != nil { admission.endAttachmentRead() } }
        for view in detailAttachmentRowsStack.arrangedSubviews {
            detailAttachmentRowsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        let accountId = BearyDraftStore.currentAccountId
        guard let read, let entryId = entry.id, !entryId.isEmpty else {
            if DiaryStamp.enabled { stampBoard.reset() }
            detailAttachments = []
            detailAttachmentsStack.isHidden = true
            bodyStack.setCustomSpacing(0, after: detailAttachmentsStack)
            return
        }
        let all = BearyDiaryAttachmentStore.entryAttachments(entryId: entryId, accountId: accountId)
        if DiaryStamp.enabled {
            let identity = BearyDiaryLock.MutationIdentity()
            let proof = BearyEntrySyncStore.RowSnapshot.capture()
            stampBoard.detailAdmission = { [weak self] in
                guard let self, self.attachmentReadRevision == read,
                      admission.beginAttachmentRead(matching: read) != nil else { return false }
                defer { admission.endAttachmentRead() }
                guard !self.bodyStack.isHidden, self.entry.id == entryId,
                      !self.entry.isPlaceholder, identity?.active == true, proof?.current() == true else { return false }
                if self.entry.isArchived { return self.responseVaultAccess?.permits(self.entry) == true }
                return !self.entry.isFaceLocked || BearyDiaryLock.isRevealed(entry: self.entry)
            }
            stampBoard.detailRefresh = { [weak self] in self?.renderAttachments() }
            if stampBoard.detailAdmission?() == true {
                stampBoard.sync(all,in: bodyLabel,entry: entryId,account: accountId)
                if all.contains(where: { $0.diaryStamp != nil }) { bodyLabel.isHidden = false }
            } else { stampBoard.reset() }
        }
        detailAttachments = all.filter { item in
            if DiaryStamp.enabled && item.diaryStamp != nil && stampBoard.displays(item) { return false }
            guard let url = BearyDiaryAttachmentStore.entryFileURL(for: item, entryId: entryId, accountId: accountId) else { return false }
            return FileManager.default.fileExists(atPath: url.path)
        }
        guard !detailAttachments.isEmpty else {
            detailAttachmentsStack.isHidden = true
            bodyStack.setCustomSpacing(0, after: detailAttachmentsStack)
            return
        }
        for (index, item) in detailAttachments.enumerated() {
            // 行分两段：内容段（图标＋文件名＋大小，点按进系统预览）与移除钮；
            // 移除钮在行外，点按不进预览手势，不用手势代理拦。
            let row = UIStackView()
            row.axis = .horizontal
            row.spacing = BearySpace.sm
            row.alignment = .center
            let contentStack = BearyDetailAttachmentContentStackView()
            contentStack.axis = .horizontal
            contentStack.spacing = BearySpace.sm
            contentStack.alignment = .center
            contentStack.isUserInteractionEnabled = true
            contentStack.tag = index
            contentStack.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(detailAttachmentTapped(_:))))
            // 整段一个按钮元素：标签含文件名与大小，子视图不单独进读屏树；
            // 双击激活与点按手势走同一预览入口（下标在渲染时定死）。
            contentStack.isAccessibilityElement = true
            contentStack.accessibilityTraits = .button
            contentStack.accessibilityLabel = String(
                format: NSLocalizedString("attachment.preview.accessibility_label", comment: ""),
                item.displayName,
                BearyStorageMeter.formatted(bytes: Int64(item.size))
            )
            contentStack.onActivate = { [weak self] in
                self?.openDetailAttachment(index: index)
            }
            let icon = UIImageView(image: BearyIconImages.image(named: "icon_attachment", pointSize: 20))
            icon.tintColor = BearyColors.ink
            icon.translatesAutoresizingMaskIntoConstraints = false
            icon.widthAnchor.constraint(equalToConstant: 20).isActive = true
            icon.heightAnchor.constraint(equalToConstant: 20).isActive = true
            let nameLabel = UILabel()
            nameLabel.text = item.displayName
            nameLabel.font = BearyDynamicType.diaryBodyFont()
            nameLabel.adjustsFontForContentSizeCategory = true
            nameLabel.textColor = BearyColors.ink
            nameLabel.lineBreakMode = .byTruncatingTail
            // 文件名先压缩（大小与移除钮不截尾、不被挤出）。
            nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let sizeLabel = UILabel()
            sizeLabel.text = BearyStorageMeter.formatted(bytes: Int64(item.size))
            sizeLabel.font = BearyDynamicType.captionFont()
            sizeLabel.adjustsFontForContentSizeCategory = true
            sizeLabel.textColor = BearyColors.gray
            sizeLabel.setContentHuggingPriority(.required, for: .horizontal)
            icon.isAccessibilityElement = false
            nameLabel.isAccessibilityElement = false
            sizeLabel.isAccessibilityElement = false
            contentStack.addArrangedSubview(icon)
            contentStack.addArrangedSubview(nameLabel)
            contentStack.addArrangedSubview(sizeLabel)
            row.addArrangedSubview(contentStack)
            if isAuthor {
                let removeButton = BearyButton.smallIconButton(
                    iconName: "icon_close", pointSize: 15, tintColor: BearyColors.gray,
                    accessibilityLabel: String(
                        format: NSLocalizedString("attachment.delete.accessibility_label", comment: ""),
                        item.displayName
                    ))
                removeButton.tag = index
                removeButton.addTarget(self, action: #selector(detailAttachmentDeleteTapped(_:)), for: .touchUpInside)
                row.addArrangedSubview(removeButton)
            }
            detailAttachmentRowsStack.addArrangedSubview(row)
        }
        detailAttachmentsStack.isHidden = false
        bodyStack.setCustomSpacing(14, after: detailAttachmentsStack)
    }

    /// 附件内容段点按：系统预览打开（QLPreviewController，数据源见下）。
    @objc func detailAttachmentTapped(_ sender: UITapGestureRecognizer) {
        guard let index = sender.view?.tag else { return }
        openDetailAttachment(index: index)
    }

    /// 附件预览入口（点按手势与 VoiceOver 激活共用）。
    func openDetailAttachment(index: Int) {
        let admission = BearyPaths.restoreAdmission
        guard let revision = attachmentReadRevision,
              admission.beginAttachmentRead(matching: revision) != nil else { return }
        defer { admission.endAttachmentRead() }
        guard detailAttachments.indices.contains(index) else { return }
        let preview = QLPreviewController()
        preview.dataSource = self
        preview.currentPreviewItemIndex = index
        present(preview, animated: BearyMotion.animated(true))
    }

    /// 附件行移除钮（仅作者可见）：危险操作走确认底 sheet（删除后无法恢复）。
    /// 清单提交后按实际列表展示，仅原附件仍可删除时提示重试。
    @objc func detailAttachmentDeleteTapped(_ sender: UIButton) {
        let admission = BearyPaths.restoreAdmission
        guard let revision = attachmentReadRevision,
              admission.beginAttachmentRead(matching: revision) != nil else { return }
        defer { admission.endAttachmentRead() }
        let index = sender.tag
        guard detailAttachments.indices.contains(index), let entryId = entry.id, !entryId.isEmpty else { return }
        let item = detailAttachments[index]
        let accountId = BearyDraftStore.currentAccountId
        BearyConfirmSheet.show(
            from: self,
            title: NSLocalizedString("attachment.delete_confirm_title", comment: ""),
            message: item.displayName,
            actions: [
                BearyConfirmSheet.Action(title: NSLocalizedString("attachment.delete", comment: ""), style: .destructive) { [weak self] in
                    guard let self = self else { return }
                    guard self.attachmentReadRevision == revision,
                          admission.beginAttachmentRead(matching: revision) != nil else { return }
                    defer { admission.endAttachmentRead() }
                    guard self.detailAttachments.indices.contains(index),
                          self.detailAttachments[index] == item else { return }
                    guard self.entry.id == entryId, BearyDraftStore.currentAccountId == accountId,
                          !self.bodyStack.isHidden else { return }
                    let committed = BearyDiaryAttachmentStore.removeDisplayedAttachment(item, entryId: entryId, accountId: accountId)
                    self.renderAttachments()
                    if committed == false, self.detailAttachments.contains(item) {
                        BearyToast.show(in: self.view, message: BearyRepeatedCopy.deleteFailedRetry)
                    }
                },
                BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel),
            ]
        )
    }

    // MARK: - QLPreviewControllerDataSource（附件预览）

    func numberOfPreviewItems(in controller: QLPreviewController) -> Int {
        guard let revision = attachmentReadRevision else { return 0 }
        return BearyPaths.restoreAdmission.withAttachmentRead(matching: revision) { _ in
            detailAttachments.count
        } ?? 0
    }

    func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
        let admission = BearyPaths.restoreAdmission
        guard let revision = attachmentReadRevision, detailAttachments.indices.contains(index),
              admission.beginAttachmentRead(matching: revision) != nil else {
            return FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) as QLPreviewItem
        }
        defer { admission.endAttachmentRead() }
        let item = detailAttachments[index]
        let accountId = BearyDraftStore.currentAccountId
        if let entryId = entry.id, let url = BearyDiaryAttachmentStore.entryFileURL(for: item, entryId: entryId, accountId: accountId) {
            return url as QLPreviewItem
        }
        // 文件已不在（渲染时已过滤，理论不可达）：仍回一个 URL，预览层报错，不崩。
        return URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(item.storedName) as QLPreviewItem
    }

    /// 首页 94 包槽位复用：9 只槽位一次建好（条目图片上限 9 张），renderImages
    /// 只改图／宽／显隐，不销毁重建；每槽位带 Feed 口径重试钮。
    func makeImageSlots() {
        guard imageSlots.isEmpty else { return }
        for index in 0..<9 {
            let slot = BearyDetailImageSlotView(frame: .zero)
            slot.translatesAutoresizingMaskIntoConstraints = false
            slot.backgroundColor = BearyColors.line
            slot.contentMode = .scaleAspectFill
            slot.clipsToBounds = true
            slot.layer.cornerRadius = BearyCorners.single
            slot.isUserInteractionEnabled = true
            slot.tag = index
            slot.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(imageTapped(_:))))
            slot.isHidden = true
            let liveView = BearyLivePhotoView(contentMode: .aspectFill)
            slot.addSubview(liveView)
            NSLayoutConstraint.activate([
                liveView.topAnchor.constraint(equalTo: slot.topAnchor),
                liveView.bottomAnchor.constraint(equalTo: slot.bottomAnchor),
                liveView.leadingAnchor.constraint(equalTo: slot.leadingAnchor),
                liveView.trailingAnchor.constraint(equalTo: slot.trailingAnchor),
            ])
            imageSlotLiveViews.append(liveView)
            imageSlotLivePresses.append(nil)
            imagesStack.addArrangedSubview(slot)
            let widthConstraint = slot.widthAnchor.constraint(equalToConstant: 280)
            // 隐藏槽位时 UIStackView 的 UISV-hiding 约束需压过槽位宽度：
            // 宽约束降到 999（仍主导宽度、捏合改 constant 不受影响），
            // 高度约束不动。
            widthConstraint.priority = UILayoutPriority(999)
            imageSlotWidthConstraints.append(widthConstraint)
            let slotHeight = slot.heightAnchor.constraint(equalToConstant: BearyImageStrip.height)
            imageSlotHeightConstraints.append(slotHeight)
            NSLayoutConstraint.activate([
                widthConstraint,
                slotHeight,
            ])
            let retry = bearyFeedRetryButton(target: self, action: #selector(detailImageRetryTapped(_:)))
            // 帧扩到 44×44，视觉圆盘保持 28：按钮底色改透明，28 圆盘作
            // 不拦截点按的子视图垫在图标下（工厂原底色/圆角即圆盘口径）。
            retry.backgroundColor = .clear
            retry.clipsToBounds = false
            let retryDisc = UIView()
            retryDisc.translatesAutoresizingMaskIntoConstraints = false
            retryDisc.backgroundColor = BearyColors.bg
            retryDisc.layer.cornerRadius = BearyCorners.single
            retryDisc.clipsToBounds = true
            retryDisc.isUserInteractionEnabled = false
            retryDisc.isAccessibilityElement = false
            retry.insertSubview(retryDisc, at: 0)
            slot.addSubview(retry)
            NSLayoutConstraint.activate([
                retry.centerXAnchor.constraint(equalTo: slot.centerXAnchor),
                retry.centerYAnchor.constraint(equalTo: slot.centerYAnchor),
                retry.widthAnchor.constraint(equalToConstant: 44),
                retry.heightAnchor.constraint(equalToConstant: 44),
                retryDisc.centerXAnchor.constraint(equalTo: retry.centerXAnchor),
                retryDisc.centerYAnchor.constraint(equalTo: retry.centerYAnchor),
                retryDisc.widthAnchor.constraint(equalToConstant: 28),
                retryDisc.heightAnchor.constraint(equalToConstant: 28),
            ])
            slot.configureAccessibility(index: index, retryButton: retry)
            slot.onActivate = { [weak self, weak slot] in
                guard let self = self, let slot = slot else { return }
                self.detailImageActivated(index: index, slot: slot)
            }
            imageSlotRetryButtons.append(retry)
            imageSlots.append(slot)
        }
        imagesScrollView.delegate = self
        installImageStripPinch()
    }

    func buildQuote() {
        quoteView.translatesAutoresizingMaskIntoConstraints = false
        // 引用卡点按走共享卡 onTapped（卡片内手势 + 来源行按钮同一路，见 BearyQuoteCardView）；
        // gone/locked 不导航的守卫仍在 quoteTapped 内，不凭渲染快照放行。
        quoteView.onTapped = { [weak self] in self?.quoteTapped() }
        quoteView.onExpansionChanged = { [weak self] animated in self?.notifyQuoteExpanded(animated: animated) }
        bodyStack.addArrangedSubview(quoteView)
    }

    /// 批 E 详情位置行（rebase 落点：新骨架正文栈 bodyStack，天气行之后、操作行之前；
    /// 旧详情挂在 chips 行后、引用卡之前，批 B 已删 chips 行与旧 stackView，故改挂正文栈）：
    /// 官方 icon_location 13 灰 + 位置文案；公开篇作者本人也只看区级，不再另附提示行；
    /// 无位置/他人视角无区级/公开篇无区级时整组隐藏，不留空行（与卡片同口径）。
    func buildLocation() {
        bodyStack.addArrangedSubview(detailLocationStack)
        // polish-p2-4：定位图标随位置文字字号缩放（高＝标签行高×13/行高，
        // 默认字号仍 13），宽高同值保方形。
        let locationIconRatio = 13 / BearyDynamicType.secondaryFont().lineHeight
        NSLayoutConstraint.activate([
            detailLocationIconView.heightAnchor.constraint(equalTo: detailLocationLabel.heightAnchor, multiplier: locationIconRatio),
            detailLocationIconView.widthAnchor.constraint(equalTo: detailLocationIconView.heightAnchor),
        ])
    }

    /// 详情标签行（卡片 refreshTagsRow 同款口径）：位置行之后、操作行之前；
    /// 无标签（nil 或空组）时整行隐藏、不占位。
    func buildTags() {
        bodyStack.addArrangedSubview(detailTagsScrollView)
    }

    /// 标签行刷新（卡片同款）：有标签时每枚 chip 显示“#标签”，点按走 onOpenTag。
    func renderTags() {
        for view in detailTagsStack.arrangedSubviews {
            detailTagsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        guard let tags = entry.tags?.normalizedTags, !tags.isEmpty else {
            detailTagsScrollView.isHidden = true
            detailTagsScrollViewHeightConstraint.isActive = false
            bodyStack.setCustomSpacing(0, after: detailTagsScrollView)
            return
        }
        // chip 视觉高 28 与时间线／卡片一致；BearyHit44Button 把命中扩到
        // 44（上下各 8 由 BearyTimelineTagsScrollView 透传），短标签横向
        // 扩区同理。下方间距 14 与时间线／卡片同口径。
        let chipHeight: CGFloat = 28
        for tag in tags {
            let chip = BearyTagChip.make(
                tag: tag,
                cornerRadius: 14, // beary-lint: allow
                contentInsets: UIEdgeInsets(top: 0, left: 10, bottom: 0, right: 10), // beary-lint: allow
                target: self,
                action: #selector(detailTagChipTapped(_:)),
                makeButton: { BearyHit44Button(type: .system) }
            )
            chip.heightAnchor.constraint(greaterThanOrEqualToConstant: chipHeight).isActive = true
            chip.accessibilityLabel = String(format: NSLocalizedString("tag.chip.accessibility_label", comment: ""), tag)
            detailTagsStack.addArrangedSubview(chip)
        }
        detailTagsScrollView.isHidden = false
        detailTagsScrollViewHeightConstraint.isActive = true
        bodyStack.setCustomSpacing(14, after: detailTagsScrollView)
    }

    @objc func detailTagChipTapped(_ sender: UIButton) {
        guard let title = sender.title(for: .normal) else { return }
        let tag = title.hasPrefix("#") ? String(title.dropFirst()) : title
        onOpenTag?(tag)
    }

    func buildEmoteRow() {
        // 回应行：首页同款——流式 chip 行 + 行末 34 虚线 + 钮，
        // 不再设“回应”标题行与“写回应…”实心钮；行高由 emoteFlowHeight 驱动。
        emoteFlowView.translatesAutoresizingMaskIntoConstraints = false
        // 行高首帧即占一行 34（+ 钮同高）：初始 0 时加号溢出、评论分隔线穿过
        // 加号中心（2026-12-11 截图实证）；多行时由 settleEmoteFlowHeight 按
        // 实际行数改约束。抗压缩 required，防栈把行高压回去。
        emoteFlowView.setContentCompressionResistancePriority(.required, for: .vertical)
        bodyStack.addArrangedSubview(emoteFlowView)
        emoteFlowHeight = emoteFlowView.heightAnchor.constraint(equalToConstant: 34)
        emoteFlowHeight?.isActive = true
    }
}
