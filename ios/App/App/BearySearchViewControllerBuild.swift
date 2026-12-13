import UIKit

// O-2 拆分：buildViews＋buildConstraints（自 BearySearchViewController.swift 纯搬移，零行为变化）

extension BearySearchViewController {

    // MARK: - 搭建

    func buildViews() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.keyboardDismissMode = .interactive
        scrollView.delegate = self
        // 底留白 90：与 Feed/时间线/消息同口径，末行不再被底栏分段器盖住。
        scrollView.contentInset = UIEdgeInsets(top: 0, left: 0, bottom: BearyChrome.chromeBottomInset(includesFab: false, width: view.bounds.width, safeAreaBottom: view.safeAreaInsets.bottom), right: 0)
        scrollView.scrollIndicatorInsets = scrollView.contentInset
        // 116 后扫查：与广场/个人页同口径——关掉 delaysContentTouches，滚动容器里的点按立即响应，不等滚动判定。
        scrollView.delaysContentTouches = false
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

        // 页顶返回行（流内，随内容滚出；框体 sticky 后它已滚出视野）。
        backRowView.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(backRowView)

        backButton.translatesAutoresizingMaskIntoConstraints = false
        backButton.setImage(BearyIconImages.image(named: "icon_back", pointSize: 24), for: .normal)
        backButton.tintColor = BearyColors.ink
        backButton.accessibilityLabel = NSLocalizedString("topbar.back", comment: "")
        backButton.addTarget(self, action: #selector(backTapped), for: .touchUpInside)
        backButton.bearyAddPressFeedback()
        backRowView.addSubview(backButton)

        backTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        backTitleLabel.font = BearyDynamicType.cappedFont(for: UIFont.boldSystemFont(ofSize: 16)) // beary-lint: allow
        backTitleLabel.adjustsFontForContentSizeCategory = true
        backTitleLabel.textColor = BearyColors.ink
        backTitleLabel.text = NSLocalizedString("search.placeholder.diary_or_user", comment: "")
        backRowView.addSubview(backTitleLabel)

        // 搜索框占位（流内 50 高）。返回行与搜索框留 12 间距，
        // 玻璃圆底边不再贴着搜索框顶边（2026-12-13 Li 截图）；
        // sticky 位移按占位位置推导，间距自动算进去。
        boxPlaceholderView.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(boxPlaceholderView)
        contentStack.setCustomSpacing(BearySpace.md, after: backRowView)

        // 搜索框：view 级视图（sticky 用，见 updateStickyBoxPosition），
        // 后于 scrollView 加入视图层级，滚动内容从它下方滑过时被盖住。
        searchBoxView.translatesAutoresizingMaskIntoConstraints = false
        searchBoxView.backgroundColor = BearyColors.surface2
        searchBoxView.layer.borderWidth = 0
        searchBoxView.layer.cornerRadius = 25 // beary-lint: allow
        // 阴影须画出框外，masksToBounds 必须关；框内元素均有内边距，不会溢出圆角。
        searchBoxView.layer.masksToBounds = false
        view.addSubview(searchBoxView)

        searchIconView.translatesAutoresizingMaskIntoConstraints = false
        searchIconView.image = BearyIconImages.image(named: "icon_search", pointSize: 21)
        searchIconView.tintColor = BearyColors.gray
        searchIconView.contentMode = .scaleAspectFit
        searchIconView.isAccessibilityElement = false
        searchBoxView.addSubview(searchIconView)

        boxRingView.translatesAutoresizingMaskIntoConstraints = false
        boxRingView.image = BearyIconImages.image(named: "icon_refresh", pointSize: 21)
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
        // 8-11：初值 27 = 54/2（首次布局前 bounds 未定时的正确帧；布局后由
        // viewDidLayoutSubviews 按高/2 重算，见该处注释）。
        stateCircle.layer.cornerRadius = 27 // beary-lint: allow
        stateCircle.layer.masksToBounds = true
        stateStack.addArrangedSubview(stateCircle)

        stateIconView.translatesAutoresizingMaskIntoConstraints = false
        // 8-12 例外：状态圆内图标 25 不归 21 档——它是 54 圆的圆内比例，
        // 统一组件 BearyStateView 同款 54 圆亦用 25，故保留。
        stateIconView.image = BearyIconImages.image(named: "icon_search", pointSize: 25)
        stateIconView.tintColor = BearyColors.ink
        stateIconView.contentMode = .scaleAspectFit
        stateCircle.addSubview(stateIconView)

        stateRingView.translatesAutoresizingMaskIntoConstraints = false
        stateRingView.image = BearyIconImages.image(named: "icon_refresh", pointSize: 25)
        stateRingView.tintColor = BearyColors.gray
        stateRingView.contentMode = .scaleAspectFit
        stateRingView.isHidden = true
        stateCircle.addSubview(stateRingView)

        stateTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        stateTitleLabel.font = BearyDynamicType.scaledFont(for: UIFont.boldSystemFont(ofSize: 15)) // beary-lint: allow
        stateTitleLabel.adjustsFontForContentSizeCategory = true
        stateTitleLabel.textColor = BearyColors.ink
        stateTitleLabel.textAlignment = .center
        stateTitleLabel.numberOfLines = 0
        stateTitleLabel.lineBreakMode = .byCharWrapping
        stateBearIconView.translatesAutoresizingMaskIntoConstraints = false
        stateBearIconView.image = BearyIconImages.image(named: "icon_mood", pointSize: 44)
        stateBearIconView.tintColor = BearyColors.ink
        stateBearIconView.contentMode = .scaleAspectFit
        stateBearIconView.isHidden = true
        stateStack.addArrangedSubview(stateBearIconView)

        stateStack.addArrangedSubview(stateTitleLabel)

        stateSubLabel.translatesAutoresizingMaskIntoConstraints = false
        stateSubLabel.font = BearyDynamicType.captionFont()
        stateSubLabel.adjustsFontForContentSizeCategory = true
        stateSubLabel.textColor = BearyColors.gray
        stateSubLabel.textAlignment = .center
        stateSubLabel.numberOfLines = 0
        stateSubLabel.lineBreakMode = .byCharWrapping
        stateStack.addArrangedSubview(stateSubLabel)

        // 失败重试：重试两档·整页档（BearyButton.retryPage，紧凑描边 pill 36 高），
        // 左右内边距 20 保留原网页 .addr-retry 口径。
        retryButton.translatesAutoresizingMaskIntoConstraints = false
        retryButton.setTitle(NSLocalizedString("common.retry", comment: ""), for: .normal)
        retryButton.contentEdgeInsets = UIEdgeInsets(top: 0, left: BearySpace.xl, bottom: 0, right: BearySpace.xl)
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
        NSLayoutConstraint.activate([
            errorStateView.topAnchor.constraint(equalTo: errorStateWrap.topAnchor, constant: 28),
            errorStateView.leadingAnchor.constraint(equalTo: errorStateWrap.leadingAnchor, constant: 20),
            errorStateView.trailingAnchor.constraint(equalTo: errorStateWrap.trailingAnchor, constant: -20),
            errorStateView.bottomAnchor.constraint(equalTo: errorStateWrap.bottomAnchor, constant: -20),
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

            // 页顶返回行：按钮 44 + gap 10 + 标题，上下 padding 0（行高仍 44，图标 24 居中，视觉不变）。
            backButton.leadingAnchor.constraint(equalTo: backRowView.leadingAnchor),
            backButton.topAnchor.constraint(equalTo: backRowView.topAnchor, constant: 0),
            backButton.bottomAnchor.constraint(equalTo: backRowView.bottomAnchor, constant: 0),
            backButton.widthAnchor.constraint(equalToConstant: 44),
            backButton.heightAnchor.constraint(equalToConstant: 44),
            backTitleLabel.leadingAnchor.constraint(equalTo: backButton.trailingAnchor, constant: 10),
            backTitleLabel.centerYAnchor.constraint(equalTo: backButton.centerYAnchor),
            backTitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: backRowView.trailingAnchor),

            boxPlaceholderView.heightAnchor.constraint(equalToConstant: 50),


            // sticky 框体：与列内容同宽（16 边距 + ≤568 居中），顶距固定 48、吸顶位移走 transform。
            searchBoxView.heightAnchor.constraint(equalToConstant: 50),
            searchBoxView.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 16),
            searchBoxView.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -16),
            searchBoxView.centerXAnchor.constraint(equalTo: view.centerXAnchor),

