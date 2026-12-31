import UIKit

// O-2 拆分：视图搭建（自 BearyTrashViewController.swift 纯搬移，零行为变化）

extension BearyTrashViewController {

    // MARK: - 视图搭建

    func buildViews() {
        // 视觉清单第 12 项：模态玻璃背板已撤（玻璃范围 Token 只允许栏/菜单，
        // 全屏页不在内）；页底改 BearyColors.bg（整页标准底色），行卡片底不动。
        scrollView.delegate = self
        // 116 后扫查：与广场/个人页同口径——关掉 delaysContentTouches，滚动容器里的点按立即响应，不等滚动判定。
        scrollView.delaysContentTouches = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        contentWrap.translatesAutoresizingMaskIntoConstraints = false
        contentStack.axis = .vertical
        contentStack.spacing = 0
        contentStack.translatesAutoresizingMaskIntoConstraints = false

        headerRow.axis = .horizontal
        headerRow.alignment = .center
        headerRow.spacing = BearySpace.sm
        titleLabel.text = NSLocalizedString("timeline.drawer.trash", comment: "")
        // 扫查组：此前裸 16 粗体，标题不跟随大字号（栈行高自适应）。
        titleLabel.font = BearyDynamicType.pageTitleFont()
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.ink
        closeButton.isHidden = false
        // 返回玻璃圆（icon_back 24pt、墨色、44×44 玻璃圆，
        // 2026-12-11 Li 定；此前裸 chevron 无圆底）。
        if let backImage = BearyIconImages.image(named: "icon_back", pointSize: 24) {
            closeButton.setImage(backImage, for: .normal)
        } else {
            // I14：资产缺失时补文字回退，不留空白热区。
            closeButton.setTitle(NSLocalizedString("topbar.back", comment: ""), for: .normal)
            closeButton.setTitleColor(BearyColors.ink, for: .normal)
            closeButton.titleLabel?.font = BearyDynamicType.cappedFont(for: UIFont.systemFont(ofSize: 15)) // beary-lint: allow
            closeButton.titleLabel?.adjustsFontForContentSizeCategory = true
        }
        closeButton.tintColor = BearyColors.ink
        closeButton.accessibilityLabel = NSLocalizedString("topbar.back", comment: "")
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        closeButton.bearyAddPressFeedback()

        // 一键清空钮：官方 icon_trash 染色＋「清空」红色胶囊（预览定版）；
        // 视觉高 36、Hit44 扩热区到 44。初始隐藏，有日记才出现。
        emptyAllButton.setTitle(NSLocalizedString("trash.empty_all", comment: ""), for: .normal)
        emptyAllButton.setTitleColor(BearyColors.destructiveText, for: .normal)
        emptyAllButton.titleLabel?.font = BearyDynamicType.buttonRegularFont()
        emptyAllButton.titleLabel?.adjustsFontForContentSizeCategory = true
        if let trashImage = BearyIconImages.image(named: "icon_trash", pointSize: 16) {
            emptyAllButton.setImage(trashImage, for: .normal)
        }
        emptyAllButton.imageView?.contentMode = .scaleAspectFit
        emptyAllButton.tintColor = BearyColors.destructiveText
        emptyAllButton.titleEdgeInsets = UIEdgeInsets(top: 0, left: 5, bottom: 0, right: 0) // beary-lint: allow
        emptyAllButton.backgroundColor = BearyColors.alpha(BearyColors.destructiveText, 0.10)
        emptyAllButton.layer.cornerRadius = 18 // beary-lint: allow（胶囊钮半高圆角，36 高的一半）
        emptyAllButton.layer.cornerCurve = .continuous
        emptyAllButton.contentEdgeInsets = UIEdgeInsets(top: 8, left: 14, bottom: 8, right: 14) // beary-lint: allow
        emptyAllButton.accessibilityLabel = NSLocalizedString("trash.empty_all_accessibility", comment: "")
        emptyAllButton.addTarget(self, action: #selector(emptyAllTapped), for: .touchUpInside)
        emptyAllButton.bearyAddPressFeedback()
        emptyAllButton.isHidden = true
        emptyAllButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 36).isActive = true


        // C-P1-6：离线标注行（初始隐藏；updateTrashStaleLabel 按快照态显隐）。
        trashStaleLabel.font = BearyDynamicType.secondaryFont()
        trashStaleLabel.adjustsFontForContentSizeCategory = true
        trashStaleLabel.textColor = BearyColors.gray
        trashStaleLabel.numberOfLines = 0
        trashStaleLabel.isHidden = true

        listStack.axis = .vertical
        listStack.spacing = 10 // beary-lint: allow
        listStack.translatesAutoresizingMaskIntoConstraints = false

        // 首屏骨架：3 行回收站形骨架（间距 10 与 listStack 同），只在无缓存
        // 网络首拉时出；扫光由各行内 BearySkeletonShimmerView 自起停。
        skeletonStack.axis = .vertical
        skeletonStack.spacing = 10 // beary-lint: allow
        skeletonStack.isHidden = true
        skeletonStack.isUserInteractionEnabled = false
        for _ in 0..<3 {
            skeletonStack.addArrangedSubview(BearyTrashSkeletonRowView(frame: .zero))
        }
        emptyStateView.translatesAutoresizingMaskIntoConstraints = false
        // Li 2026-11-23 定（第三批第 48 题）：页顶说明行删掉，保留期
        // 信息改写进空态副文案，不常驻页顶。保留期按门控动态天数
        // （免费 30／Plus 90），renderStateViews 每次重配跟随 Plus 态。
        refreshTrashEmptyState()
        emptyStateView.isHidden = true

        // B 批示范：失败态由 BearyStateView 承载（标题“加载失败”+ 紧凑描边重试钮，
        // 动作复用 retryTapped；钮边框深浅重刷改由组件内 trait 处理，不再由本页重刷）。
        // 失败态统一：图标＋全站同一句副文案＋带图标重试钮（重配见 renderStateViews）。
        failureStateView.translatesAutoresizingMaskIntoConstraints = false
        failureStateView.configure(kind: .error, title: NSLocalizedString("trash.load_failed.title", comment: ""), subtitle: NSLocalizedString("common.network_unstable", comment: ""), iconName: "icon_cloud_off", actionTitle: NSLocalizedString("common.retry", comment: ""), actionIconName: "icon_refresh", onAction: { [weak self] in self?.retryTapped() })

        // 翻页脚部：广场同款三点加载态；失败仍走 loadMoreRetryWrap，
        // 不接脚部 onRetry。高走共享脚部 height；藏起时 stack 自动收起。
        loadMoreFooterView.translatesAutoresizingMaskIntoConstraints = false
        loadMoreFooterView.heightAnchor.constraint(equalToConstant: BearyLoadMoreFooterView.height).isActive = true
        loadMoreFooterView.isHidden = true

        // 翻页失败尾部重试节：居中一钮，44 高热区；平时隐藏，失败时才出现。
        loadMoreRetryWrap.axis = .vertical
        loadMoreRetryWrap.alignment = .center
        loadMoreRetryWrap.isHidden = true
        loadMoreRetryButton.setTitle(NSLocalizedString("common.retry", comment: ""), for: .normal)
        loadMoreRetryButton.setTitleColor(BearyColors.ink, for: .normal)
        loadMoreRetryButton.titleLabel?.font = BearyDynamicType.secondaryFont()
        loadMoreRetryButton.titleLabel?.adjustsFontForContentSizeCategory = true
        loadMoreRetryButton.accessibilityLabel = NSLocalizedString("trash.load_more_retry_accessibility_label", comment: "")
        loadMoreRetryButton.addTarget(self, action: #selector(retryLoadMoreTapped), for: .touchUpInside)
        loadMoreRetryButton.bearyAddPressFeedback()
        // 文字钮高只设下限（样式§5 禁硬高）：secondaryFont 未封顶，
        // 大字号下钮随字长高不裁字，常态仍 44。
        loadMoreRetryButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        loadMoreRetryWrap.addArrangedSubview(loadMoreRetryButton)

        // W7：401 登录空态（与时间线“请先登录 + 去登录”同口径）。
        loginWrap.axis = .vertical
        loginWrap.alignment = .center
        loginWrap.spacing = BearySpace.md
        loginWrap.isHidden = true
        let loginTitleLabel = UILabel()
        loginTitleLabel.text = NSLocalizedString("common.load_failed", comment: "")
        // 扫查组：此前裸 15pt，未登录空态标题不跟随大字号。
        loginTitleLabel.font = BearyDynamicType.secondaryFont()
        loginTitleLabel.adjustsFontForContentSizeCategory = true
        loginTitleLabel.textColor = BearyColors.ink
        loginTitleLabel.textAlignment = .center
        loginButton.setTitle(NSLocalizedString("common.retry", comment: ""), for: .normal)
        loginButton.setTitleColor(BearyColors.ink, for: .normal)
        // 扫查组：此前裸 14pt；本钮无固定高，走 scaledFont 全跟随。
        loginButton.titleLabel?.font = BearyDynamicType.buttonRegularFont()
        loginButton.titleLabel?.adjustsFontForContentSizeCategory = true
        loginButton.addTarget(self, action: #selector(retryTapped), for: .touchUpInside)
        loginButton.bearyAddPressFeedback()
        // Hit44 扩区受 loginWrap 栈界裁剪：给钮本身 44 高下限，文字居中视觉不变。
        loginButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        loginWrap.addArrangedSubview(loginTitleLabel)
        loginWrap.addArrangedSubview(loginButton)

        // toast 已委托 B 批统一 BearyToast（见 showToast），此处不再建常驻容器。
        view.addSubview(scrollView)
        scrollView.addSubview(contentWrap)
        contentWrap.addSubview(contentStack)
        let headerSpacer = UIView()
        headerSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        // 全屏左箭头统一：返回钮放行首、标题紧随其后（此前返回钮在行尾）。
        headerRow.addArrangedSubview(closeButton)
        headerRow.addArrangedSubview(titleLabel)
        headerRow.addArrangedSubview(headerSpacer)
        headerRow.addArrangedSubview(emptyAllButton)
        contentStack.addArrangedSubview(headerRow)
        contentStack.addArrangedSubview(trashStaleLabel)
        contentStack.addArrangedSubview(listStack)
        contentStack.addArrangedSubview(skeletonStack)
        // 空／失败／登录态进滚动栈 wrap：wrap 高＝视口高－顶留 8－
        // 头行 44－间距－底留 16，中心坐 wrap 上三分之一。
        stateWrap.translatesAutoresizingMaskIntoConstraints = false
        stateWrap.isHidden = true
        contentStack.addArrangedSubview(stateWrap)
        let stateWrapHeight = stateWrap.heightAnchor.constraint(
            equalTo: scrollView.frameLayoutGuide.heightAnchor, constant: -76)
        stateWrapHeight.priority = UILayoutPriority(999)
        stateWrapHeight.isActive = true
        for stateView in [emptyStateView, failureStateView] {
            stateWrap.addSubview(stateView)
            NSLayoutConstraint.activate([
                stateView.centerXAnchor.constraint(equalTo: stateWrap.centerXAnchor),
                BearyStateView.upperThirdCenterYConstraint(for: stateView, in: stateWrap),
                stateView.leadingAnchor.constraint(greaterThanOrEqualTo: stateWrap.leadingAnchor, constant: BearySpace.lg),
                stateView.trailingAnchor.constraint(lessThanOrEqualTo: stateWrap.trailingAnchor, constant: -BearySpace.lg),
                stateView.topAnchor.constraint(greaterThanOrEqualTo: stateWrap.topAnchor),
                stateView.bottomAnchor.constraint(lessThanOrEqualTo: stateWrap.bottomAnchor),
            ])
        }
        loginWrap.translatesAutoresizingMaskIntoConstraints = false
        stateWrap.addSubview(loginWrap)
        NSLayoutConstraint.activate([
            loginWrap.centerXAnchor.constraint(equalTo: stateWrap.centerXAnchor),
            BearyStateView.upperThirdCenterYConstraint(for: loginWrap, in: stateWrap),
            loginWrap.leadingAnchor.constraint(greaterThanOrEqualTo: stateWrap.leadingAnchor, constant: BearySpace.lg),
            loginWrap.trailingAnchor.constraint(lessThanOrEqualTo: stateWrap.trailingAnchor, constant: -BearySpace.lg),
            loginWrap.topAnchor.constraint(greaterThanOrEqualTo: stateWrap.topAnchor),
            loginWrap.bottomAnchor.constraint(lessThanOrEqualTo: stateWrap.bottomAnchor),
        ])
        contentStack.addArrangedSubview(loadMoreFooterView)
        contentStack.addArrangedSubview(loadMoreRetryWrap)
        contentStack.setCustomSpacing(6, after: headerRow)
        // C-P1-6：标注行与首行卡片留 8pt；标注隐藏时栈跳过隐藏视图，
        contentStack.setCustomSpacing(8, after: trashStaleLabel)
        contentStack.setCustomSpacing(10, after: listStack)
    }

    func buildConstraints() {
        closeButton.widthAnchor.constraint(equalToConstant: 44).isActive = true
        closeButton.heightAnchor.constraint(equalToConstant: 44).isActive = true
        // Hit44：头行高放开到 44（钮 44 与行同高，视觉尺寸即热区）；标题跟随放大时行高随字长高，不裁字。
        headerRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true  // 32-17：标题跟随放大时行高随字长高，不裁字
        // 列宽 = 全宽减 32（两侧各 16），宽 ≥821 时取 600 居中；值由 updateColumnWidth
        // 在 viewDidLayoutSubviews 里按 bounds 直派（必需约束，设置页 #92 同款）。
        // 旧 @750 协商宽 + 上限开关在 95 包加载态实证失效（列退化成约 92pt 内容拟合宽，
        // 说明文案被截断），故整段替换，不再保留协商路径。
        let trashColWidth = contentStack.widthAnchor.constraint(equalTo: contentWrap.widthAnchor, constant: -32)
        trashColWidthConstraint = trashColWidth
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            contentWrap.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            contentWrap.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            contentWrap.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            contentWrap.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            contentWrap.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
            // 顶留 8 与共用顶栏同口径（60 栏高、44 圆居中）：返回玻璃圆按下扩张约 8pt，
            // 贴 scrollView 顶边会被其 clipsToBounds 裁平（2026-12-16 Li 真机回收站实证）。
            contentStack.topAnchor.constraint(equalTo: contentWrap.topAnchor, constant: 8), // beary-lint: allow（顶栏 60/44 居中余量）
            contentStack.bottomAnchor.constraint(equalTo: contentWrap.bottomAnchor, constant: -16),
            contentStack.centerXAnchor.constraint(equalTo: contentWrap.centerXAnchor),
            trashColWidth,
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: contentWrap.leadingAnchor, constant: 16),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: contentWrap.trailingAnchor, constant: -16),
        ])
    }

    /// 空态副文案保留期动态天数（免费 30／Plus 90，与行内倒计时
    /// 同口径走 canUsePlusFeature）；buildViews 与 renderStateViews
    /// 共用，Plus 态变化后下一次渲染即跟随，不写死 30。
    func refreshTrashEmptyState() {
        let retentionDays = BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser)
            ? BearyPlusGate.plusTrashRetentionDays : BearyPlusGate.freeTrashRetentionDays
        emptyStateView.configure(kind: .empty, title: NSLocalizedString("trash.empty.title", comment: ""), subtitle: String(format: NSLocalizedString("trash.empty.retention_subtitle", comment: ""), "\(retentionDays)"), iconName: "icon_trash", actionTitle: nil, mood: .trash)
    }
}
