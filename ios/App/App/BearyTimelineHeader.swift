import UIKit

// O-2 拆分：时间线表头搭建／统计行（自 BearyTimelineViewController.swift 纯搬移，零行为变化）

/// 留灯·回来卡片：离上一篇超过 7 天时在时间线表头顶部轻轻放一张。
/// 标题「你回来了」＋「上次写是 M 月 d 日」＋上一篇最后一句（带引号）；
/// 锚点与引用只取非暗格篇（Li 2026-12-09 21:10 定：原话引用只留 App 内回来卡片，且绝不引暗格的）。
/// 点卡片进那篇旧日记（onTap），右上角 × 关掉（onDismiss）。
/// 无障碍：整卡为一个按钮元素（点按进详情），关闭走自定义操作。
final class BearyWelcomeBackCardView: UIView, UIGestureRecognizerDelegate {
    var onTap: (() -> Void)?
    var onDismiss: (() -> Void)?

    private let dateLabel = UILabel()
    private let quoteLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = BearyColors.surface2
        layer.cornerRadius = BearyCorners.single
        clipsToBounds = true

        let titleLabel = UILabel()
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = BearyDynamicType.cardTitleFont()
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.ink
        titleLabel.text = NSLocalizedString("timeline.welcome_back.title", comment: "")

        dateLabel.translatesAutoresizingMaskIntoConstraints = false
        dateLabel.font = BearyDynamicType.secondaryFont()
        dateLabel.adjustsFontForContentSizeCategory = true
        dateLabel.textColor = BearyColors.gray

        quoteLabel.translatesAutoresizingMaskIntoConstraints = false
        quoteLabel.font = BearyDynamicType.secondaryFont()
        quoteLabel.adjustsFontForContentSizeCategory = true
        quoteLabel.textColor = BearyColors.ink
        quoteLabel.numberOfLines = 0

        let closeButton = BearyHit44Button(type: .system)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.setImage(BearyIconImages.image(named: "icon_close", pointSize: 16), for: .normal)
        closeButton.tintColor = BearyColors.gray
        closeButton.accessibilityLabel = NSLocalizedString("common.close", comment: "")
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)

        let textStack = UIStackView(arrangedSubviews: [titleLabel, dateLabel, quoteLabel])
        textStack.translatesAutoresizingMaskIntoConstraints = false
        textStack.axis = .vertical
        textStack.spacing = BearySpace.sm
        addSubview(textStack)
        addSubview(closeButton)
        NSLayoutConstraint.activate([
            textStack.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            textStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            textStack.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor, constant: -8),
            textStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
            closeButton.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            closeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            closeButton.widthAnchor.constraint(equalToConstant: 44),
            closeButton.heightAnchor.constraint(equalToConstant: 44),
        ])
        // 点按反馈与点按进详情：× 钮的触摸不进卡片手势（见 gestureRecognizer(_:shouldReceive:)）。
        bearyAddRowPressFeedback()
        let tap = UITapGestureRecognizer(target: self, action: #selector(cardTapped))
        tap.delegate = self
        addGestureRecognizer(tap)
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(dateText: String, quote: String?) {
        dateLabel.text = dateText
        quoteLabel.text = quote.map { "“\($0)”" }
        quoteLabel.isHidden = quote == nil
        var labelParts = [NSLocalizedString("timeline.welcome_back.title", comment: ""), dateText]
        if let quote { labelParts.append(quote) }
        accessibilityLabel = labelParts.joined(separator: "，")
        accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: NSLocalizedString("common.close", comment: ""), target: self, selector: #selector(closeViaAccessibilityAction))
        ]
    }

    override func accessibilityActivate() -> Bool {
        onTap?()
        return true
    }

    @objc private func cardTapped() { onTap?() }
    @objc private func closeTapped() { onDismiss?() }
    @objc private func closeViaAccessibilityAction() -> Bool {
        onDismiss?()
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // × 钮自己消费触摸，不触发卡片点按。
        if let touched = touch.view, touched is UIButton { return false }
        return true
    }
}

extension BearyTimelineViewController {

    // MARK: - 表头搭建


