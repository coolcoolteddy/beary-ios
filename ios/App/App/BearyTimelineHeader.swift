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
    private var redactedHeight: NSLayoutConstraint?
    var isRedacted: Bool { redactedHeight != nil }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = BearyColors.surface2
        layer.cornerRadius = BearyCorners.single
        clipsToBounds = true

        let titleLabel = BearySettingsUI.makeLabel(font: BearyDynamicType.cardTitleFont(), color: BearyColors.ink, alignment: .natural, lineBreakMode: .byTruncatingTail)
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
        restoreAfterRedaction()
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

    /// Withdraw private content immediately without shifting the list's
    /// header while a newer archive read is pending.
    func redactKeepingHeight() {
        if !isHidden, bounds.height > 0, redactedHeight == nil {
            let hold = heightAnchor.constraint(equalToConstant: bounds.height)
            hold.priority = UILayoutPriority(999)
            hold.isActive = true
            redactedHeight = hold
        }
        clearSensitiveContent()
        alpha = 0
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
    }

    func restoreAfterRedaction() {
        redactedHeight?.isActive = false
        redactedHeight = nil
        alpha = 1
        isUserInteractionEnabled = true
        accessibilityElementsHidden = false
    }

    func clearSensitiveContent() {
        dateLabel.text = nil
        quoteLabel.text = nil
        accessibilityLabel = nil
        accessibilityCustomActions = nil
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


/// 游客备份提示轻卡（专家48第三批第4条，Li 2026-12-20 定版）：
/// 未登录、iCloud 未在同步、写满阈值时放时间线表头（留灯卡下方），
/// 云图标＋标题＋正文＋「开启 iCloud 同步」直达同步页（不用登录
/// Beary 账号），右上角 × 关掉。样式与留灯卡同档（surface2 底、
/// BearyCorners.single），图标用官方 icon_cloud，不自画。
/// 无障碍：标题正文为静态文本，开启与关闭是两个独立按钮。
final class BearyGuestBackupCardView: UIView {
    var onOpenSync: (() -> Void)?
    var onDismiss: (() -> Void)?

    private let bodyLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = BearyColors.surface2
        layer.cornerRadius = BearyCorners.single
        clipsToBounds = true

        let iconView = UIImageView(image: BearyIconImages.image(named: "icon_cloud", pointSize: 24))
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.tintColor = BearyColors.deepOrangeText
        iconView.contentMode = .scaleAspectFit
        iconView.isAccessibilityElement = false

        let titleLabel = BearySettingsUI.makeLabel(font: BearyDynamicType.cardTitleFont(), color: BearyColors.ink, lines: 0, alignment: .natural, lineBreakMode: .byTruncatingTail)
        titleLabel.text = NSLocalizedString("timeline.guest_backup.title", comment: "")

        bodyLabel.translatesAutoresizingMaskIntoConstraints = false
        bodyLabel.font = BearyDynamicType.secondaryFont()
        bodyLabel.adjustsFontForContentSizeCategory = true
        bodyLabel.textColor = BearyColors.gray
        bodyLabel.numberOfLines = 0

        let openButton = UIButton(type: .system)
        openButton.translatesAutoresizingMaskIntoConstraints = false
        openButton.setTitle(NSLocalizedString("timeline.guest_backup.open_sync", comment: ""), for: .normal)
        openButton.setTitleColor(BearyColors.deepOrangeText, for: .normal)
        openButton.titleLabel?.font = BearyDynamicType.secondarySemiboldFont()
        openButton.titleLabel?.adjustsFontForContentSizeCategory = true
        openButton.contentHorizontalAlignment = .leading
        openButton.addTarget(self, action: #selector(openTapped), for: .touchUpInside)

        let closeButton = BearyHit44Button(type: .system)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.setImage(BearyIconImages.image(named: "icon_close", pointSize: 16), for: .normal)
        closeButton.tintColor = BearyColors.gray
        closeButton.accessibilityLabel = NSLocalizedString("common.close", comment: "")
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)

        let titleRow = UIStackView(arrangedSubviews: [iconView, titleLabel])
        titleRow.translatesAutoresizingMaskIntoConstraints = false
        titleRow.axis = .horizontal
        titleRow.alignment = .center
        titleRow.spacing = BearySpace.sm

        let textStack = UIStackView(arrangedSubviews: [titleRow, bodyLabel, openButton])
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
            iconView.widthAnchor.constraint(equalToConstant: 24),
            iconView.heightAnchor.constraint(equalToConstant: 24),
            openButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            closeButton.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            closeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            closeButton.widthAnchor.constraint(equalToConstant: 44),
            closeButton.heightAnchor.constraint(equalToConstant: 44),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(entryCount: Int) {
        bodyLabel.text = NSString.localizedStringWithFormat(NSLocalizedString("timeline.guest_backup.body", comment: "") as NSString, entryCount) as String
    }

    @objc private func openTapped() { onOpenSync?() }
    @objc private func closeTapped() { onDismiss?() }
}

/// 时间线日期组头（真实组头与吸顶条共用同一组件、同一套指标，单源防漂）：
/// 日期组上 12／下 2（2026-12-18 空距收紧 18 → 12）、当日面板上 BearySpace.sm／下 4，左缩进 16 与正文
/// 左线对齐，15 粗体灰（daySectionHeaderFont），多行不截断，不透明底。
/// 当日面板失败时日期旁出文字重试钮（onRetry 回调，重拉选中日不清行）。
final class BearyTimelineDayHeaderView: UIView {
    enum Kind {
        case date
        case dayPanel

        var topInset: CGFloat { self == .date ? BearySpace.md : BearySpace.sm }
        var bottomInset: CGFloat { self == .date ? 2 : 4 }
    }

    var onRetry: (() -> Void)?

    private let kind: Kind
    private let label = UILabel()
    private var retryButton: UIButton?
    private var labelTrailingEqual: NSLayoutConstraint?
    private var labelTrailingAtMost: NSLayoutConstraint?

    init(kind: Kind) {
        self.kind = kind
        super.init(frame: .zero)
        backgroundColor = BearyColors.bg
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = BearyDynamicType.daySectionHeaderFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.gray
        label.numberOfLines = 0
        label.accessibilityTraits = .header
        addSubview(label)
        labelTrailingEqual = label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16)
        labelTrailingAtMost = label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor, constant: kind.topInset),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -kind.bottomInset),
        ])
        labelTrailingEqual?.isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(title: String, showsRetry: Bool = false) {
        label.text = title
        if showsRetry {
            if retryButton == nil {
                let button = BearyButton.retryInline()
                button.translatesAutoresizingMaskIntoConstraints = false
                button.addTarget(self, action: #selector(retryTapped), for: .touchUpInside)
                button.bearyAddPressFeedback()
                button.accessibilityLabel = NSLocalizedString("timeline.day_panel.retry_accessibility_label", comment: "")
                addSubview(button)
                NSLayoutConstraint.activate([
                    button.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 8),
                    button.centerYAnchor.constraint(equalTo: label.centerYAnchor),
                    button.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
                ])
                retryButton = button
            }
            retryButton?.isHidden = false
            label.setContentCompressionResistancePriority(.init(749), for: .horizontal)
            labelTrailingEqual?.isActive = false
            labelTrailingAtMost?.isActive = true
        } else {
            retryButton?.isHidden = true
            labelTrailingAtMost?.isActive = false
            labelTrailingEqual?.isActive = true
        }
    }

    // 吸顶滚动只保留上次测量。日期、可用宽度或实际字体改变时重新排版。
    private var lastMeasurement: (title: String, width: CGFloat, font: UIFont, height: CGFloat)?

    /// 与约束同口径的组头高（吸顶顶替贴合点用，不等布局落定）：
    /// 上下边距 + 标题在可用宽（总宽 − 左右 16）内的折行高。
    func height(title: String, width: CGFloat) -> CGFloat {
        let font = BearyDynamicType.daySectionHeaderFont()
        // 宽未落定（布局前）按单行估，不让零宽折行把高度算爆。
        guard width > 32 else { return kind.topInset + ceil(font.lineHeight) + kind.bottomInset }
        if let cached = lastMeasurement, cached.title == title, cached.width == width, cached.font == font {
            return cached.height
        }
        let textWidth = width - 32
        let textHeight = (title as NSString).boundingRect(
            with: CGSize(width: textWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font], context: nil).height
        let height = kind.topInset + ceil(textHeight) + kind.bottomInset
        lastMeasurement = (title, width, font, height)
        return height
    }

    @objc private func retryTapped() { onRetry?() }
}

