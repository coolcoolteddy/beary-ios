import UIKit
import CoreLocation
import Photos
import PhotosUI
import UniformTypeIdentifiers
import CoreText

// O-2 拆分：编辑器布局（自 BearyComposerViewController.swift 纯搬移，零行为变化）

extension BearyComposerViewController {

    // MARK: - 布局（内容栈顺序即 E6 网页顺序；隐藏的 arranged 子项自动塌掉）


    func buildLayout() {
        topBar.translatesAutoresizingMaskIntoConstraints = false
        toolbarContainer.translatesAutoresizingMaskIntoConstraints = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        // 52 批收键盘：滚动拖动即收（keyboardDismissMode）+ 点空白处收（下方 tap 手势，cancelsTouchesInView=false
        // 不吞控件点按；正文区点按由手势代理放行给 textView 聚焦，不走收键盘）。打开即自动聚焦（viewDidAppear）不动。
        // 焦点滚动口径钉死：滚动区可视区顶的计算口径钉死——默认 .automatic 会随
        // 呈现/安全区再补一份顶 inset，scrollFocusedFieldIntoView 按 contentInset.top
        // 算可视区顶就会错位；本页滚动区顶已锚顶栏底、不贴安全区，.never 让数学精确。
        scrollView.contentInsetAdjustmentBehavior = .never
        // 2026-11-16 跳动审计第三批第 3 条：外层滚动区设 delegate，只为
        // 键盘快照服务——键盘显示期间用户主动拖动（scrollViewWillBeginDragging）
        // 即作废弹出前存的旧位置，收起时不再滚回；类已随 UITextViewDelegate
        // 间接遵循 UIScrollViewDelegate，不再另声明。
        scrollView.delegate = self
        scrollView.delaysContentTouches = false
        scrollView.keyboardDismissMode = .onDrag
        // 收键盘手势挂整页 view（2026-12-21 Li 反馈）：meta 行/工具栏/
        // 顶栏都在 scrollView 之外，挂 scrollView 时点地点/天气/标签/
        // 工具钮都收不了键盘；挂 view 后全页空白与入口都收，排除项
        // 见 gestureRecognizer shouldReceive（正文/标题/标签浮条）。
        let dismissTap = UITapGestureRecognizer(target: self, action: #selector(dismissKeyboardTap))
        dismissTap.cancelsTouchesInView = false
        dismissTap.delegate = self
        toolbarDismissTap = dismissTap
        dismissTap.require(toFail: toolbarHold)
        view.addGestureRecognizer(dismissTap)
        contentView.translatesAutoresizingMaskIntoConstraints = false
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.axis = .vertical
        contentStack.spacing = 0
        contentStack.alignment = .fill
        contentStack.isLayoutMarginsRelativeArrangement = true
        contentStack.layoutMargins = UIEdgeInsets(top: BearySpace.lg, left: BearySpace.lg, bottom: BearySpace.md, right: BearySpace.lg)
        view.addSubview(topBar)
        view.addSubview(toolbarContainer)
        view.addSubview(toolStripStack)
        view.addSubview(scrollView)
        view.addSubview(transientBarContainer)
        scrollView.addSubview(contentView)
        contentView.addSubview(contentStack)
        // C1：正文从顶栏下方直接开始（scrollView 顶锚顶栏）；工具栏贴键盘上方，
        // 选择条贴工具栏上方；scrollView 底锚切换（见 updateScrollBottomAnchoring），初始锚选择条顶（条高 0 时即工具栏顶）。
        scrollBottomToStripConstraint = scrollView.bottomAnchor.constraint(equalTo: toolStripStack.topAnchor)
        scrollBottomToViewConstraint = scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        // B 修法：工具栏底锚两档在此建好（键盘档激活、自身档待命），见声明注释。
        toolbarBottomToKeyboardConstraint = toolbarContainer.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor)
        toolbarBottomToSafeAreaConstraint = toolbarContainer.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
        toolbarBottomToKeyboardConstraint?.isActive = true
        toolbarBottomToSafeAreaConstraint?.isActive = false
        // 滚动区底锚初始即选择条档（新建/编辑同值，后续由 updateScrollBottomAnchoring 切换）。
        scrollBottomToStripConstraint?.isActive = true
        // 选择条：竖栈，现只剩写给区（心情条第 27 项、天气条补缺 P2-20 已先后脱离栈）；
        // 全藏时栈高为 0，不占位。左右与工具栏同宽（跟随居中 568）。
        toolStripStack.axis = .vertical
        toolStripStack.spacing = 0
        toolStripStack.alignment = .fill
        toolStripStack.translatesAutoresizingMaskIntoConstraints = false
        // 浮条容器：竖栈装两条，间距 8；初始全藏、不占位。
        transientBarContainer.translatesAutoresizingMaskIntoConstraints = false
        transientBarStack.axis = .vertical
        transientBarStack.spacing = BearySpace.sm
        transientBarStack.alignment = .fill
        transientBarStack.translatesAutoresizingMaskIntoConstraints = false
        transientBarContainer.addSubview(transientBarStack)
        transientBarContainer.isHidden = true
        // 92 包整页列宽：贴边约束与居中约束二选一，由 updateColumnConstraints 按宽切换
        //（个人主页同款：lazy 式成对约束、状态变化时才切换）。居中约束初始不激活。
        // 窄屏分支：左右锚横向安全区（非 view 边缘）——竖屏安全区左右 inset 为 0，
        // 故竖屏几何不变；横屏（刘海/主屏幕指示器侧边 inset）与 iPad 窄分屏时，
        // 顶栏按钮、滚动内容、工具栏不再贴到安全区外。栏宽 ≥632 的居中约束不动。
        topBarLeadingConstraint = topBar.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor)
        topBarTrailingConstraint = topBar.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor)
        toolbarLeadingConstraint = toolbarContainer.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor)
        toolbarTrailingConstraint = toolbarContainer.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor)
        scrollLeadingConstraint = scrollView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor)
        scrollTrailingConstraint = scrollView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor)
        topBarCenterXConstraint = topBar.centerXAnchor.constraint(equalTo: view.centerXAnchor)
        topBarWidthConstraint = topBar.widthAnchor.constraint(equalToConstant: BearyDesktop.columnWidth)
        toolbarCenterXConstraint = toolbarContainer.centerXAnchor.constraint(equalTo: view.centerXAnchor)
        toolbarWidthConstraint = toolbarContainer.widthAnchor.constraint(equalToConstant: BearyDesktop.columnWidth)
        scrollCenterXConstraint = scrollView.centerXAnchor.constraint(equalTo: view.centerXAnchor)
        scrollWidthConstraint = scrollView.widthAnchor.constraint(equalToConstant: BearyDesktop.columnWidth)
        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            topBarLeadingConstraint!,
            topBarTrailingConstraint!,
            // 顶栏高与全站共用顶栏同口径 60（BearyTopBar.defaultHeight，
            // 2026-11-23 Li 定全站 60、2026-12-13 设置页落地；编辑器此前
            // 自写 44，返回玻璃圆填满栏高贴分隔线，本次一并对齐）：
            // 44 高的圆/胶囊居中，上下各留 8。
            topBar.heightAnchor.constraint(equalToConstant: BearyTopBar.defaultHeight),
            scrollView.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            toolbarBottomToKeyboardConstraint!,
            toolStripStack.leadingAnchor.constraint(equalTo: toolbarContainer.leadingAnchor, constant: BearySpace.lg),
            toolStripStack.trailingAnchor.constraint(equalTo: toolbarContainer.trailingAnchor, constant: -BearySpace.lg),
            // 选择条底贴工具栏顶。
            toolStripStack.bottomAnchor.constraint(equalTo: toolbarContainer.topAnchor),
            // 浮条容器：左右跟工具栏同宽；底边与工具栏顶边留 12pt
            //（2026-11-27 Li 定：跟 toolRowTopToSeparator 的 12pt 一致，约束定死；工具栏底锚键盘顶，键盘升起时浮条一起抬，间隙不变）。
            transientBarContainer.leadingAnchor.constraint(equalTo: toolbarContainer.leadingAnchor, constant: BearySpace.lg),
            transientBarContainer.trailingAnchor.constraint(equalTo: toolbarContainer.trailingAnchor, constant: -BearySpace.lg),
            transientBarContainer.bottomAnchor.constraint(equalTo: toolbarContainer.topAnchor, constant: -BearySpace.md),
            transientBarStack.topAnchor.constraint(equalTo: transientBarContainer.topAnchor),
            transientBarStack.leadingAnchor.constraint(equalTo: transientBarContainer.leadingAnchor),
            transientBarStack.trailingAnchor.constraint(equalTo: transientBarContainer.trailingAnchor),
            transientBarStack.bottomAnchor.constraint(equalTo: transientBarContainer.bottomAnchor),
            toolbarLeadingConstraint!,
            toolbarTrailingConstraint!,
            scrollLeadingConstraint!,
            scrollTrailingConstraint!,
            contentView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            contentView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            contentView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            contentView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
            contentStack.topAnchor.constraint(equalTo: contentView.topAnchor),
            contentStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            contentStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            contentStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        ])
    }

    /// 整页列宽：仅 iPad 且窗宽 ≥821、栏宽 ≥632（600＋两侧各 16）时顶栏/滚动区 600 居中、工具栏 568 居中
    /// （与详情共用 BearyDesktop.centerDiary），
    /// 窄屏恢复贴边；只在跨阈值时切换一次，分屏/旋转由 viewDidLayoutSubviews 的宽门驱动。
    func updateColumnConstraints() {
        let centered = BearyDesktop.centerDiary(in: view, paneWidth: view.bounds.width)
        guard centered != isColumnCentered else { return }
        isColumnCentered = centered
        topBarLeadingConstraint?.isActive = !centered
        topBarTrailingConstraint?.isActive = !centered
        toolbarLeadingConstraint?.isActive = !centered
        toolbarTrailingConstraint?.isActive = !centered
        scrollLeadingConstraint?.isActive = !centered
        scrollTrailingConstraint?.isActive = !centered
        topBarCenterXConstraint?.isActive = centered
        topBarWidthConstraint?.isActive = centered
        toolbarCenterXConstraint?.isActive = centered
        toolbarWidthConstraint?.isActive = centered
        scrollCenterXConstraint?.isActive = centered
        scrollWidthConstraint?.isActive = centered
    }

    /// 编辑器已改整页；iPad 列宽由本文件 updateColumnConstraints 定，
    /// preferredContentSize 不再决定外框尺寸，仅保留计算。
    /// 再与 88%/80% 封顶取小，故只给栈高会少一个顶栏高、短内容仍需内滚；顶栏必须计入。
    /// 量取口径：contentStack.systemLayoutSizeFitting（给定当前宽、纵向压缩），
    /// 栈内隐藏的 arranged 子项自动塌掉，正文/已选 Chip 行/图片/
    /// 引用（lite 卡）/引用面板各区当前可见高度全计入；栈边距由 fitting 自带。
    /// A3：规则框已移出内容栈、浮在工具栏上方，不再计入栈高（它盖在滚动区
    /// 底部，不另占 sheet 高）。
    /// 变化小于 0.5pt 不赋值，避免改 preferred → 容器重布局 → viewDidLayoutSubviews 的循环。
    func updatePreferredContentSize() {
        guard isViewLoaded else { return }
        // 首帧前 view.bounds 可能仍为 0：按窗口宽估算呈现宽（居中列 min(600, 窗口宽-80)、
        // 底 sheet 即窗口宽），先算出非 0 的首帧高，不以占位满高上屏；布局落定后再纠正。
        let fittingWidth: CGFloat
        if view.bounds.width > 0 {
            fittingWidth = view.bounds.width
        } else {
            // S8：本分支 view.bounds 已知为 0，故不以它作中间回退；窗口宽为准，
            // 未挂窗时回退 trait 默认列宽。阈值 821 / 居中 600 不动。
            let screenWidth = view.window?.bounds.width ?? bearyFallbackWidth(for: view)
            fittingWidth = screenWidth >= 821 ? min(600, screenWidth - 80) : screenWidth
        }
        guard fittingWidth > 0 else { return }
        // 钉住的工具栏不在内容栈里：sheet 高须另加它（面板打开时它隐藏，计 0）。
        // 高度取容器 fitting（内容驱动：分隔线 1 + 间距 12 + 工具行 + 底 6），不硬编码；
        // 容器本身无高度约束，fitting 不会被自身约束带偏。
        let toolbarHeight: CGFloat
        if toolbarContainer.isHidden {
            toolbarHeight = 0
        } else {
            toolbarHeight = toolbarContainer.systemLayoutSizeFitting(
                CGSize(width: toolbarContainer.bounds.width > 0 ? toolbarContainer.bounds.width : fittingWidth, height: UIView.layoutFittingCompressedSize.height),
                withHorizontalFittingPriority: .required,
                verticalFittingPriority: .fittingSizeLevel
            ).height
        }
        let targetSize = CGSize(width: fittingWidth, height: UIView.layoutFittingCompressedSize.height)
        let fitted = contentStack.systemLayoutSizeFitting(targetSize, withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
        // meta 行已移出内容栈固定工具栏上方（2026-12-17），高度另加：
        // 容器拟合高（按实际宽流式排布实测，2026-12-21 重做：不再读
        // bounds.height，布局前读旧高正是天气/标签被裁的来源之一）
        // ＋上下间距，未搭建时计 0。拟合宽认容器实宽；首帧实宽为 0
        // 时按列宽估（居中 600 列扣左右 lg，窄屏扣左右 lg）。
        let metaHeight: CGFloat
        if metaFlowView.superview == nil {
            metaHeight = 0
        } else {
            let metaWidth = metaFlowView.bounds.width > 0
                ? metaFlowView.bounds.width
                : max(0, (BearyDesktop.centerDiary(in: view, paneWidth: fittingWidth)
                    ? BearyDesktop.columnWidth : fittingWidth) - BearySpace.lg * 2)
            let songHeight = songMetaButton.isHidden ? 0
                : songMetaButton.fittingHeight(forWidth: metaWidth) + metaSectionStack.spacing
            metaHeight = metaFlowView.fittingHeight(forWidth: metaWidth) + songHeight + BearySpace.sm * 2
        }
        let total = fitted.height + BearyTopBar.defaultHeight + toolbarHeight + metaHeight
        guard abs(preferredContentSize.height - total) > 0.5 else {
            return
        }
        preferredContentSize = CGSize(width: fittingWidth, height: total)
        setNeedsLayoutUnlessPresenting()
    }

    /// 87 包修法：转场进行中只改 preferredContentSize，不同步触发 superview 布局。
    /// 转场里 setNeedsLayout 会重入呈现层布局（天气看门狗事故同源）；且此时 sheet
    /// 容器布局本就从 preferredContentSize 读高，不会丢高度；转场结束后 viewDidAppear
    /// 补一次 setNeedsLayout 让高度 settle。判定用 UIKit 现成的 isBeingPresented，
    /// 不新增状态（呈现控制器类是 SceneDelegate.swift 文件私有的，跨文件读 flag
    /// 要改可见性，反而更重）。
    func setNeedsLayoutUnlessPresenting() {
        if !isBeingPresented {
            view.superview?.setNeedsLayout()
        }
    }

    func buildTopBar() {
        // Resolve an edit's actual assignment before building the menu.
        // A new diary without an explicit choice remains uncategorized.
        restoreInitialBookSelection()
        // 玻璃批：顶栏实色 surface 底会盖住 view 的玻璃背板，改 clear 让玻璃透出来；分隔线不动。
        topBar.backgroundColor = UIColor.clear
        // 分隔线纯装饰、不吞点：顶栏钮均为 44 高居中于 60 高顶栏，
        // 本线在钮之后加入，不关交互会截掉贴线那条命中带。
        topSeparator.isUserInteractionEnabled = false
        // 全屏页左上角统一左箭头：此前是 plain X 叉叉，现改 icon_back 24pt
        // 墨色（深色反白走 ink 动态色）、44pt 热区；VoiceOver 读“返回”。
        // 行为不变：引用面板打开时本钮只退面板（面板现为通顶底 sheet，退面板即
        // 关 sheet，见 didTapCancel 的 quotePanelOpen 分支）；面板关着时点按
        // 仍走 didTapCancel 原取消流程（存草稿/清临时文件）。
        cancelButton.setTitle(nil, for: .normal)
        cancelButton.setImage(BearyIconImages.image(named: "icon_back", pointSize: 24), for: .normal)
        cancelButton.tintColor = BearyColors.ink
        cancelButton.accessibilityLabel = NSLocalizedString("topbar.back", comment: "")
        cancelButton.contentEdgeInsets = .zero
        cancelButton.addTarget(self, action: #selector(didTapCancel), for: .touchUpInside)
        cancelButton.bearyAddPressFeedback()
        // 保存：「保存」文字套液态玻璃胶囊（Li 2026-12-13 定，覆盖
        // 2026-12-12 裸文字版；本地版没东西可“发布”，文字仍是保存）。
        // 44 高与左上返回圆同高同基线，草稿/日记本裸图标同为 44 框；
        // 着色/置灰走 refreshPublishAppearance，形态两态不变。
        publishButton.setTitle(NSLocalizedString("books.save", comment: ""), for: .normal)
        publishButton.setImage(nil, for: .normal)
        publishButton.accessibilityLabel = NSLocalizedString("books.save", comment: "")
        publishButton.glassInteractive = true
        // 标题走 cappedFont（上限 20），超大字号档不被固定高度裁剪。
        publishButton.titleLabel?.font = BearyDynamicType.cappedFont(for: UIFont.systemFont(ofSize: 16, weight: .bold)) // beary-lint: allow
        // 字号由 refreshPublishButtonWidth 按 trait 手动缩放并量宽，
        // 关自动调整防双轨：自动缩放不认 20 上限、与量宽字体不一致。
        publishButton.titleLabel?.adjustsFontForContentSizeCategory = false
        // 保存两字恒横排：宽度按实际字号算（见 refreshPublishButtonWidth），
        // 单行兜底，宽度差一线也不逐字竖排。
        publishButton.titleLabel?.numberOfLines = 1
        publishButton.titleLabel?.lineBreakMode = .byTruncatingTail
        publishButton.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        publishButton.contentEdgeInsets = UIEdgeInsets(top: 0, left: BearySpace.lg, bottom: 0, right: BearySpace.lg)
        publishButton.titleEdgeInsets = .zero
        publishButton.bearyAddPressFeedback()
        publishButton.addTarget(self, action: #selector(didTapPublish), for: .touchUpInside)
        // 保存中 spinner：胶囊正中转圈、文字隐去，胶囊宽高不变、
        // 邻钮不跳位（见 refreshPublishBusyState）。
        publishRingView.translatesAutoresizingMaskIntoConstraints = false
        publishRingView.isHidden = true
        publishRingView.isUserInteractionEnabled = false
        publishButton.addSubview(publishRingView)
        NSLayoutConstraint.activate([
            publishRingView.centerXAnchor.constraint(equalTo: publishButton.centerXAnchor),
            publishRingView.centerYAnchor.constraint(equalTo: publishButton.centerYAnchor),
            publishRingView.widthAnchor.constraint(equalToConstant: 18),
            publishRingView.heightAnchor.constraint(equalToConstant: 18),
        ])
        // 顶栏标题靠左：新日记/编辑日记两态，17 semibold 固定容器封顶，
        // 墨色；单行截断，抗压低于右组钮（大字号/窄屏先截标题不挤钮）。
        topTitleLabel.text = NSLocalizedString(isEditMode ? "composer.title.edit" : "composer.title.new", comment: "")
        topTitleLabel.font = BearyDynamicType.cappedFont(for: UIFont.systemFont(ofSize: 17, weight: .semibold)) // beary-lint: allow
        topTitleLabel.textColor = BearyColors.ink
        topTitleLabel.numberOfLines = 1
        topTitleLabel.lineBreakMode = .byTruncatingTail
        topTitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        topTitleLabel.accessibilityTraits = .header
        topTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        topBar.addSubview(topTitleLabel)
        for v in [cancelButton, publishButton, topSeparator] {
            v.translatesAutoresizingMaskIntoConstraints = false
            topBar.addSubview(v)
        }
        // v6-3：草稿 pill 文字 → 纯图标：定版 icon_draft_box_24 24pt 墨色（深色反白），
        // 2026-12-14 Li 定去玻璃圆底裸图标（玻璃只留返回/保存），
        // 无文字、无数量角标、44pt 热区，位置仍在发布钮左边；行为全保留（点开草稿箱、
        // 引用面板打开时随发布钮同藏、iPad 动作表单锚点仍为本钮，见 didTapDraftBox
        // 与 setQuotePanelOpen）；数量只在草稿箱内可见，不再画在钮上。
        // 编辑态与日记本钮同口径隐藏（编辑不切草稿，点了只 toast 是半摆设）：
        // 隐藏且宽度收 0（refreshDraftPillWidth），标题右缘随之伸到保存钮边。
        draftPillButton.setTitle(nil, for: .normal)
        draftPillButton.setAttributedTitle(nil, for: .normal)
        draftPillButton.setImage(BearyIconImages.image(named: "icon_draft_box_24", pointSize: 24), for: .normal)
        draftPillButton.tintColor = BearyColors.ink
        draftPillButton.accessibilityLabel = NSLocalizedString("settings.data_status.drafts", comment: "")
        draftPillButton.titleEdgeInsets = .zero
        draftPillButton.contentEdgeInsets = .zero
        draftPillButton.addTarget(self, action: #selector(didTapDraftBox), for: .touchUpInside)
        draftPillButton.bearyAddPressFeedback()
        BearyMotion.setHidden(isEditMode, on: draftPillButton)
        draftPillButton.translatesAutoresizingMaskIntoConstraints = false
        topBar.addSubview(draftPillButton)
        // 顶栏日记本钮：纯图标 24pt 墨色、44pt 热区，紧贴发布钮左侧（间距 8，
        // 与现行顶栏钮间距一致）；新建与编辑同显（编辑可改归属），菜单由
        // refreshBookMenu 按本列表重建，当前本打勾。
        bookButton.setImage(BearyIconImages.image(named: "icon_diary", pointSize: 24), for: .normal)
        bookButton.tintColor = BearyColors.ink
        bookButton.accessibilityLabel = NSLocalizedString("books.composer_button", comment: "")
        bookButton.menu = makeBookMenu()
        bookButton.showsMenuAsPrimaryAction = true
        bookButton.bearyAddPressFeedback()
        bookButton.translatesAutoresizingMaskIntoConstraints = false
        topBar.addSubview(bookButton)
        NSLayoutConstraint.activate([
            cancelButton.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 16),
            cancelButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            cancelButton.widthAnchor.constraint(equalToConstant: 44),
            cancelButton.heightAnchor.constraint(equalToConstant: 44),
            // 顶栏标题贴返回圆右侧靠左，右缘不越草稿钮。
            topTitleLabel.leadingAnchor.constraint(equalTo: cancelButton.trailingAnchor, constant: BearySpace.md),
            topTitleLabel.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            topTitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: draftPillButton.leadingAnchor, constant: -BearySpace.sm),
            // 顶栏右上角三钮间距：钮框间 gap 统一 4（2026-12-20 标题恢复
            // 预览 v2 定：8→4 给靠左标题留空，按钮与图标尺寸不变；
            // 草稿—日记本、日记本—保存同口径，新建与编辑同排）。
            // 右沿留白仍 16，与左沿返回钮对称口径不变。
            bookButton.trailingAnchor.constraint(equalTo: publishButton.leadingAnchor, constant: -BearySpace.xs),
            bookButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            bookButton.widthAnchor.constraint(equalToConstant: 44),
            bookButton.heightAnchor.constraint(equalToConstant: 44),
            draftPillButton.trailingAnchor.constraint(equalTo: bookButton.leadingAnchor, constant: -BearySpace.xs),
            draftPillButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            draftPillButton.heightAnchor.constraint(equalToConstant: 44),
            publishButton.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -16),
            publishButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            // 玻璃胶囊高 44，与返回圆同高同基线。
            publishButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            topSeparator.leadingAnchor.constraint(equalTo: topBar.leadingAnchor),
            topSeparator.trailingAnchor.constraint(equalTo: topBar.trailingAnchor),
            topSeparator.bottomAnchor.constraint(equalTo: topBar.bottomAnchor),
            // 全站分隔线统一 dividerHeight 0.5pt（2026-12-20 Li 定），顶栏线与行间线同档。
        ])
        // 清单第 15 项：发布钮显式宽度约束（初值由 refreshPublishButtonWidth 按当前标题算出，
        // 此后标题/图标/边距每次变化都经 refreshPublishBusyState 重算，见该函数末尾）。
        let publishWidth = publishButton.widthAnchor.constraint(equalToConstant: 0)
        publishWidth.isActive = true
        publishWidthConstraint = publishWidth
        refreshPublishButtonWidth()
        refreshPublishAppearance()
        // 清单第 15 项：草稿 pill 显式宽度约束（随 pill 从工具栏搬到顶栏，口径不变；
        // 纯图标固定 44，宽度由 refreshDraftPillWidth 钉死，不再按标题/计数重算（审计第 25 项）。
        let draftPillWidth = draftPillButton.widthAnchor.constraint(equalToConstant: 0)
        draftPillWidth.isActive = true
        draftPillWidthConstraint = draftPillWidth
        refreshDraftPillWidth()
        refreshBookMenu()
        // 草稿 pill 抗压钉死（2026-10-29）：99 包真机上 pill 在工具栏右端完全不渲染，
        // 静态排查已排除隐藏/移除/宽度为 0/溢出；剩余疑似布局引擎在某次布局中压没了它，
        // 故把水平抗压提到 required，让标题先截断而不是 pill 被压没。
        draftPillButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        // 日记本钮同为固定 44 图标钮，抗压同款钉死。
        bookButton.setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    /// 保存胶囊显式宽度：只按常态「保存」文字＋左右内边距算，胶囊 hug
    /// 内容——旧版预留「保存中…」忙态宽、文字居中，视觉上与左邻钮的
    /// 间距被撑大一截（2026-12-13 Li 实测间距不一致根因）。忙态改
    /// 胶囊内转圈＋文字隐去（refreshPublishBusyState），宽高不变、
    /// 邻钮不跳位，故宽度只认常态一档；字号档变化时重算（trait 回调）。
    func refreshPublishButtonWidth() {
        // 按本页 traitCollection 的实际字号档缩放再量宽：cappedFont 走
        // UIFontMetrics.default 无 trait 口径（系统默认档），Li 的字号档
        // 更大时 titleLabel 实际渲染字号比量宽用的大，胶囊宽差一截、
        // 「保存」逐字竖排（2026-12-16 Li 真机）。量宽与渲染用同一字体，
        // 上限仍 20、开发者字号倍率同 cappedFont 口径。
        let base = UIFont.systemFont(ofSize: 16, weight: .bold) // beary-lint: allow
        let devScale = BearyDevPreviewState.fontScale
        let sized = devScale == 1.0 ? base : base.withSize(base.pointSize * CGFloat(devScale))
        var font = UIFontMetrics.default.scaledFont(for: sized, compatibleWith: traitCollection)
        if font.pointSize > BearyDynamicType.fixedContainerMaxPointSize {
            font = base.withSize(BearyDynamicType.fixedContainerMaxPointSize)
        }
        // 全仓等宽数字：量宽与渲染同用这一最终字体，不分叉。
        font = BearyDynamicType.tabular(font)
        publishButton.titleLabel?.font = font
        let textWidth = ceil((NSLocalizedString("books.save", comment: "") as NSString).size(withAttributes: [NSAttributedString.Key.font: font]).width)
        // +2 余量：两字宽与内边距恰好严丝合缝时，渲染取整差一线就换行。
        publishWidthConstraint?.constant = publishButton.contentEdgeInsets.left + textWidth + BearySpace.xs / 2 + publishButton.contentEdgeInsets.right
    }

    /// 保存胶囊外观跟随启用态：可保存＝橙玻璃着色＋onBrand 深墨字
    /// （橙底前景口径与 primaryPill(.orange) 一致，深浅恒墨色保对比）；
    /// 不可保存＝中性玻璃＋灰字，胶囊形态不变、不像裸灰字禁用态。
    /// glassTint 同值赋值在 BearyGlassButton 内已短路，打字高频调用不重建玻璃。
    func refreshPublishAppearance() {
        if publishButton.isEnabled {
            publishButton.accessibilityTraits.remove(.notEnabled)
            publishButton.glassTint = BearyColors.orange
            publishButton.setTitleColor(BearyColors.onBrand, for: .normal)
            publishButton.tintColor = BearyColors.onBrand
            publishRingView.tintColor = BearyColors.onBrand
        } else {
            publishButton.accessibilityTraits.insert(.notEnabled)
            publishButton.glassTint = BearyGlass.neutralTint
            publishButton.setTitleColor(BearyColors.gray, for: .normal)
            publishButton.tintColor = BearyColors.gray
            publishRingView.tintColor = BearyColors.gray
        }
    }

    // 109：标题输入区见 buildHeadlineField（内容栈首项）；进页聚焦默认
    // 仍只走正文 textView（见 viewDidAppear），标题框点按聚焦、回车跳正文。

    /// 109 标题输入区（新写）：内容栈首项。单行 UITextView + 底部细线，
    /// 回车跳正文；输入变化即走草稿防抖保存（与正文同流），不另起定时器。
    func buildHeadlineField() {
        headlineWrap.translatesAutoresizingMaskIntoConstraints = false
        headlineField.translatesAutoresizingMaskIntoConstraints = false
        headlinePlaceholderLabel.translatesAutoresizingMaskIntoConstraints = false
        headlineClearButton.translatesAutoresizingMaskIntoConstraints = false
        headlineField.font = headlineFont
        headlineField.textColor = BearyColors.ink
        headlineField.backgroundColor = UIColor.clear
        headlineField.textContainerInset = UIEdgeInsets.zero
        headlineField.textContainer.lineFragmentPadding = 0
        // 多行口径（2026-12-12 Li 定）：容器宽跟随视图宽，长标题自然换行，
        // 高度随行数长（updateHeadlineHeight）；回车仍在 delegate 里拦、跳正文。
        headlineField.textContainer.widthTracksTextView = true
        headlineField.isScrollEnabled = false
        headlineField.showsHorizontalScrollIndicator = false
        headlineField.showsVerticalScrollIndicator = false
        headlineField.returnKeyType = .next
        headlineField.delegate = self
        headlineField.typingAttributes = [.font: headlineFont, .foregroundColor: BearyColors.ink]
        headlineField.accessibilityLabel = NSLocalizedString("settings.import.manual_role_title", comment: "")
        headlineField.accessibilityUserInputLabels = [NSLocalizedString("settings.import.manual_role_title", comment: "")]
        headlinePlaceholderLabel.text = NSLocalizedString("composer.headline.placeholder", comment: "")
        headlinePlaceholderLabel.isAccessibilityElement = false
        headlinePlaceholderLabel.font = headlinePlaceholderFont
        headlinePlaceholderLabel.textColor = BearyColors.gray
        headlinePlaceholderLabel.isUserInteractionEnabled = false
        // 窄屏 5 项之 5：标题清除钮改官方 beary-ui icon_close（16pt，与位置
        // 清除钮同口径），不再混用 SF Symbol xmark.circle.fill——本文件内
        // 关闭类图标至此一律 icon_close，不补新资产、不自绘。
        // 清除钮形制与主搜索同款：26 圆 surface2 底＋icon_close 13 灰。
        headlineClearButton.setImage(BearyIconImages.image(named: "icon_close", pointSize: 13), for: .normal)
        headlineClearButton.tintColor = BearyColors.gray
        headlineClearButton.backgroundColor = BearyColors.surface2
        headlineClearButton.layer.cornerRadius = 13 // beary-lint: allow（26 圆半高，与主搜索清除钮同值）
        headlineClearButton.clipsToBounds = true
        headlineClearButton.isHidden = true
        headlineClearButton.addTarget(self, action: #selector(clearHeadline), for: .touchUpInside)
        headlineWrap.addSubview(headlineField)
        headlineWrap.addSubview(headlinePlaceholderLabel)
        headlineWrap.addSubview(headlineClearButton)
        headlineWrap.addSubview(headlineRule)
        contentStack.addArrangedSubview(headlineWrap)
        headlineHeightConstraint = headlineField.heightAnchor.constraint(equalToConstant: max(28, ceil(headlineFont.lineHeight) + 2))
        NSLayoutConstraint.activate([
            headlineField.topAnchor.constraint(equalTo: headlineWrap.topAnchor),
            headlineField.leadingAnchor.constraint(equalTo: headlineWrap.leadingAnchor),
            headlineField.trailingAnchor.constraint(equalTo: headlineWrap.trailingAnchor),
            headlineHeightConstraint!,
            headlinePlaceholderLabel.topAnchor.constraint(equalTo: headlineField.topAnchor),
            headlinePlaceholderLabel.leadingAnchor.constraint(equalTo: headlineField.leadingAnchor),
            headlinePlaceholderLabel.trailingAnchor.constraint(lessThanOrEqualTo: headlineWrap.trailingAnchor),
            headlineClearButton.trailingAnchor.constraint(equalTo: headlineWrap.trailingAnchor),
            headlineClearButton.topAnchor.constraint(equalTo: headlineField.topAnchor, constant: 2),
            headlineClearButton.widthAnchor.constraint(equalToConstant: 26),
            headlineClearButton.heightAnchor.constraint(equalToConstant: 26),
            headlineRule.topAnchor.constraint(equalTo: headlineField.bottomAnchor, constant: BearySpace.tightGap),
            headlineRule.leadingAnchor.constraint(equalTo: headlineWrap.leadingAnchor),
            headlineRule.trailingAnchor.constraint(equalTo: headlineWrap.trailingAnchor),
            headlineRule.bottomAnchor.constraint(equalTo: headlineWrap.bottomAnchor),
        ])
        // 审计三轮第 2 项：命中钮不进 headlineWrap（44 高以标题行为中心会伸出 wrap
        // 上沿、命中又被 wrap 边界裁掉），改浮在内容栈上层，右缘与视觉钮对齐，
        // 全 44×44 都在内容栈内可点；视觉钮只留样子，读屏元素只留命中钮。
        headlineClearHitButton.translatesAutoresizingMaskIntoConstraints = false
        headlineClearHitButton.addTarget(self, action: #selector(clearHeadline), for: .touchUpInside)
        headlineClearHitButton.accessibilityLabel = NSLocalizedString("composer.clear_title_accessibility", comment: "")
        headlineClearButton.isAccessibilityElement = false
        contentStack.addSubview(headlineClearHitButton)
        NSLayoutConstraint.activate([
            headlineClearHitButton.trailingAnchor.constraint(equalTo: headlineClearButton.trailingAnchor),
            headlineClearHitButton.centerYAnchor.constraint(equalTo: headlineClearButton.centerYAnchor),
            headlineClearHitButton.widthAnchor.constraint(equalToConstant: 44),
            headlineClearHitButton.heightAnchor.constraint(equalToConstant: 44),
        ])
        // 2026-11-22 纵向位置修（问题 A）：标题字顶离顶栏分隔线约 19pt，
        // 正文首行字顶离标题分隔线也应约 19pt 才平均。2026-12-14 正文行距
        // 收紧到字号×1.41 后首行行片段变矮、字顶上移，标题后间距按旧
        // 1.7 倍与新 pitch 差的一半补回，视觉空距与收紧前一致。
        let headlineBodySpacing = 6 + max(0, (bodyFont.lineHeight * 1.7 - bodyFont.pointSize * BearyDynamicType.bodyLineHeightRatio) / 2)
        contentStack.setCustomSpacing(headlineBodySpacing, after: headlineWrap)
    }

    @objc func clearHeadline() {
        // 清除按钮直接赋值，不会走标题的 textViewDidChange。回填标题仍不算输入。
        stopWeatherForInput()
        headlineField.attributedText = NSAttributedString()
        headlineField.typingAttributes = [.font: headlineFont, .foregroundColor: BearyColors.ink]
        headlineDidChange()
    }

    /// 标题占位与清除钮：占位只在空标题时显；清除钮只在编辑中且非空时显，
    /// 显时正文右留 44pt 不让末字被 44pt 命中钮盖住（原 28pt 只够 22pt 视觉钮）。
    func refreshHeadlineChrome() {
        let empty = (headlineField.attributedText?.length ?? 0) == 0
        BearyMotion.setHidden(!empty, on: headlinePlaceholderLabel)
        let showClear = headlineField.isFirstResponder && !empty
        BearyMotion.setHidden(!showClear, on: headlineClearButton)
        BearyMotion.setHidden(!showClear, on: headlineClearHitButton)
        headlineField.textContainerInset = UIEdgeInsets(top: 0, left: 0, bottom: 0, right: showClear ? 44 : 0) // beary-lint: allow
        updateHeadlineHeight()
    }

    /// 标题多行高度：按当前宽量 fitting 高写入约束（宽未落位时保持单行高，
    /// viewDidLayoutSubviews 宽变化时再纠正）；同值不赋值防布局循环。
    func updateHeadlineHeight() {
        let minHeight = max(28, ceil(headlineFont.lineHeight) + 2)
        let width = headlineField.bounds.width
        guard width > 0 else {
            if headlineHeightConstraint?.constant != minHeight {
                headlineHeightConstraint?.constant = minHeight
            }
            return
        }
        let fitted = headlineField.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let target = max(minHeight, ceil(fitted) + 2)
        if abs((headlineHeightConstraint?.constant ?? 0) - target) > 0.5 {
            headlineHeightConstraint?.constant = target
        }
    }

    /// 标题回填/清空统一入口：纯文本记号转回熊脸附件（换行压成空格保单行），
    /// 之后 typingAttributes 复位，免得附件后的打字跟了附件字体。
    func setHeadlineText(_ plain: String?) {
        let text = (plain ?? "").replacingOccurrences(of: "\n", with: " ")
        headlineField.attributedText = BearyText.inlineAttributedText(from: text, font: headlineFont, color: BearyColors.ink, paragraphStyle: nil, dark: headlineIsDark, gifImageKeys: inlineGifKeys, gifFirstFrames: gifFirstFrames)
        headlineField.typingAttributes = [.font: headlineFont, .foregroundColor: BearyColors.ink]
        refreshHeadlineChrome()
        // 回填／清空后标题 GIF 覆盖层同步（附件重建过，位置要重算）。
        refreshEditorGIFOverlays()
    }

    func headlineDidChange() {
        // GIF 覆盖层先刷新：标题打字走 textViewDidChange 的 headline 分支
        // 进来、清标题等程序化路径直接调这里，附件位置与覆盖视图同步。
        refreshEditorGIFOverlays()
        // 审计第 26 项：标题变化（打字、清标题、图片插入、粘贴改写均走这里）
        // 递增编辑版本，使在途的异步草稿恢复不再覆盖已填的标题。
        editorEditVersion += 1
        refreshHeadlineChrome()
        updatePreferredContentSize()
        updatePublishState()
        scheduleDraftSave()
    }

    /// 标题聚焦（2026-11-01 Li 定：点标题只聚焦，不做任何页面滚动/跳动）。
    /// 此前“先上滑、0.35 秒后闪回标题行”正是本函数 + 键盘完成回调的
    /// 标题抵消/守卫复查两路打架所致；本支把标题滚动链整段删掉
    /// （快照/代次/延迟复查/抵消/守卫函数/滚动区 delegate 守卫一并清），
    /// 不留半截逻辑。标题本身是单行输入框，聚焦后光标即在可视区内，
    /// 不需要外层滚动兜底；正文聚焦滚动口径一字不动。
    func headlineDidBeginEditing() {
        lastFocusedComposerInput = .headline
        refreshHeadlineChrome()
    }

    func buildTextArea() {
        buildHeadlineField()
        // 正文/标题只收 Writing Tools 纯文本结果（记号纯文本模型）。
        configureWritingToolsResultOptions()
        textView.accessibilityLabel = NSLocalizedString("settings.import.manual_role_body", comment: "")
        textView.accessibilityUserInputLabels = [NSLocalizedString("settings.import.manual_role_body", comment: "")]
        textView.delegate = self
        textView.textStorage.delegate = self
        let fusion = textView.fusion
        let session = SessionManager.shared.currentSessionGeneration
        let epoch = SessionManager.shared.currentAuthEpoch
        fusion.permitted = { [weak self] in
            guard let self else { return false }
            return session == SessionManager.shared.currentSessionGeneration
                && epoch == SessionManager.shared.currentAuthEpoch
                && !self.isPublishOriginMismatch() && !self.editOriginFrozen
                && !self.editDocumentRetiredByClear && !self.writingToolsSessionActive
        }
        fusion.didReflow = { [weak self] in
            guard let self, self.textView.window != nil, UIApplication.shared.applicationState == .active,
                  !self.editOriginFrozen, !self.editDocumentRetiredByClear, !self.isPublishOriginMismatch() else { return }
            self.bodyGIFOverlay.clear()
            self.bodyMoodOverlay.clear()
            self.refreshEditorGIFOverlays()
            self.updateTextViewHeight()
            self.updatePreferredContentSize()
        }
        for name in [Notification.Name.bearyUserDidChange, .bearyLocalDataDidClear,
                     BearyLocalClearDurableState.didBeginNotification, BearyAPI.authEpochDidChange, // local-first: allow Observe local invalidation only.
                     .bearyPeoplePrivacySourcesDidChange] {
            NotificationCenter.default.addObserver(fusion, selector: #selector(BearyBodyFusion.cancelFromNotification(_:)),
                                                   name: name, object: nil)
        }
        textView.font = bodyFont
        textView.textColor = BearyColors.ink
        // 无框正文：透明底。正式修法（2026-10-26，微信输入法×编辑器隔离结论）：
        // 根因是正文区自身滚动关闭——isScrollEnabled=false 时微信输入法打不上字，
        // 改 true 后真机已证实能打，故自身滚动保持开启，绝不能改回去。
        // typingAttributes 恢复段落样式（正文统一行距，字号×1.41）：
        // 之前去掉段落样式只证明了它单独不是根因；段落样式×可滚动这个组合此前
        // 从未在真机验过，组合待真机复验。
        // 已填入的正文行高仍由 applyBodyLineHeight() 套统一口径（见 setupEditContent/restoreDraft）。
        // 编辑器批：倍数抽成局部量，placeholder 基线偏移与 caret 锚定同用它（见下）。
        let bodyLineMultiple = BearyDynamicType.bodyLineHeightMultiple
        let bodyParagraph = NSMutableParagraphStyle()
        bodyParagraph.lineHeightMultiple = bodyLineMultiple
        textView.typingAttributes = [.font: bodyFont, .foregroundColor: BearyColors.ink, .paragraphStyle: bodyParagraph]
        // caret 锚定同用该倍数（见 BearyBodyTextView.fixedLineHeightMultiple）：光标处
        // 属性 lookup 在输入法提交文本上不可靠，固定倍数优先，防回退居中致光标偏上。
        textView.fixedLineHeightMultiple = bodyLineMultiple
        textView.onPasteImageRejected = { [weak self] in
            guard let self = self else { return }
            self.showToast(message: NSLocalizedString("composer.paste_image_use_image_button", comment: ""))
        }
        textView.backgroundColor = UIColor.clear
        textView.layer.cornerRadius = 0
        textView.isScrollEnabled = true
        textView.textContainer.lineFragmentPadding = 0
        textView.textContainerInset = UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        placeholderLabel.font = bodyFont
        // 占位灰走统一 gray token（旧 alpha(gray,0.7) 浅色仅约 3.0:1，
        // 不达 17pt 以下文字 4.5:1；2026-12-15 灰字统一）。
        placeholderLabel.textColor = BearyColors.gray
        // 正文空态随机句（2026-12-19 Li 定）：新建随机一句、点省略号填入，
        // 编辑已有日记保留原占位；搭建与填入见 BearyComposerText.setupBodyPlaceholder。
        setupBodyPlaceholder()
        textView.translatesAutoresizingMaskIntoConstraints = false
        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(textView)
        textView.addSubview(placeholderLabel)
        let textHeightConstraint = textView.heightAnchor.constraint(equalToConstant: 140)
        textViewHeightConstraint = textHeightConstraint
        let placeholderTop = placeholderLabel.topAnchor.constraint(equalTo: textView.topAnchor, constant: bodyFont.ascender * (bodyLineMultiple - 1))
        placeholderTopConstraint = placeholderTop
        NSLayoutConstraint.activate([
            // 自身滚动开启后 textView 无内在高度：先给下限 140（正式修法前原值），
            // 实际高度由 updateTextViewHeight() 随 contentSize 动态更新（下限 140、上限按 sheet 封顶算）。
            textHeightConstraint,
            // 编辑器批同款（基线对齐）：行高倍数把首行基线推到片段顶 + ascender × 倍数，
            // 占位 label 若贴顶 0，其基线会比打出来的字高 ascender × (倍数 − 1)，
            // 空态占位与落字位置对不上；占位顶下移该量，让两者基线重合。
            placeholderTop,
            placeholderLabel.leadingAnchor.constraint(equalTo: textView.leadingAnchor),
            placeholderLabel.trailingAnchor.constraint(lessThanOrEqualTo: textView.trailingAnchor),
        ])
        contentStack.setCustomSpacing(12, after: textView)
    }

    /// 正文区动态高度：随内容撑高（下限 140），上限按 sheet 可用高度封顶，
    /// 让工具栏始终可见、超长只在区内滚动。
    /// 容器高取 view.window bounds（未挂窗时回退屏高），窗口宽阈值 821 与呈现层分流一致。
    func updateTextViewHeight() {
        guard isViewLoaded, let heightConstraint = textViewHeightConstraint else { return }
        // 宽度：布局前 bounds 可能为 0，走 updatePreferredContentSize 同款窗口宽估算
        // （未挂窗回退 trait 默认列宽）；前两支已处理 textView/view 的实宽，本支 view 宽已知为 0。
        let width: CGFloat
        if textView.bounds.width > 0 {
            width = textView.bounds.width
        } else if view.bounds.width > 0 {
            width = view.bounds.width
        } else {
            let screenWidth = view.window?.bounds.width ?? bearyFallbackWidth(for: view)
            width = screenWidth >= 821 ? min(600, screenWidth - 80) : screenWidth
        }
        guard width > 0 else { return }
        // 栈内除正文外的高度：当前栈 fitting 高减去当前正文约束高（间距已含在 fitting 内）。
        let fittingWidth = view.bounds.width > 0 ? view.bounds.width : width
        let stackHeight = contentStack.systemLayoutSizeFitting(
            CGSize(width: fittingWidth, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        ).height
        let othersHeight = stackHeight - heightConstraint.constant
        // 2026-11-01 空白根因修：旧口径按底 sheet 封顶（容器高 ×0.88/0.80）
        // 再减顶栏/工具栏/其他区/键盘高算正文高，但编辑器自 92 包起已是
        // .fullScreen 整页（SceneDelegate.configureComposerPresentation），
        // 0.88 系数本身就是 sheet 时代残留；更关键的是正文高只随内容走，
        // 内容栈顶对齐、短于滚动区时，滚动区剩余高度就成了正文末行与
        // 工具栏之间的死空白——键盘收起实测约 114pt、升起实测约 150pt，
        // 与键盘 inset 无关（收起时 inset 已为 0，升起也有空白）。
        // 新口径：正文区撑满滚动区可用高（滚动区帧底已锚工具栏顶、
        // 工具栏底已锚键盘顶，键盘高不再另减，减了就是 double-count）。
        // 内容短时区高 = 可用高，空白变可点按的正文区（点按落光标到末尾）；
        // 内容长时区高仍 = 可用高，超长走正文内层滚动，工具栏始终可见。
        // 下限仍保 140（可用高不足时外层滚动兜底，口径不变）。
        // 撑满口径下 toolbarHeight 不再参与目标计算（滚动区帧高已含工具栏位置），
        // 仅未布局回退分支仍用它。
        let availableHeight = scrollView.bounds.height
        let target: CGFloat
        if availableHeight > 0 {
            target = max(140, availableHeight - othersHeight)
        } else {
            // R2 G-12：正文全文测量与工具栏 fitting 只在未布局回退分支
            // 用得上，正常逐键路径不再白算（长文 sizeThatFits 是 O(n)）。
            let contentHeight = textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
            // 钉住的工具栏不在内容栈里：同 updatePreferredContentSize 口径另加（隐藏计 0）。
            let toolbarHeight: CGFloat
            if toolbarContainer.isHidden {
                toolbarHeight = 0
            } else {
                toolbarHeight = toolbarContainer.systemLayoutSizeFitting(
                    CGSize(width: toolbarContainer.bounds.width > 0 ? toolbarContainer.bounds.width : fittingWidth, height: UIView.layoutFittingCompressedSize.height),
                    withHorizontalFittingPriority: .required,
                    verticalFittingPriority: .fittingSizeLevel
                ).height
            }
            // 未布局时 bounds 为 0：回退旧封顶口径，布局落定后重算纠正。
            let containerHeight = view.window?.bounds.height ?? view.bounds.height
            let windowWidth = view.window?.bounds.width ?? bearyFallbackWidth(for: view)
            let sheetCap = containerHeight * (windowWidth >= 821 ? 0.80 : 0.88)
            let cap = sheetCap - 44 - toolbarHeight - othersHeight - currentKeyboardHeight
            target = min(max(contentHeight, 140), max(140, cap))
        }
        guard abs(heightConstraint.constant - target) > 0.5 else { return }
        heightConstraint.constant = target
    }

    /// 已填入的正文套统一行高（字号×1.41）（只换呈现属性，不改文字与光标语义；空文本只留 typingAttributes）。
    func applyBodyLineHeight() {
        guard !writingToolsSessionActive else {
            bodyLineHeightRefreshPending = true
            return
        }
        bodyLineHeightRefreshPending = false
        let current = textView.attributedText ?? NSAttributedString()
        guard current.length > 0 else {
            indentationEdits.reset()
            return
        }
        let savedRange = textView.selectedRange
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineHeightMultiple = BearyDynamicType.bodyLineHeightMultiple
        // 只换呈现属性：附件格原样保留（熊脸图与内联 GIF 不被纯文本重建吃掉），
        // 文字格换正文字体 + 墨色 + 统一行高。
        let styled = NSMutableAttributedString()
        let fullString = current.string as NSString
        current.enumerateAttributes(in: NSRange(location: 0, length: current.length), options: []) { attrs, range, _ in
            if attrs[BearyText.inlineMoodKeyAttribute] != nil
                || attrs[BearyText.inlineGifKeyAttribute] != nil {
                styled.append(current.attributedSubstring(from: range))
            } else {
                var newAttrs = attrs
                newAttrs[.font] = effectiveBodyFont
                newAttrs[.foregroundColor] = BearyColors.ink
                newAttrs[.paragraphStyle] = paragraph
                styled.append(NSAttributedString(string: fullString.substring(with: range), attributes: newAttrs))
            }
        }
        installFormattedBody(styled, font: effectiveBodyFont)
        let maxLocation = styled.length
        let location = min(savedRange.location, maxLocation)
        let length = min(savedRange.length, maxLocation - location)
        textView.selectedRange = NSRange(location: location, length: length)
    }
}