    /// 追加项二：悬浮日期头搭建。样式与现有时间线组头一致（13 粗体灰、
    /// 左缩进 16（与组头／正文左线对齐）、
    /// 上下边距 18/2，与组头同高——2026-12-13 组头下边距 8→2 后吸顶
    /// 没跟，高出 6pt，顶替贴合点错位，2026-12-14 对齐）；不透明底；
    /// 落在安全区下方（top 锚 safeAreaLayoutGuide）；本身不拦截触摸。
    func setupStickyHeader() {
        // 容器钉在安全区顶沿、裁掉上滑出界的部分；显隐统一走容器，
        // 吸顶条自身不再单独 isHidden（容器藏即全藏）。
        stickyHeaderContainer.translatesAutoresizingMaskIntoConstraints = false
        stickyHeaderContainer.backgroundColor = .clear
        stickyHeaderContainer.isUserInteractionEnabled = false
        stickyHeaderContainer.clipsToBounds = true
        stickyHeaderContainer.isHidden = true
        view.addSubview(stickyHeaderContainer)
        NSLayoutConstraint.activate([
            stickyHeaderContainer.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            stickyHeaderContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            stickyHeaderContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        stickyHeaderView.translatesAutoresizingMaskIntoConstraints = false
        stickyHeaderView.backgroundColor = BearyColors.bg
        stickyHeaderView.isUserInteractionEnabled = false
        stickyHeaderLabel.translatesAutoresizingMaskIntoConstraints = false
        stickyHeaderLabel.font = BearyDynamicType.daySectionHeaderFont()
        stickyHeaderLabel.adjustsFontForContentSizeCategory = true
        stickyHeaderLabel.textColor = BearyColors.gray
        stickyHeaderLabel.numberOfLines = 1
        stickyHeaderLabel.isUserInteractionEnabled = false
        stickyHeaderView.addSubview(stickyHeaderLabel)
        stickyHeaderContainer.addSubview(stickyHeaderView)
        NSLayoutConstraint.activate([
            stickyHeaderView.topAnchor.constraint(equalTo: stickyHeaderContainer.topAnchor),
            stickyHeaderView.leadingAnchor.constraint(equalTo: stickyHeaderContainer.leadingAnchor),
            stickyHeaderView.trailingAnchor.constraint(equalTo: stickyHeaderContainer.trailingAnchor),
            stickyHeaderView.bottomAnchor.constraint(equalTo: stickyHeaderContainer.bottomAnchor),
            stickyHeaderLabel.topAnchor.constraint(equalTo: stickyHeaderView.topAnchor, constant: 18),
            stickyHeaderLabel.leadingAnchor.constraint(equalTo: stickyHeaderView.leadingAnchor, constant: 16),
            stickyHeaderLabel.trailingAnchor.constraint(equalTo: stickyHeaderView.trailingAnchor, constant: -16),
            stickyHeaderLabel.bottomAnchor.constraint(equalTo: stickyHeaderView.bottomAnchor, constant: -2),
        ])
        statusBarBgView.translatesAutoresizingMaskIntoConstraints = false
        statusBarBgView.backgroundColor = BearyColors.bg
        statusBarBgView.isUserInteractionEnabled = false
        statusBarBgView.isHidden = false
        view.insertSubview(statusBarBgView, belowSubview: stickyHeaderContainer)
        // 层级钉死：底色恒在表之上、吸顶容器之下，后续再加覆盖层也不至于把它压到表后。
        view.bringSubviewToFront(statusBarBgView)
        view.bringSubviewToFront(stickyHeaderContainer)
        NSLayoutConstraint.activate([
            statusBarBgView.topAnchor.constraint(equalTo: view.topAnchor),
            statusBarBgView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            statusBarBgView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            statusBarBgView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
        ])
    }

    /// 追加项二：悬浮日期头跟随。位置跟随只走 transform、不做 UIView 动画
    /// （减动效下同样是跟随，无需分支）；日期变化时的新旧交替走
    /// animateStickyDateChange（同一 label 两段衔接，只动 transform/opacity，
    /// 减动效下直接换字）。顶替位移同样只动 transform，滚动回调不改约束、
    /// 不调 layoutIfNeeded，滑出部分由容器裁掉。
    /// 当前分区 = 组头已越过悬浮区顶沿、且分区底仍在顶沿下方的最末分区；
    /// 当日面板分区是当前分区时悬浮头全程不出现（面板组头可见时不重复，
    /// 面板行仍占顶时也不抢；面板整体滚出、后续分区接管时才出现）。
    /// 接替口径（2026-12-14 Li 真机改）：组头顶沿一到悬浮区顶沿，悬浮头
    /// 立即同位接替——两者同高同样式同文案，悬浮头不透明底盖住真实组头，
    /// 重叠不可见。旧 112 门控（组头底沿滑出顶沿才亮）防双显，却在下一组
    /// 头顶替完成后再留一整组头高的空档：current 已切下一组、其组头仍占
    /// 悬浮区被门控藏起，须再推到组头快消失吸顶才出现。删门控后顶替与
    /// 接替同帧衔接。日期文案与分组/排序/分页逻辑不动。
    /// 下一分区组头顶进悬浮区时，吸顶条 transform.ty 随之变负、被顶上去
    /// （标准顶替；滑出容器顶沿的部分被裁掉，不改高度、不改约束）。
    func updateStickyHeader() {
        // 刷新失败条在屏时吸顶日期头让位：两者同占内容顶区，叠加会重叠且错位；
        // 条收起后 updateStickyHeader 重入即恢复。
        if refreshFailedBanner.isBannerVisible { hideStickyHeader(); return }
        guard tableView.window != nil else { hideStickyHeader(); return }
        let sections = currentSections()
        let count = min(tableView.numberOfSections, sections.count)
        guard count > 0 else { hideStickyHeader(); return }
        let top = tableView.contentOffset.y + view.safeAreaInsets.top
        // 顶替贴合点取吸顶条实测高度（布局后即准），未布局时回落字体算式。
        let headerHeight = stickyHeaderView.bounds.height > 0
            ? stickyHeaderView.bounds.height
            : 18 + ceil(stickyHeaderLabel.font.lineHeight) + 2
        let bottom = top + headerHeight
        var current: Int?
        for index in 0..<count {
            let headerTop = tableView.rectForHeader(inSection: index).minY
            let sectionBottom = tableView.rect(forSection: index).maxY
            if headerTop <= top && sectionBottom > top {
                current = index
            }
        }
        guard let current = current, current < sections.count else { hideStickyHeader(); return }
        // 当日面板分区永不进悬浮头；置顶区无标题，也不进悬浮头。
        if isDayPanelSection(current, in: sections) || isPinnedSection(current, in: sections) { hideStickyHeader(); return }
        // 当前组头实测 frame 优先（headerView 仅在组头真实显示时返回，
        // 不受估算行高影响）；取不到时回落 rectForHeader。组头仍与悬浮区
        // 重叠即同位接替时刻（见上接替口径），不藏悬浮头。
        let currentHeaderRect: CGRect
        if let headerView = tableView.headerView(forSection: current) {
            currentHeaderRect = headerView.frame
        } else {
            currentHeaderRect = tableView.rectForHeader(inSection: current)
        }
        var offset: CGFloat = 0
        let next = current + 1
        if next < count {
            let nextHeaderTop = tableView.rectForHeader(inSection: next).minY
            if nextHeaderTop < bottom {
                offset = nextHeaderTop - bottom
            }
        }
        let title = sections[current].title
        if stickyHeaderCurrentSection != current || stickyHeaderCurrentTitle != title {
            // 滚动接替（真实组头仍在悬浮区内同位、或正被下一组头顶替）
            // 直接换字：滑入淡入会与同位真实组头错位双显、接替跳一截。
            // 非接替的换日（跳滚/数据刷新后标题变）保留两段动效。
            if currentHeaderRect.maxY > top || offset < 0 {
                stickyHeaderLabel.layer.removeAllAnimations()
                stickyHeaderLabel.transform = .identity
                stickyHeaderLabel.alpha = 1
                stickyHeaderLabel.text = title
            } else {
                animateStickyDateChange(to: title)
            }
            stickyHeaderCurrentSection = current
            stickyHeaderCurrentTitle = title
        }
        // 顶替只动 transform：立即生效、不触发布局，滚动回调不改约束；
        // 滑出容器顶沿的部分由容器裁掉，不进状态栏区。换日时旧条已被全裁
        // （不可见），位移归零无可见跳变。
        if stickyHeaderView.transform.ty != offset {
            stickyHeaderView.transform = CGAffineTransform(translationX: 0, y: offset)
        }
        if stickyHeaderContainer.isHidden {
            stickyHeaderContainer.isHidden = false
        }
    }

    /// 吸顶日期换日动效：旧日期上滑淡出、新日期从下方滑入淡入，同时走、
    /// 吸顶日期换日动效：同一 label 两段衔接、只动 transform/opacity。
    /// 旧日期上滑淡出（motion.micro 0.18s easeIn）→ 在 alpha=0 时换字 → 新日期从下方
    /// 滑入淡入（motion.micro 0.18s easeOut），总时长 0.36s；任何时刻只显示一个日期，
    /// 相邻日期文案仅差一字时也不再出现双字重影。快速连续换日时新退场以
    /// beginFromCurrentState 从当前呈现态平滑反向（不 snap）；只有最后一段
    /// 退场完成时才换字，中途被取代的退场 completion 以 finished=false 回调、
    /// 跳过换字，不闪中间日期。减动效下直接换字。
    func animateStickyDateChange(to title: String) {
        let wasHidden = stickyHeaderContainer.isHidden
        if UIAccessibility.isReduceMotionEnabled {
            stickyHeaderLabel.layer.removeAllAnimations()
            stickyHeaderLabel.transform = .identity
            stickyHeaderLabel.alpha = 1
            stickyHeaderLabel.text = title
            return
        }
        if wasHidden {
            // 首次出现（刚从隐藏恢复）：容器尚不可见，打断复位无可见 snap；
            // 只有出场（从下方滑入淡入），无旧日期可退。
            stickyHeaderLabel.layer.removeAllAnimations()
            stickyHeaderLabel.transform = .identity
            stickyHeaderLabel.alpha = 1
            stickyHeaderLabel.text = title
            stickyHeaderLabel.transform = CGAffineTransform(translationX: 0, y: 8)
            stickyHeaderLabel.alpha = 0
            UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut]) {
                self.stickyHeaderLabel.transform = .identity
                self.stickyHeaderLabel.alpha = 1
            }
            return
        }
        // 可见态换日：不 removeAllAnimations（那会把呈现态 snap 回模型态），
        // 新退场直接从当前呈现态起手；被取代的旧退场 completion 以
        // finished=false 回调、跳过换字。
        UIView.animate(withDuration: BearyMotion.micro, delay: 0, options: [.curveEaseIn, .beginFromCurrentState]) {
            self.stickyHeaderLabel.transform = CGAffineTransform(translationX: 0, y: -8)
            self.stickyHeaderLabel.alpha = 0
        } completion: { finished in
            guard finished else { return }
            // 此时 alpha=0：换字与 transform 复位（上滑终态 -8 → 下方 +8）
            // 均不可见，入场从 +8 滑回静止态，静止 frame 与基线与换日前一致。
            self.stickyHeaderLabel.text = title
            self.stickyHeaderLabel.transform = CGAffineTransform(translationX: 0, y: 8)
            UIView.animate(withDuration: BearyMotion.micro, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
                self.stickyHeaderLabel.transform = .identity
                self.stickyHeaderLabel.alpha = 1
            }
        }
    }

