import UIKit

// O-2 拆分：buildViews＋buildConstraints（自 BearySearchViewController.swift 纯搬移，零行为变化）

extension BearySearchViewController {

    // MARK: - 搭建

    func buildViews() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.keyboardDismissMode = .interactive
        view.bearyInstallTapToDismissKeyboard()
        scrollView.delegate = self
        // 底留白 90：与 Feed/时间线/消息同口径，末行不再被底栏分段器盖住。
        scrollView.contentInset = UIEdgeInsets(top: 0, left: 0, bottom: BearyChrome.chromeBottomInset(includesFab: false, width: view.bounds.width, safeAreaBottom: view.safeAreaInsets.bottom), right: 0)
        scrollView.scrollIndicatorInsets = scrollView.contentInset
        // 116 后扫查：与广场/个人页同口径——关掉 delaysContentTouches，滚动容器里的点按立即响应，不等滚动判定。
        scrollView.delaysContentTouches = false
        scrollView.showsVerticalScrollIndicator = false
        view.addSubview(scrollView)

        columnWrap.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(columnWrap)

        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.axis = .vertical
        contentStack.spacing = 0
        // 列内边距 16 由 stack layoutMargins 承担（网页 #searchPage .pf-col padding 16
        // 同口径）：列本身不再收窄，见 buildConstraints。
        contentStack.isLayoutMarginsRelativeArrangement = true
        contentStack.layoutMargins = UIEdgeInsets(top: 0, left: BearySpace.lg, bottom: 0, right: BearySpace.lg)
        columnWrap.addSubview(contentStack)

        // 顶栏占位（流内 60 高，与固定顶栏同高，内容不跳动）。
        boxPlaceholderView.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(boxPlaceholderView)

        // 顶栏 backdrop＋共享顶栏：后于 scrollView 加入，滚动内容从其下穿过；
        // backdrop 底色与页面同色，盖住安全区段，内容不露进状态栏区。
        headerBackdropView.translatesAutoresizingMaskIntoConstraints = false
        headerBackdropView.backgroundColor = BearyColors.bg
        view.addSubview(headerBackdropView)
        topBar.titleLabel.isHidden = true
        view.addSubview(topBar)

        // 搜索框：顶栏内视图，返回钮右侧占满（见 buildConstraints）。
        searchBoxView.translatesAutoresizingMaskIntoConstraints = false
        searchBoxView.backgroundColor = BearyColors.surface2
        searchBoxView.layer.borderWidth = 0
        searchBoxView.layer.cornerRadius = 22 // beary-lint: allow（规范 §5 主搜索胶囊半高）
        // 阴影须画出框外，masksToBounds 必须关；框内元素均有内边距，不会溢出圆角。
        searchBoxView.layer.masksToBounds = false
        topBar.addSubview(searchBoxView)

        searchIconView.translatesAutoresizingMaskIntoConstraints = false
        searchIconView.image = BearyIconImages.image(named: "icon_search", pointSize: 24)
        searchIconView.tintColor = BearyColors.gray
        searchIconView.contentMode = .scaleAspectFit
        searchIconView.isAccessibilityElement = false
        searchBoxView.addSubview(searchIconView)

        boxRingView.translatesAutoresizingMaskIntoConstraints = false
        boxRingView.image = BearyIconImages.image(named: "icon_refresh", pointSize: 24)
        boxRingView.tintColor = BearyColors.gray
        boxRingView.contentMode = .scaleAspectFit
        boxRingView.isAccessibilityElement = false
        boxRingView.isHidden = true
        searchBoxView.addSubview(boxRingView)

        // 搜索框口径走共享工厂 BearySearchField（capped 16、灰占位、return 键、delegate、敲键回调）。
        BearySearchField.configure(
            searchField,
            placeholder: NSLocalizedString("search.placeholder.diary_or_user", comment: ""),
            pointSize: 16,
            scaling: .capped,
            delegate: self,
            changeTarget: self,
            changeAction: #selector(searchFieldChanged)
        )
        searchBoxView.addSubview(searchField)