extension BearyTimelineViewController {

    // MARK: - 表头搭建


    /// 日期吸顶搭建（2026-12-17 重做，Li 定方案 B：置顶不吸顶，只重做
    /// 日期吸顶）。吸顶条与真实组头共用 BearyTimelineDayHeaderView 同一
    /// 组件、同一套指标，不再双源手对齐。容器顶边跟顶栏显隐走（顶栏显
    /// 时贴顶栏底边、收起时贴安全区顶，开发者横幅开着再叠其高），不与
    /// 顶栏重叠；刷新失败条在屏时容器移到失败条底边（表框顶）让位。
    /// 容器 clipsToBounds 裁掉顶替上滑出界的部分；本身不拦截触摸，
    /// 无障碍隐藏（真实组头已可读，不重复播报）。
    func setupStickyHeader() {
        stickyHeaderContainer.translatesAutoresizingMaskIntoConstraints = false
        stickyHeaderContainer.backgroundColor = .clear
        stickyHeaderContainer.isUserInteractionEnabled = false
        stickyHeaderContainer.clipsToBounds = true
        stickyHeaderContainer.isHidden = true
        stickyHeaderContainer.accessibilityElementsHidden = true
        view.addSubview(stickyHeaderContainer)
        stickyHeaderTopConstraint = stickyHeaderContainer.topAnchor.constraint(
            equalTo: view.safeAreaLayoutGuide.topAnchor, constant: stickyHeaderTopOffset())
        NSLayoutConstraint.activate([
            stickyHeaderTopConstraint!,
            stickyHeaderContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            stickyHeaderContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        stickyHeaderView.translatesAutoresizingMaskIntoConstraints = false
        stickyHeaderView.isUserInteractionEnabled = false
        stickyHeaderContainer.addSubview(stickyHeaderView)
        NSLayoutConstraint.activate([
            stickyHeaderView.topAnchor.constraint(equalTo: stickyHeaderContainer.topAnchor),
            stickyHeaderView.leadingAnchor.constraint(equalTo: stickyHeaderContainer.leadingAnchor),
            stickyHeaderView.trailingAnchor.constraint(equalTo: stickyHeaderContainer.trailingAnchor),
            stickyHeaderView.bottomAnchor.constraint(equalTo: stickyHeaderContainer.bottomAnchor),
        ])
        statusBarBgView.translatesAutoresizingMaskIntoConstraints = false
        statusBarBgView.backgroundColor = BearyColors.bg
        statusBarBgView.isUserInteractionEnabled = false
        statusBarBgView.isHidden = false
        view.insertSubview(statusBarBgView, belowSubview: stickyHeaderContainer)
        // 层级钉死：底色恒在表之上、吸顶容器之下，后续再加覆盖层也不至于把它压到表后。
        // 同步缝线在容器层、随内容滚动，层级在吸顶条之下，不冲突（#3651 裁剪口径不动）。
        view.bringSubviewToFront(statusBarBgView)
        view.bringSubviewToFront(stickyHeaderContainer)
        NSLayoutConstraint.activate([
            statusBarBgView.topAnchor.constraint(equalTo: view.topAnchor),
            statusBarBgView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            statusBarBgView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            statusBarBgView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
        ])
    }

    /// 吸顶容器模型顶边距安全区顶的距离（恒为顶栏显时位置）：
    /// 失败条在屏时贴失败条底边；否则贴顶栏底边（60），开发者
    /// 横幅开着再叠其高。收起位移不改约束，由统一进度 transform
    /// 与顶栏同拍上移（applyStickyChromeProgress），模型位恒定。
    func stickyHeaderTopOffset() -> CGFloat {
        if stickyBannerVisible {
            let bannerHeight = max(44, refreshFailedBanner.bounds.height)
            let bannerTop = (refreshFailedBannerTopConstraint?.constant ?? 0)
            return bannerTop + bannerHeight
        }
        return 60 + (SceneDelegate.chrome?.devBannerReservedHeight
            ?? BearyDeveloperMode.shared.devBannerInset)
    }

    /// 统一收起进度落位（容器 applyChromeHideProgress 同拍调用）：
    /// 吸顶容器与失败条同走 60pt 行程，顶边全程贴顶栏底边，
    /// 不再与顶栏各跑动画裂缝。落位后按呈现位置重算吸顶内容。
    func applyStickyChromeProgress(_ progress: CGFloat) {
        stickyChromeProgress = progress
        let transform = CGAffineTransform(translationX: 0, y: -60 * progress)
        stickyHeaderContainer.transform = transform
        refreshFailedBanner.transform = transform
        updateStickyHeader()
    }

    /// 刷新失败条显隐（setRefreshFailedBannerVisible 调用）：吸顶条移到
    /// 失败条底边／移回顶栏底边，与失败条淡入淡出同速，不再生硬藏起。
    func refreshBannerVisibilityChanged(visible: Bool) {
        stickyBannerVisible = visible
        moveStickyHeaderTop(animated: true)
    }

    /// 顶距口径变化（开发者横幅开关／安全区）后对齐吸顶顶边，无变化不动作。
    func refreshStickyHeaderTop() {
        guard let topConstraint = stickyHeaderTopConstraint,
              topConstraint.constant != stickyHeaderTopOffset() else { return }
        topConstraint.constant = stickyHeaderTopOffset()
        updateStickyHeader()
    }

    private func moveStickyHeaderTop(animated: Bool) {
        guard let topConstraint = stickyHeaderTopConstraint else { return }
        let target = stickyHeaderTopOffset()
        guard topConstraint.constant != target else { updateStickyHeader(); return }
        if animated && !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: BearyMotion.normal, delay: 0,
                           options: [.beginFromCurrentState, .allowUserInteraction]) {
                topConstraint.constant = target
                self.view.layoutIfNeeded()
            } completion: { _ in
                self.updateStickyHeader()
            }
        } else {
            topConstraint.constant = target
            updateStickyHeader()
        }
    }