    func hideStickyHeader() {
        if stickyHeaderContainer.isHidden == false {
            stickyHeaderContainer.isHidden = true
        }
        // 注意：此处不再藏 statusBarBgView——换日交接时吸顶头藏起的那几帧，
        // 正是真实组头滑进状态栏区的时刻，底色必须留着盖住它。
        stickyHeaderCurrentSection = nil
        stickyHeaderCurrentTitle = nil
        // 隐藏时在途动效一律打断并复位（此时容器不可见，无 snap 可见），
        // 顶替位移同步归零，不留残影与残位移给下次出现。
        stickyHeaderLabel.layer.removeAllAnimations()
        stickyHeaderLabel.transform = .identity
        stickyHeaderLabel.alpha = 1
        stickyHeaderView.transform = .identity
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === tableView else { return }
        // 节日飘落：用户一滑动就整体淡出（程序滚动不算）。
        if scrollView.isDragging {
            festivalFallOverlay?.dismiss()
            christmasSnowOverlay?.dismiss()
        }
        updateCustomPullIndicator()
        // 同步缝线在内容区最顶端，随日记同速滚动（Li 2026-12-16 定）。
        SceneDelegate.chrome?.updateSyncSeamScroll(
            delta: scrollView.contentOffset.y + scrollView.contentInset.top)
        updateStickyHeader()
        // 滚动收栏（Li 2026-12-13 定）：上滑藏顶栏、底栏与悬浮 +，
        // 下滑/近顶恢复；多选激活时栏给操作条让位，滚动不恢复。
        if batchSelect?.isActive == true {
            chromeScrollTracker.reset()
        } else if let hidden = chromeScrollTracker.update(
            offsetY: scrollView.contentOffset.y,
            topInset: scrollView.adjustedContentInset.top,
            userScrolling: scrollView.isDragging || scrollView.isDecelerating) {
            SceneDelegate.chrome?.setChromeHidden(hidden, animated: true)
        }
        // 加载三件套·加载更多：滑到离底部一屏时预加载下一页（复用现有
        // loadTimelineNextPage；loading/失败/无更多时守卫拦住）。
        if !timelineLoadingMore, timelineHasMore, !timelinePageFailed, !timelineEntries.isEmpty {
            let y = scrollView.contentOffset.y
            let remaining = scrollView.contentSize.height - (y + scrollView.bounds.height - scrollView.adjustedContentInset.bottom)
            if remaining <= scrollView.bounds.height {
                loadTimelineNextPage()
            }
        }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        guard scrollView === tableView else { return }
        // 自定义下拉触发（消息页同款）：手指原始行程满 140pt 松手才刷新。
        // M12（91 包）：触发给一次轻触觉；程序触发的刷新不走这里。
        let panTranslation = scrollView.panGestureRecognizer.translation(in: scrollView).y
        let fingerRaw = max(0, panTranslation - (pullEngageTranslation ?? panTranslation))
        pullEngageTranslation = nil
        if fingerRaw >= 140 && timelineState != .loading && !isCustomPullRefreshing {
            BearyHaptics.press()
            beginCustomPullRefresh()
        } else {
            // 未过阈值松手回弹：缝线进度清掉，恢复状态机显隐。
            SceneDelegate.chrome?.updatePullSyncSeam(progress: nil)
        }
        // 秒开批·图片预热：不减速即已停稳，直接预热下一屏。
        if !decelerate {
            prefetchNextScreen()
            consumePendingSyncRefreshIfNeeded()
        }
    }