        clearButton.translatesAutoresizingMaskIntoConstraints = false
        // 112：帧本身扩到 44×44（见约束处），淡底圆不再由按钮底色画满帧，
        // 改内嵌 26×26 居中圆视图：视觉圆心/半径与原来完全一致，图标仍 13pt 居中。
        // 按钮底透明，BearyHit44Button 的 point(inside:) 扩区此时已是冗余兜底（帧已 44）。
        clearButton.backgroundColor = UIColor.clear
        let clearVisual = UIView()
        clearVisual.translatesAutoresizingMaskIntoConstraints = false
        clearVisual.backgroundColor = BearyColors.surface2
        clearVisual.layer.cornerRadius = 13 // beary-lint: allow
        clearVisual.clipsToBounds = true
        clearVisual.isUserInteractionEnabled = false
        clearVisual.isAccessibilityElement = false
        clearButton.addSubview(clearVisual)
        NSLayoutConstraint.activate([
            clearVisual.centerXAnchor.constraint(equalTo: clearButton.centerXAnchor),
            clearVisual.centerYAnchor.constraint(equalTo: clearButton.centerYAnchor),
            clearVisual.widthAnchor.constraint(equalToConstant: 26),
            clearVisual.heightAnchor.constraint(equalToConstant: 26),
        ])
        clearButton.setImage(BearyIconImages.image(named: "icon_close", pointSize: 13), for: .normal)
        clearButton.tintColor = BearyColors.gray
        clearButton.accessibilityLabel = NSLocalizedString("common.clear", comment: "")
        clearButton.isHidden = true
        clearButton.addTarget(self, action: #selector(clearTapped), for: .touchUpInside)
        clearButton.bearyAddPressFeedback()
        searchBoxView.addSubview(clearButton)

        // 状态区（初始/加载/无结果/失败四态共用一处容器，互斥显示）
        stateWrap.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(stateWrap)

        stateStack.translatesAutoresizingMaskIntoConstraints = false
        stateStack.axis = .vertical
        stateStack.alignment = .center
        stateStack.spacing = 0
        stateWrap.addSubview(stateStack)

        stateCircle.translatesAutoresizingMaskIntoConstraints = false
        // 空态圈视觉统一：与 BearyStateView 同款——浅灰底无描边墨图标
        //（黑白灰新标准，橙圈已删）。
        stateCircle.backgroundColor = BearyColors.surface2
        stateCircle.layer.borderWidth = 0
        // 初值 28 = 56/2（首次布局前 bounds 未定时的正确帧；布局后由
        // viewDidLayoutSubviews 按高/2 重算，见该处注释）。同槽三态统一
        // 整页空态档：圆 56／圆内图 28（与失败态
        // BearyStateView 56/28 同值，切换不跳尺寸）。
        stateCircle.layer.cornerRadius = 28 // beary-lint: allow
        stateCircle.layer.masksToBounds = true
        stateStack.addArrangedSubview(stateCircle)

        stateIconView.translatesAutoresizingMaskIntoConstraints = false
        stateIconView.image = BearyIconImages.image(named: "icon_search", pointSize: 28)
        stateIconView.tintColor = BearyColors.ink
        stateIconView.contentMode = .scaleAspectFit
        stateCircle.addSubview(stateIconView)

        stateRingView.translatesAutoresizingMaskIntoConstraints = false
        stateRingView.image = BearyIconImages.image(named: "icon_refresh", pointSize: 28)
        stateRingView.tintColor = BearyColors.gray
        stateRingView.contentMode = .scaleAspectFit
        stateRingView.isHidden = true
        stateCircle.addSubview(stateRingView)

        stateTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        stateTitleLabel.font = BearyDynamicType.emptyStateTitleFont()
        stateTitleLabel.adjustsFontForContentSizeCategory = true
        stateTitleLabel.textColor = BearyColors.ink
        stateTitleLabel.textAlignment = .center
        stateTitleLabel.numberOfLines = 0
        stateTitleLabel.lineBreakMode = .byWordWrapping
        // 无结果空态 v8：96 容器内 72 浅暖圆底、中心放大镜，圆外
        // 铅笔/标签/日历三个官方手绘小物件灰淡散布（无星星/纸片/橙点）。
        stateEmptyIconWrap.translatesAutoresizingMaskIntoConstraints = false
        stateEmptyIconWrap.isAccessibilityElement = false
        stateEmptyIconWrap.isHidden = true
        stateEmptyCircleView.translatesAutoresizingMaskIntoConstraints = false
        stateEmptyCircleView.backgroundColor = BearyColors.surface1Warm
        stateEmptyCircleView.layer.cornerRadius = 36 // beary-lint: allow（72 圆底半高）
        stateEmptyCircleView.isAccessibilityElement = false
        stateEmptyIconWrap.addSubview(stateEmptyCircleView)
        let emptySearchIcon = UIImageView(image: BearyIconImages.image(named: "icon_search", pointSize: 32))
        emptySearchIcon.tintColor = BearyColors.ink
        emptySearchIcon.contentMode = .scaleAspectFit
        emptySearchIcon.translatesAutoresizingMaskIntoConstraints = false
        emptySearchIcon.isAccessibilityElement = false
        stateEmptyCircleView.addSubview(emptySearchIcon)
        let emptyDecorSpecs: [(String, CGFloat, CGFloat, CGFloat)] = [
            ("icon_edit", 0, 8, -0.5), ("icon_tag", 78, 5, 0.25), ("icon_calendar", 76, 64, 0.08),
        ]
        for (index, spec) in emptyDecorSpecs.enumerated() {
            let decor = UIImageView(image: BearyIconImages.image(named: spec.0, pointSize: 18))
            decor.tintColor = BearyColors.gray
            decor.alpha = BearyStateView.emptyDecorMotion(at: index).alpha
            decor.contentMode = .scaleAspectFit
            decor.frame = CGRect(x: spec.1, y: spec.2, width: 18, height: 18)
            decor.transform = CGAffineTransform(rotationAngle: spec.3)
            decor.isUserInteractionEnabled = false
            decor.isAccessibilityElement = false
            stateEmptyIconWrap.addSubview(decor)
            stateEmptyDecorViews.append(decor)
            stateEmptyDecorBaseTransforms.append(decor.transform)
        }
        NSLayoutConstraint.activate([
            stateEmptyCircleView.centerXAnchor.constraint(equalTo: stateEmptyIconWrap.centerXAnchor),
            stateEmptyCircleView.centerYAnchor.constraint(equalTo: stateEmptyIconWrap.centerYAnchor),
            stateEmptyCircleView.widthAnchor.constraint(equalToConstant: 72),
            stateEmptyCircleView.heightAnchor.constraint(equalToConstant: 72),
            emptySearchIcon.centerXAnchor.constraint(equalTo: stateEmptyCircleView.centerXAnchor),
            emptySearchIcon.centerYAnchor.constraint(equalTo: stateEmptyCircleView.centerYAnchor),
            emptySearchIcon.widthAnchor.constraint(equalToConstant: 32),
            emptySearchIcon.heightAnchor.constraint(equalToConstant: 32),
        ])
        stateStack.addArrangedSubview(stateEmptyIconWrap)

        stateStack.addArrangedSubview(stateTitleLabel)

        stateSubLabel.translatesAutoresizingMaskIntoConstraints = false
        stateSubLabel.font = BearyDynamicType.captionFont()
        stateSubLabel.adjustsFontForContentSizeCategory = true
        stateSubLabel.textColor = BearyColors.gray
        stateSubLabel.textAlignment = .center
        stateSubLabel.numberOfLines = 2
        stateSubLabel.lineBreakMode = .byWordWrapping
        stateStack.addArrangedSubview(stateSubLabel)

        // 失败重试：重试两档·整页档（BearyButton.retryPage，紧凑描边 pill 36 高），
        // 左右内边距 20 保留原网页 .addr-retry 口径。
        retryButton.translatesAutoresizingMaskIntoConstraints = false
        retryButton.setTitle(NSLocalizedString("common.retry", comment: ""), for: .normal)
        retryButton.contentEdgeInsets = UIEdgeInsets(top: 0, left: BearySpace.xxl, bottom: 0, right: BearySpace.xxl)
        retryButton.heightAnchor.constraint(greaterThanOrEqualToConstant: BearyButton.retryPageStyle.height).isActive = true
        retryButton.addTarget(self, action: #selector(retryTapped), for: .touchUpInside)
        retryButton.bearyAddPressFeedback()
        stateStack.addArrangedSubview(retryButton)

        // 空态 CTA：常规描边钮（BearyStateView 同款口径，左右内边距 20 由调用方下）。
        emptyActionButton.translatesAutoresizingMaskIntoConstraints = false
        emptyActionButton.contentEdgeInsets = UIEdgeInsets(top: 0, left: 20, bottom: 0, right: 20) // beary-lint: allow（BearyButton.retryPage 同款：左右内边距 20 由调用方下）
        emptyActionButton.heightAnchor.constraint(greaterThanOrEqualToConstant: BearyButton.retryPageStyle.height).isActive = true
        emptyActionButton.addTarget(self, action: #selector(emptyActionTapped), for: .touchUpInside)
        emptyActionButton.bearyAddPressFeedback()
        emptyActionButton.isHidden = true
        stateStack.addArrangedSubview(emptyActionButton)

        // 8-6：错误态 BearyStateView（wrap 与 stateWrap 同槽位、互斥显隐；
        // 内边距 28/20/20 与 bespoke stateStack 同口径，切换只在 showState /
        // showFailedState 做显隐，不在滚动回调里动约束）。
        errorStateWrap.translatesAutoresizingMaskIntoConstraints = false
        errorStateWrap.isHidden = true
        contentStack.addArrangedSubview(errorStateWrap)
        errorStateView.translatesAutoresizingMaskIntoConstraints = false
        errorStateView.configure(kind: .error, title: NSLocalizedString("search.failed_title", comment: ""), subtitle: nil, iconName: "icon_search", actionTitle: NSLocalizedString("common.retry", comment: ""), onAction: { [weak self] in self?.retryTapped() })
        errorStateWrap.addSubview(errorStateView)
        // 失败态与无结果空态同口径：wrap 撑满视口（减内容顶 4＋顶栏
        // 占位 60，与 stateWrap 同值），中心坐 wrap 上三分之一，
        // 不再贴顶 28 堆在搜索框下。wrap 隐藏时栈自动塌掉。
        let errorWrapHeight = errorStateWrap.heightAnchor.constraint(
            equalTo: scrollView.frameLayoutGuide.heightAnchor, constant: -64)
        errorWrapHeight.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            errorWrapHeight,
            errorStateView.centerXAnchor.constraint(equalTo: errorStateWrap.centerXAnchor),
            BearyStateView.upperThirdCenterYConstraint(for: errorStateView, in: errorStateWrap),
            errorStateView.leadingAnchor.constraint(greaterThanOrEqualTo: errorStateWrap.leadingAnchor, constant: 20),
            errorStateView.trailingAnchor.constraint(lessThanOrEqualTo: errorStateWrap.trailingAnchor, constant: -20),
            errorStateView.topAnchor.constraint(greaterThanOrEqualTo: errorStateWrap.topAnchor, constant: 28),
            errorStateView.bottomAnchor.constraint(lessThanOrEqualTo: errorStateWrap.bottomAnchor, constant: -20),
        ])

        // Q9 最近搜索区：标题 + 本机记录行（行高 44、圆角 14 卡片口径）；
        // 内容由 renderRecentSearches 重建，初始态外一律隐藏（见 showState）。
        recentWrap.translatesAutoresizingMaskIntoConstraints = false
        recentWrap.isHidden = true
        contentStack.addArrangedSubview(recentWrap)
        recentStack.translatesAutoresizingMaskIntoConstraints = false
        recentStack.axis = .vertical
        recentStack.spacing = BearySpace.sm
        recentWrap.addSubview(recentStack)
        NSLayoutConstraint.activate([
            recentStack.topAnchor.constraint(equalTo: recentWrap.topAnchor),
            recentStack.bottomAnchor.constraint(equalTo: recentWrap.bottomAnchor),
            recentStack.leadingAnchor.constraint(equalTo: recentWrap.leadingAnchor),
            recentStack.trailingAnchor.constraint(equalTo: recentWrap.trailingAnchor),
        ])

        // 结果区
        resultsStack.translatesAutoresizingMaskIntoConstraints = false
        resultsStack.axis = .vertical
        resultsStack.spacing = 0
        contentStack.addArrangedSubview(resultsStack)

        // 88 包 M13：结果区尾行（共享脚部：加载中三点／到底／失败重试），
        // 平时隐藏；高度与 BearyLoadMoreFooterView.height 同口径。
        searchFooterRow.translatesAutoresizingMaskIntoConstraints = false
        searchFooterRow.isHidden = true
        contentStack.addArrangedSubview(searchFooterRow)
        // 尾行改复用共享脚部（BearyLoadMoreFooterView：加载中三点、到底
        // “没有更多了”、失败重试）；脚部重试走 retryTapped，翻页重试与
        // 整搜重试仍按 searchFooterRetryIsLoadMore 分流。
        searchLoadMoreFooterView.translatesAutoresizingMaskIntoConstraints = false
        searchLoadMoreFooterView.onRetry = { [weak self] in self?.retryTapped() }
        searchFooterRow.addSubview(searchLoadMoreFooterView)
        NSLayoutConstraint.activate([
            searchFooterRow.heightAnchor.constraint(equalToConstant: BearyLoadMoreFooterView.height),
            searchLoadMoreFooterView.topAnchor.constraint(equalTo: searchFooterRow.topAnchor),
            searchLoadMoreFooterView.leadingAnchor.constraint(equalTo: searchFooterRow.leadingAnchor),
            searchLoadMoreFooterView.trailingAnchor.constraint(equalTo: searchFooterRow.trailingAnchor),
            searchLoadMoreFooterView.bottomAnchor.constraint(equalTo: searchFooterRow.bottomAnchor),
        ])

        updateBorderColors()
    }