    /// 日期吸顶跟随（2026-12-17 重做）：只由滚动偏移驱动顶替 transform
    /// 1:1 跟手（减动效同样是跟随位移，无额外动画）；换日不播 label
    /// 动画，日期随下一组头顶替推挤自然换。当前组只在可见行覆盖的
    /// 分区范围内推导（组头实测 frame／可见行 frame 为准），不再逐帧
    /// 全表扫描 rectForHeader。下一组头顶到吸顶位同帧接替：当前组切
    /// 到下一组、吸顶条同位盖住真实组头（同组件同文案），无空档、
    /// 无跳动、无迟滞。置顶区与当日面板本身不进吸顶（方案 B 定版），
    /// 但其后第一组日期头一到吸顶位即同帧接管，不留空窗。
    func updateStickyHeader() {
        guard tableView.window != nil else { hideStickyHeader(); return }
        let sections = currentSections()
        let count = min(tableView.numberOfSections, sections.count)
        guard count > 0,
              let visibleRows = tableView.indexPathsForVisibleRows,
              let firstVisible = visibleRows.map(\.section).min(),
              let lastVisible = visibleRows.map(\.section).max() else {
            hideStickyHeader()
            return
        }
        // 吸顶线在内容坐标里的位置：容器顶边（视图坐标）换算到表内容。
        // 吸顶线按模型位＋进度位移算：滚动逐帧时即呈现位置；
        // 吸附动画时即终态位置，顶替位移同在动画块内写终值，
        // 容器与顶替同拍插值，不留动画后 stale 偏移。
        let stickyTopInView = view.safeAreaInsets.top
            + stickyHeaderTopOffset() - 60 * stickyChromeProgress
        let top = tableView.contentOffset.y + (stickyTopInView - tableView.frame.minY)
        // 可见行 frame 按分区归拢（只碰可见行，数量有界）。
        var cellTopBySection: [Int: CGFloat] = [:]
        var cellBottomBySection: [Int: CGFloat] = [:]
        for cell in tableView.visibleCells {
            guard let indexPath = tableView.indexPath(for: cell) else { continue }
            cellTopBySection[indexPath.section] = min(cellTopBySection[indexPath.section] ?? .greatestFiniteMagnitude, cell.frame.minY)
            cellBottomBySection[indexPath.section] = max(cellBottomBySection[indexPath.section] ?? -.greatestFiniteMagnitude, cell.frame.maxY)
        }
        var current: Int?
        for index in firstVisible...min(lastVisible, count - 1) {
            let headerTop: CGFloat
            if let headerView = tableView.headerView(forSection: index) {
                headerTop = headerView.frame.minY
            } else if let cellTop = cellTopBySection[index], cellTop <= top {
                // 组头在首行之上、首行已越过吸顶线，组头必然已越过。
                headerTop = top
            } else {
                headerTop = tableView.rectForHeader(inSection: index).minY
            }
            let sectionBottom = cellBottomBySection[index] ?? tableView.rect(forSection: index).maxY
            if headerTop <= top && sectionBottom > top {
                current = index
            }
        }
        guard let current = current,
              !isDayPanelSection(current, in: sections),
              !isPinnedSection(current, in: sections) else {
            hideStickyHeader()
            return
        }
        let title = sections[current].title
        if stickyHeaderCurrentSection != current || stickyHeaderCurrentTitle != title {
            stickyHeaderView.configure(title: title)
            stickyHeaderCurrentSection = current
            stickyHeaderCurrentTitle = title
        }
        var offset: CGFloat = 0
        let next = current + 1
        if next < count {
            let headerHeight = stickyHeaderView.height(title: title, width: stickyHeaderContainer.bounds.width)
            // 下一组头位置认 rectForHeader 几何，不认 headerView
            // 是否已建：组头刚进顶替区时视图可能尚未创建，旧版
            // 因此整段顶替不发生、旧日期直接消失（2026-12-21
            // Li 真机）。几何恒在，新条上来 1:1 把旧条顶走。
            let nextHeaderTop = tableView.rectForHeader(inSection: next).minY
            if nextHeaderTop < top + headerHeight {
                offset = max(nextHeaderTop - (top + headerHeight), -headerHeight)
            }
        }
        if stickyHeaderView.transform.ty != offset {
            stickyHeaderView.transform = CGAffineTransform(translationX: 0, y: offset)
        }
        if stickyHeaderContainer.isHidden {
            stickyHeaderContainer.isHidden = false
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
        // 顶替位移归零，不留残位移给下次出现（容器不可见，无可见跳变）。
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
        // 滚动收栏（2026-12-21 根本修法）：位移逐帧换算统一进度，
        // 顶栏＋吸顶条＋横幅＋底栏同拍落位；多选激活时栏给操作条
        // 让位，滚动不驱动。进度先落，吸顶再按新呈现位置算。
        var stickyUpdated = false
        if batchSelect?.isActive == true {
            chromeScrollTracker.reset()
        } else if let progress = chromeScrollTracker.update(
            offsetY: scrollView.contentOffset.y,
            topInset: scrollView.adjustedContentInset.top,
            userScrolling: scrollView.isDragging || scrollView.isDecelerating,
            currentProgress: SceneDelegate.chrome?.chromeHideProgress ?? 0) {
            SceneDelegate.chrome?.applyChromeHideProgress(progress)
            stickyUpdated = SceneDelegate.chrome != nil
        }
        if !stickyUpdated { updateStickyHeader() }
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
        // 触觉在填满那刻已渐强震到 medium（宿主侧），松手不再补震。
        let panTranslation = scrollView.panGestureRecognizer.translation(in: scrollView).y
        let fingerRaw = max(0, panTranslation - (pullEngageTranslation ?? panTranslation))
        pullEngageTranslation = nil
        // 滞回：拉满武装后回落至解除线（140×0.82）以上松手仍触发，
        // 与缝线文案/虚线满格一致；未武装照旧满 140 才触发。
        let pullArmed = SceneDelegate.chrome?.syncSeamPullArmed == true
            && fingerRaw >= 140 * BearySyncSeamTiming.pullDisarmProgress
        if (fingerRaw >= 140 || pullArmed) && timelineState != .loading && !isCustomPullRefreshing {
            beginCustomPullRefresh()
        } else {
            // 未过阈值松手回弹：缝线进度清掉，恢复状态机显隐。
            SceneDelegate.chrome?.updatePullSyncSeam(progress: nil)
        }
        // 松手不减速：收栏进度吸附到最近终态。
        if !decelerate, batchSelect?.isActive != true {
            SceneDelegate.chrome?.settleChromeHideProgress()
        }
        // 秒开批·图片预热：不减速即已停稳，直接预热下一屏。
        if !decelerate {
            prefetchNextScreen()
            consumePendingSyncRefreshIfNeeded()
            consumeDeferredWelcomeBack()
        }
    }

    /// 秒开批·图片预热：滚动停稳时预热下一屏；滚动开始时取消在途预热，
    /// 不与当前屏抢连接。
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        guard scrollView === tableView else { return }
        // 减速停稳：收栏进度吸附到最近终态。
        if batchSelect?.isActive != true {
            SceneDelegate.chrome?.settleChromeHideProgress()
        }
        prefetchNextScreen()
        consumePendingSyncRefreshIfNeeded()
        consumeDeferredWelcomeBack()
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        guard scrollView === tableView else { return }
        BearyImagePrefetcher.shared.cancel()
        // 用户接管滚动：定位高亮挂起作废，不在滚走后误闪。
        pendingLocateHighlight = nil
        locateHighlightGeneration += 1
    }