            searchIconView.leadingAnchor.constraint(equalTo: searchBoxView.leadingAnchor, constant: 16),
            searchIconView.centerYAnchor.constraint(equalTo: searchBoxView.centerYAnchor),
            searchIconView.widthAnchor.constraint(equalToConstant: 21),
            searchIconView.heightAnchor.constraint(equalToConstant: 21),

            boxRingView.leadingAnchor.constraint(equalTo: searchBoxView.leadingAnchor, constant: 16),
            boxRingView.centerYAnchor.constraint(equalTo: searchBoxView.centerYAnchor),
            boxRingView.widthAnchor.constraint(equalToConstant: 21),
            boxRingView.heightAnchor.constraint(equalToConstant: 21),

            searchField.leadingAnchor.constraint(equalTo: searchBoxView.leadingAnchor, constant: 44),
            searchField.topAnchor.constraint(equalTo: searchBoxView.topAnchor),
            searchField.bottomAnchor.constraint(equalTo: searchBoxView.bottomAnchor),

            // 112：清空钮热区帧本身 44×44。视觉圆心须与原来一致：
            // 原 trailing -12、宽 26，圆心在框右 -25；现 trailing -3、宽 44，
            // 圆心仍在 -25（-3-22），内嵌 26 圆与 13pt 图标均居中，视觉不动。
            clearButton.trailingAnchor.constraint(equalTo: searchBoxView.trailingAnchor, constant: -3),
            clearButton.centerYAnchor.constraint(equalTo: searchBoxView.centerYAnchor),
            clearButton.widthAnchor.constraint(equalToConstant: 44),
            clearButton.heightAnchor.constraint(equalToConstant: 44),