    /// 秒开批·图片预热：滚动停稳时预热下一屏；滚动开始时取消在途预热，
    /// 不与当前屏抢连接。
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        guard scrollView === tableView else { return }
        prefetchNextScreen()
        consumePendingSyncRefreshIfNeeded()
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        guard scrollView === tableView else { return }
        BearyImagePrefetcher.shared.cancel()
    }

    func buildHeader() {
        headerContainer.backgroundColor = BearyColors.bg


        // 本月篇数统计已并入日历卡年月标题行右侧（2026-12-12 收紧），
        // 不再单独占一行恒占位，表头高度不再随计数写入变化。

        calendarCard.translatesAutoresizingMaskIntoConstraints = false
        calendarCard.onSelectDay = { [weak self] day in
            self?.didSelectCalendarDay(day)
        }
        calendarCard.onToggleView = { [weak self] in
            self?.toggleCalendarView()
        }
        // 横滑切周/切月：步长由 VC 按模式换算。
        calendarCard.onStepCalendar = { [weak self] delta in
            self?.stepCalendar(delta: delta)
        }
        // 跟手横滑预览：卡片横滑锁定时问 VC 要邻周/邻月格子（不改状态、不拉数）。
        calendarCard.onPreviewStepDays = { [weak self] delta in
            self?.calendarDaysPreviewingStep(delta: delta)
        }
        // 点年月标题出选择日期弹窗（长按拖动改年月已去掉）。
        calendarCard.onTapTitleDate = { [weak self] in
            self?.presentCalendarDatePicker()
        }
        calendarCard.onGoToday = { [weak self] in
            self?.goToToday()
        }
        // R15-L1：日历失败重试只留卡内一处（didTapStats 重拉全部可视失败月份）。
        calendarCard.onRetry = { [weak self] in
            self?.didTapStats()
        }

        // 表头顺序（v14 改版；标题 2026-12-07 Li 定摘掉，pill 组随 #3090
        // 撤掉、整行消失）：留灯回来卡片（有需要时才显示）→ 合并统计行
        // （本月篇数，本月计数只在统计行留）→ 日历 → 日记。
        // ≥821pt 居中列 / ≤820pt 全宽列与左右各 16 边距一律不动
        // （见下方约束与 SceneDelegate 宽度口径）。
        // 留灯·回来卡片：默认隐藏；离上一篇超过 7 天时由 refreshWelcomeBackCard
        // 填内容并显示（隐藏的 arrangedSubview 不占高度，见 UIStackView 口径）。
        let welcomeBackCard = BearyWelcomeBackCardView()
        welcomeBackCard.translatesAutoresizingMaskIntoConstraints = false
        welcomeBackCard.isHidden = true
        welcomeBackCard.onTap = { [weak self] in
            guard let self, let entry = self.welcomeBackEntry else { return }
            // 假锚点不进详情页。
            if entry.id?.hasPrefix("dev-fake") == true { return }
            self.onOpenEntry?(entry)
        }
        welcomeBackCard.onDismiss = { [weak self] in self?.hideWelcomeBackCard() }
        welcomeBackCardView = welcomeBackCard
        // 标签筛选条（2026-12-13 v8）：#标签 · 正在筛选＋清除钮，筛选态
        // 显示并藏日历卡（见 updateTagFilterBar）；微明度底、圆角卡。
        tagFilterBar.backgroundColor = BearyColors.surface1
        tagFilterBar.layer.cornerRadius = BearyCorners.single
        tagFilterBar.clipsToBounds = true
        tagFilterBar.isHidden = true
        tagFilterBar.translatesAutoresizingMaskIntoConstraints = false
        tagFilterLabel.font = BearyDynamicType.secondaryFont()
        tagFilterLabel.adjustsFontForContentSizeCategory = true
        tagFilterLabel.textColor = BearyColors.ink
        tagFilterLabel.numberOfLines = 1
        tagFilterLabel.lineBreakMode = .byTruncatingTail
        tagFilterLabel.translatesAutoresizingMaskIntoConstraints = false
        tagFilterClearButton.setTitle(NSLocalizedString("common.clear", comment: ""), for: .normal)
        tagFilterClearButton.setTitleColor(BearyColors.deepOrangeText, for: .normal)
        tagFilterClearButton.titleLabel?.font = BearyDynamicType.secondaryFont()
        tagFilterClearButton.titleLabel?.adjustsFontForContentSizeCategory = true
        tagFilterClearButton.accessibilityLabel = NSLocalizedString("common.clear", comment: "")
        tagFilterClearButton.translatesAutoresizingMaskIntoConstraints = false
        tagFilterClearButton.addAction(UIAction { [weak self] _ in
            self?.setTagFilter(nil)
        }, for: .touchUpInside)
        tagFilterBar.addSubview(tagFilterLabel)
        tagFilterBar.addSubview(tagFilterClearButton)
        NSLayoutConstraint.activate([
            tagFilterBar.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
            tagFilterLabel.leadingAnchor.constraint(equalTo: tagFilterBar.leadingAnchor, constant: BearySpace.lg),
            tagFilterLabel.centerYAnchor.constraint(equalTo: tagFilterBar.centerYAnchor),
            tagFilterLabel.trailingAnchor.constraint(lessThanOrEqualTo: tagFilterClearButton.leadingAnchor, constant: -BearySpace.sm),
            tagFilterClearButton.trailingAnchor.constraint(equalTo: tagFilterBar.trailingAnchor, constant: -BearySpace.sm),
            tagFilterClearButton.centerYAnchor.constraint(equalTo: tagFilterBar.centerYAnchor),
            tagFilterClearButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
        let stack = UIStackView(arrangedSubviews: [welcomeBackCard, tagFilterBar, calendarCard])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 0
        stack.setCustomSpacing(12, after: welcomeBackCard)
        stack.setCustomSpacing(12, after: tagFilterBar)
        headerContainer.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: headerContainer.topAnchor, constant: BearySpace.md),
            stack.leadingAnchor.constraint(equalTo: headerContainer.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: headerContainer.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: headerContainer.bottomAnchor),
        ])
        tableView.tableHeaderView = headerContainer
    }

    func refreshHeaderHeight() {
        let width = tableView.bounds.width
        guard width > 0 else {
            headerHeightNeedsRefresh = true
            return
        }
        headerHeightNeedsRefresh = false
        lastHeaderWidth = width
        headerContainer.frame = CGRect(x: 0, y: 0, width: width, height: 0)
        let size = headerContainer.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        )
        if headerContainer.frame.height != size.height {
            headerContainer.frame = CGRect(x: 0, y: 0, width: width, height: size.height)
            tableView.tableHeaderView = headerContainer
        }
    }

    func fittingHeaderHeight() -> CGFloat {
        let width = tableView.bounds.width
        guard width > 0 else { return headerContainer.frame.height }
        headerContainer.frame = CGRect(x: 0, y: 0, width: width, height: 0)
        let size = headerContainer.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        )
        return size.height
    }

    /// TL-4 翻页/切换动效（审计 14 重构）：目标切换与补拉请求先行——
    /// mutate（含 renderCalendar 与 fetchCalendarMonthsForCurrentView）
    /// 在动画开始前同步执行，请求不再等 0.18s 淡出才发起；视觉只剩
    /// 一次 0.22s 交接（淡入 + 表头高度 FLIP），合计约 0.22s（原 0.18 淡出
    /// + 0.24 淡回 ≈ 0.42s）。同一 runloop 内先 mutate 再把卡片置为淡出初态，
    /// 下一帧才开始呈现，故用户看不到未过动画的新内容闪现；减动效时仍直接
    /// 变更、无动效。
    /// 周/月切换卡片不再横移：旧口径淡入 + 横移 8pt 回位，切换时卡片先偏右
    /// 8pt 再滑回原位，观感即“左右漂移”；现只剩淡入，卡片位置与宽度纹丝
    /// 不动，只有里面的日期内容变。翻页（stepCalendar）早已不走本过渡。
    /// 6-3 例外（日历高度部分，定版不改 transform）：表头高度本身就是
    /// tableHeaderView 的布局高度，表体各行必须随高度差整体平移——只对
    /// calendarCard 做 scaleY 会把格子/日期圆压扁（30pt 圆、44pt 行高失真），
    /// 只做平移 + 裁剪则新月多出的行会被裁掉、或与表体行重叠；高度差只能
    /// 由 frame + layoutIfNeeded 带过去。卡片自身的淡入仍只动 alpha，不在此例外内。删行高度收起不在本文件（回收站
    /// 文件，#5 批已定例外），此处不动。
    func performCalendarTransition(mutate: @escaping () -> Void) {
        if UIAccessibility.isReduceMotionEnabled {
            mutate()
            refreshHeaderHeight()
            return
        }
        let oldHeight = headerContainer.frame.height
        mutate()
        let newHeight = fittingHeaderHeight()
        calendarCard.alpha = 0
        UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.beginFromCurrentState, .curveEaseOut], animations: {
            self.calendarCard.alpha = 1
            if abs(newHeight - oldHeight) >= 1 {
                self.headerContainer.frame = CGRect(x: 0, y: 0, width: self.tableView.bounds.width, height: newHeight)
                self.tableView.tableHeaderView = self.headerContainer
                self.tableView.layoutIfNeeded()
            }
        }, completion: { [weak self] _ in self?.refreshHeaderHeight() })
    }


    /// 月视图错峰时要跳过的本周日期 key（网页 calStaggerMonthCells 口径）。
    func currentWeekKeys() -> Set<String> {
        guard let anchor = calendarAnchor else { return [] }
        guard let weekStart = BearyBeijingDay.weekStartOf(year: anchor.year, month: anchor.month, day: anchor.day) else { return [] }
        var keys: Set<String> = []
        for offset in 0..<7 {
            guard let day = BearyBeijingDay.shifted(year: weekStart.year, month: weekStart.month, day: weekStart.day, byDays: offset) else { continue }
            keys.insert(BearyBeijingDay.dayKey(year: day.year, month: day.month, day: day.day))
        }
        return keys
    }


    /// 116 数据填入动效：文案／数字变化时只淡入该元素本身（alpha 0→1、
    /// 0.26s，不动 transform／布局、不重建节点、不缩放弹一下）；同值不赋值
    /// 不重播；减动效或未进窗口时直设终值。按钮只淡入 titleLabel，图标
    /// （火苗／回收站图标）不动，符合“数字只动数字本身”。
    func setLabelTextFaded(_ label: UILabel, _ text: String) {
        BearyLabelFade.setText(text, on: label, duration: BearyMotion.normal)
    }

    /// 计数行入口（v14 改版）：统计已并入标题下方一行小字，统一走
    /// updateMergedStatsLine（116：文案不变时不重写、不重播淡入）。
    func updateCountsLabel() {
        updateMergedStatsLine()
    }

    /// 64 包反馈修（第 3 项）：写新日记后统计行失效——清已渲染签名并丢掉当前视图月份缓存，
    /// 使随后 reloadTimeline 的非强制月份拉取真正走网络（否则缓存命中、统计恒旧）。
    /// 切日期、翻页、删除、恢复均不调本方法（删除/恢复走强制重拉 + 签名比对）。
    func invalidateStatsLine() {
        lastStatsLineSignature = nil
        lastStatsMonthTotal = nil
        for key in monthKeysForCurrentView() {
            calendarCache.removeValue(forKey: key)
            // r17-C1：calendarSnapshotRestoreTried 故意不清——删缓存后走网络重拉，
            // 不得用旧落盘把刚失效的缓存顶回去。
        }
    }

    // MARK: - 统计行与日历失败态（R15-L1：悬浮条已收掉，重试只留卡内）

    /// 合并统计行（v14 改版：statsButton 已删，统计退到标题下方一行小字）：
    /// 只留“本月共 X 篇”（2026-12-09 留灯：连续天数不再报）；日历失败/
    /// 未知态时只出 counts 部分。updateCountsLabel 与 updateStatsLine 都走本函数；
    /// 文案不变时不重写（签名守卫）。
    func updateMergedStatsLine() {
        // 卡内失败行先于签名守卫更新——切月/重试后失败态可能已变，显隐每次重算
        //（不靠签名守卫）；显隐真变时重算表头高度（失败行约 20pt）。
        let visibleKeys = monthKeysForCurrentView()
        let failedUncached = visibleKeys.filter { calendarFailed.contains($0) && calendarCache[$0] == nil }
        let failedStale = visibleKeys.filter { calendarFailed.contains($0) && calendarCache[$0] != nil }
        let anyVisibleCached = visibleKeys.contains { calendarCache[$0] != nil }
        let failedText: String
        if !failedUncached.isEmpty, anyVisibleCached {
            failedText = NSLocalizedString("common.partially_loaded", comment: "")
        } else if !failedStale.isEmpty, failedUncached.isEmpty {
            failedText = NSLocalizedString("common.showing_previous_content", comment: "")
        } else {
            failedText = NSLocalizedString("timeline.calendar.load_failed", comment: "")
        }
        if calendarCard.setLoadFailed(!failedUncached.isEmpty || !failedStale.isEmpty, text: failedText) {
            refreshHeaderHeight()
        }
        var parts: [String] = []
        // 2026-12-06 本地优先收窄：篇数统计行不再分私密／公开（全部日记
        // 均为私密，timeline.stats.summary 的「公开 %d」恒为 0、已过期）；
        // 总篇数显示待后续 xcstrings 支补一个「共 %d 篇」单 key 再恢复，
        // 本支先去掉整段计数。2026-12-09 留灯：连续天数也不再报，只留本月篇数。
        let anyVisibleFailed = visibleKeys.contains { calendarFailed.contains($0) && calendarCache[$0] == nil }
        if !anyVisibleFailed, let primaryKey = primaryStatsMonthKey(), let data = calendarCache[primaryKey] {
            let monthTotal = data.monthTotal ?? 0
            parts.append(String(format: NSLocalizedString("timeline.stats.month_total", comment: ""), monthTotal))
        }
        let text = parts.joined(separator: " · ")
        guard text != lastStatsLineSignature else { return }
        lastStatsLineSignature = text
        setLabelTextFaded(calendarCard.statsLabel, text)
    }

    /// 旧统计行入口（statsButton 已删）：统一走合并统计行。
    func updateStatsLine() {
        updateMergedStatsLine()
    }

    // MARK: - 留灯·回来卡片

    /// 回来卡片已展示过的日记 id（UserDefaults）：展示即记，写新日记前不再重复显示。
    private static let welcomeBackShownEntryIdKey = "beary.welcomeBack.shownForEntryId"

    /// 评估是否显示回来卡片：后台读本地日记库，最新一篇距今天超过 7 天、
    /// 且未对这篇展示过时显示；读盘失败保持现状（不闪现、不闪藏）。
    /// 入口：viewDidLoad、viewWillAppear、发布新日记落盘后（写了新日记卡即消失）。
    func refreshWelcomeBackCard() {
        // 留灯回来卡预览（开发者模式难触发）：假锚点 30 天前，
        // 不读本地库、不写已展示标记（见 showWelcomeBackCard 假 id 守卫）。
        if BearyDevPreviewState.welcomeBackPreview {
            var fake = Entry()
            fake.id = "dev-fake-welcome-back"
            fake.content = NSLocalizedString("devmode.trigger.welcome_back_fake_content", comment: "")
            let fakeDate = Calendar.current.date(byAdding: .day, value: -30, to: Date()) ?? Date()
            fake.createdAt = Int(fakeDate.timeIntervalSince1970 * 1000)
            showWelcomeBackCard(entry: fake, date: fakeDate)
            return
        }
        guard let accountId = SessionManager.shared.currentUser?.id else {
            hideWelcomeBackCard()
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let entries = BearyEntrySyncStore.loadAllEntries(accountId: accountId) else { return }
            // 锚点取最新一篇非暗格日记：暗格篇不做锚点、不引用（Li 2026-12-09 21:10 定；
            // 原话引用只留 App 内回来卡片，且绝不引暗格的）。无可引用的上一篇时卡片藏起。
            // 上锁篇同样不做锚点、不引用（2026-12-11 日记上锁）：留灯卡片不得引锁住的原话。
            guard let latest = entries.first(where: { !$0.isArchived && !$0.isFaceLocked }),
                  let createdAt = latest.createdAt else {
                DispatchQueue.main.async { [weak self] in self?.hideWelcomeBackCard() }
                return
            }
            let latestDate = Date(millisecondsSince1970: createdAt)
            let calendar = latest.diaryCalendar
            let latestDay = calendar.startOfDay(for: latestDate)
            let today = calendar.startOfDay(for: Date())
            let gap = calendar.dateComponents([.day], from: latestDay, to: today).day ?? 0
            let shownId = UserDefaults.standard.string(forKey: Self.welcomeBackShownEntryIdKey)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard gap > 7, let id = latest.id else {
                    self.hideWelcomeBackCard()
                    return
                }
                if id == shownId {
                    // 已展示过：正显示着同一篇就留着不动（回页不闪藏）；
                    // 否则（重建后回来、或已 × 关掉）不再重复显示。
                    if self.welcomeBackEntry?.id != id {
                        self.hideWelcomeBackCard()
                    }
                    return
                }
                self.showWelcomeBackCard(entry: latest, date: latestDate)
            }
        }
    }

    @objc func handlePublishedEntryLanded() {
        refreshWelcomeBackCard()
    }

    private func showWelcomeBackCard(entry: Entry, date: Date) {
        // 暗格篇绝不进卡片（fail-closed；正常只由已过滤的锚点调入）。
        // 上锁篇同样绝不进卡片（2026-12-11 日记上锁）。
        guard !entry.isArchived, !entry.isFaceLocked, let id = entry.id else { return }
        if welcomeBackEntry?.id == id, welcomeBackCardView?.isHidden == false { return }
        let calendar = entry.diaryCalendar
        let timeZone = calendar.timeZone
        let year = calendar.component(.year, from: date)
        let currentYear = calendar.component(.year, from: Date())
        let dateString = year == currentYear
            ? BearyLocalizedDate.monthDayString(from: date, timeZone: timeZone)
            : BearyLocalizedDate.yearMonthDayString(from: date, timeZone: timeZone)
        let dateText = String(format: NSLocalizedString("timeline.welcome_back.last_wrote", comment: ""), dateString)
        let quote = BearyText.lastSentence(of: entry.content ?? "")
        welcomeBackEntry = entry
        welcomeBackCardView?.configure(dateText: dateText, quote: quote)
        welcomeBackCardView?.isHidden = false
        // 假锚点不写已展示标记，关预览后真实卡片口径不变。
        if !id.hasPrefix("dev-fake") {
            UserDefaults.standard.set(id, forKey: Self.welcomeBackShownEntryIdKey)
        }
        refreshHeaderHeight()
    }

    func hideWelcomeBackCard() {
        guard welcomeBackCardView?.isHidden == false else { return }
        welcomeBackCardView?.isHidden = true
        welcomeBackEntry = nil
        refreshHeaderHeight()
    }

    func primaryStatsMonthKey() -> String? {
        switch calendarMode {
        case .week:
            guard let anchor = calendarAnchor else { return nil }
            return BearyBeijingDay.monthKey(year: anchor.year, month: anchor.month)
        case .month:
            guard let displayed = calendarDisplayedMonth else { return nil }
            return BearyBeijingDay.monthKey(year: displayed.year, month: displayed.month)
        }
    }
}