    /// 程序化定位滚动结束：消费高亮挂起（等滚动落定才闪）。
    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        guard scrollView === tableView else { return }
        consumePendingLocateHighlight()
        consumeDeferredWelcomeBack()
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
            guard let self, let entry = self.welcomeBackEntry, entry.isContentVisible,
                  self.welcomeBackPresentedScope == self.currentWelcomeBackScope else { return }
            // 假锚点不进详情页。
            if entry.id?.hasPrefix("dev-fake") == true { return }
            self.onOpenEntry?(entry)
        }
        welcomeBackCard.onDismiss = { [weak self] in self?.hideWelcomeBackCard() }
        welcomeBackCardView = welcomeBackCard
        // 游客备份提示轻卡：默认隐藏，评估见 refreshGuestBackupCard；
        // 排在留灯卡下方，两卡同现时不叠（预览定版）。
        let guestBackupCard = BearyGuestBackupCardView()
        guestBackupCard.translatesAutoresizingMaskIntoConstraints = false
        guestBackupCard.isHidden = true
        guestBackupCard.onOpenSync = { [weak self] in self?.onOpenSyncSettings?() }
        guestBackupCard.onDismiss = { [weak self] in self?.dismissGuestBackupCard() }
        guestBackupCardView = guestBackupCard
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
        tagFilterClearButton.bearyAddPressFeedback()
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
        let stack = UIStackView(arrangedSubviews: [welcomeBackCard, guestBackupCard, tagFilterBar, calendarCard])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 0
        stack.setCustomSpacing(12, after: welcomeBackCard)
        stack.setCustomSpacing(12, after: guestBackupCard)
        stack.setCustomSpacing(12, after: tagFilterBar)
        headerContainer.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: headerContainer.topAnchor, constant: BearySpace.xs),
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
        // 表头高变了（月历行数／筛选条／卡片显隐）空态表尾高重算，
        // 空态中心仍落在表头下方剩余区的上三分之一。
        resizeTimelineEmptyFooter()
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
        let oldMode = calendarMode
        mutate()
        let newHeight = fittingHeaderHeight()
        // 周→月展开：新格已有 alpha+y 错峰，整卡 alpha 不再叠一层
        // （双层相乘使新格比复用格慢一拍亮起），只留高度 FLIP；
        // 月→周无格错峰，整卡淡入保留不变。
        let expandingToMonth = oldMode != .month && calendarMode == .month
        if expandingToMonth {
            calendarCard.layer.removeAllAnimations()
            calendarCard.alpha = 1
        } else {
            calendarCard.alpha = 0
        }
        UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.beginFromCurrentState, .curveEaseOut], animations: {
            if expandingToMonth == false {
                self.calendarCard.alpha = 1
            }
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
        // 标题紧邻月份时只显示紧凑篇数；读屏仍报完整“本月共 X 篇”。
        // 没有可用数据时继续隐藏计数，不把未知态当成 0。
        var text = ""
        var accessibilityText: String?
        let anyVisibleFailed = visibleKeys.contains { calendarFailed.contains($0) && calendarCache[$0] == nil }
        if !anyVisibleFailed, let primaryKey = primaryStatsMonthKey(), let data = calendarCache[primaryKey] {
            let monthTotal = data.monthTotal ?? 0
            text = NSString.localizedStringWithFormat(NSLocalizedString("timeline.stats.month_total_compact", comment: "") as NSString, monthTotal) as String
            accessibilityText = NSString.localizedStringWithFormat(NSLocalizedString("timeline.stats.month_total", comment: "") as NSString, monthTotal) as String
        }
        guard text != lastStatsLineSignature else { return }
        lastStatsLineSignature = text
        calendarCard.statsLabel.accessibilityLabel = accessibilityText
        calendarCard.statsLabel.isAccessibilityElement = accessibilityText != nil
        setLabelTextFaded(calendarCard.statsLabel, text)
    }

    /// 旧统计行入口（statsButton 已删）：统一走合并统计行。
    func updateStatsLine() {
        updateMergedStatsLine()
    }

    // MARK: - 留灯·回来卡片

    /// 回来卡片已展示过的日记 id（UserDefaults）：展示即记，写新日记前不再重复显示。
    private static let welcomeBackShownEntryIdKey = "beary.welcomeBack.shownForEntryId"

    private var currentWelcomeBackScope: WelcomeBackScope? {
        guard let accountId = SessionManager.shared.currentUser?.id else { return nil }
        return WelcomeBackScope(accountId: accountId, authEpoch: SessionManager.shared.currentAuthEpoch)
    }

    /// The first evaluation must not decode the archive on the main thread.
    /// Keep one in-flight read for the current identity and apply only its
    /// newest generation; a delayed insertion waits until the header is safe.
    func refreshWelcomeBackCard() {
        welcomeBackRefreshWork?.cancel()
        welcomeBackRefreshWork = nil
        if BearyDevPreviewState.welcomeBackPreview {
            invalidateWelcomeBackRead()
            var fake = Entry()
            fake.id = "dev-fake-welcome-back"
            fake.content = NSLocalizedString("devmode.trigger.welcome_back_fake_content", comment: "")
            let fakeDate = Calendar.current.date(byAdding: .day, value: -30, to: Date()) ?? Date()
            fake.createdAt = Int(fakeDate.timeIntervalSince1970 * 1000)
            showWelcomeBackCard(entry: fake, date: fakeDate)
            return
        }
        guard let scope = currentWelcomeBackScope else {
            hideWelcomeBackCard()
            return
        }
        if welcomeBackPresentedScope != nil && welcomeBackPresentedScope != scope {
            hideWelcomeBackCard()
        }
        if welcomeBackActiveRead?.scope == scope { return }
        if welcomeBackDeferred?.read.scope == scope {
            consumeDeferredWelcomeBack()
            return
        }
        welcomeBackGeneration &+= 1
        let read = WelcomeBackRead(scope: scope, generation: welcomeBackGeneration)
        welcomeBackActiveRead = read
        dayDiskReadQueue.async { [weak self] in
            let revision = BearyEntrySyncStore.archiveRevision(accountId: scope.accountId)
            let snapshot = BearyEntrySyncStore.loadWelcomeBackArchive(accountId: scope.accountId)
            let latest = snapshot?.latestVisible
            let readable = snapshot != nil
            let stable = revision > 0 && BearyEntrySyncStore.archiveRevision(accountId: scope.accountId) == revision
            DispatchQueue.main.async {
                guard let self, self.welcomeBackActiveRead == read,
                      self.welcomeBackGeneration == read.generation,
                      self.currentWelcomeBackScope == scope,
                      !BearyDevPreviewState.welcomeBackPreview else { return }
                self.welcomeBackActiveRead = nil
                // The small revision marker is the publication gate, not
                // just a background-read check: a store change can be ahead
                // of its queued main-thread mutation notification. Unknown
                // revisions also cannot authorize a convenience quote.
                guard stable,
                      BearyEntrySyncStore.archiveRevision(accountId: scope.accountId) == revision else {
                    self.redactWelcomeBackPresentation()
                    self.finishWelcomeBackWithoutCandidate()
                    return
                }
                // A strict miss suppresses only this convenience quote.
                // It does not imply an empty archive or consume a shown mark.
                guard readable else {
                    self.redactWelcomeBackPresentation()
                    self.finishWelcomeBackWithoutCandidate()
                    return
                }
                self.evaluateWelcomeBack(latest: latest, read: read, revision: revision)
            }
        }
    }

    private func evaluateWelcomeBack(latest: Entry?, read: WelcomeBackRead, revision: Int) {
        guard let latest, latest.isContentVisible, let id = latest.id, !id.isEmpty,
              let createdAt = latest.createdAt else {
            finishWelcomeBackWithoutCandidate()
            return
        }
        let latestDate = Date(millisecondsSince1970: createdAt)
        let calendar = latest.diaryCalendar
        let gap = calendar.dateComponents([.day], from: calendar.startOfDay(for: latestDate),
                                          to: calendar.startOfDay(for: Date())).day ?? 0
        guard gap > 7 else {
            finishWelcomeBackWithoutCandidate()
            return
        }
        let shownId = UserDefaults.standard.string(forKey: Self.welcomeBackShownEntryIdKey)
        let alreadyPresentedHere = welcomeBackPresentedScope == read.scope && welcomeBackPresentedId == id
        guard id != shownId || alreadyPresentedHere else {
            finishWelcomeBackWithoutCandidate()
            return
        }
        if welcomeBackEntry?.id == id, welcomeBackCardView?.isHidden == false { return }
        welcomeBackDeferred = (read, revision, latest, latestDate)
        consumeDeferredWelcomeBack()
    }

    private var canApplyWelcomeBackAtTop: Bool {
        isViewLoaded && view.window != nil && !view.isHidden &&
            UIApplication.shared.applicationState == .active &&
            view.window?.windowScene?.activationState == .foregroundActive &&
            presentedViewController == nil &&
            view.window?.rootViewController?.presentedViewController == nil &&
            tableView.window != nil && tableView.tableHeaderView === headerContainer &&
            !tableView.isTracking && !tableView.isDragging && !tableView.isDecelerating &&
            !isCustomPullRefreshing &&
            abs(tableView.contentOffset.y + tableView.adjustedContentInset.top) <= 1
    }

    func consumeDeferredWelcomeBack() {
        guard canApplyWelcomeBackAtTop else { return }
        guard let candidate = welcomeBackDeferred else {
            if welcomeBackCardView?.isRedacted == true,
               welcomeBackActiveRead == nil, welcomeBackRefreshWork == nil {
                clearWelcomeBackPresentation()
            }
            return
        }
        guard candidate.read.scope == currentWelcomeBackScope,
              candidate.read.generation == welcomeBackGeneration,
              candidate.entry.isContentVisible, welcomeBackCardView != nil else {
            welcomeBackDeferred = nil
            return
        }
        // The candidate may have waited through a scroll or another page.
        // Recheck the tiny live revision marker immediately before revealing
        // it. A stale/unknown revision drops the quote, without a refresh loop
        // or consuming the one-time displayed marker.
        guard candidate.revision > 0,
              BearyEntrySyncStore.archiveRevision(accountId: candidate.read.scope.accountId) == candidate.revision else {
            redactWelcomeBackPresentation()
            finishWelcomeBackWithoutCandidate()
            return
        }
        welcomeBackDeferred = nil
        welcomeBackPresentedScope = candidate.read.scope
        welcomeBackPresentedId = candidate.entry.id
        showWelcomeBackCard(entry: candidate.entry, date: candidate.date)
    }

    private func invalidateWelcomeBackRead() {
        welcomeBackGeneration &+= 1
        welcomeBackActiveRead = nil
        welcomeBackDeferred = nil
        welcomeBackRefreshWork?.cancel()
        welcomeBackRefreshWork = nil
    }

    private func scheduleWelcomeBackRefresh() {
        welcomeBackRefreshWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.refreshWelcomeBackCard() }
        welcomeBackRefreshWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + BearyMotion.micro, execute: work)
    }

    /// The store reports a physical or logical account. An active/pending
    /// quote must be revoked on any relevant mutation before a new disk read.
    /// Coalesce write bursts; no full scan for a card with no active projection.
    @objc func handleWelcomeBackArchiveChange(_ note: Notification) {
        guard !BearyDevPreviewState.welcomeBackPreview else { return }
        guard let scope = currentWelcomeBackScope else { hideWelcomeBackCard(); return }
        if let accountId = note.userInfo?["accountId"] as? Int,
           accountId != scope.accountId, accountId != SessionManager.localAccountId { return }
        guard welcomeBackEntry != nil || welcomeBackDeferred != nil ||
              welcomeBackActiveRead != nil || welcomeBackRefreshWork != nil else { return }
        invalidateWelcomeBackRead()
        redactWelcomeBackPresentation()
        scheduleWelcomeBackRefresh()
    }

    @objc func handleWelcomeBackSceneActivation(_ note: Notification) {
        guard let scene = note.object as? UIScene, scene === viewIfLoaded?.window?.windowScene else { return }
        consumeDeferredWelcomeBack()
    }

    @objc func handleWelcomeBackIdentityChange() {
        hideWelcomeBackCard()
        refreshWelcomeBackCard()
    }

    @objc func handlePublishedEntryLanded() {
        // New writes invalidate any old deferred quote even if the store
        // notification has not reached this controller yet.
        invalidateWelcomeBackRead()
        redactWelcomeBackPresentation()
        refreshWelcomeBackCard()
        refreshGuestBackupCard()
    }

    private func showWelcomeBackCard(entry: Entry, date: Date) {
        guard entry.isContentVisible, let id = entry.id,
              let card = welcomeBackCardView else { return }
        if welcomeBackEntry?.id == id, !card.isHidden { return }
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
        card.configure(dateText: dateText, quote: quote)
        card.isHidden = false
        // Only a genuinely inserted card is marked shown. A deferred or
        // developer-preview candidate never consumes this one-time marker.
        if !id.hasPrefix("dev-fake") {
            UserDefaults.standard.set(id, forKey: Self.welcomeBackShownEntryIdKey)
        }
        refreshHeaderHeight()
    }

    private func redactWelcomeBackPresentation() {
        welcomeBackEntry = nil
        guard let card = welcomeBackCardView, !card.isHidden else { return }
        if card.bounds.height > 0 { card.redactKeepingHeight() }
        else { clearWelcomeBackPresentation() }
    }

    private func finishWelcomeBackWithoutCandidate() {
        invalidateWelcomeBackRead()
        welcomeBackPresentedScope = nil
        welcomeBackPresentedId = nil
        if welcomeBackCardView?.isRedacted == true && !canApplyWelcomeBackAtTop { return }
        clearWelcomeBackPresentation()
    }

    private func clearWelcomeBackPresentation() {
        welcomeBackEntry = nil
        guard let card = welcomeBackCardView else { return }
        card.clearSensitiveContent()
        card.restoreAfterRedaction()
        guard !card.isHidden else { return }
        card.isHidden = true
        refreshHeaderHeight()
    }

    func hideWelcomeBackCard() {
        invalidateWelcomeBackRead()
        welcomeBackPresentedScope = nil
        welcomeBackPresentedId = nil
        clearWelcomeBackPresentation()
    }

    // MARK: - 游客备份提示轻卡

    /// 评估是否显示游客备份卡：未登录（登录态未知／有缓存会话时不按
    /// 游客处理，与 SessionManager 口径一致）、iCloud 未真正开着
    /// （开关开且设备登了 iCloud 账号才算已备份；开关默认开但没登
    /// iCloud 账号时日记仍只在本机，照样提示）、本地篇数到阈值。
    /// 篇数口径与小组件统计一致（isCountable：上锁计、暗格／
    /// 示例／占位不计；回收站不在日文件里，本就不计）。
    /// 防叠弹：有 modal 在场（如降档 sheet）时延后不评估，回页时
    /// viewWillAppear 再评；卡本身在表头里，不与 sheet 叠。
    /// 入口：viewDidLoad、viewWillAppear、发布落盘后。
    /// 窗口根的呈现链上是否有 modal（降档 sheet 等由容器呈现，
    /// 不挂在时间线自己的 presentedViewController 上，故查根链）。
    private var hasModalPresented: Bool {
        view.window?.rootViewController?.presentedViewController != nil
    }

    @objc func refreshGuestBackupCard() {
        let session = SessionManager.shared
        guard session.currentUser == nil, !session.authUnknown, !session.hasCachedSession else {
            hideGuestBackupCard()
            return
        }
        let iCloudBackedUp = BearyCloudKitSync.isEnabled
            && FileManager.default.ubiquityIdentityToken != nil
        guard !iCloudBackedUp else {
            hideGuestBackupCard()
            return
        }
        guard BearyGuestBackupPrompt.dismissalCount < 2 else {
            hideGuestBackupCard()
            return
        }
        guard !hasModalPresented else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let entries = BearyEntrySyncStore.loadReadableEntries(
                accountId: SessionManager.localAccountId,
                requireCompletionMarker: false) else { return }
            let count = entries.filter { $0.isCountable }.count
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                // 后台读盘期间登录态／呈现态可能已变，显示前再核一遍。
                let session = SessionManager.shared
                guard session.currentUser == nil, !session.authUnknown,
                      !self.hasModalPresented else { return }
                if BearyGuestBackupPrompt.shouldShow(
                    entryCount: count,
                    dismissalCount: BearyGuestBackupPrompt.dismissalCount,
                    firstDismissedAtCount: BearyGuestBackupPrompt.firstDismissedAtCount,
                    isLoggedIn: false, iCloudBackedUp: false) {
                    self.guestBackupEntryCount = count
                    self.guestBackupCardView?.configure(entryCount: count)
                    if self.guestBackupCardView?.isHidden == true {
                        self.guestBackupCardView?.isHidden = false
                        self.refreshHeaderHeight()
                    }
                } else {
                    self.hideGuestBackupCard()
                }
            }
        }
    }

    /// × 关掉：记一次关闭（最多两次，见 BearyGuestBackupPrompt），收卡。
    func dismissGuestBackupCard() {
        BearyGuestBackupPrompt.recordDismissal(entryCount: guestBackupEntryCount)
        hideGuestBackupCard()
    }

    func hideGuestBackupCard() {
        guard guestBackupCardView?.isHidden == false else { return }
        guestBackupCardView?.isHidden = true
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