    func buildConstraints() {
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            // 内容列（P2-1）：宽 ≥821 时 600 居中、宽 ≤820 时满宽（见 updateColumnLayout）；
            // 16 边距改由 contentStack layoutMargins 承担（窄屏仍是 16）。
            columnWrap.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            columnWrap.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            columnWrap.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            columnWrap.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            columnWrap.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),

            contentStack.topAnchor.constraint(equalTo: columnWrap.topAnchor, constant: 4),
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: columnWrap.leadingAnchor, constant: 0),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: columnWrap.trailingAnchor, constant: 0),
            contentStack.centerXAnchor.constraint(equalTo: columnWrap.centerXAnchor),
            contentStack.bottomAnchor.constraint(equalTo: columnWrap.bottomAnchor),

            boxPlaceholderView.heightAnchor.constraint(equalToConstant: BearyTopBar.defaultHeight),

            // 顶栏：安全区顶起 60 高，宽随内容列（≤600 居中、窄屏满宽，
            // 满宽走下方 defaultHigh 等宽约束，600 上限 required 时自然胜出）。
            headerBackdropView.topAnchor.constraint(equalTo: view.topAnchor),
            headerBackdropView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            headerBackdropView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            headerBackdropView.bottomAnchor.constraint(equalTo: topBar.bottomAnchor),
            topBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            topBar.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            topBar.widthAnchor.constraint(lessThanOrEqualToConstant: BearyDesktop.columnWidth),
            topBar.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor),
            topBar.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor),

            // 搜索框：行 60、框高 44 居中、圆角 22 半高，与返回玻璃圆
            // 并排不重叠（框左缘锚返回钮右缘＋12 间距，148 真机反馈
            // 并进框内看着像重叠）；大字号走 capped 16 不撑高顶栏。
            searchBoxView.heightAnchor.constraint(equalToConstant: 44),
            searchBoxView.leadingAnchor.constraint(equalTo: topBar.backButton.trailingAnchor, constant: BearySpace.md),
            searchBoxView.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -BearySpace.lg),
            searchBoxView.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),

            searchIconView.leadingAnchor.constraint(equalTo: searchBoxView.leadingAnchor, constant: BearySpace.lg),
            searchIconView.centerYAnchor.constraint(equalTo: searchBoxView.centerYAnchor),
            searchIconView.widthAnchor.constraint(equalToConstant: 24),
            searchIconView.heightAnchor.constraint(equalToConstant: 24),

            boxRingView.leadingAnchor.constraint(equalTo: searchBoxView.leadingAnchor, constant: BearySpace.lg),
            boxRingView.centerYAnchor.constraint(equalTo: searchBoxView.centerYAnchor),
            boxRingView.widthAnchor.constraint(equalToConstant: 24),
            boxRingView.heightAnchor.constraint(equalToConstant: 24),

            searchField.leadingAnchor.constraint(equalTo: searchIconView.trailingAnchor, constant: BearySpace.sm),
            searchField.topAnchor.constraint(equalTo: searchBoxView.topAnchor),
            searchField.bottomAnchor.constraint(equalTo: searchBoxView.bottomAnchor),

            // 112：清空钮热区帧本身 44×44。视觉圆心须与原来一致：
            // 原 trailing -12、宽 26，圆心在框右 -25；现 trailing -3、宽 44，
            // 圆心仍在 -25（-3-22），内嵌 26 圆与 13pt 图标均居中，视觉不动。
            clearButton.trailingAnchor.constraint(equalTo: searchBoxView.trailingAnchor, constant: -3),
            clearButton.centerYAnchor.constraint(equalTo: searchBoxView.centerYAnchor),
            clearButton.widthAnchor.constraint(equalToConstant: 44),
            clearButton.heightAnchor.constraint(equalToConstant: 44),

            stateStack.leadingAnchor.constraint(equalTo: stateWrap.leadingAnchor, constant: 20),
            stateStack.trailingAnchor.constraint(equalTo: stateWrap.trailingAnchor, constant: -20),
            stateStack.topAnchor.constraint(greaterThanOrEqualTo: stateWrap.topAnchor, constant: 28),
            stateStack.bottomAnchor.constraint(lessThanOrEqualTo: stateWrap.bottomAnchor, constant: -20),

            stateCircle.widthAnchor.constraint(equalToConstant: 56),
            stateCircle.heightAnchor.constraint(equalToConstant: 56),

            stateEmptyIconWrap.widthAnchor.constraint(equalToConstant: 96),
            stateEmptyIconWrap.heightAnchor.constraint(equalToConstant: 96),

            stateIconView.centerXAnchor.constraint(equalTo: stateCircle.centerXAnchor),
            stateIconView.centerYAnchor.constraint(equalTo: stateCircle.centerYAnchor),
            stateIconView.widthAnchor.constraint(equalToConstant: 28),
            stateIconView.heightAnchor.constraint(equalToConstant: 28),

            stateRingView.centerXAnchor.constraint(equalTo: stateCircle.centerXAnchor),
            stateRingView.centerYAnchor.constraint(equalTo: stateCircle.centerYAnchor),
            stateRingView.widthAnchor.constraint(equalToConstant: 28),
            stateRingView.heightAnchor.constraint(equalToConstant: 28),
        ])
        // 无结果空态上三分之一约束组（showState 按态切换，见声明处注释）：
        // wrap 高＝视口高减内容顶 4＋顶栏占位 60，栈中心坐 wrap 上三分之一。
        stateStackTopConstraint = stateStack.topAnchor.constraint(equalTo: stateWrap.topAnchor, constant: 28)
        stateStackBottomConstraint = stateStack.bottomAnchor.constraint(equalTo: stateWrap.bottomAnchor, constant: -20)
        stateStackCenterYConstraint = BearyStateView.upperThirdCenterYConstraint(for: stateStack, in: stateWrap)
        stateWrapViewportHeightConstraint = stateWrap.heightAnchor.constraint(
            equalTo: scrollView.frameLayoutGuide.heightAnchor, constant: -64)
        // 999：小屏大字号栈高超视口时让位上下边距不等式，内容可滚动看全。
        stateWrapViewportHeightConstraint?.priority = UILayoutPriority(999)
        stateStackTopConstraint?.isActive = true
        stateStackBottomConstraint?.isActive = true
        // P2-1：列宽二选一约束（初始按桌面态建，viewDidLayoutSubviews 的
        // updateColumnLayout 按实际宽度纠正；窄屏满宽约束与上限约束永不同时激活）。
        contentStackWidthCap = contentStack.widthAnchor.constraint(lessThanOrEqualToConstant: BearyDesktop.columnWidth)
        contentStackWidthCap?.isActive = true
        contentStackFullWidth = contentStack.widthAnchor.constraint(equalTo: columnWrap.widthAnchor)
        contentStackFullWidth?.isActive = false
        let topBarFullWidth = topBar.widthAnchor.constraint(equalTo: view.widthAnchor)
        // 999 钉常态宽（750 与标签压缩阻力同级会塌宽，同年报引言页）。
        topBarFullWidth.priority = UILayoutPriority(999)
        topBarFullWidth.isActive = true
        // 输入框右缘：清空钮显示时贴清空钮、无清空钮时贴框右 16（两条约束互斥切换）。
        searchFieldToBoxTrailing = searchField.trailingAnchor.constraint(equalTo: searchBoxView.trailingAnchor, constant: -16)
        // 112：输入框右缘到清空钮视觉圆左缘仍留 8pt。钮帧已扩到 44，
        // 视觉圆左缘 = 帧左缘 + 9（(44-26)/2），故此处常量由 -8 改为 +1；
        // 换算回框右：原 -38-8 = -46，现 -47+1 = -46，输入框宽度原样不变。
        searchFieldToClearLeading = searchField.trailingAnchor.constraint(equalTo: clearButton.leadingAnchor, constant: 1)
        searchFieldToBoxTrailing?.isActive = true
        searchFieldToClearLeading?.isActive = false
        // 同槽间距与整页空态同档：图标→标题 16／标题→副文 8／副文→钮 24；
        // 无副文时标题→钮 24 由 showState 按态切换（与两空态组件同口径）。
        stateStack.setCustomSpacing(BearySpace.lg, after: stateCircle)
        stateStack.setCustomSpacing(BearySpace.lg, after: stateEmptyIconWrap)
        stateStack.setCustomSpacing(BearySpace.sm, after: stateTitleLabel)
        stateStack.setCustomSpacing(BearySpace.xxl, after: stateSubLabel)
    }
}