            stateStack.topAnchor.constraint(equalTo: stateWrap.topAnchor, constant: 28),
            stateStack.leadingAnchor.constraint(equalTo: stateWrap.leadingAnchor, constant: 20),
            stateStack.trailingAnchor.constraint(equalTo: stateWrap.trailingAnchor, constant: -20),
            stateStack.bottomAnchor.constraint(equalTo: stateWrap.bottomAnchor, constant: -20),

            stateCircle.widthAnchor.constraint(equalToConstant: 54),
            stateCircle.heightAnchor.constraint(equalToConstant: 54),

            stateBearIconView.widthAnchor.constraint(equalToConstant: 44),
            stateBearIconView.heightAnchor.constraint(equalToConstant: 44),

            stateIconView.centerXAnchor.constraint(equalTo: stateCircle.centerXAnchor),
            stateIconView.centerYAnchor.constraint(equalTo: stateCircle.centerYAnchor),
            stateIconView.widthAnchor.constraint(equalToConstant: 25),
            stateIconView.heightAnchor.constraint(equalToConstant: 25),

            stateRingView.centerXAnchor.constraint(equalTo: stateCircle.centerXAnchor),
            stateRingView.centerYAnchor.constraint(equalTo: stateCircle.centerYAnchor),
            stateRingView.widthAnchor.constraint(equalToConstant: 25),
            stateRingView.heightAnchor.constraint(equalToConstant: 25),
        ])
        // P2-1：列宽二选一约束（初始按桌面态建，viewDidLayoutSubviews 的
        // updateColumnLayout 按实际宽度纠正；窄屏满宽约束与上限约束永不同时激活）。
        contentStackWidthCap = contentStack.widthAnchor.constraint(lessThanOrEqualToConstant: 600)
        contentStackWidthCap?.isActive = true
        contentStackFullWidth = contentStack.widthAnchor.constraint(equalTo: columnWrap.widthAnchor)
        contentStackFullWidth?.isActive = false
        searchBoxWidthCap = searchBoxView.widthAnchor.constraint(lessThanOrEqualToConstant: 568)
        searchBoxWidthCap?.isActive = true
        searchBoxFullWidth = searchBoxView.widthAnchor.constraint(equalTo: view.widthAnchor, constant: -32)
        searchBoxFullWidth?.isActive = false
        // sticky 框体顶距固定 48（1-4：栈顶 4 + 返回行 44）；吸顶位移走 transform，约束此后不再改动。
        boxTopConstraint = searchBoxView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 48)
        boxTopConstraint?.isActive = true
        // 输入框右缘：清空钮显示时贴清空钮、无清空钮时贴框右 16（两条约束互斥切换）。
        searchFieldToBoxTrailing = searchField.trailingAnchor.constraint(equalTo: searchBoxView.trailingAnchor, constant: -16)
        // 112：输入框右缘到清空钮视觉圆左缘仍留 8pt。钮帧已扩到 44，
        // 视觉圆左缘 = 帧左缘 + 9（(44-26)/2），故此处常量由 -8 改为 +1；
        // 换算回框右：原 -38-8 = -46，现 -47+1 = -46，输入框宽度原样不变。
        searchFieldToClearLeading = searchField.trailingAnchor.constraint(equalTo: clearButton.leadingAnchor, constant: 1)
        searchFieldToBoxTrailing?.isActive = true
        searchFieldToClearLeading?.isActive = false
        // 标题与副文案间距：网页 .addr-state b margin-bottom 4；圆到底部文案间距 11。
        stateStack.setCustomSpacing(11, after: stateCircle)
        stateStack.setCustomSpacing(BearySpace.md, after: stateBearIconView)
        stateStack.setCustomSpacing(4, after: stateTitleLabel)
        stateStack.setCustomSpacing(10, after: stateSubLabel)
    }
}
