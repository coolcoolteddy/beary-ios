import UIKit
import CoreLocation
import Photos
import PhotosUI
import UniformTypeIdentifiers
import CoreText

// O-2 拆分：编辑器工具栏／底部元信息行／状态行（自 BearyComposerViewController.swift 纯搬移，零行为变化）

/// 编辑器 meta 单行容器（2026-12-23 Li 定横滚版）：日期固定最左
/// 不随滚，其余（地点/天气/标签）单行横向滚动，地点取全文宽
/// 完整不截断，内容超宽横滚看全；天气/标签无底灰字同级占宽小，
/// 常规地址一屏全见。AX 大字号回退换行完整显示。高度走显式约束
/// 按实宽写入（#4162 定根：intrinsic 读 bounds 循环依赖冻高）。
final class BearyComposerMetaFlowView: UIView {

    /// 顺序即排布顺序（日期/地点/天气/标签）；首项日期固定，
    /// 其余进横滚区。赋值即入树重排。
    var items: [UIView] = [] {
        didSet {
            for item in items {
                item.translatesAutoresizingMaskIntoConstraints = true
            }
            accessibilityElements = items
            refresh()
        }
    }

    /// item 实测口径（item, 可用宽）→ 尺寸；非 AX 地点传无限宽取
    /// 全文，AX 传容器宽换行。
    var measureItem: ((UIView, CGFloat) -> CGSize)?

    private var heightConstraint: NSLayoutConstraint!
    private let scrollView = UIScrollView()

    private var isAX: Bool {
        traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        heightConstraint = heightAnchor.constraint(equalToConstant: 32) // beary-lint: allow（chip 最小高 32 同值）
        heightConstraint.isActive = true
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.alwaysBounceHorizontal = true
        addSubview(scrollView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func refresh() {
        if bounds.width > 0 {
            updateHeight(forWidth: bounds.width)
        }
        setNeedsLayout()
    }

    private func updateHeight(forWidth width: CGFloat) {
        let height = fittingHeight(forWidth: width)
        if abs(heightConstraint.constant - height) > 0.5 {
            heightConstraint.constant = height
        }
    }

    func fittingHeight(forWidth width: CGFloat) -> CGFloat {
        frames(forWidth: width).height
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, !items.isEmpty else { return }
        let result = frames(forWidth: bounds.width)
        if abs(heightConstraint.constant - result.height) > 0.5 {
            heightConstraint.constant = result.height
        }
        if isAX {
            scrollView.isHidden = true
            for (item, frame) in result.frames {
                if item.superview !== self { addSubview(item) }
                if item.frame != frame { item.frame = frame }
            }
            return
        }
        scrollView.isHidden = false
        let visible = items.filter { !$0.isHidden }
        guard let dateItem = visible.first,
              let dateFrame = result.frames.first(where: { $0.0 === dateItem })?.1 else { return }
        if dateItem.superview !== self { addSubview(dateItem) }
        if dateItem.frame != dateFrame { dateItem.frame = dateFrame }
        let spacing = BearySpace.sm
        let scrollX = dateFrame.maxX + spacing
        scrollView.frame = CGRect(x: scrollX, y: 0,
                                  width: max(0, bounds.width - scrollX),
                                  height: result.height)
        var contentWidth: CGFloat = 0
        for (item, frame) in result.frames where item !== dateItem {
            if item.superview !== scrollView { scrollView.addSubview(item) }
            if item.frame != frame { item.frame = frame }
            contentWidth = max(contentWidth, frame.maxX)
        }
        let newContentSize = CGSize(width: contentWidth, height: result.height)
        if scrollView.contentSize != newContentSize {
            scrollView.contentSize = newContentSize
        }
        // 内容变窄后偏移收回，不留空白尾巴。
        let maxOffset = max(0, contentWidth - scrollView.bounds.width)
        if scrollView.contentOffset.x > maxOffset {
            scrollView.contentOffset.x = maxOffset
        }
    }

    /// 44 热区：横滚内容必须先有实际可见部分，热区横向不得越过
    /// scrollView 的可见边界；纵向仍允许扩到原有上下间距。
    private func hitRect(for item: UIView, expanded: Bool) -> CGRect? {
        guard !item.isHidden, let parent = item.superview,
              parent === self || (parent === scrollView && !scrollView.isHidden) else { return nil }
        let rect = item.convert(item.bounds, to: self)
        let hit = expanded ? BearyHit44.expandedRect(for: rect) : rect
        if parent === self { return hit }
        let viewport = scrollView.convert(scrollView.bounds, to: self)
        let visible = rect.intersection(viewport)
        guard !visible.isNull, !visible.isEmpty else { return nil }
        let left = max(hit.minX, viewport.minX)
        let right = min(hit.maxX, viewport.maxX)
        guard right > left else { return nil }
        return CGRect(x: left, y: hit.minY, width: right - left, height: hit.height)
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if super.point(inside: point, with: event) { return true }
        return items.contains { hitRect(for: $0, expanded: true)?.contains(point) == true }
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, alpha > 0.01, isUserInteractionEnabled else { return nil }
        for item in items.reversed() {
            guard hitRect(for: item, expanded: false)?.contains(point) == true else { continue }
            let itemPoint = convert(point, to: item)
            if item.bounds.contains(itemPoint) {
                return item.hitTest(itemPoint, with: event) ?? item
            }
        }
        // 扩大的 44 热区也走同一个可见边界，不能抢日期或横滚区外的触点。
        for item in items.reversed() {
            if hitRect(for: item, expanded: true)?.contains(point) == true {
                return item
            }
        }
        return super.hitTest(point, with: event)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            refresh()
        }
    }

    /// 排布：AX 换行流式；非 AX 日期帧在容器坐标、其余帧在横滚
    /// 内容坐标（x 从 0 起按序排，地点全文宽不截断）。
    private func frames(forWidth width: CGFloat) -> (frames: [(UIView, CGRect)], height: CGFloat) {
        guard width > 0, !items.isEmpty else { return ([], 32) } // beary-lint: allow（chip 最小高 32 同值）
        let spacing = BearySpace.sm
        let visible = items.filter { !$0.isHidden }
        if isAX {
            var rows: [[(UIView, CGSize)]] = [[]]
            var rowWidths: [CGFloat] = [0]
            for item in visible {
                let size = itemSize(item, maxWidth: width)
                let current = rows.count - 1
                let needed = rows[current].isEmpty ? size.width : rowWidths[current] + spacing + size.width
                if needed <= width || rows[current].isEmpty {
                    rows[current].append((item, size))
                    rowWidths[current] = needed
                } else {
                    rows.append([(item, size)])
                    rowWidths.append(size.width)
                }
            }
            var result: [(UIView, CGRect)] = []
            var y: CGFloat = 0
            for row in rows where !row.isEmpty {
                let rowHeight = max(32, row.map { $0.1.height }.max() ?? 0) // beary-lint: allow（chip 最小高 32 同值）
                var x: CGFloat = 0
                for (item, size) in row {
                    result.append((item, CGRect(x: x, y: y + (rowHeight - size.height) / 2, width: size.width, height: size.height)))
                    x += size.width + spacing
                }
                y += rowHeight + spacing
            }
            return (result, max(32, y - spacing)) // beary-lint: allow（chip 最小高 32 同值）
        }
        var sizes: [ObjectIdentifier: CGSize] = [:]
        for item in visible {
            // 地点全文宽：传无限宽，标签单行不截断，超宽靠横滚看全。
            sizes[ObjectIdentifier(item)] = itemSize(item, maxWidth: CGFloat.greatestFiniteMagnitude)
        }
        let rowHeight = max(32, sizes.values.map { $0.height }.max() ?? 0) // beary-lint: allow（chip 最小高 32 同值）
        var result: [(UIView, CGRect)] = []
        var scrollX: CGFloat = 0
        for (index, item) in visible.enumerated() {
            let size = sizes[ObjectIdentifier(item)] ?? .zero
            let x = index == 0 ? 0 : scrollX
            if index > 0 { scrollX += size.width + spacing }
            result.append((item, CGRect(x: x, y: (rowHeight - size.height) / 2, width: size.width, height: size.height)))
        }
        return (result, rowHeight)
    }

    private func itemSize(_ item: UIView, maxWidth: CGFloat) -> CGSize {
        if let measureItem = measureItem {
            return measureItem(item, maxWidth)
        }
        let fitted = item.sizeThatFits(CGSize(width: maxWidth, height: CGFloat.greatestFiniteMagnitude))
        return CGSize(width: min(maxWidth, ceil(fitted.width)), height: ceil(fitted.height))
    }
}

extension BearyComposerViewController {

    // MARK: - 键盘上方的工具栏与草稿状态

    /// 统一工具图标、读屏名称和按压反馈。
    func configureToolButton(button: UIButton, icon: UIImage?, label: String, action: Selector) {
        button.translatesAutoresizingMaskIntoConstraints = false
        button.setImage(icon, for: .normal)
        button.accessibilityLabel = label
        button.tintColor = BearyColors.ink
        button.addTarget(self, action: action, for: .touchUpInside)
        button.bearyAddPressFeedback()
    }

    func buildToolbarRow() {
        configureToolButton(button: templateToolButton, icon: BearyIconImages.image(named: "icon_file_text", pointSize: 24), label: NSLocalizedString("template.composer.tool_label", comment: ""), action: #selector(didTapTemplateTool))
        configureToolButton(button: imageToolButton, icon: BearyIconImages.image(named: "ink_form_composer_add_image", pointSize: 24), label: NSLocalizedString("timeline.composer.add_image", comment: ""), action: #selector(didTapAddImage))
        // 无相机设备沿用原来的隐藏条件。
        configureToolButton(button: cameraToolButton, icon: BearyIconImages.image(named: "ink_form_composer_camera", pointSize: 24), label: NSLocalizedString("composer.camera.take_photo", comment: ""), action: #selector(didTapCamera))
        cameraToolButton.isHidden = !UIImagePickerController.isSourceTypeAvailable(.camera)
        configureToolButton(button: stickerToolButton, icon: BearyToolbarArtwork.sticker,
            label: NSLocalizedString("stamp.library", comment: ""), action: #selector(didTapStickerTool))
        configureToolButton(button: voiceToolButton, icon: BearyIconImages.image(named: "icon_mic", pointSize: 24), label: NSLocalizedString("composer.voice.add", comment: ""), action: #selector(didTapVoice))
        configureToolButton(button: fileToolButton, icon: BearyIconImages.image(named: "icon_attachment", pointSize: 24), label: NSLocalizedString("attachment.add", comment: ""), action: #selector(didTapAddFile))
        configureToolButton(button: songToolButton, icon: BearyIconImages.image(named: "ink_form_composer_song", pointSize: 24), label: NSLocalizedString("song.of_day", comment: ""), action: #selector(didTapSongTool))
        configureToolButton(button: quoteToolButton, icon: BearyIconImages.image(named: "ink_form_composer_quote", pointSize: 24), label: NSLocalizedString("timeline.composer.quote", comment: ""), action: #selector(didTapQuoteTool))
        // @ 人钮（2026-12-23 Li 定）：工具栏末位，官方 icon_at（与卡片/
        // 详情 @ 行同款同义）；点按在光标处插入 @ 并弹人物浮条，
        // 与正文打 @ 同一套逻辑（见 didTapMentionTool）。
        configureToolButton(button: mentionToolButton, icon: BearyIconImages.image(named: "icon_at", pointSize: 24), label: NSLocalizedString("people.title", comment: ""), action: #selector(didTapMentionTool))
        toolbarContainer.addSubview(toolbarSeparator)
        toolbarTools.axis = .vertical
        toolbarTools.isLayoutMarginsRelativeArrangement = true
        toolbarTools.insetsLayoutMarginsFromSafeArea = false
        toolbarTools.translatesAutoresizingMaskIntoConstraints = false
        toolbarContainer.addSubview(toolbarTools)
        toolbarDockContainer.translatesAutoresizingMaskIntoConstraints = false
        toolbarDockContainer.isHidden = true
        toolbarContainer.addSubview(toolbarDockContainer)
        installOrganizer()
        updateToolbarRows(width: view.safeAreaLayoutGuide.layoutFrame.width)

        // 保存、错误和重试共用上排，工具始终贴在键盘上方。
        draftStatusBanner.axis = .horizontal
        draftStatusBanner.spacing = BearySpace.sm
        draftStatusBanner.alignment = .center
        draftStatusBanner.translatesAutoresizingMaskIntoConstraints = false
        draftStatusBanner.isHidden = true
        toolbarContainer.addSubview(draftStatusBanner)
        let spacer = UIView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        draftStatusBanner.addArrangedSubview(spacer)
        draftStatusIcon.contentMode = .scaleAspectFit
        draftStatusIcon.isAccessibilityElement = false
        draftStatusBanner.addArrangedSubview(draftStatusIcon)
        draftStatusLabel.font = BearyDynamicType.captionFont()
        draftStatusLabel.adjustsFontForContentSizeCategory = true
        draftStatusLabel.numberOfLines = 0
        draftStatusLabel.lineBreakMode = .byWordWrapping
        draftStatusLabel.setContentCompressionResistancePriority(UILayoutPriority(749), for: .horizontal)
        draftStatusBanner.addArrangedSubview(draftStatusLabel)
        draftStatusRetryButton.setTitle(NSLocalizedString("common.retry", comment: ""), for: .normal)
        draftStatusRetryButton.setTitleColor(BearyColors.ink, for: .normal)
        // P2-12：重试钮 13 semibold 跟随系统字号（原字号为默认基准）。
        draftStatusRetryButton.titleLabel?.font = BearyDynamicType.buttonSmallFont()
        draftStatusRetryButton.titleLabel?.numberOfLines = 0
        draftStatusRetryButton.titleLabel?.adjustsFontForContentSizeCategory = true
        draftStatusRetryButton.contentEdgeInsets = UIEdgeInsets(top: 6, left: 10, bottom: 6, right: 10) // beary-lint: allow
        draftStatusRetryButton.accessibilityLabel = NSLocalizedString("composer.draft_save_retry_accessibility", comment: "")
        draftStatusRetryButton.addTarget(self, action: #selector(didTapDraftStatusRetry), for: .touchUpInside)
        draftStatusRetryButton.bearyAddPressFeedback()
        draftStatusRetryButton.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        draftStatusRetryButton.isHidden = true
        draftStatusBanner.addArrangedSubview(draftStatusRetryButton)
        // 横栈隐藏子项时会加零宽约束，只让被隐藏项的宽度让步。
        let iconWidth = draftStatusIcon.widthAnchor.constraint(equalToConstant: 15)
        let retryWidth = draftStatusRetryButton.widthAnchor.constraint(greaterThanOrEqualToConstant: BearyHit44.minSize)
        iconWidth.priority = UILayoutPriority(999)
        retryWidth.priority = UILayoutPriority(999)
        let compactTop = toolbarTools.topAnchor.constraint(equalTo: toolbarSeparator.bottomAnchor, constant: BearySpace.md)
        toolbarToolRowTopToSeparatorConstraint = compactTop
        toolbarToolRowTopToBannerConstraint = toolbarTools.topAnchor.constraint(equalTo: draftStatusBanner.bottomAnchor, constant: BearySpace.sm)
        let dockHeight = toolbarDockContainer.heightAnchor.constraint(equalToConstant: 0)
        let dockBelow = toolbarDockContainer.topAnchor.constraint(equalTo: toolbarTools.bottomAnchor)
        toolbarDockHeightConstraint = dockHeight
        toolbarDockBelowToolsConstraint = dockBelow
        toolbarDockReplacingToolsConstraint = toolbarDockContainer.topAnchor.constraint(equalTo: toolbarTools.topAnchor)
        NSLayoutConstraint.activate([
            iconWidth, retryWidth, compactTop,
            draftStatusIcon.heightAnchor.constraint(equalToConstant: 15),
            draftStatusRetryButton.heightAnchor.constraint(greaterThanOrEqualToConstant: BearyHit44.minSize),
            toolbarSeparator.topAnchor.constraint(equalTo: toolbarContainer.topAnchor),
            toolbarSeparator.leadingAnchor.constraint(equalTo: toolbarContainer.leadingAnchor, constant: BearySpace.lg),
            toolbarSeparator.trailingAnchor.constraint(equalTo: toolbarContainer.trailingAnchor, constant: -BearySpace.lg),
            draftStatusBanner.topAnchor.constraint(equalTo: toolbarSeparator.bottomAnchor, constant: BearySpace.sm),
            draftStatusBanner.leadingAnchor.constraint(equalTo: toolbarSeparator.leadingAnchor),
            draftStatusBanner.trailingAnchor.constraint(equalTo: toolbarSeparator.trailingAnchor),
            toolbarTools.leadingAnchor.constraint(equalTo: toolbarContainer.leadingAnchor),
            toolbarTools.trailingAnchor.constraint(equalTo: toolbarContainer.trailingAnchor),
            toolbarDockContainer.leadingAnchor.constraint(equalTo: toolbarContainer.leadingAnchor),
            toolbarDockContainer.trailingAnchor.constraint(equalTo: toolbarContainer.trailingAnchor),
            toolbarDockContainer.bottomAnchor.constraint(equalTo: toolbarContainer.bottomAnchor, constant: -BearySpace.tightGap),
            dockBelow, dockHeight,
        ])
    }

    // One real, content-sized dock above the keyboard. The sticker shelf adds
    // to the existing row; the organizer takes its place. The same container
    // height drives the existing metadata and body viewport constraints.
    func toolbarDockMaximumHeight(replacingTools: Bool) -> CGFloat {
        let metadata = metaSectionStack.superview == nil ? 0 : metaSectionStack.bounds.height + 2 * BearySpace.sm
        let originalTools = replacingTools ? 0 : toolbarTools.bounds.height
        let available = max(0, toolbarContainer.frame.maxY - topBar.frame.maxY
                            - max(0, toolbarTools.frame.minY) - originalTools
                            - BearySpace.tightGap - toolStripStack.bounds.height - metadata)
        // Keep a body touch target whenever there is room for the header and
        // at least one row. A short dock scrolls instead of covering metadata.
        let bodyReserve = min(BearyHit44.minSize, max(0, available - 2 * BearyHit44.minSize))
        return max(0, available - bodyReserve)
    }

    func updateToolbarDockHeight() {
        guard let height = toolbarDockHeightConstraint else { return }
        let active = toolbarDockOrganizing || toolbarStickerDockView != nil
        let target = active ? min(toolbarDockRequestedHeight,
                                  toolbarDockMaximumHeight(replacingTools: toolbarDockOrganizing)) : 0
        if abs(height.constant - target) > 0.5 {
            height.constant = target
            view.setNeedsLayout()
        }
    }

    private func attachToolbarDockContent(_ content: UIView) {
        content.translatesAutoresizingMaskIntoConstraints = false
        toolbarDockContainer.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: toolbarDockContainer.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: toolbarDockContainer.trailingAnchor),
            content.topAnchor.constraint(equalTo: toolbarDockContainer.topAnchor),
            content.bottomAnchor.constraint(equalTo: toolbarDockContainer.bottomAnchor)
        ])
        toolbarDockContainer.isHidden = false
    }

    // nil only retires the sticker shelf; it cannot close a live organizer.
    func setStickerDock(_ content: UIView?, height: CGFloat) {
        if let content {
            guard toolbarEditor == nil, !toolbarDockOrganizing, height.isFinite,
                  toolbarDockHeightConstraint != nil else { return }
            if toolbarStickerDockView !== content {
                toolbarStickerDockView?.removeFromSuperview()
                toolbarStickerDockView = content
                attachToolbarDockContent(content)
            }
            toolbarDockRequestedHeight = max(0, height)
        } else {
            guard let old = toolbarStickerDockView else { return }
            old.removeFromSuperview()
            toolbarStickerDockView = nil
            toolbarDockRequestedHeight = 0
            toolbarDockContainer.isHidden = true
        }
        updateToolbarDockHeight()
    }

    func mountToolbarOrganizer(_ content: UIView, height: CGFloat) -> Bool {
        guard !toolbarDockOrganizing, toolbarStickerDockView == nil,
              let below = toolbarDockBelowToolsConstraint,
              let replacing = toolbarDockReplacingToolsConstraint else { return false }
        toolbarDockOrganizing = true
        below.isActive = false
        replacing.isActive = true
        // Keep the original recognizer's view alive for the initiating hold.
        // The opaque organizer occupies its actual layout slot instead.
        toolbarTools.alpha = 0
        toolbarTools.accessibilityElementsHidden = true
        attachToolbarDockContent(content)
        setToolbarOrganizerDockHeight(height)
        return true
    }

    func setToolbarOrganizerDockHeight(_ height: CGFloat) {
        guard toolbarDockOrganizing, height.isFinite else { return }
        toolbarDockRequestedHeight = max(0, height)
        updateToolbarDockHeight()
    }

    func unmountToolbarOrganizer(_ content: UIView) {
        guard toolbarDockOrganizing, content.superview === toolbarDockContainer else { return }
        content.removeFromSuperview()
        toolbarDockOrganizing = false
        toolbarDockRequestedHeight = 0
        toolbarDockReplacingToolsConstraint?.isActive = false
        toolbarDockBelowToolsConstraint?.isActive = true
        toolbarTools.alpha = 1
        toolbarTools.accessibilityElementsHidden = false
        toolbarDockContainer.isHidden = true
        updateToolbarDockHeight()
    }

    @objc private func didTapStickerTool() {
        guard DiaryStamp.enabled, toolbarEditor == nil, presentedViewController == nil else { return }
        stampBoard.refresh(self)
        stampBoard.toggleToolbarDock()
    }

    /// 先给每个实际按钮留足 44pt，再分配两侧留白。只有跨过换行阈值才重排。
    func updateToolbarRows(width: CGFloat) {
        guard width != lastToolLayoutWidth else { return }
        lastToolLayoutWidth = width
        let mapping = toolbarButtons
        let buttons = toolbarOrder.compactMap { mapping[$0] }
        guard !buttons.isEmpty else { return }
        let layout = ToolbarGrid(width: width, count: buttons.count, minimum: BearyHit44.minSize, inset: BearySpace.lg)
        let (rowCount, columns, margin) = (layout.rows, layout.columns, layout.margin)
        toolbarTools.directionalLayoutMargins = NSDirectionalEdgeInsets(top: toolbarTools.directionalLayoutMargins.top, leading: margin, bottom: 0, trailing: margin)
        let current = toolbarTools.arrangedSubviews.flatMap { ($0 as? UIStackView)?.arrangedSubviews ?? [] }.compactMap { $0 as? UIButton }
        guard toolbarTools.arrangedSubviews.count != rowCount || !current.elementsEqual(buttons, by: { $0 === $1 }) else { return }
        for oldRow in toolbarTools.arrangedSubviews { oldRow.removeFromSuperview() }
        for start in stride(from: 0, to: buttons.count, by: columns) {
            let row = UIStackView()
            row.axis = .horizontal
            row.distribution = .fillEqually
            row.heightAnchor.constraint(equalToConstant: BearyHit44.minSize).isActive = true
            for button in buttons[start..<min(start + columns, buttons.count)] {
                row.addArrangedSubview(button)
            }
            for _ in min(columns, buttons.count - start)..<columns {
                let spacer = UIView()
                spacer.isUserInteractionEnabled = false
                spacer.isAccessibilityElement = false
                row.addArrangedSubview(spacer)
            }
            toolbarTools.addArrangedSubview(row)
        }
    }

    /// 审计第 25 项：草稿钮已是纯图标（v6-3），计数不再画在钮上，真实计数
    /// 只在草稿箱内可见、由草稿箱自己读取——编辑器侧不再为 pill 读整库：
    /// updateDraftPillCount（ioQueue 整库读 + loadAll().count）与
    /// setDraftPillCount（参数已不使用、只调宽度刷新）整段删除，
    /// 各调用点直接刷固定按钮规格。草稿保存/读取语义本身一字不动；
    /// saveDraftNow 回读循环仍保留——它用于确认本篇是否落盘成功，
    /// 不是 pill 计数（见该处注释）。
    /// 草稿钮显式宽度（v6 纯图标版）：固定 44，与图标热区一致；旧“按标题算宽”
    /// 口径随文字 pill 一并作废（标题算宽曾把 pill 压成“...”的历史教训不再适用）。
    func refreshDraftPillWidth() {
        // 编辑态 pill 隐藏，宽度一并收 0 不留空档（标题锚 pill 左缘，
        // 收 0 后标题右缘伸到保存钮边）；新建态固定 44。
        draftPillWidthConstraint?.constant = isEditMode ? 0 : 44
    }

    /// C1：引用入口之一（工具栏引用钮）开关 qp-mode 面板（C6：编辑模式也可改引用，不再早退）。
    @objc func didTapQuoteTool() {
        // P1-14：冻结之外的第二道守卫（按钮禁用本已拦点按，防其他调用路径）。
        if isPublishing {
            showToast(message: isEditMode ? BearyRepeatedCopy.saving : BearyRepeatedCopy.publishing)
            return
        }
        setQuotePanelOpen(!quotePanelOpen)
    }

    /// 标签入口（2026-12-14 移到元信息行标签 chip）：弹标签选择器
    /// （可挑旧标签、可新建）；确定后记进 selectedTags 并刷新元信息行。
    @objc func didTapTagTool() {
        presentTagPicker(suggestion: nil)
    }

    private var acceptsTagEdit: Bool {
        tagNamesOriginIsCurrent && !editOriginFrozen && !editDocumentCloseRequested
            && !isPublishing && !writingToolsSessionActive && !applyingRemoteText
            && textView.markedTextRange == nil && headlineField.markedTextRange == nil
    }

    private func presentTagPicker(suggestion: String?) {
        guard acceptsTagEdit, presentedViewController == nil else { return }
        let body = textView.textStorage.string
        let generation = knownTagLoadGeneration
        let presentation = realtimePresentation
        let originalTags = selectedTags
        let originalTokenKeys = hashTokenTagKeys
        let beforeBlur = editorEditVersion
        // A suggestion only appends its literal candidate. Blurring must not reconcile unrelated tokens.
        presentingTagSuggestion = suggestion != nil
        view.endEditing(false)
        presentingTagSuggestion = false
        let revision = suggestion == nil ? editorEditVersion : beforeBlur
        let admission: () -> Bool = { [weak self] in
            guard let self, self.acceptsTagEdit, self.realtimePresentation == presentation,
                  self.editorEditVersion == revision else { return false }
            guard let suggestion else { return true }
            return self.knownTagLoadGeneration == generation && self.canIdentifyUnknownTag
                && self.selectedTags == originalTags && self.hashTokenTagKeys == originalTokenKeys
                && self.textView.textStorage.string.utf8.elementsEqual(body.utf8)
                && !(self.knownTagNames + self.selectedTags).contains {
                    BearyTagPath.key($0) == BearyTagPath.key(suggestion)
                }
        }
        guard admission() else { return }
        BearyTagPicker.show(from: self, selected: selectedTags, suggestion: suggestion,
                            admission: admission) { [weak self] tags in
            guard let self, admission(), tags != self.selectedTags else { return }
            let editVersion = self.editorEditVersion
            if let suggestion {
                let expected = originalTags + [suggestion]
                guard tags.elementsEqual(expected, by: { $0.utf8.elementsEqual($1.utf8) }) else { return }
                self.hashTokenTagKeys.insert(BearyTagPath.key(suggestion))
                self.selectedTags = expected
            } else {
                // Ordinary picker removals still delete their matching body tokens.
                let removed = self.selectedTags.filter { old in
                    !tags.contains { $0.lowercased() == old.lowercased() }
                }
                self.removeHashTokens(forTags: removed)
                self.selectedTags = tags
            }
            // A selection-only edit has no text delegate callback.
            if self.editorEditVersion == editVersion { self.editorEditVersion += 1 }
            self.scheduleDraftSave()
            self.refreshTagsRow()
            self.updatePublishState()
        }
    }

    /// 模板钮：弹模板选择底 sheet（预置 5 套＋自定义）；选定后按正文是否为空
    /// 决定直接套用还是先问（保留插入／清空重套）。
    @objc func didTapTemplateTool() {
        // P1-14：冻结之外的第二道守卫（按钮禁用本已拦点按，防其他调用路径）。
        if isPublishing {
            showToast(message: isEditMode ? BearyRepeatedCopy.saving : BearyRepeatedCopy.publishing)
            return
        }
        // 模板桶账号：与 makeBookMenu 同款口径（当前登录 id，游客哨兵 −1），
        // 模板与日记本共用同一账号桶。
        BearyTemplatePicker.show(from: self, accountId: SessionManager.shared.currentUser?.id ?? -1, onSelect: { [weak self] template in
            guard let self = self else { return }
            self.applyTemplate(template)
        }, onSaveAsTemplate: { [weak self] in
            self?.saveCurrentBodyAsTemplate()
        })
    }

    /// 套用模板：正文为空直接套；已有正文先问——保留正文插入，还是清空重套。
    func applyTemplate(_ template: BearyDiaryTemplate) {
        guard !template.body.isEmpty else { return }
        if trimmedContent().isEmpty {
            applyTemplateBody(template.body, replacing: true)
            return
        }
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("template.apply.title", comment: ""), message: NSLocalizedString("template.apply.message", comment: ""), actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("template.apply.insert", comment: ""), style: .default) { [weak self] in
                guard let self = self else { return }
                self.applyTemplateBody(template.body, replacing: false)
            },
            BearyConfirmSheet.Action(title: NSLocalizedString("template.apply.replace", comment: ""), style: .destructive) { [weak self] in
                guard let self = self else { return }
                self.applyTemplateBody(template.body, replacing: true)
            },
            BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel),
        ])
    }

    /// 套用模板正文：模板按记号口径存（committedContent），套用必须把
    /// [mood:]/[gif:] 转回附件再插，不能 insertText 纯文本让记号原文
    /// 露在编辑器里。清空重套时先全选再插，光标落到第一小标题后的
    /// 空行上、接着写；保留插入时前后缺换行自动补一个，免得模板
    /// 小标题粘在旧文同一行。占位/落点按转换后的编辑器形态算
    /// （记号转附件后只占 1 格），在富文本的 string 上找，不按原文长度。
    func applyTemplateBody(_ body: String, replacing: Bool) {
        if textView.markedTextRange != nil {
            textView.unmarkText()
        }
        textView.becomeFirstResponder()
        if replacing {
            textView.selectedRange = NSRange(location: 0, length: (textView.attributedText ?? NSAttributedString()).length)
            let inserted = insertTemplateBody(body)
            let nsInserted = inserted.string as NSString
            // 有占位下划线（记账模板 ¥____）先选中第一处，打字直接替换不用删；
            // 没有占位才落到第一小标题后的空行。
            let placeholder = nsInserted.range(of: "_{2,}", options: .regularExpression)
            if placeholder.location != NSNotFound {
                textView.selectedRange = placeholder
                return
            }
            let firstNewline = nsInserted.range(of: "\n")
            if firstNewline.location != NSNotFound {
                textView.selectedRange = NSRange(location: firstNewline.location + 1, length: 0)
            }
            return
        }
        var padded = body
        let raw = textView.text ?? ""
        let nsRaw = raw as NSString
        let cursor = min(max(textView.selectedRange.location, 0), nsRaw.length)
        if cursor > 0 && nsRaw.character(at: cursor - 1) != 10 {
            padded = "\n" + padded
        }
        if cursor < nsRaw.length && nsRaw.character(at: cursor) != 10 {
            padded = padded + "\n"
        }
        let inserted = insertTemplateBody(padded)
        // 保留插入同样选中第一处占位下划线，打字直接替换。
        let placeholder = (inserted.string as NSString).range(of: "_{2,}", options: .regularExpression)
        if placeholder.location != NSNotFound {
            textView.selectedRange = NSRange(location: cursor + placeholder.location, length: placeholder.length)
        }
    }

    /// 把记号形态模板正文插进当前选区并转成富文本：先 insertText
    /// 纯文本占位（触发 textViewDidChange，计数／发布态／草稿保存／
    /// 仅表情字号／实时上送全走现有口径，且整段是一次撤销），再在
    /// 同一撤销组内把刚插的区间换成 inlineAttributedText 富文本，
    /// 记号变回熊脸/GIF 附件。返回插入的富文本供占位/落点定位。
    @discardableResult
    func insertTemplateBody(_ plain: String) -> NSAttributedString {
        let insertionLocation = textView.selectedRange.location
        let font = effectiveBodyFont
        let attributed = BearyText.inlineAttributedText(
            from: plain, font: font, color: BearyColors.ink,
            paragraphStyle: bodyParagraphStyle(),
            dark: traitCollection.userInterfaceStyle == .dark,
            gifImageKeys: inlineGifKeys, gifFirstFrames: gifFirstFrames)
        textView.undoManager?.beginUndoGrouping()
        textView.insertText(plain)
        let plainRange = NSRange(location: insertionLocation, length: (plain as NSString).length)
        if plainRange.location + plainRange.length <= textView.textStorage.length {
            textView.textStorage.replaceCharacters(in: plainRange, with: attributed)
        }
        textView.undoManager?.endUndoGrouping()
        textView.selectedRange = NSRange(location: insertionLocation + attributed.length, length: 0)
        // 区间换富文本不触发 textViewDidChange：GIF 覆盖层与首行缩进
        // 按附件形态补刷，草稿再存一拍（记号口径不变，防覆盖层位置旧）。
        updateBodyEmojiOnlyFont()
        refreshEditorGIFOverlays()
        refreshFullBodyIndentation()
        scheduleDraftSave()
        return attributed
    }

    /// 存为模板：当前正文（committedContent 口径，含 [mood:]/[gif:] 记号）
    /// 存一份；名字走输入底 sheet，默认取正文首行。
    func saveCurrentBodyAsTemplate() {
        let body = trimmedContent()
        guard !body.isEmpty else {
            showToast(message: NSLocalizedString("template.empty_body.toast", comment: ""))
            return
        }
        let firstLine = body.components(separatedBy: .newlines).map { $0.trimmedWhitespace }.first(where: { !$0.isEmpty }) ?? ""
        let defaultName = String(firstLine.prefix(20))
        BearyInputSheet.show(from: self, title: NSLocalizedString("template.picker.save_title", comment: ""), message: NSLocalizedString("template.picker.save_message", comment: ""), placeholder: NSLocalizedString("template.picker.save_placeholder", comment: ""), initialText: defaultName.nilIfEmpty, keyboardType: .default, autocapitalizationType: .sentences, emptyTextMessage: NSLocalizedString("template.picker.name_required", comment: ""), onConfirm: { [weak self] raw in
            guard let self = self else { return }
            let name = raw.trimmed
            guard !name.isEmpty else {
                self.showToast(message: NSLocalizedString("template.picker.name_required", comment: ""))
                return
            }
            let accountId = SessionManager.shared.currentUser?.id ?? -1
            if BearyDiaryTemplateStore.saveTemplate(accountId: accountId, name: name, body: body) != nil {
                BearyTemplateSync.shared.noteLocalChange(accountId: accountId)
                self.showToast(message: NSLocalizedString("template.saved.toast", comment: ""))
            } else {
                self.showToast(message: NSLocalizedString("template.picker.save_failed", comment: ""))
            }
        })
    }

    /// 标签刷新（2026-12-14：标签进元信息行，旧 chips 横滚行退役隐藏；
    /// 无标签 meta chip 显「添加标签」，有标签显首枚 +N，点 chip 进选择器
    /// 改/删，不再有 × 逐枚移除行）。保留本函数名，全部调用点不变。
    func refreshTagsRow() {
        tagsScrollView.isHidden = true
        contentStack.setCustomSpacing(0, after: tagsScrollView)
        refreshMetaRow()
    }

    // MARK: - C1 选择条与已选 Chip 行（替代旧附加选项栏）





    /// 选择条总口：选择条已随 @ 删除而整组拆除，只剩滚动底锚与 chip 行刷新。
    func refreshToolStrip() {
        updateScrollBottomAnchoring()
        refreshSelectedChips()
        updatePreferredContentSize()
    }

    // MARK: - 底部元信息行与选地点面板（2026-11-18 定位重做，预览 v2）


    /// 底部元信息行搭建：固定在工具栏上方常显（2026-12-17 移出滚动内容），
    /// 日期（无框首项）＋定位钮（图钉＋地名）＋天气 pill＋标签 pill，
    /// 日期钉左、天气/标签钉右、地点中间封顶（2026-12-22 153 根修，AX 回退换行，
    /// 见 BearyComposerMetaFlowView）。内容刷新见 refreshMetaRow。
    /// meta 行轻量项样式（天气/标签）：与日期/地点同字号同灰色、
    /// 无底无框无内边距，热区由 meta 容器扩区承接（44）。
    func configureMetaLight(_ button: UIButton) {
        button.titleLabel?.font = BearyDynamicType.secondaryFont()
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.titleLabel?.numberOfLines = 1
        button.titleLabel?.lineBreakMode = .byTruncatingTail
        button.titleLabel?.adjustsFontSizeToFitWidth = false
        button.setTitleColor(BearyColors.gray, for: .normal)
        button.tintColor = BearyColors.gray
        button.backgroundColor = .clear
        button.layer.cornerRadius = 0
        button.layer.masksToBounds = false
        button.contentEdgeInsets = .zero
    }

    func buildMetaRow() {
        metaFlowView.translatesAutoresizingMaskIntoConstraints = false
        // 地点钮高＝标签行高、不拉满行高：标签 top/bottom 钉满钮，
        // 拉满 32 时字形在标签框内居中、图钉钉框顶，图钉中心比字形
        // 高约 4pt（2026-12-20 截图实测）；meta 容器行内居中承接。
        locationMetaButton.tintColor = BearyColors.gray
        // 地址显示分档：AX 多行换行全文；非 AX 单行封顶、尾部
        // 省略号截断（与同行日期/天气/标签同口径），完整地名点开面板看。
        // 图钉＋标签自钉进 UIControl 容器：容器无 intrinsic，尺寸由
        // meta 容器按标签实测（见 measureItem）；用 UIButton 时其
        // intrinsic 不算自钉子视图，宽塌陷、地址逐字竖排。
        locationMetaIconView.image = BearyLocationIcon.image(pointSize: 16)
        locationMetaIconView.tintColor = BearyColors.gray
        locationMetaIconView.translatesAutoresizingMaskIntoConstraints = false
        locationMetaIconView.setContentHuggingPriority(.required, for: .horizontal)
        locationMetaIconView.setContentCompressionResistancePriority(.required, for: .horizontal)
        locationMetaLabel.font = BearyDynamicType.secondaryFont()
        locationMetaLabel.adjustsFontForContentSizeCategory = true
        locationMetaLabel.textColor = BearyColors.gray
        // 非 AX 单行封顶截尾（天气/标签钉右恒可见，完整地名点开
        // 面板看）；AX 在 refreshMetaRow 切回多行按字换行全文显示。
        locationMetaLabel.numberOfLines = 1
        locationMetaLabel.lineBreakMode = .byTruncatingTail
        locationMetaLabel.translatesAutoresizingMaskIntoConstraints = false
        locationMetaLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        locationMetaLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        locationMetaIconView.contentMode = .scaleAspectFit
        locationMetaIconView.isUserInteractionEnabled = false
        locationMetaLabel.isUserInteractionEnabled = false
        locationMetaButton.isAccessibilityElement = true
        locationMetaButton.accessibilityTraits = .button
        locationMetaButton.addSubview(locationMetaIconView)
        locationMetaButton.addSubview(locationMetaLabel)
        // 图钉定尺寸＋锚首行中心（2026-12-20）：此前只钉 leading/top，
        // 无宽高约束，frame 被 solver 拉伸（截图字形高 19pt、资产
        // 16pt 画布字形应约 12pt）；centerY 锚标签首行中心，
        // 多行地址图钉仍对首行，常量随字号在 refreshMetaRow 更新。
        locationMetaIconCenterYConstraint = locationMetaIconView.centerYAnchor.constraint(
            equalTo: locationMetaLabel.topAnchor,
            constant: locationMetaLabel.font.lineHeight / 2)
        NSLayoutConstraint.activate([
            locationMetaIconView.leadingAnchor.constraint(equalTo: locationMetaButton.leadingAnchor),
            locationMetaIconView.widthAnchor.constraint(equalToConstant: 16), // beary-lint: allow（图钉 16 与 image pointSize 同值）
            locationMetaIconView.heightAnchor.constraint(equalToConstant: 16), // beary-lint: allow（图钉 16 同值）
            locationMetaIconCenterYConstraint!,
            locationMetaLabel.leadingAnchor.constraint(equalTo: locationMetaIconView.trailingAnchor, constant: BearySpace.iconTextGap),
            locationMetaLabel.trailingAnchor.constraint(equalTo: locationMetaButton.trailingAnchor),
            locationMetaLabel.topAnchor.constraint(equalTo: locationMetaButton.topAnchor),
            locationMetaLabel.bottomAnchor.constraint(equalTo: locationMetaButton.bottomAnchor),
        ])
        locationMetaButton.addTarget(self, action: #selector(didTapMetaLocationRow), for: .touchUpInside)
        locationMetaButton.bearyAddPressFeedback()
        locationMetaButton.setContentHuggingPriority(.required, for: .horizontal)
        locationMetaButton.setContentCompressionResistancePriority(.required, for: .vertical)
        // 天气/标签与日期/地点同级（2026-12-23 Li 定）：灰字
        // 灰图标、无底色无框，不再 surface2 灰底 pill 突出成方块；
        // 无内边距占宽只剩文字，地点封顶段变宽不截断。
        configureMetaLight(weatherChipButton)
        weatherChipButton.imageView?.contentMode = .scaleAspectFit
        weatherChipButton.isHidden = true
        weatherChipButton.isUserInteractionEnabled = false
        weatherChipButton.addTarget(self, action: #selector(didTapWeatherChip), for: .touchUpInside)
        weatherChipButton.setContentHuggingPriority(.required, for: .horizontal)
        weatherChipButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        // 标签项：同级灰字无底，图标 icon_tag；内容由 refreshMetaRow
        // 按 selectedTags 刷（添加标签／首枚 +N，不带 #）。
        configureMetaLight(tagMetaButton)
        tagMetaButton.addTarget(self, action: #selector(didTapTagTool), for: .touchUpInside)
        tagMetaButton.bearyAddPressFeedback()
        tagMetaButton.setContentHuggingPriority(.required, for: .horizontal)
        tagMetaButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        tagMetaButton.titleLabel?.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // 日期项（2026-12-20 Li 定 A 版无外框）：meta 行首，与位置
        // 同款轻量——secondaryFont、灰字灰图标、无底色无边框，
        // 不走天气／标签的 pill；图标 icon_calendar，内容由
        // refreshMetaRow 按 currentDiaryDateKey 刷，点按弹日期选择
        // （didTapDateMeta），改完按新日期归档。热区仍 44。
        dateMetaButton.titleLabel?.font = BearyDynamicType.secondaryFont()
        dateMetaButton.titleLabel?.adjustsFontForContentSizeCategory = true
        dateMetaButton.titleLabel?.numberOfLines = 1
        dateMetaButton.titleLabel?.lineBreakMode = .byTruncatingTail
        dateMetaButton.setTitleColor(BearyColors.gray, for: .normal)
        dateMetaButton.backgroundColor = .clear
        dateMetaButton.layer.cornerRadius = 0
        dateMetaButton.layer.masksToBounds = false
        dateMetaButton.contentEdgeInsets = .zero
        dateMetaButton.addTarget(self, action: #selector(didTapDateMeta), for: .touchUpInside)
        dateMetaButton.bearyAddPressFeedback()
        dateMetaButton.setContentHuggingPriority(.required, for: .horizontal)
        dateMetaButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        dateMetaButton.titleLabel?.setContentCompressionResistancePriority(.required, for: .horizontal)
        dateMetaButton.setContentHuggingPriority(.required, for: .vertical)
        dateMetaButton.setContentCompressionResistancePriority(.required, for: .vertical)
        for chip in [weatherChipButton, tagMetaButton] {
            chip.setContentHuggingPriority(.required, for: .vertical)
            chip.setContentCompressionResistancePriority(.required, for: .vertical)
        }
        // 四项实测口径：尺寸只认 item 自身实测。日期/天气/标签取
        // 全文宽，地点可用宽为中间封顶段（容器按钉位算好传入）；
        // AX 回退时可用宽回容器宽、长名换行完整显示。
        // 高下限 32、各项宽下限 44（热区）。
        metaFlowView.measureItem = { [weak self] item, maxWidth in
            guard let self = self else { return .zero }
            if item === self.locationMetaButton {
                let labelMaxWidth = max(0, maxWidth - 16 - BearySpace.iconTextGap) // beary-lint: allow（图钉 16 同值）
                let labelFitted = self.locationMetaLabel.sizeThatFits(
                    CGSize(width: labelMaxWidth, height: CGFloat.greatestFiniteMagnitude))
                let width = min(maxWidth, max(44, 16 + BearySpace.iconTextGap + ceil(labelFitted.width))) // beary-lint: allow（热区下限/图钉 16）
                return CGSize(width: width, height: ceil(labelFitted.height))
            }
            let fitted = item.sizeThatFits(CGSize(width: maxWidth, height: CGFloat.greatestFiniteMagnitude))
            // 日期截断防线（152 真机「12月2…」）：sizeThatFits 在钮
            // 当前帧偏窄/标题已被压时可能回截后宽，与 intrinsic
            // （图标＋完整标题＋内边距）取大，帧宽永不小于全文宽。
            let intrinsic = item.intrinsicContentSize
            let minWidth: CGFloat = 44 // beary-lint: allow（meta 项热区下限；无底无内边距后不设 76 宽下限，地点让位空间回收）
            // titleEdgeInsets 不进 sizeThatFits/intrinsic（153 真机日期
            // 尾字截断根因：左移 5pt 没算进帧宽、标题可用宽少 5pt）；
            // 日期/天气/标签同款左移一并补算，帧宽永不小于全文宽。
            let titleInsets = (item as? UIButton).map { $0.titleEdgeInsets.left + $0.titleEdgeInsets.right } ?? 0
            // 日期不可截断宽按内容重算（2026-12-22 探针：帧 84、
            // 标题可用 59 < intrinsic 68.67、需约 91.3）：图标宽＋
            // 标题 intrinsic＋titleEdgeInsets＋contentEdgeInsets，
            // 不受 maxWidth 封顶，地点让位截断。
            var contentWidth: CGFloat = 0
            if item === self.dateMetaButton {
                let imageWidth = self.dateMetaButton.currentImage?.size.width ?? 0
                let titleWidth = ceil(self.dateMetaButton.titleLabel?.intrinsicContentSize.width ?? 0)
                let insets = self.dateMetaButton.contentEdgeInsets
                contentWidth = imageWidth + titleWidth + titleInsets + insets.left + insets.right
            }
            let naturalWidth = max(minWidth, ceil(fitted.width), ceil(intrinsic.width)) + titleInsets
            let width = item === self.dateMetaButton
                ? max(naturalWidth, ceil(contentWidth))
                : min(maxWidth, naturalWidth)
            return CGSize(width: width,
                          height: max(32, ceil(fitted.height), ceil(intrinsic.height))) // beary-lint: allow（chip 最小高 32 同值）
        }
        // Li 2026-12-24 定版：选中的歌独立于日期/地址/天气/标签横滚行。
        // 仍为原换歌/删除入口，不新增播放或自动播放路径。
        songMetaButton.addTarget(self, action: #selector(didTapSongMeta), for: .touchUpInside)
        songMetaButton.bearyAddPressFeedback()
        // Read the edit baseline once after the composer owner is bound.
        // A user-selected nil is never refilled here.
        metaFlowView.items = [dateMetaButton, locationMetaButton, weatherChipButton, tagMetaButton]
        metaFlowView.setContentHuggingPriority(.required, for: .vertical)
        metaFlowView.setContentCompressionResistancePriority(.required, for: .vertical)
        // meta 行移出滚动内容、固定在工具栏上方常显（2026-12-17 Li 真机
        // 天气/标签仍不显示，三方核定）：此前在 contentStack 末尾，正文
        // 撑满口径下 othersHeight fitting 低估几 pt 就把整行推出可视区，
        // 键盘升起更甚；前两轮 alpha/压缩/最小尺寸硬保证救不回位置。
        // 左右跟滚动区同列（iPad 600 居中随 scrollView 走），底贴选择条
        // 上方，滚动区底锚改到 meta 行顶，正文高自动让出这一行。
        // 唯一底部元信息栈接管原有锚点。无歌时隐藏 arranged 子项，
        // 其高度和相邻间距均由 UIStackView 折叠，正文不留空白行。
        metaSectionStack.axis = .vertical
        metaSectionStack.alignment = .fill
        metaSectionStack.spacing = BearySpace.xs
        metaSectionStack.translatesAutoresizingMaskIntoConstraints = false
        metaSectionStack.addArrangedSubview(songMetaButton)
        metaSectionStack.addArrangedSubview(metaFlowView)
        view.addSubview(metaSectionStack)
        view.bringSubviewToFront(metaSectionStack)
        view.bringSubviewToFront(transientBarContainer)
        NSLayoutConstraint.activate([
            metaSectionStack.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor, constant: BearySpace.lg),
            metaSectionStack.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor, constant: -BearySpace.lg),
            metaSectionStack.bottomAnchor.constraint(equalTo: toolStripStack.topAnchor, constant: -BearySpace.sm),
        ])
        scrollBottomToStripConstraint?.isActive = false
        scrollBottomToStripConstraint = scrollView.bottomAnchor.constraint(equalTo: metaSectionStack.topAnchor, constant: -BearySpace.sm)
        scrollBottomToStripConstraint?.isActive = true
        refreshMetaRow()
    }

    /// 底部元信息行刷新：定位钮（有地点才显）＋天气 chip（有天气才显）；
    /// 两者皆无时整行隐藏、不占位。
    /// animated 只在选定/清除地点时传 true：定位钮淡入＋天气 chip 位移
    /// （FLIP：先记 chip 旧帧，再改布局、按帧差反向位移、动画归零），
    /// 取消定位时 chip 滑回左下角；其余刷新直接换字，不带动效。
    /// 天气 chip 图标走 icon_wx_*，12 个天气资产已核齐全、无缺款；
    /// drizzle/hail/overcast 无专属静态图与中文名，就近取 rain/snow/cloudy
    /// 的图与名，不再隐藏。图标只是视觉辅助：accessibilityLabel 一律保留
    /// 完整表述（“天气：晴”），不只靠图标传达信息。
    /// 展示审计 G5-07：天气 chip 只留静态图标＋气温，不再叠加动态 Lottie
    /// 表情（引用面板行的天气 Lottie 不动）；定位切换时的位移保留。
    func refreshMetaRow(animated: Bool = false) {
        refreshSongMeta()
        // 地点标签行数随字号档：AX 多行全文，非 AX 单行封顶截断。
        let metaIsAX = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        locationMetaLabel.numberOfLines = metaIsAX ? 0 : 1
        locationMetaLabel.lineBreakMode = metaIsAX ? .byCharWrapping : .byTruncatingTail
        // 天气入口常驻：五态都直接落终值显隐/alpha，不走淡入
        // （淡入残留只会把入口藏掉；2026-12-16 Li 真机能点看不见）。
        let showWeatherChip = {
            self.weatherChipButton.isHidden = false
            self.weatherChipButton.alpha = 1
        }
        // 渐显判定（2026-12-15 Li：地址直接蹦出来）：先记旧文案，
        // 改完后变了的项淡入；同值不重播。旧实现末尾 crossfade 时
        // 文案已换完、快照拍的是新画面，等于没动画。
        let oldLocationText = locationMetaLabel.text
        // animated 兑现（此前被忽略）：只有选定/清除地点等显式传 true
        // 才播定位淡入＋chip FLIP，且两者同钟 normal 同一块；其余刷新
        // （天气异步回包等）直接换字落终值，不带动效。
        let shouldAnimate = animated && BearyMotion.animated(true) && metaFlowView.window != nil
        // chip 换宽 FLIP：先记各钮旧中心，换字落位后按位移反向
        // transform 再动画归零，后排 chip 滑过去不跳位。
        let flipViews: [UIView] = [dateMetaButton, locationMetaButton, weatherChipButton, tagMetaButton]
        let flipOldCenters: [ObjectIdentifier: CGPoint] = {
            guard shouldAnimate else { return [:] }
            metaFlowView.layoutIfNeeded()
            var centers: [ObjectIdentifier: CGPoint] = [:]
            for view in flipViews where !view.isHidden {
                // 上一轮 FLIP 未完时以呈现中心为旧位，连点不跳回模型位。
                var center = metaFlowView.convert(view.center, from: view.superview)
                if let presentation = view.layer.presentation() {
                    center.x += presentation.transform.m41
                    center.y += presentation.transform.m42
                }
                centers[ObjectIdentifier(view)] = center
            }
            return centers
        }()
        // 天气 chip 三态（2026-12-14）：有天气显图标+名+气温；代码认不出
        // 只显气温；取数中弱占位；网络失败显重试；其余隐藏。
        if let weather = selectedWeather, let name = BearyText.weatherNames[BearyText.weatherStaticKey(for: weather)] {
            showWeatherChip()
            let weatherTitle = selectedTemperature != nil ? "\(name) \(selectedTemperature!)°" : name
            weatherChipButton.setTitle(weatherTitle, for: .normal)
            // UIButton measures its image at the UIImage's intrinsic point size.
            // A trait-resolved UIImageAsset can return a different scale than the
            // one used when registering a resized image. Keep this compact
            // metadata chip on the exact static weather artwork but detach that
            // asset lookup from UIButton sizing. refreshMetaRow runs on theme change.
            let key = weather == "sun" ? clearSkyArtwork : weather
            let icon = BearyWeatherLottie.image(key, pointSize: 15).flatMap { image -> UIImage? in
                let resolved = image.imageAsset?.image(with: traitCollection) ?? image
                guard let cg = resolved.cgImage, cg.width > 0, cg.height > 0 else { return nil }
                let scale = CGFloat(max(cg.width, cg.height)) / 15
                return UIImage(cgImage: cg, scale: scale, orientation: .up).withRenderingMode(.alwaysOriginal)
            }
            if icon == nil {
                BearyLog.debug(tag: "BearyComposer", "selected weather chip icon missing key=%@", weather)
            }
            weatherChipButton.setImage(icon, for: .normal)
            weatherChipButton.tintColor = BearyColors.gray
            weatherChipButton.titleEdgeInsets = UIEdgeInsets(top: 0, left: icon == nil ? 0 : 5, bottom: 0, right: 0) // beary-lint: allow
            weatherChipButton.accessibilityLabel = selectedTemperature != nil ? String(format: NSLocalizedString("composer.weather_accessibility_with_temp", comment: ""), name, selectedTemperature!) : String(format: NSLocalizedString("composer.weather_accessibility", comment: ""), name)
            weatherChipButton.accessibilityTraits = .button
            weatherChipButton.isUserInteractionEnabled = true
        } else if let displayTemp = weatherDisplayOnlyTemperature {
            // 代码认不出、气温有效：只显气温，不给重试（重试回来同一代码）。
            showWeatherChip()
            weatherChipButton.setTitle(String(format: NSLocalizedString("composer.weather_temp_only", comment: ""), displayTemp), for: .normal)
            weatherChipButton.setImage(nil, for: .normal)
            weatherChipButton.titleEdgeInsets = .zero
            weatherChipButton.tintColor = BearyColors.gray
            weatherChipButton.accessibilityLabel = String(format: NSLocalizedString("composer.weather_accessibility_with_temp", comment: ""), "", displayTemp)
            weatherChipButton.accessibilityTraits = .button
            weatherChipButton.isUserInteractionEnabled = true
        } else if weatherRetryAvailable {
            showWeatherChip()
            weatherChipButton.setTitle(NSLocalizedString("common.retry", comment: ""), for: .normal)
            weatherChipButton.setImage(nil, for: .normal)
            weatherChipButton.titleEdgeInsets = .zero
            weatherChipButton.accessibilityLabel = NSLocalizedString("common.retry", comment: "")
            weatherChipButton.accessibilityTraits = .button
            weatherChipButton.isUserInteractionEnabled = true
        } else if weatherPlaceholderVisible {
            // 取数中弱占位：固定高 pill（与天气 chip 同高不跳行），灰字省略号；
            // 约 3 秒未回收起（beginWeatherPlaceholder），不延迟弹出。
            showWeatherChip()
            weatherChipButton.setTitle("···", for: .normal)
            weatherChipButton.setImage(nil, for: .normal)
            weatherChipButton.titleEdgeInsets = .zero
            weatherChipButton.tintColor = BearyColors.gray
            weatherChipButton.accessibilityLabel = NSLocalizedString("timeline.composer.add_weather", comment: "")
            weatherChipButton.accessibilityTraits = .button
            weatherChipButton.isUserInteractionEnabled = true
        } else {
            // 无天气常显「添加天气」入口，点按弹选择器手动选
            // （自动识别开关在设置里，关了也靠这里手动选）。
            showWeatherChip()
            weatherChipButton.setTitle(NSLocalizedString("timeline.composer.add_weather", comment: ""), for: .normal)
            weatherChipButton.setImage(nil, for: .normal)
            weatherChipButton.titleEdgeInsets = .zero
            weatherChipButton.tintColor = BearyColors.gray
            weatherChipButton.accessibilityLabel = NSLocalizedString("timeline.composer.add_weather", comment: "")
            weatherChipButton.accessibilityTraits = .button
            weatherChipButton.isUserInteractionEnabled = true
        }
        // 日期项：恒显本篇日期（新建今天／选定日，编辑原篇日／
        // 改选日），点按改日；文案按地区模板格式化，不写死年月日字。
        dateMetaButton.setTitle(diaryDateDisplayText(), for: .normal)
        dateMetaButton.setImage(BearyIconImages.image(named: "icon_calendar", pointSize: 15), for: .normal)
        dateMetaButton.tintColor = BearyColors.gray
        dateMetaButton.titleEdgeInsets = UIEdgeInsets(top: 0, left: 5, bottom: 0, right: 0) // beary-lint: allow
        dateMetaButton.accessibilityLabel = NSLocalizedString("composer.date_time.title", comment: "") + " " + diaryDateDisplayText()
        dateMetaButton.accessibilityTraits = .button
        dateMetaButton.isHidden = false
        dateMetaButton.alpha = 1
        // 地址：有地点显地名，无地点显「添加位置」（整行永远可点不空白，
        // 2026-12-14 Li 定）；点按重开选地点面板手动选。
        let locationName = selectedLocation.map { BearyLocationDisplay.dedupedAddressName($0.name ?? $0.district ?? "") } ?? ""
        if let location = selectedLocation, !location.isEmpty, !locationName.isEmpty {
            let name = locationName
            locationMetaLabel.text = name
            locationMetaLabel.textColor = BearyColors.gray
            locationMetaButton.accessibilityLabel = String(format: NSLocalizedString("composer.location_accessibility", comment: ""), name)
        } else {
            locationMetaLabel.text = NSLocalizedString("timeline.composer.add_location", comment: "")
            locationMetaLabel.textColor = BearyColors.gray
            locationMetaButton.accessibilityLabel = NSLocalizedString("timeline.composer.add_location", comment: "")
        }
        locationMetaButton.isHidden = false
        // 标签 chip：无标签「添加标签」，有标签首枚 +N（多枚折叠，点开选择器看全）。
        tagMetaButton.setAttributedTitle(nil, for: .normal)
        if let first = selectedTags.first {
            tagMetaButton.setTitle(selectedTags.count > 1 ? "\(first) +\(selectedTags.count - 1)" : first, for: .normal)
            if let path = BearyTagPath.components(first) {
                let label = NSMutableAttributedString(string: path.parent + " / ")
                label.append(NSAttributedString(string: path.child, attributes: [
                    .font: UIFont.preferredFont(forTextStyle: .headline),
                    .foregroundColor: BearyColors.ink
                ]))
                label.append(NSAttributedString(string: selectedTags.count > 1 ? " +\(selectedTags.count - 1) ›" : " ›"))
                tagMetaButton.setAttributedTitle(label, for: .normal)
            }
            tagMetaButton.accessibilityLabel = selectedTags.joined(separator: "、")
        } else {
            tagMetaButton.setTitle(NSLocalizedString("timeline.composer.add_tag", comment: ""), for: .normal)
            tagMetaButton.accessibilityLabel = NSLocalizedString("timeline.composer.add_tag", comment: "")
        }
        tagMetaButton.setImage(BearyIconImages.image(named: "icon_tag", pointSize: 15), for: .normal)
        tagMetaButton.tintColor = BearyColors.gray
        tagMetaButton.titleEdgeInsets = UIEdgeInsets(top: 0, left: 5, bottom: 0, right: 0) // beary-lint: allow
        // 元信息行常驻（地址/标签入口永在），不再整行隐藏；标签 chip
        // 显式落终值，防动效残留 alpha/isHidden 把入口藏掉。
        metaFlowView.isHidden = false
        tagMetaButton.isHidden = false
        tagMetaButton.alpha = 1
        tagMetaButton.transform = .identity
        // 钉位重排：文案已落终值，只通知容器按实际宽重新实测
        // 排布、高度写显式约束驱动；不再手算
        // 宽度/定宽/切行，测量时序与抢宽问题整类删除。
        locationMetaLabel.invalidateIntrinsicContentSize()
        metaFlowView.refresh()
        metaFlowView.layoutIfNeeded()
        locationMetaIconCenterYConstraint?.constant = locationMetaLabel.font.lineHeight / 2
        updatePreferredContentSize()
        updateTextViewHeight()
        locationMetaButton.alpha = 1
        guard shouldAnimate else {
            // 非 animated 刷新直设终值，并摘掉上一轮未完的淡入/FLIP
            // 呈现占用，免得旧动画继续写 alpha/transform。
            BearyMotion.cancelAnimations(on: locationMetaLabel, keyPaths: ["opacity"])
            locationMetaLabel.alpha = 1
            for view in flipViews {
                BearyMotion.cancelAnimations(on: view, keyPaths: ["transform"])
                view.transform = .identity
            }
            metaFlowView.layoutIfNeeded()
            return
        }
        // 地址文案变了才渐显文字（不淡图钉；normal 档只动 opacity）。
        // 天气/标签入口不参与淡入（2026-12-16 Li 真机能点看不见），
        // 换字直接落终值。淡入中再刷新不从 0 重播：alpha 已在动画中
        // 时只续到 1。定位淡入与 chip FLIP 同钟 normal、同一动画块。
        let locationTextChanged = locationMetaLabel.text != oldLocationText
        if locationTextChanged, locationMetaLabel.alpha >= 1 {
            locationMetaLabel.alpha = 0
        }
        locationMetaButton.transform = .identity
        weatherChipButton.transform = .identity
        metaFlowView.layoutIfNeeded()
        // FLIP 落位：位移超过 1pt 的钮反向偏移后滑回；
        // 新出现/消失的钮不参与（显隐由 setHidden 承接）。
        var hasFlip = false
        for view in flipViews {
            guard let oldCenter = flipOldCenters[ObjectIdentifier(view)], !view.isHidden else { continue }
            let newCenter = metaFlowView.convert(view.center, from: view.superview)
            let dx = oldCenter.x - newCenter.x
            let dy = oldCenter.y - newCenter.y
            if abs(dx) >= 1 || abs(dy) >= 1 {
                view.transform = CGAffineTransform(translationX: dx, y: dy)
                hasFlip = true
            }
        }
        if hasFlip || locationTextChanged {
            UIView.animate(withDuration: BearyMotion.normal, delay: 0,
                           options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction],
                           animations: {
                self.locationMetaLabel.alpha = 1
                for view in flipViews { view.transform = .identity }
                self.metaFlowView.layoutIfNeeded()
            })
        } else {
            locationMetaLabel.alpha = 1
            for view in flipViews { view.transform = .identity }
        }
    }

    /// 天气取数开始：亮弱占位 chip，约 3 秒未回收起（慢网不长期占位、
    /// 结果回来直接显真 chip）。代次守卫：新一轮取数/落数后旧任务不误收。
    func beginWeatherPlaceholder(generation: Int) {
        weatherPlaceholderWorkItem?.cancel()
        guard selectedWeather == nil, weatherDisplayOnlyTemperature == nil, !weatherRetryAvailable else { return }
        weatherPlaceholderVisible = true
        refreshMetaRow()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.weatherFetchGeneration == generation else { return }
            self.weatherPlaceholderVisible = false
            self.refreshMetaRow()
        }
        weatherPlaceholderWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }

    /// 天气取数落定（成功/失败/认不出）：收占位、取消延迟收起任务。
    func endWeatherPlaceholder() {
        weatherPlaceholderWorkItem?.cancel()
        weatherPlaceholderWorkItem = nil
        weatherPlaceholderVisible = false
    }

    // MARK: - 编辑器日期（专家48第二批第5条）

    /// 本篇计日时区：编辑认原篇 tzName，新建认草稿创建时时区，
    /// 都没有回落设备时区（与归档 dayKey 同口径）。
    var diaryDateTimeZone: TimeZone {
        // draftTimeZoneName 未取（新建未落草稿）时认设备时区，
        // 与落草稿时取的时区一致；不能走 BearyBeijingDay 的
        // nil 回落上海，海外用户计日会差一天。
        if let entry = editingEntry {
            // 编辑认原篇归档口径：tzName 为 nil 时与 dayKey 落盘
            // 同走 BearyBeijingDay 默认时区，不读残留草稿时区。
            return BearyBeijingDay.timeZone(tzName: entry.tzName)
        }
        if let tzName = draftTimeZoneName {
            return BearyBeijingDay.timeZone(tzName: tzName)
        }
        return TimeZone.current
    }

    // Shared with the paper intro: the stored clear-sky key stays "sun".
    var clearSkyArtwork: String {
        let ms: Int?
        if let selectedDiaryInstantMs {
            ms = selectedDiaryInstantMs
        } else if isEditMode {
            ms = editedDiaryInstantMs
        } else {
            let date = selectedDiaryDate.flatMap { $0 == diaryTodayKey() ? nil : $0 }
            ms = BearyPublishCenter.localOnlyCreatedAtMs(date: date, tzName: diaryDateTimeZone.identifier)
        }
        return BearyText.weatherArtwork("sun", createdAt: ms, timeZone: diaryDateTimeZone)
    }

    /// 计日日历（时区同 diaryDateTimeZone）。
    var diaryDateCalendar: Calendar {
        BearyBeijingDay.calendar(timeZone: diaryDateTimeZone)
    }

    /// 日记时区下的今天（yyyy-MM-dd，真实时间，不走开发者假日）。
    func diaryTodayKey() -> String {
        let comps = diaryDateCalendar
            .dateComponents([.year, .month, .day], from: Date())
        return BearyBeijingDay.dayKey(year: comps.year ?? 1970, month: comps.month ?? 1, day: comps.day ?? 1)
    }

    /// 当前生效的日记日期：改选值优先，其次编辑原篇日期，
    /// 新建未选即今天。
    func currentDiaryDateKey() -> String {
        if let selectedDiaryDate = selectedDiaryDate { return selectedDiaryDate }
        if let entry = editingEntry, let createdAt = entry.createdAt,
           let key = BearyBeijingDay.dayKey(ofMs: createdAt, tzName: entry.tzName) {
            return key
        }
        return diaryTodayKey()
    }

    private var editedDiaryInstantMs: Int? {
        guard let entry = editingEntry else { return nil }
        guard let selectedDiaryDate else { return entry.createdAt }
        return Self.diaryDateMovedMs(dayKey: selectedDiaryDate, originalMs: entry.createdAt, tzName: entry.tzName)
    }

    func diaryDateDisplayText() -> String {
        if let instant = selectedDiaryInstantMs ?? editedDiaryInstantMs {
            return BearyLocalizedDate.formatter(template: "yMMMdjm", zhFormat: "yyyy年M月d日 HH:mm",
                timeZone: diaryDateTimeZone).string(from: Date(millisecondsSince1970: instant))
        }
        let key = currentDiaryDateKey()
        guard let (year, month, day) = BearyBeijingDay.parseDayKey(key) else { return key }
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = 12
        let calendar = diaryDateCalendar
        guard let date = calendar.date(from: comps) else { return key }
        let thisYear = calendar.component(.year, from: Date())
        // 日期语言跟 App 语言档，不跟系统（UI133 N45）；中文输出不变。
        let formatter = BearyLocalizedDate.formatter(
            template: year == thisYear ? "MMMd" : "yyyyMMMd",
            zhFormat: year == thisYear ? "M月d日" : "yyyy年M月d日",
            timeZone: diaryDateTimeZone)
        return formatter.string(from: date)
    }

    /// 点日期项弹日期选择（滚轮、上限今天——日记不写未来）。
    /// 选定即落 selectedDiaryDate 并走
    /// 草稿／检查点防抖保存，保存时按新日期归档；选回原日期
    /// （编辑）或今天（新建）清改选值，不判脏、不正午化。
    func currentMetadataScope() -> MetadataScope {
        MetadataScope(document: draftDocumentIdentity.generation,
                      owner: BearyBookmarkStore.currentOwner(),
                      diaryDay: currentDiaryDateKey(), today: diaryTodayKey(),
                      timeZone: diaryDateTimeZone.identifier)
    }

    func acceptsMetadata(_ scope: MetadataScope) -> Bool {
        editDocumentClearIsCurrent && scope == currentMetadataScope() && !metadataRetired && !isPublishOriginMismatch()
            && !isClosing && !isBeingDismissed && !isDraftExitSaving && !editOriginFrozen && !isPublishing
    }

    private var allowsAmbientMetadata: Bool {
        !isEditMode && metadataFreshDocumentOwner == BearyBookmarkStore.currentOwner()
            && currentDiaryDateKey() == diaryTodayKey()
    }

    private var allowsAutomaticWeather: Bool {
        !weatherUserDecided && (selectedWeather == nil || weatherIsAutoFilled)
            && currentDiaryDateKey() == diaryTodayKey()
            && BearyAutoFetch.isWeatherEnabled
    }

    private func weatherCoordinates(of location: DiaryLocation?) -> WeatherCoordinates? {
        guard let location, location.hasCoordinates,
              let latitude = location.latitude, let longitude = location.longitude else { return nil }
        return WeatherCoordinates(latitude: latitude, longitude: longitude)
    }

    private func clearAutomaticWeather() {
        guard weatherIsAutoFilled else { return }
        selectedWeather = nil
        selectedTemperature = nil
        weatherIsAutoFilled = false
        automaticWeatherCoordinates = nil
    }

    /// Do not pair a changing place with the old place's derived weather.
    /// An explicit repeat of the same valid coordinate (including a renamed
    /// place) preserves the sample unless known provenance contradicts it.
    private func reconcileAutomaticWeather(for location: DiaryLocation?) {
        guard weatherIsAutoFilled else { return }
        if let next = weatherCoordinates(of: location) {
            if let source = automaticWeatherCoordinates {
                if source == next { return }
            } else if weatherCoordinates(of: selectedLocation) == next {
                return
            }
        }
        clearAutomaticWeather()
    }

    /// Late completion retires only the operation that still owns the
    /// generation. A naturally changed date/timezone cannot strand a busy
    /// flag or dismiss a newer operation.
    private func acceptsWeatherCompletion(_ scope: MetadataScope, generation: Int) -> Bool {
        guard weatherFetchGeneration == generation else { return false }
        guard acceptsMetadata(scope) else {
            invalidateWeatherRequests()
            if acceptsMetadata(currentMetadataScope()) { refreshMetaRow() }
            return false
        }
        return true
    }

    private func acceptsLocationCompletion(_ scope: MetadataScope, generation: Int) -> Bool {
        guard locationFetchGeneration == generation else { return false }
        guard acceptsMetadata(scope) else {
            invalidateLocationRequests()
            autoLocationFillAttempted = false
            return false
        }
        return true
    }

    private func invalidateWeatherRequests() {
        weatherFetchGeneration &+= 1
        manualWeatherRetry = nil
        ambientWeather = nil
        pickedLocationWeatherFetchInFlight = false
        weatherRetryAvailable = false
        weatherRetryCoordinates = nil
        weatherRetryScope = nil
        weatherDisplayOnlyTemperature = nil
        endWeatherPlaceholder()
    }

    private func invalidateLocationRequests() {
        locationFetchGeneration &+= 1
        autoLocationFillInFlight = false
    }

    func invalidateMetadataRequests() {
        stopWeatherIntro()
        songMetaButton.stopPreview()
        metadataPickerGeneration &+= 1
        invalidateWeatherRequests()
        invalidateLocationRequests()
    }

    /// Every accepted document/metadata replacement retires the old
    /// picker, weather, and location requests, even if owner/day are equal.
    /// Restored fields are a recorded snapshot, not an ambient request.
    func resetMetadataForDocumentReplacement() {
        invalidateMetadataRequests()
        autoLocationFillAttempted = false
        weatherUserDecided = false
        locationUserDecided = false
        automaticWeatherCoordinates = nil
        metadataFreshDocumentOwner = nil
        weatherIsAutoFilled = false
        locationIsAutoFilled = false
    }

    func retireMetadataForBusyEditor() {
        invalidateMetadataRequests()
        if isViewLoaded, metaFlowView.superview != nil { refreshMetaRow() }
    }

    private func metadataDidChange(animated: Bool = false, weatherFade: Bool = false) {
        if weatherFade, weatherChipButton.window != nil {
            UIView.transition(with: weatherChipButton, duration: 0.25, // beary-lint: allow existing weather refresh fade
                              options: [.transitionCrossDissolve, .allowUserInteraction]) {
                self.refreshMetaRow()
            }
        } else {
            refreshMetaRow(animated: animated)
        }
        scheduleDraftSave()
        updatePublishState()
    }

    @objc func didTapDateMeta() {
        if quotePanelOpen {
            showToast(message: NSLocalizedString("composer.close_quote_panel_first", comment: ""))
            return
        }
        if isPublishing {
            showToast(message: isEditMode ? BearyRepeatedCopy.saving : BearyRepeatedCopy.publishing)
            return
        }
        guard !isClosing, !isDraftExitSaving, !editOriginFrozen else { return }
        let calendar = diaryDateCalendar
        let now = Date()
        let originalMs = editingEntry?.createdAt
        let original = originalMs.map { Date(millisecondsSince1970: $0) }
        let initialMs = selectedDiaryInstantMs ?? editedDiaryInstantMs ?? selectedDiaryDate.map {
            BearyPublishCenter.localOnlyCreatedAtMs(date: $0, tzName: diaryDateTimeZone.identifier)
        }
        let initialDate = initialMs.map { Date(millisecondsSince1970: $0) } ?? now
        let picker = BearyCalendarDatePickerSheetViewController(
            initialDate: initialDate, maximumDate: max(now, original ?? now), timeZone: diaryDateTimeZone)
        picker.includesTime = true
        metadataPickerGeneration &+= 1
        let pickerGeneration = metadataPickerGeneration
        let scope = currentMetadataScope()
        picker.onPick = { [weak self] picked in
            guard let self = self, self.metadataPickerGeneration == pickerGeneration,
                  self.acceptsMetadata(scope) else { return }
            let pickedComps = calendar.dateComponents([.year, .month, .day], from: picked)
            guard let year = pickedComps.year, let month = pickedComps.month,
                  let day = pickedComps.day else { return }
            let key = BearyBeijingDay.dayKey(year: year, month: month, day: day)
            guard let minute = calendar.dateInterval(of: .minute, for: picked)?.start,
                  !calendar.isDate(minute, equalTo: initialDate, toGranularity: .minute) else { return }
            let instant = Int((minute.timeIntervalSince1970 * 1000).rounded())
            if self.isEditMode {
                let originalKey = originalMs.flatMap {
                    BearyBeijingDay.dayKey(ofMs: $0, tzName: self.editingEntry?.tzName)
                } ?? self.diaryTodayKey()
                self.selectedDiaryDate = key == originalKey ? nil : key
                // Retain seconds and milliseconds when only the calendar day changed.
                let unchanged = key == originalKey ? originalMs :
                    Self.diaryDateMovedMs(dayKey: key, originalMs: originalMs, tzName: self.editingEntry?.tzName)
                let sameMinute = unchanged.map {
                    calendar.isDate(minute, equalTo: Date(millisecondsSince1970: $0), toGranularity: .minute)
                } ?? false
                self.selectedDiaryInstantMs = sameMinute ? nil : instant
            } else {
                // Pin even today's date so a draft reopened tomorrow keeps the chosen minute.
                self.draftTimeZoneName = scope.timeZone
                self.selectedDiaryDate = key
                self.selectedDiaryInstantMs = instant
            }
            if key == scope.diaryDay {
                self.metadataDidChange(animated: true)
                return
            }
            // 改到非今天：今天自动填的天气／地点不挂到那一天上，
            // 在途取数作废；手动选的值保留。选回今天则重新自动填。
            self.invalidateMetadataRequests()
            if !self.locationUserDecided { self.autoLocationFillAttempted = false }
            if self.currentDiaryDateKey() != self.diaryTodayKey() {
                self.clearAutomaticWeather()
                if self.locationIsAutoFilled {
                    self.selectedLocation = nil
                    self.locationIsAutoFilled = false
                    self.autoLocationFillAttempted = false
                }
            }
            self.metadataDidChange(animated: true)
            if self.currentDiaryDateKey() == self.diaryTodayKey() {
                self.autoFillWeatherIfNeeded()
            }
        }
        BearySystemSheet.present(picker, from: self)
    }

    /// 点底部地址行重开选地点面板（重选/清除/手动添加，元信息行即入口）。
    @objc func didTapMetaLocationRow() {
        if quotePanelOpen {
            showToast(message: NSLocalizedString("composer.close_quote_panel_first", comment: ""))
            return
        }
        if isPublishing {
            showToast(message: isEditMode ? BearyRepeatedCopy.saving : BearyRepeatedCopy.publishing)
            return
        }
        guard !isClosing, !isDraftExitSaving, !editOriginFrozen else { return }
        presentLocationPickerSheet()
    }

    // A tap authorizes retrying the original input, never a new GPS fix.
    // Invalid tickets fall through to the existing manual weather picker.
    private func canRetryWeather(_ ticket: WeatherRetryCoordinates) -> Bool {
        switch ticket.source {
        case .ambientGPS: return hasLocationPermission
        case .pickedLocation:
            return weatherCoordinates(of: selectedLocation) ==
                WeatherCoordinates(latitude: ticket.latitude, longitude: ticket.longitude)
        case .ip: return false
        }
    }

    /// 点天气 chip：重试态按存的坐标真重试；其余弹选择器手动选
    /// （识别错可改；自动识别开关在设置里）。
    @objc func didTapWeatherChip() {
        let scope = currentMetadataScope()
        guard acceptsMetadata(scope) else { return }
        if weatherRetryAvailable, let coordinates = weatherRetryCoordinates,
           canRetryWeather(coordinates), weatherRetryScope == scope, scope.diaryDay == scope.today {
            invalidateWeatherRequests()
            // User explicitly retries the current admitted coordinate request.
            fetchWeatherWith(latitude: coordinates.latitude, longitude: coordinates.longitude,
                             source: coordinates.source, scope: scope, generation: weatherFetchGeneration, isAutomatic: false)
            return
        }
        if weatherRetryAvailable {
            invalidateWeatherRequests()
            refreshMetaRow()
        }
        metadataPickerGeneration &+= 1
        let pickerGeneration = metadataPickerGeneration
        let sheet = BearyWeatherPickerSheetViewController(
            clearSkyArtwork: selectedWeather == "night" ? "night" : clearSkyArtwork,
            selectedKey: selectedWeather.map { $0 == "night" ? "sun" : BearyText.weatherStaticKey(for: $0) }) { [weak self] key in
            guard let self = self, self.metadataPickerGeneration == pickerGeneration,
                  self.acceptsMetadata(scope) else { return nil }
            self.metadataPickerGeneration &+= 1
            self.invalidateWeatherRequests()
            self.weatherUserDecided = true
            let afterDismissal = self.applyPickedWeather(key, scope: scope)
            self.weatherIsAutoFilled = false
            self.automaticWeatherCoordinates = nil
            self.selectedTemperature = nil
            self.metadataDidChange(animated: true)
            return afterDismissal
        }
        BearySystemSheet.present(sheet, from: self)
    }

    /// A picked or cleared location retires both a pending GPS/geocode and
    /// the previous coordinates' weather, including an old retry ticket.
    func presentLocationPickerSheet() {
        let scope = currentMetadataScope()
        guard acceptsMetadata(scope) else { return }
        metadataPickerGeneration &+= 1
        let pickerGeneration = metadataPickerGeneration
        BearyLocationPicker.show(from: self, currentLocation: selectedLocation) { [weak self] location in
            guard let self = self, self.metadataPickerGeneration == pickerGeneration,
                  self.acceptsMetadata(scope) else { return }
            self.invalidateMetadataRequests()
            self.locationUserDecided = true
            self.reconcileAutomaticWeather(for: location)
            self.selectedLocation = location
            self.locationIsAutoFilled = false
            self.metadataDidChange(animated: true)
            // The existing selected-coordinate weather path is explicit;
            // it may not silently overwrite a manually chosen weather value.
            if let coordinates = self.weatherCoordinates(of: location) {
                self.refreshWeatherForLocation(latitude: coordinates.latitude, longitude: coordinates.longitude, source: .pickedLocation)
            }
        } onClear: { [weak self] in
            guard let self = self, self.metadataPickerGeneration == pickerGeneration,
                  self.acceptsMetadata(scope) else { return }
            self.invalidateMetadataRequests()
            self.locationUserDecided = true
            self.reconcileAutomaticWeather(for: nil)
            self.selectedLocation = nil
            self.locationIsAutoFilled = false
            self.metadataDidChange(animated: true)
        }
    }

    /// Ambient suggestions belong only to a fresh today's diary. A restored
    /// draft or editing checkpoint is already an explicit recorded document.
    func autoFillWeatherIfNeeded() {
        let scope = currentMetadataScope()
        guard acceptsMetadata(scope), allowsAmbientMetadata else { return }
        autoFillLocationIfNeeded()
        guard allowsAutomaticWeather, !pickedLocationWeatherFetchInFlight,
              manualWeatherRetry == nil,
              !locationUserDecided || selectedLocation != nil else { return }
        // Use the existing cache/TTL rule only for new-document suggestions.
        if selectedWeather == nil, selectedLocation == nil,
           let cached = BearyAPI.cachedWeatherForInstantDisplay(),
           let key = cached.weatherKey {
            selectedWeather = key
            selectedTemperature = cached.temperature
            weatherIsAutoFilled = true
            automaticWeatherCoordinates = nil
            metadataDidChange()
        }
        invalidateWeatherRequests()
        let generation = weatherFetchGeneration
        if let location = selectedLocation, location.hasCoordinates,
           let latitude = location.latitude, let longitude = location.longitude {
            fetchWeatherWith(latitude: latitude, longitude: longitude,
                             source: locationUserDecided ? .pickedLocation : .ambientGPS,
                             scope: scope, generation: generation)
            return
        }
        guard BearyAutoFetch.isLocationEnabled, !locationUserDecided else {
            // A cleared location does not authorize another ambient GPS request.
            if !locationUserDecided {
                fetchWeatherWith(latitude: nil, longitude: nil, source: .ip, scope: scope, generation: generation)
            }
            return
        }
        BearyOneShotLocation.request { [weak self] locationResult in
            DispatchQueue.main.async {
                guard let self = self, self.acceptsWeatherCompletion(scope, generation: generation),
                      self.allowsAmbientMetadata, self.allowsAutomaticWeather,
                      !self.locationUserDecided else { return }
                guard BearyAutoFetch.isLocationEnabled else {
                    self.fetchWeatherWith(latitude: nil, longitude: nil, source: .ip, scope: scope, generation: generation)
                    return
                }
                switch locationResult {
                case .coordinate(let latitude, let longitude, _):
                    self.fetchWeatherWith(latitude: latitude, longitude: longitude, source: .ambientGPS, scope: scope, generation: generation)
                case .denied, .unavailable:
                    self.fetchWeatherWith(latitude: nil, longitude: nil, source: .ip, scope: scope, generation: generation)
                }
            }
        }
    }

    /// The location request and its reverse geocode share one generation.
    /// Weather has its own GPS/IP fallback; a denied precise location never
    /// starts a second competing weather request.
    func autoFillLocationIfNeeded() {
        let scope = currentMetadataScope()
        guard acceptsMetadata(scope), allowsAmbientMetadata, !locationUserDecided,
              selectedLocation == nil, BearyAutoFetch.isLocationEnabled,
              !autoLocationFillInFlight, !autoLocationFillAttempted else { return }
        autoLocationFillAttempted = true
        autoLocationFillInFlight = true
        locationFetchGeneration &+= 1
        let generation = locationFetchGeneration
        BearyOneShotLocation.request(mode: .precise) { [weak self] locationResult in
            DispatchQueue.main.async {
                guard let self = self, self.acceptsLocationCompletion(scope, generation: generation),
                      self.allowsAmbientMetadata, !self.locationUserDecided,
                      self.selectedLocation == nil else { return }
                guard BearyAutoFetch.isLocationEnabled else {
                    self.autoLocationFillInFlight = false
                    return
                }
                switch locationResult {
                case .coordinate(let latitude, let longitude, let accuracy):
                    self.reverseGeocodeAndSetCurrentLocation(latitude: latitude, longitude: longitude,
                        accuracy: accuracy, scope: scope, generation: generation)
                case .denied, .unavailable:
                    self.autoLocationFillInFlight = false
                }
            }
        }
    }

    // An explicit retry reuses the ticket's fix without requesting a new one.
    private var hasLocationPermission: Bool {
        switch CLLocationManager().authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse: return true
        default: return false
        }
    }

    private var allowsAmbientLocation: Bool {
        BearyAutoFetch.isLocationEnabled && hasLocationPermission
    }

    private func canReuseAmbientWeather(latitude: Double, longitude: Double, scope: MetadataScope) -> Bool {
        guard let request = ambientWeather,
              request.scope == scope, request.generation == weatherFetchGeneration,
              BearyAPI.sameWeatherRequestCell(latitude: latitude, longitude: longitude,
                  otherLatitude: request.coordinates.latitude, otherLongitude: request.coordinates.longitude)
        else { return false }
        // Switching off automatic weather must not erase an accepted manual retry.
        guard let fetchedAt = request.fetchedAt else { return allowsAutomaticWeather }
        return weatherIsAutoFilled && automaticWeatherCoordinates == request.coordinates
            && Date().timeIntervalSince(fetchedAt) <= BearyAPI.weatherRecentCacheTTL
    }

    func reverseGeocodeAndSetCurrentLocation(latitude: Double, longitude: Double, accuracy: Double,
                                             scope: MetadataScope, generation: Int) {
        BearyCurrentPlaceResolver.resolve(latitude: latitude, longitude: longitude, accuracy: accuracy) { [weak self] place in
            DispatchQueue.main.async {
                guard let self = self, self.acceptsLocationCompletion(scope, generation: generation),
                      self.allowsAmbientMetadata, !self.locationUserDecided,
                      self.selectedLocation == nil else { return }
                self.autoLocationFillInFlight = false
                guard self.allowsAmbientLocation else {
                    let revoked = !self.hasLocationPermission &&
                        (self.manualWeatherRetry != nil || self.weatherRetryCoordinates?.source == .ambientGPS)
                    if self.ambientWeather != nil || revoked {
                        self.invalidateWeatherRequests()
                        self.refreshMetaRow()
                    }
                    return
                }
                // The place uses these same GPS coordinates. Still reconcile an
                // unproven instant cache sample while the shared request is pending.
                let reuseWeather = self.canReuseAmbientWeather(latitude: latitude, longitude: longitude, scope: scope)
                if let place {
                    if !reuseWeather || self.ambientWeather?.fetchedAt == nil {
                        self.reconcileAutomaticWeather(for: place)
                    }
                    self.selectedLocation = place
                    self.locationIsAutoFilled = true
                    self.metadataDidChange(animated: true)
                }
                if reuseWeather { return }
                // Even when geocoding returns no place, these current GPS
                // coordinates may still provide the weather suggestion.
                // The late ambient address result must not replace an explicit
                // retry of the same coarse weather cell with a new 5s request.
                // A different cell still follows the existing location path.
                if let retry = self.manualWeatherRetry,
                   retry.scope == scope, retry.generation == self.weatherFetchGeneration,
                   BearyAPI.sameWeatherRequestCell(latitude: latitude, longitude: longitude,
                       otherLatitude: retry.coordinates.latitude, otherLongitude: retry.coordinates.longitude) {
                    return
                }
                // The same admitted cell must also keep a retry that is
                // offered but has not yet been tapped. A different cell still
                // retires it, or replaces it with the existing automatic path.
                if self.weatherRetryAvailable, self.weatherRetryScope == scope,
                   let ticket = self.weatherRetryCoordinates, self.canRetryWeather(ticket),
                   BearyAPI.sameWeatherRequestCell(latitude: latitude, longitude: longitude,
                       otherLatitude: ticket.latitude, otherLongitude: ticket.longitude) {
                    return
                }
                if !self.allowsAutomaticWeather,
                   self.manualWeatherRetry != nil || self.weatherRetryCoordinates != nil {
                    self.invalidateWeatherRequests()
                    self.refreshMetaRow()
                    return
                }
                self.refreshWeatherForLocation(latitude: latitude, longitude: longitude, source: .ambientGPS)
            }
        }
    }

    /// A new selected coordinate may refresh suggested (not hand-entered)
    /// weather only for today's diary, using the existing automatic switch.
    func refreshWeatherForLocation(latitude: Double, longitude: Double, source: WeatherSource) {
        let scope = currentMetadataScope()
        guard acceptsMetadata(scope), allowsAutomaticWeather else { return }
        invalidateWeatherRequests()
        let generation = weatherFetchGeneration
        pickedLocationWeatherFetchInFlight = true
        fetchWeatherWith(latitude: latitude, longitude: longitude, source: source, scope: scope, generation: generation)
    }

    /// 引用面板行天气图标全部停播并摘掉（行重渲染／面板关闭时调）。
    func clearQuoteWeatherEmotes() {
        for overlay in quoteWeatherEmoteViews {
            var weatherOverlay: BearyEmoteView? = overlay
            BearyWeatherLottie.stop(overlay: &weatherOverlay)
        }
        quoteWeatherEmoteViews.removeAll()
    }

    func refreshSelectedChips() {
        contentStack.setCustomSpacing(0, after: selectedChipsRow)
        // chip 行显隐改内容栈高，正文高滞留则底部留空（同 refreshQuoteSection）。
        updateTextViewHeight()
    }

    func buildSelectedChipsRow() {
        // 外层竖栈：首行现无 chip（写给已删）；标签行在下方。
        selectedChipsRow.axis = .vertical
        selectedChipsRow.spacing = BearySpace.sm // beary-lint: allow
        selectedChipsRow.alignment = .fill
        selectedChipsRow.translatesAutoresizingMaskIntoConstraints = false
        selectedChipsFirstRow.axis = .horizontal
        selectedChipsFirstRow.spacing = BearySpace.sm // beary-lint: allow
        selectedChipsFirstRow.alignment = .center
        selectedChipsFirstRow.translatesAutoresizingMaskIntoConstraints = false
        selectedChipsRow.addArrangedSubview(selectedChipsFirstRow)
        contentStack.addArrangedSubview(selectedChipsRow)
        contentStack.setCustomSpacing(0, after: selectedChipsRow)
        // 标签完整版（2026-11-18）：标签 chips 横向滚动行（selectedChipsRow 下方），
        // 无标签时隐藏、不占位；chip 点 × 移除该标签（见 refreshTagsRow）。
        tagsScrollView.showsHorizontalScrollIndicator = false
        tagsScrollView.isHidden = true
        tagsScrollView.translatesAutoresizingMaskIntoConstraints = false
        tagsStackView.axis = .horizontal
        tagsStackView.spacing = BearySpace.sm // beary-lint: allow
        tagsStackView.alignment = .center
        tagsStackView.translatesAutoresizingMaskIntoConstraints = false
        tagsScrollView.addSubview(tagsStackView)
        NSLayoutConstraint.activate([
            tagsStackView.topAnchor.constraint(equalTo: tagsScrollView.topAnchor),
            tagsStackView.bottomAnchor.constraint(equalTo: tagsScrollView.bottomAnchor),
            tagsStackView.leadingAnchor.constraint(equalTo: tagsScrollView.leadingAnchor),
            tagsStackView.trailingAnchor.constraint(equalTo: tagsScrollView.trailingAnchor),
            // polish-p2-7：行高 32→44，chip Hit44 热区不再被容器裁掉；
            // stack alignment center，chip 视觉居中不变。
            tagsStackView.heightAnchor.constraint(equalToConstant: 44),
        ])
        tagsScrollView.heightAnchor.constraint(equalToConstant: 44).isActive = true
        contentStack.addArrangedSubview(tagsScrollView)
        contentStack.setCustomSpacing(0, after: tagsScrollView)
    }

    /// C11：删图撤销条（图片条下方）：文案 + 撤销钮；显隐与间距由 refreshImageUndoBar 管。
    func buildImageUndoBar() {
        imageUndoBar.backgroundColor = BearyColors.surface2
        imageUndoBar.layer.cornerRadius = BearyCorners.single
        imageUndoBar.layer.masksToBounds = true
        imageUndoLabel.text = NSLocalizedString("composer.image_deleted", comment: "")
        imageUndoLabel.font = BearyDynamicType.secondaryFont()
        imageUndoLabel.adjustsFontForContentSizeCategory = true
        imageUndoLabel.textColor = BearyColors.ink
        imageUndoButton.setTitle(NSLocalizedString("common.undo", comment: ""), for: .normal)
        imageUndoButton.setTitleColor(BearyColors.ink, for: .normal)
        imageUndoButton.titleLabel?.font = BearyDynamicType.buttonSmallFont()
        imageUndoButton.titleLabel?.adjustsFontForContentSizeCategory = true
        imageUndoButton.contentEdgeInsets = UIEdgeInsets(top: 10, left: 14, bottom: 10, right: 14) // beary-lint: allow
        imageUndoButton.addTarget(self, action: #selector(didTapUndoRemovedImage), for: .touchUpInside)
        imageUndoButton.bearyAddPressFeedback()
        imageUndoBar.translatesAutoresizingMaskIntoConstraints = false
        imageUndoLabel.translatesAutoresizingMaskIntoConstraints = false
        imageUndoButton.translatesAutoresizingMaskIntoConstraints = false
        // 2026-11-27 浮条：撤销条不再进内容栈，改放浮层容器（见 transientBarContainer）。
        transientBarStack.addArrangedSubview(imageUndoBar)
        imageUndoBar.addSubview(imageUndoLabel)
        imageUndoBar.addSubview(imageUndoButton)
        NSLayoutConstraint.activate([
            imageUndoLabel.leadingAnchor.constraint(equalTo: imageUndoBar.leadingAnchor, constant: BearySpace.cardInset),
            imageUndoLabel.topAnchor.constraint(equalTo: imageUndoBar.topAnchor, constant: BearySpace.compactInset),
            imageUndoLabel.bottomAnchor.constraint(equalTo: imageUndoBar.bottomAnchor, constant: -BearySpace.compactInset),
            imageUndoButton.trailingAnchor.constraint(equalTo: imageUndoBar.trailingAnchor, constant: -BearySpace.cardInset),
            imageUndoButton.centerYAnchor.constraint(equalTo: imageUndoBar.centerYAnchor),
            imageUndoButton.leadingAnchor.constraint(greaterThanOrEqualTo: imageUndoLabel.trailingAnchor, constant: 8),
        ])
        imageUndoBar.isHidden = true
    }

    /// 天气取数（地点坐标／GPS／IP 回落三路共用）：成功填类型与气温、刷新底部
    /// 元信息行并保存草稿；失败静默（有坐标时亮重试 chip，见
    /// noteWeatherFetchFailed），不 toast、不编假数据。weatherKey 为 nil 时
    /// 整组不写（旧类型配新气温会存进草稿）。
    private func fetchWeatherWith(latitude: Double?, longitude: Double?, source: WeatherSource,
                                  scope: MetadataScope, generation: Int, isAutomatic: Bool = true) {
        guard acceptsMetadata(scope), scope.diaryDay == scope.today,
              weatherFetchGeneration == generation, !weatherUserDecided,
              !isAutomatic || allowsAutomaticWeather else { return }
        let ambientGPS = source == .ambientGPS
        if isAutomatic && ambientGPS && !allowsAmbientLocation {
            invalidateWeatherRequests()
            refreshMetaRow()
            return
        }
        if ambientGPS, isAutomatic, let latitude, let longitude {
            ambientWeather = (scope, generation, WeatherCoordinates(latitude: latitude, longitude: longitude), nil)
        }
        if !isAutomatic, let latitude, let longitude {
            manualWeatherRetry = (scope, generation, WeatherCoordinates(latitude: latitude, longitude: longitude))
        }
        beginWeatherPlaceholder(generation: generation)
        BearyAPI.shared.fetchLocalWeather(latitude: latitude, longitude: longitude, isAutomatic: isAutomatic) { [weak self] result in // local-first: allow 天气取数复用既有天气接口，自动开关闸在取数层，坐标 0.1°
            DispatchQueue.main.async {
                guard let self = self, self.acceptsWeatherCompletion(scope, generation: generation) else { return }
                if !isAutomatic, self.manualWeatherRetry?.generation != generation { return }
                if ambientGPS && isAutomatic {
                    guard let request = self.ambientWeather, request.generation == generation,
                          request.fetchedAt == nil else { return }
                    self.ambientWeather = nil
                }
                self.manualWeatherRetry = nil
                self.pickedLocationWeatherFetchInFlight = false
                self.endWeatherPlaceholder()
                guard !self.weatherUserDecided, !isAutomatic || self.allowsAutomaticWeather,
                      !ambientGPS || (isAutomatic ? self.allowsAmbientLocation : self.hasLocationPermission) else {
                    self.refreshMetaRow()
                    return
                }
                switch result {
                case .success(let fetched):
                    // 本地化批4支21：缓存天气只在 TTL 内算当前，过期
                    // 绝不写进日记冒充此刻天气（取数层已拦，此处再核）。
                    if fetched.fromCache,
                       Date().timeIntervalSince(fetched.fetchedAt) > BearyAPI.weatherRecentCacheTTL {
                        self.noteWeatherFetchFailed(latitude: latitude, longitude: longitude,
                                                    error: NSError(domain: "BearyWeather", code: -4, userInfo: nil), scope: scope, source: source)
                        return
                    }
                    self.weatherRetryAvailable = false
                    self.weatherRetryCoordinates = nil
                    self.weatherRetryScope = nil
                    guard let key = fetched.weatherKey else {
                        // 代码认不出、气温有效：只展示气温（display-only，不写
                        // selectedWeather 防旧类型配新气温存草稿），不给重试。
                        self.weatherDisplayOnlyTemperature = fetched.temperature
                        self.refreshMetaRow()
                        return
                    }
                    self.weatherDisplayOnlyTemperature = nil
                    let changed = self.selectedWeather != key || self.selectedTemperature != fetched.temperature
                    self.selectedWeather = key
                    self.weatherIsAutoFilled = true
                    if let latitude, let longitude {
                        self.automaticWeatherCoordinates = WeatherCoordinates(latitude: latitude, longitude: longitude)
                        if ambientGPS, let coordinates = self.automaticWeatherCoordinates {
                            self.ambientWeather = (scope, generation, coordinates, fetched.fetchedAt)
                        }
                    } else {
                        self.automaticWeatherCoordinates = nil
                    }
                    self.selectedTemperature = fetched.temperature
                    self.metadataDidChange(weatherFade: changed)
                case .failure(let error):
                    self.noteWeatherFetchFailed(latitude: latitude, longitude: longitude, error: error, scope: scope, source: source)
                }
            }
        }
    }

    /// 天气取数失败：仅网络失败（URLError，取消类除外）且有坐标时亮重试
    /// chip；非 200/字段缺失等非网络失败静默（重试结果一样，不留死路入口）；
    /// 无坐标的 IP 回落失败保持静默。
    private func noteWeatherFetchFailed(latitude: Double?, longitude: Double?, error: Error, scope: MetadataScope, source: WeatherSource) {
        let isNetworkFailure = (error as? URLError).map { $0.code != .cancelled } ?? false
        if isNetworkFailure, source != .ip, let latitude = latitude, let longitude = longitude {
            weatherRetryCoordinates = (latitude: latitude, longitude: longitude, source: source)
            weatherRetryScope = scope
            weatherRetryAvailable = true
        } else {
            weatherRetryAvailable = false
            weatherRetryCoordinates = nil
            weatherRetryScope = nil
        }
        refreshMetaRow()
    }

    // MARK: - 草稿状态

    func showSavingBanner() {
        draftStatusRetryButton.isHidden = true
        draftStatusIcon.image = BearyIconImages.image(named: "icon_refresh", pointSize: 15)
        draftStatusIcon.tintColor = BearyColors.gray
        draftStatusIcon.isHidden = false
        draftStatusLabel.text = NSLocalizedString("repeated.saving", comment: "")
        draftStatusLabel.textColor = BearyColors.deepBlueText
        setDraftStatusBannerVisible(true)
        if draftStatusIcon.layer.animation(forKey: "bearyDraftSavingSpin") == nil {
            BearyIconMotion.startSpin(on: draftStatusIcon, duration: BearyIconMotion.spinDuration, key: "bearyDraftSavingSpin")
        }
    }

    func updateDraftStatusLabel(animated: Bool = false) {
        BearyIconMotion.stopSpin(on: draftStatusIcon, key: "bearyDraftSavingSpin")
        guard !isEditMode, let level = draftStatusLevel else {
            setDraftStatusBannerVisible(false)
            return
        }
        // 文字落盘失败才重试保存。未处理完的图片仍从原图入口重试。
        draftStatusRetryButton.isHidden = level != 0
        draftStatusIcon.isHidden = level != 2
        draftStatusIcon.image = BearyIconImages.image(named: "icon_check", pointSize: 15)
        draftStatusIcon.tintColor = BearyColors.blue
        if level == 2 {
            draftStatusLabel.text = NSLocalizedString("composer.voice.saved", comment: "")
        } else if level == 1 {
            draftStatusLabel.text = NSLocalizedString("composer.draft_saved_image_uploading", comment: "")
        } else {
            draftStatusLabel.text = NSLocalizedString("composer.draft_save_failed", comment: "")
        }
        draftStatusLabel.textColor = level == 0 ? BearyColors.destructiveText : BearyColors.deepBlueText
        setDraftStatusBannerVisible(true)
        if animated && BearyMotion.animated(true) {
            if level == 2 { draftStatusIcon.alpha = 0 }
            draftStatusLabel.alpha = 0
            UIView.animate(withDuration: BearyMotion.micro, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut], animations: {
                self.draftStatusIcon.alpha = 1
                self.draftStatusLabel.alpha = 1
            })
        }
    }

    /// 仅切换上方锚点。隐藏的横栈不参与量高，也不把子控件压成零高。
    func setDraftStatusBannerVisible(_ visible: Bool) {
        if draftStatusBanner.isHidden == visible {
            draftStatusBanner.isHidden = !visible
            if visible {
                toolbarToolRowTopToSeparatorConstraint?.isActive = false
                toolbarToolRowTopToBannerConstraint?.isActive = true
            } else {
                toolbarToolRowTopToBannerConstraint?.isActive = false
                toolbarToolRowTopToSeparatorConstraint?.isActive = true
            }
        }
        updatePreferredContentSize()
    }

    /// 只重跑已有的写盘流程，不关闭编辑器。
    @objc func didTapDraftStatusRetry() {
        saveDraftNow()
    }

    // MARK: - 打 # 浮最近标签（2026-12-15 Li 定）

    /// 浮条搭建：进 transientBarStack（工具栏上方浮层，与删图撤销条同栈），
    /// 已有标签横滚，触控高 44。新建建议独立成行，初始隐藏。
    func buildTagHashBar() {
        tagHashBar.backgroundColor = BearyColors.surface2
        tagHashBar.layer.cornerRadius = BearyCorners.single
        tagHashBar.layer.masksToBounds = true
        tagHashBar.translatesAutoresizingMaskIntoConstraints = false
        let minimumHeight = tagHashBar.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        minimumHeight.priority = UILayoutPriority(rawValue: 999)
        minimumHeight.isActive = true
        tagHashScrollView.showsHorizontalScrollIndicator = false
        tagHashScrollView.translatesAutoresizingMaskIntoConstraints = false
        tagHashStackView.axis = .horizontal
        tagHashStackView.spacing = BearySpace.sm // beary-lint: allow
        tagHashStackView.alignment = .center
        tagHashStackView.translatesAutoresizingMaskIntoConstraints = false
        tagHashBar.addSubview(tagHashScrollView)
        tagHashScrollView.addSubview(tagHashStackView)
        NSLayoutConstraint.activate([
            tagHashScrollView.topAnchor.constraint(equalTo: tagHashBar.topAnchor),
            tagHashScrollView.heightAnchor.constraint(equalToConstant: 44),
            tagHashScrollView.leadingAnchor.constraint(equalTo: tagHashBar.leadingAnchor, constant: BearySpace.md),
            tagHashScrollView.trailingAnchor.constraint(equalTo: tagHashBar.trailingAnchor, constant: -BearySpace.md),
            tagHashStackView.topAnchor.constraint(equalTo: tagHashScrollView.topAnchor),
            tagHashStackView.bottomAnchor.constraint(equalTo: tagHashScrollView.bottomAnchor),
            tagHashStackView.leadingAnchor.constraint(equalTo: tagHashScrollView.leadingAnchor),
            tagHashStackView.trailingAnchor.constraint(equalTo: tagHashScrollView.trailingAnchor),
            tagHashStackView.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
        tagHashBar.isHidden = true
        transientBarStack.addArrangedSubview(tagHashBar)
        buildMentionBar()
    }

    /// 已知标签只取本地可见日记，按首现序去重。云端未完整同步时不推断未知标签。
    /// 本地读盘走后台队列，回主线程合并，不挡编辑器打开。
    private var tagNamesOriginIsCurrent: Bool {
        editDocumentClearIsCurrent
            && composerOriginAccountId == BearyBookmarkStore.currentOwner().accountId
            && videoPreviewOriginSession == SessionManager.shared.currentSessionGeneration
            && videoPreviewOriginAuthEpoch == SessionManager.shared.currentAuthEpoch
    }

    @objc func retireKnownTagNames() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.retireKnownTagNames() }
            return
        }
        knownTagLoadGeneration += 1
        knownTagLoading = false
        knownTagNames = []
        knownTagProof = nil
        knownTagSourceComplete = false
        hideTagHashBar()
    }

    private var hasCurrentTagSource: Bool {
        tagNamesOriginIsCurrent && knownTagProof?.current() == true
    }

    private var currentKnownTagNames: [String] {
        hasCurrentTagSource ? knownTagNames : []
    }

    func loadKnownTagNames() {
        guard tagNamesOriginIsCurrent, !knownTagLoading,
              let proof = BearyEntrySyncStore.RowSnapshot.capture() else { return }
        let owner = BearyBookmarkStore.currentOwner()
        knownTagLoadGeneration += 1
        let generation = knownTagLoadGeneration
        knownTagLoading = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let projection = BearyTagStats.strictProjection(accountId: owner.accountId, proof: proof)
            var names: [String] = []
            var seen = Set<String>()
            for entry in projection?.entries ?? [] {
                for tag in entry.tags ?? [] where !tag.isEmpty {
                    if seen.insert(BearyTagPath.key(tag)).inserted { names.append(tag) }
                }
            }
            DispatchQueue.main.async {
                guard let self, generation == self.knownTagLoadGeneration else { return }
                self.knownTagLoading = false
                guard self.tagNamesOriginIsCurrent, BearyBookmarkStore.currentOwner() == owner,
                      projection != nil, proof.current() else { return }
                self.knownTagNames = names
                self.knownTagProof = proof
                self.knownTagSourceComplete = projection?.complete == true
                if self.textView.isFirstResponder { self.updateTagHashBar() }
            }
        }
    }

    /// 正文变化入口（textViewDidChange 调）：拼音组合中冻结（不更新浮条、
    /// 不重算，选词空格不关条）；落字后更新浮条并派生 token 标签。
    func handleTagHashTextChange() {
        guard textView.markedTextRange == nil else { hideTagHashBar(); return }
        updateMentionBar()
        // 提交重算时机：光标前一字是空白/标点（刚打完定界），或正文里
        // 已无任何 #token（整 token 删掉）；其余只加不解绑，删半个字
        // 不立即解绑。失焦提交在 textViewDidEndEditing。
        let body = textView.attributedText?.string ?? ""
        let ns = body as NSString
        let cursor = min(max(textView.selectedRange.location, 0), ns.length)
        var commit = false
        if cursor > 0 {
            let prev = ns.substring(with: NSRange(location: cursor - 1, length: 1))
            if prev.rangeOfCharacter(from: .whitespacesAndNewlines) != nil
                || prev.rangeOfCharacter(from: .punctuationCharacters) != nil {
                commit = true
            }
        }
        if let query = currentTagHashQuery(), query.text.contains("/") || query.text.contains("／") {
            // A pending path may invalidate a formerly complete parent/child.
            // Reconcile the derived set now, not only after blur.
            commit = true
        }
        // 删除缩短不自动选上（删 #工作 成 #工 不切绑）；提交解绑照常。
        let shrank = ns.length < lastTagHashBodyLength
        lastTagHashBodyLength = ns.length
        if commit || !shrank || !hashTokenTagKeys.isEmpty {
            // Body, selection, known names and RowSnapshot are main-actor
            // state. Only the source's validity can change during this scan.
            let useKnown = !knownTagNames.isEmpty && hasCurrentTagSource
            let candidates = useKnown ? knownTagNames + selectedTags : selectedTags
            var derived = BearyTagPath.tokenRanges(body: body, candidates: candidates)
            if !knownTagNames.isEmpty, useKnown != hasCurrentTagSource {
                derived = hashTokenRanges(in: body)
            }
            if derived.isEmpty, !hashTokenTagKeys.isEmpty { commit = true }
            if commit || !shrank { applyHashTokenTags(derived, commit: commit) }
        }
        updateTagHashBar()
    }

    /// 浮条显隐与内容：光标在 #查询段内（# 在行首或空白后、段内无
    /// 空白/标点、长 ≤20）。未知完整键提供显式新建，前缀匹配保持原序，
    /// 至多 5 枚。完整打出已有标签名即自动选上并收条（Li 定）。
    func updateTagHashBar() {
        guard acceptsTagEdit, textView.isFirstResponder, let query = currentTagHashQuery() else {
            hideTagHashBar()
            return
        }
        if knownTagProof?.current() != true { loadKnownTagNames() }
        let names = currentKnownTagNames
        clearTagCreationRow()
        let q = query.text.lowercased()
        if !q.isEmpty, names.contains(where: { $0.lowercased() == q }) {
            hideTagHashBar()
            return
        }
        let matches = names
            .filter { q.isEmpty || $0.lowercased().hasPrefix(q) }
            .prefix(5)
        let unknown = unknownTagAtCaret()
        guard !matches.isEmpty else {
            if let candidate = unknown {
                showTagCreationRow(candidate, range: query.range)
                return
            }
            hideTagHashBar()
            return
        }
        tagHashQueryRange = query.range
        for sub in tagHashStackView.arrangedSubviews {
            tagHashStackView.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }
        for name in matches {
            let chip = BearyHit44Button(type: .system)
            BearyPillButton.configureDisplay(chip)
            chip.setTitle(name, for: .normal)
            chip.setTitleColor(BearyColors.ink, for: .normal)
            chip.accessibilityLabel = name
            chip.tag = names.firstIndex(of: name) ?? 0
            chip.addTarget(self, action: #selector(didTapTagHashChip(_:)), for: .touchUpInside)
            chip.bearyAddPressFeedback()
            chip.translatesAutoresizingMaskIntoConstraints = false
            chip.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            tagHashStackView.addArrangedSubview(chip)
        }
        if let unknown {
            showTagCreationRow(unknown, range: query.range, keepingMatches: true)
        } else if tagHashBar.isHidden {
            tagHashBar.isHidden = false
            refreshTransientBarContainer()
        }
    }

    private var canIdentifyUnknownTag: Bool {
        guard acceptsTagEdit, knownTagProof?.current() == true, !knownTagLoading else { return false }
        guard let uid = SessionManager.shared.currentUser?.id else { return true }
        return knownTagSourceComplete || !BearySyncRouter.allowsBearyServerSync(accountId: uid)
    }

    private func unknownTagAtCaret() -> String? {
        BearyTagPath.creationQuery(body: textView.textStorage.string, selection: textView.selectedRange,
                                   marked: textView.markedTextRange != nil, authoritative: canIdentifyUnknownTag,
                                   known: knownTagNames, selected: selectedTags)
    }

    private func clearTagCreationRow() {
        guard let row = tagCreationRow else { return }
        row.removeFromSuperview()
        tagCreationRow = nil
        tagHashScrollView.isHidden = false
        tagHashBar.backgroundColor = BearyColors.surface2
    }

    private func showTagCreationRow(_ candidate: String, range: NSRange, keepingMatches: Bool = false) {
        let path = BearyTagPath.components(candidate)
        let name = UILabel()
        name.text = "#" + (path.map { $0.parent + " / " + $0.child } ?? candidate)
        name.font = UIFont.preferredFont(forTextStyle: .headline)
        name.textColor = BearyColors.ink
        name.lineBreakMode = .byTruncatingMiddle
        let hint = UILabel()
        hint.text = NSLocalizedString("tag.not_created", comment: "")
        hint.font = BearyDynamicType.secondaryFont()
        hint.textColor = BearyColors.gray
        for label in [name, hint] { label.adjustsFontForContentSizeCategory = true }
        let labels = UIStackView(arrangedSubviews: [name, hint])
        labels.axis = .vertical
        let button = BearyHit44Button(type: .system)
        let action = NSLocalizedString(path == nil ? "tag.create" : "tag.create_child", comment: "")
        button.setTitle("＋ " + action, for: .normal)
        button.setTitleColor(BearyColors.ink, for: .normal)
        button.titleLabel?.font = UIFont.preferredFont(forTextStyle: .headline)
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.accessibilityLabel = action + " " + candidate
        button.setContentCompressionResistancePriority(UILayoutPriority(rawValue: 751), for: .horizontal)
        let row = UIStackView(arrangedSubviews: [labels, button])
        row.axis = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? .vertical : .horizontal
        row.alignment = .center
        row.isLayoutMarginsRelativeArrangement = true
        row.layoutMargins = UIEdgeInsets(top: 8, left: 16, bottom: 8, right: 16)
        row.spacing = BearySpace.sm
        row.backgroundColor = BearyColors.sheetBackground
        row.layer.cornerRadius = BearyCorners.single - 1
        row.translatesAutoresizingMaskIntoConstraints = false
        let revision = editorEditVersion
        let generation = knownTagLoadGeneration
        let presentation = realtimePresentation
        button.addAction(UIAction { [weak self, weak row] _ in
            guard let self, let row, row === self.tagCreationRow, self.textView.isFirstResponder,
                  self.editorEditVersion == revision, self.knownTagLoadGeneration == generation,
                  self.realtimePresentation == presentation, self.currentTagHashQuery()?.range == range,
                  self.unknownTagAtCaret()?.utf8.elementsEqual(candidate.utf8) == true else { return }
            self.hideTagHashBar()
            self.presentTagPicker(suggestion: candidate)
        }, for: .touchUpInside)
        tagHashQueryRange = range
        tagCreationRow = row
        tagHashScrollView.isHidden = !keepingMatches
        tagHashBar.backgroundColor = keepingMatches ? BearyColors.surface2 : BearyColors.line
        tagHashBar.addSubview(row)
        tagHashBar.isHidden = false
        NSLayoutConstraint.activate([
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
            row.leadingAnchor.constraint(equalTo: tagHashBar.leadingAnchor, constant: 1),
            row.trailingAnchor.constraint(equalTo: tagHashBar.trailingAnchor, constant: -1),
            row.topAnchor.constraint(equalTo: tagHashBar.topAnchor, constant: keepingMatches ? 45 : 1),
            row.bottomAnchor.constraint(equalTo: tagHashBar.bottomAnchor, constant: -1)
        ])
        refreshTransientBarContainer()
    }

    func hideTagHashBar() {
        clearTagCreationRow()
        tagHashQueryRange = nil
        guard !tagHashBar.isHidden else { return }
        tagHashBar.isHidden = true
        refreshTransientBarContainer()
    }

    /// 点 chip：#查询段整段替换为 #标签名（中文后不强加空格，光标停
    /// 标签尾）；走 insertText 合并为一次 Undo，并触发 textViewDidChange
    /// 派生关联。替换前重核查询段仍对得上正文，防浮条过期误替换。
    @objc func didTapTagHashChip(_ sender: UIButton) {
        let names = currentKnownTagNames
        guard textView.markedTextRange == nil,
              !tagHashScrollView.isHidden, sender.superview === tagHashStackView,
              names.indices.contains(sender.tag),
              let range = tagHashQueryRange,
              currentTagHashQuery()?.range == range else { return }
        let name = names[sender.tag]
        guard sender.currentTitle == name else { hideTagHashBar(); return }
        let ns = (textView.attributedText?.string ?? "") as NSString
        guard range.location >= 0, range.location + range.length <= ns.length,
              ns.substring(with: NSRange(location: range.location, length: 1)) == "#" else {
            hideTagHashBar()
            return
        }
        hideTagHashBar()
        textView.becomeFirstResponder()
        textView.selectedRange = range
        textView.insertText("#\(name)")
    }

    /// 标签浮条回车选第一条：浮条开着且有 chip 时按第一枚 chip
    /// 的点按路径选中，返回 true 表示回车已消费（不插换行）；
    /// 组词中／浮条关着返回 false，回车照常。
    func handleTagHashReturnKey() -> Bool {
        guard !tagHashScrollView.isHidden, textView.markedTextRange == nil, !tagHashBar.isHidden,
              let first = tagHashStackView.arrangedSubviews.first as? UIButton else {
            return false
        }
        didTapTagHashChip(first)
        return true
    }

    /// 光标当前 #查询段：从光标往回找 #，段内不许有空白/标点/附件占位，
    /// # 须在行首或空白后；查询长（# 后字数）≤20（标签上限）。
    func currentTagHashQuery() -> (range: NSRange, text: String)? {
        BearyTagPath.editingQuery(body: textView.attributedText?.string ?? "", selection: textView.selectedRange)
    }

    /// 正文全部 #token 段（# 在行首或空白后、后跟已知标签名最长匹配）：
    /// 返回 (标签名, token 段含 #)。标点/空白/文末定界，中文紧跟靠
    /// 最长匹配定界（#旅行记事 里已知 旅行 即认旅行）。
    func hashTokenRanges(in body: String) -> [(name: String, range: NSRange)] {
        BearyTagPath.tokenRanges(body: body, candidates: currentKnownTagNames + selectedTags)
    }

    /// token 派生重算：派生集 = 正文 token 标签（去重，重复出现删一
    /// 不解绑）。非提交只加（完整打出即选上）；提交时解绑已消失的
    /// token 标签，存量/选择器标签（不在 token 集里）不动。
    func recomputeHashTokenTags(commit: Bool) {
        let body = textView.attributedText?.string ?? ""
        applyHashTokenTags(hashTokenRanges(in: body), commit: commit)
    }

    private func applyHashTokenTags(_ derived: [(name: String, range: NSRange)], commit: Bool) {
        var derivedKeys = Set<String>()
        var derivedNames: [String] = []
        for token in derived where derivedKeys.insert(token.name.lowercased()).inserted {
            derivedNames.append(token.name)
        }
        var next = selectedTags
        if commit {
            next.removeAll { hashTokenTagKeys.contains($0.lowercased()) && !derivedKeys.contains($0.lowercased()) }
            hashTokenTagKeys = derivedKeys
        } else {
            hashTokenTagKeys.formUnion(derivedKeys)
        }
        for name in derivedNames where !next.contains(where: { $0.lowercased() == name.lowercased() }) {
            next.append(name)
        }
        guard next != selectedTags else { return }
        selectedTags = next
        refreshTagsRow()
        updatePublishState()
    }

    /// 选择器删除标签时同步删正文 token：整 token 连同其后一个空格
    /// 一并删（重复出现全删）；走 attributedText 重建保留附件与样式，
    /// 光标按删除量前移夹定。无 token 时不动正文。
    func removeHashTokens(forTags removed: [String]) {
        guard !removed.isEmpty else { return }
        // Writing Tools 会话中不整篇重建正文：记待删、会话结束补做
        // （与远端回填/深浅重建同一延后队列）。
        guard !writingToolsSessionActive else {
            pendingRemovedHashTags.append(contentsOf: removed)
            return
        }
        let removedKeys = Set(removed.map { $0.lowercased() })
        let body = textView.attributedText?.string ?? ""
        let tokens = hashTokenRanges(in: body).filter { removedKeys.contains($0.name.lowercased()) }
        guard !tokens.isEmpty, let attributed = textView.attributedText else { return }
        let ns = body as NSString
        var ranges = tokens.map { $0.range }
        for index in ranges.indices {
            let end = ranges[index].location + ranges[index].length
            if end < ns.length, ns.substring(with: NSRange(location: end, length: 1)) == " " {
                ranges[index].length += 1
            }
        }
        let mutable = NSMutableAttributedString(attributedString: attributed)
        var cursor = textView.selectedRange.location
        for range in ranges.sorted(by: { $0.location > $1.location }) {
            mutable.deleteCharacters(in: range)
            if cursor > range.location { cursor = max(range.location, cursor - range.length) }
        }
        installFormattedBody(mutable, font: effectiveBodyFont)
        textView.selectedRange = NSRange(location: min(cursor, mutable.length), length: 0)
        hashTokenTagKeys.subtract(removedKeys)
        editorEditVersion += 1
        scheduleDraftSave()
    }

    /// 正文失焦：收浮条并提交重算（删半个字在此刻定局解绑）。
    func textViewDidEndEditing(_ textView: UITextView) {
        guard textView === self.textView else { return }
        self.textView.fusion.cancel()
        if textView.markedTextRange != nil { textView.unmarkText() }
        hideTagHashBar()
        if !presentingTagSuggestion { recomputeHashTokenTags(commit: true) }
    }
}

// MARK: - 天气选择器（2026-12-16 Li 定：点天气弹弹窗手动选，自动识别在设置里）

/// 3×3 官方 icon_wx_* 网格＋底部「清除天气」；选中墨边＋对勾，点选即落定收起。
/// 图标整组轻动态（填色描边同变换）：幅度克制，减动效静态，离屏即停。
final class BearyWeatherPickerSheetViewController: UIViewController, BearySystemSheetSizing {
    private let selectedKey: String?
    private let onPick: (String?) -> (() -> Void)?
    private let order = ["sun", "cloud", "cloudy", "rain", "snow", "fog", "thunder", "wind"]
    private var iconViews: [(key: String, view: UIImageView)] = []
    private var lottieOverlays: [String: BearyEmoteView] = [:]
    private let titleLabel = UILabel()

    private let clearSkyArtwork: String

    init(clearSkyArtwork: String, selectedKey: String?, onPick: @escaping (String?) -> (() -> Void)?) {
        self.clearSkyArtwork = clearSkyArtwork
        self.selectedKey = selectedKey
        self.onPick = onPick
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(reduceMotionChanged),
            name: UIAccessibility.reduceMotionStatusDidChangeNotification,
            object: nil
        )
        BearySheetChrome.applyTopCorners(to: view)
        let title = titleLabel
        title.translatesAutoresizingMaskIntoConstraints = false
        title.text = NSLocalizedString("composer.weather_picker_title", comment: "")
        BearySheetChrome.configureTitle(title)
        let viewport = UIScrollView()
        viewport.translatesAutoresizingMaskIntoConstraints = false
        viewport.contentInsetAdjustmentBehavior = .never
        viewport.delaysContentTouches = false
        view.addSubview(viewport)
        let content = UIView()
        content.translatesAutoresizingMaskIntoConstraints = false
        viewport.addSubview(content)
        NSLayoutConstraint.activate([
            viewport.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            viewport.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            viewport.topAnchor.constraint(equalTo: view.topAnchor),
            viewport.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            content.topAnchor.constraint(equalTo: viewport.contentLayoutGuide.topAnchor),
            content.leadingAnchor.constraint(equalTo: viewport.contentLayoutGuide.leadingAnchor),
            content.bottomAnchor.constraint(equalTo: viewport.contentLayoutGuide.bottomAnchor),
            content.trailingAnchor.constraint(equalTo: viewport.contentLayoutGuide.trailingAnchor),
            content.widthAnchor.constraint(equalTo: viewport.frameLayoutGuide.widthAnchor),
        ])
        content.addSubview(title)

        let grid = UIStackView()
        grid.axis = .vertical
        grid.spacing = BearySpace.sm
        // 三行等高：量高有余量时均摊到行，不堆进标题与网格之间成空块
        // （2026-12-17 Li 真机：标题下空一大截）。
        grid.distribution = .fillEqually
        grid.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(grid)
        for row in 0..<3 {
            let rowStack = UIStackView()
            rowStack.axis = .horizontal
            rowStack.spacing = BearySpace.sm
            rowStack.distribution = .fillEqually
            for col in 0..<3 {
                let index = row * 3 + col
                rowStack.addArrangedSubview(index < order.count ? makeCell(key: order[index]) : UIView())
            }
            grid.addArrangedSubview(rowStack)
        }

        let clear = UIButton(type: .system)
        clear.translatesAutoresizingMaskIntoConstraints = false
        clear.setTitle(NSLocalizedString("composer.weather_clear", comment: ""), for: .normal)
        clear.setTitleColor(BearyColors.destructiveText, for: .normal)
        clear.titleLabel?.font = BearyDynamicType.secondaryFont()
        clear.titleLabel?.adjustsFontForContentSizeCategory = true
        clear.contentHorizontalAlignment = .leading
        clear.backgroundColor = BearyColors.surface2
        clear.layer.cornerRadius = BearyCorners.single
        clear.contentEdgeInsets = UIEdgeInsets(top: 0, left: BearySpace.lg, bottom: 0, right: BearySpace.lg)
        clear.addTarget(self, action: #selector(clearTapped), for: .touchUpInside)
        clear.titleLabel?.numberOfLines = 0
        clear.bearyAddPressFeedback()
        content.addSubview(clear)

        NSLayoutConstraint.activate([
            // 顶距走全站标题口径（抓手区＋lg），不锚安全区：安全区顶随
            // 呈现状态变，量高公式对不上就会多出空块。
            title.topAnchor.constraint(equalTo: content.topAnchor, constant: BearySheetChrome.titleTopInset),
            title.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: BearySpace.lg),
            title.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -BearySpace.lg),
            grid.topAnchor.constraint(equalTo: title.bottomAnchor, constant: BearySpace.lg),
            grid.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: BearySpace.lg),
            grid.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -BearySpace.lg),
            clear.topAnchor.constraint(equalTo: grid.bottomAnchor, constant: BearySpace.lg),
            clear.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: BearySpace.lg),
            clear.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -BearySpace.lg),
            clear.heightAnchor.constraint(greaterThanOrEqualToConstant: BearySheetChrome.listRowMinHeight),
            clear.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -BearySpace.lg),
        ])
    }

    private func makeCell(key: String) -> UIButton {
        let button = UIButton(type: .system)
        button.backgroundColor = BearyColors.surface2
        button.layer.cornerRadius = BearyCorners.single
        button.tintColor = BearyColors.ink
        // UI 审查二轮 A8：原 titleEdgeInsets 上 44/左 -28＋imageEdgeInsets
        // 上 -20 的固定偏移排版，大字号下名称被顶出格外。改图标＋名称
        // 竖栈按 intrinsic 排版，格高改最小 84 随字长高；栈顶距 18、
        // 图标名称间距 9 即原 edgeInsets 折算位置（图标顶 18、名称顶约
        // 55），默认字号视觉不变。
        let iconView = UIImageView(image: BearyWeatherLottie.image(key == "sun" ? clearSkyArtwork : key, pointSize: 28))
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.tintColor = BearyColors.ink
        iconView.contentMode = .scaleAspectFit
        iconViews.append((key: key, view: iconView))
        let nameLabel = UILabel()
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.text = BearyText.weatherNames[key]
        nameLabel.textColor = BearyColors.ink
        nameLabel.font = BearyDynamicType.secondaryFont()
        nameLabel.adjustsFontForContentSizeCategory = true
        nameLabel.textAlignment = .center
        nameLabel.numberOfLines = 0
        let contentStack = UIStackView(arrangedSubviews: [iconView, nameLabel])
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.axis = .vertical
        contentStack.spacing = 9 // beary-lint: allow（原 edgeInsets 折算的图标名称间距）
        contentStack.alignment = .center
        contentStack.isUserInteractionEnabled = false
        button.addSubview(contentStack)
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 28),
            iconView.heightAnchor.constraint(equalToConstant: 28),
            // 栈撑满格宽再 alignment .center：图标与名称都按格宽居中。
            // 只锚 centerX 时栈宽随最宽子视图走，图标中心会偏离格中心
            // （2026-12-17 Li 真机：九个天气图标全偏左约 7pt）。
            contentStack.leadingAnchor.constraint(equalTo: button.leadingAnchor, constant: BearySpace.xs),
            contentStack.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -BearySpace.xs),
            contentStack.topAnchor.constraint(equalTo: button.topAnchor, constant: 18),
            contentStack.bottomAnchor.constraint(lessThanOrEqualTo: button.bottomAnchor, constant: -BearySpace.sm),
        ])
        button.accessibilityLabel = BearyText.weatherNames[key]
        if key == selectedKey {
            button.layer.borderWidth = 1.5
            button.layer.bearyDynamicBorderColor = BearyColors.ink
            button.accessibilityTraits = [.button, .selected]
            let check = UIImageView(image: BearyIconImages.image(named: "icon_check", pointSize: 16))
            check.tintColor = BearyColors.ink
            check.translatesAutoresizingMaskIntoConstraints = false
            button.addSubview(check)
            NSLayoutConstraint.activate([
                check.topAnchor.constraint(equalTo: button.topAnchor, constant: BearySpace.sm),
                check.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -BearySpace.sm),
            ])
        }
        button.tag = order.firstIndex(of: key) ?? 0
        button.addTarget(self, action: #selector(cellTapped(_:)), for: .touchUpInside)
        button.bearyAddPressFeedback()
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 84).isActive = true
        return button
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        startIconAnimations()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopIconAnimations()
    }

    @objc private func reduceMotionChanged() {
        if UIAccessibility.isReduceMotionEnabled {
            stopIconAnimations()
        } else if viewIfLoaded?.window != nil {
            startIconAnimations()
        }
    }

    private func stopIconAnimations() {
        for key in Array(lottieOverlays.keys) {
            var overlay = lottieOverlays[key]
            BearyWeatherLottie.stop(overlay: &overlay)
            lottieOverlays[key] = nil
        }
    }

    /// 用现成 LottieWeather 动态版（明暗两份，卡片/详情同款播放组件），
    /// 不再整图变换。只播选中格、其余静帧（费电与注意力，2026-12-18
    /// 动效审查定）；减动效不播、静态 icon_wx_* 兜底。
    private func startIconAnimations() {
        stopIconAnimations()
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        for entry in iconViews where entry.key == selectedKey {
            var overlay: BearyEmoteView?
            BearyWeatherLottie.play(weatherKey: entry.key == "sun" ? clearSkyArtwork : entry.key, iconView: entry.view, overlay: &overlay)
            lottieOverlays[entry.key] = overlay
        }
    }

    /// 关闭门控：正常走系统 sheet 动画；减动效时短淡出再无动画关闭，
    /// 不滑动、也不硬切。
    private func dismissPicker(_ completion: (() -> Void)?) {
        guard UIAccessibility.isReduceMotionEnabled else {
            dismiss(animated: BearyMotion.animated(true), completion: completion)
            return
        }
        UIView.animate(withDuration: BearyMotion.micro, delay: 0,
                       options: [BearyMotion.easeIn, .beginFromCurrentState],
                       animations: { self.view.alpha = 0 },
                       completion: { _ in self.dismiss(animated: false, completion: completion) })
    }

    @objc private func cellTapped(_ sender: UIButton) {
        dismissPicker(onPick(order[sender.tag]))
    }

    @objc private func clearTapped() {
        dismissPicker(onPick(nil))
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // 进窗口后以 extra=0 重算、读真实安全区封顶并刷新 detent
        // （2026-12-20 全 App 修：此前只在 present 前量一次，进窗口
        // 安全区变化不跟，压区未生效时网格行被均摊拉高）。
        updatePreferredContentSize(extraBottomInset: 0)
    }

    func updatePreferredContentSize(extraBottomInset: CGFloat) {
        // 按约束链实算内容高，不再写死 480：旧值比内容高约 70pt，
        // 多出的高度全堆进标题与网格之间（2026-12-17 Li 真机上半空
        // 一大截）。格高＝最小 84 与「顶距 18＋图标 28＋间距 9＋名称
        // 行高＋底距 sm」取大，大字号随名称长高。段距合成走一处，
        // 回落宽统一 sheetWidth（原手写 390）。
        let titleHeight = ceil(titleLabel.intrinsicContentSize.height)
        let nameHeight = ceil(BearyDynamicType.secondaryFont().lineHeight)
        let cellHeight = max(84, 18 + 28 + 9 + nameHeight + BearySpace.sm)
        let gridHeight = cellHeight * 3 + BearySpace.sm * 2
        BearySystemSheet.applyComposedContentSize(
            for: self,
            fittingHeights: [titleHeight + gridHeight],
            bottomPadding: BearySheetChrome.titleTopInset + BearySpace.lg
                + BearySpace.lg + BearySheetChrome.listRowMinHeight + BearySpace.lg,
            extraBottomInset: extraBottomInset
        )
    }
}

extension BearyComposerViewController {
    // MARK: - 输入 @ 浮人物选择（2026-12-23 Li 定）

    func buildMentionBar() {
        mentionBar.backgroundColor = BearyColors.surface2
        mentionBar.layer.cornerRadius = BearyCorners.single
        mentionBar.layer.masksToBounds = true
        mentionBar.translatesAutoresizingMaskIntoConstraints = false
        mentionBar.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        mentionScrollView.showsHorizontalScrollIndicator = false
        mentionScrollView.translatesAutoresizingMaskIntoConstraints = false
        mentionStackView.axis = .horizontal
        mentionStackView.spacing = BearySpace.sm // beary-lint: allow
        mentionStackView.alignment = .center
        mentionStackView.translatesAutoresizingMaskIntoConstraints = false
        mentionBar.addSubview(mentionScrollView)
        mentionScrollView.addSubview(mentionStackView)
        NSLayoutConstraint.activate([
            mentionScrollView.topAnchor.constraint(equalTo: mentionBar.topAnchor),
            mentionScrollView.bottomAnchor.constraint(equalTo: mentionBar.bottomAnchor),
            mentionScrollView.leadingAnchor.constraint(equalTo: mentionBar.leadingAnchor, constant: BearySpace.md),
            mentionScrollView.trailingAnchor.constraint(equalTo: mentionBar.trailingAnchor, constant: -BearySpace.md),
            mentionStackView.topAnchor.constraint(equalTo: mentionScrollView.topAnchor),
            mentionStackView.bottomAnchor.constraint(equalTo: mentionScrollView.bottomAnchor),
            mentionStackView.leadingAnchor.constraint(equalTo: mentionScrollView.leadingAnchor),
            mentionStackView.trailingAnchor.constraint(equalTo: mentionScrollView.trailingAnchor),
            mentionStackView.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
        mentionBar.isHidden = true
        transientBarStack.addArrangedSubview(mentionBar)
    }

    func currentMentionQuery() -> (range: NSRange, text: String)? {
        let ns = (textView.attributedText?.string ?? "") as NSString
        let cursor = min(max(textView.selectedRange.location, 0), ns.length)
        guard textView.selectedRange.length == 0, cursor > 0 else { return nil }
        var i = cursor - 1
        while i >= 0, cursor - i <= 21 {
            let ch = ns.substring(with: NSRange(location: i, length: 1))
            if ch == "@" {
                if i > 0 {
                    let before = ns.substring(with: NSRange(location: i - 1, length: 1))
                    guard before.rangeOfCharacter(from: .whitespacesAndNewlines) != nil else { return nil }
                }
                return (NSRange(location: i, length: cursor - i),
                        ns.substring(with: NSRange(location: i + 1, length: cursor - i - 1)))
            }
            if ch.rangeOfCharacter(from: .whitespacesAndNewlines) != nil
                || ch.rangeOfCharacter(from: .punctuationCharacters) != nil
                || ch == "\u{FFFC}" {
                return nil
            }
            i -= 1
        }
        return nil
    }

    // These epochs were captured when this composer opened. Never acquire
    // a fresh People edit for an old document after re-login or clear.
    private var mentionOriginIsCurrent: Bool {
        editDocumentClearIsCurrent
            && videoPreviewOriginSession == SessionManager.shared.currentSessionGeneration
            && videoPreviewOriginAuthEpoch == SessionManager.shared.currentAuthEpoch
            && videoPreviewOriginClearEpoch == BearyCloudKitCheckpointStore.currentClearEpoch
    }

    @objc func refreshMentionProof() {
        hideMentionBar()
        if textView.isFirstResponder { updateMentionBar(requestIfMissing: false) }
    }

    func updateMentionBar(requestIfMissing: Bool = true) {
        guard mentionOriginIsCurrent, let query = currentMentionQuery() else {
            hideMentionBar()
            return
        }
        let q = query.text
        guard let (proof, edit, profiles) = BearyPeopleStore.Edit.mentionCandidates(),
              composerOriginAccountId == edit.scope.accountId else {
            hideMentionBar()
            if requestIfMissing { BearyPeopleStore.requestExposure() }
            return
        }
        var byName: [String: [BearyPerson]] = [:]
        var names: [String] = []
        for person in profiles {
            let name = person.name
            if byName[name] == nil {
                if names.count < 5, q.isEmpty || name.hasPrefix(q) {
                    names.append(name)
                } else if name != q {
                    continue
                }
            }
            byName[name, default: []].append(person)
        }
        // 没建档的名字也能 @：最后一枚新建并关联。
        if !q.isEmpty, !names.contains(q) { names.append(q) }
        guard !names.isEmpty else {
            hideMentionBar()
            return
        }
        var chips: [BearyHit44Button] = []
        for (idx, name) in names.enumerated() {
            let chip = BearyHit44Button(type: .system)
            BearyPillButton.configureDisplay(chip)
            chip.setTitle("@" + name, for: .normal)
            if byName[name]?.count == 1 {
                chip.setImage(mentionPortrait(name: name, image: nil), for: .normal)
            }
            chip.setTitleColor(BearyColors.ink, for: .normal)
            chip.accessibilityLabel = name
            chip.tag = idx
            chip.addTarget(self, action: #selector(didTapMentionChip(_:)), for: .touchUpInside)
            chip.bearyAddPressFeedback()
            chip.translatesAutoresizingMaskIntoConstraints = false
            chip.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            chips.append(chip)
        }
        for sub in mentionStackView.arrangedSubviews {
            mentionStackView.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }
        guard mentionOriginIsCurrent, composerOriginAccountId == edit.scope.accountId,
              edit.active, edit.revision == BearyPeopleStore.currentPeopleNameRevision else {
            hideMentionBar()
            return
        }
        mentionEdit = edit
        mentionQueryRange = query.range
        mentionNames = names
        for (name, chip) in zip(names, chips) {
            mentionStackView.addArrangedSubview(chip)
            if let matches = byName[name], matches.count == 1, let person = matches.first {
                BearyPeopleStore.loadPortrait(for: person, in: proof, target: chip) { [weak self] target, image in
                    guard let self, self.mentionOriginIsCurrent, let button = target as? UIButton,
                          self.mentionEdit?.scope == proof.scope,
                          self.mentionEdit?.active == true,
                          self.mentionEdit?.revision == BearyPeopleStore.currentPeopleNameRevision,
                          self.mentionStackView.arrangedSubviews.contains(where: { $0 === button })
                    else { return }
                    button.setImage(self.mentionPortrait(name: name, image: image), for: .normal)
                }
            }
        }
        if mentionBar.isHidden {
            mentionBar.isHidden = false
            refreshTransientBarContainer()
        }
    }

    private func mentionPortrait(name: String, image: UIImage?) -> UIImage {
        let side: CGFloat = 22
        let circle = CGRect(x: 0, y: 0, width: side, height: side)
        let size = CGSize(width: side + 5, height: side)
        return UIGraphicsImageRenderer(size: size).image { _ in
            UIBezierPath(ovalIn: circle).addClip()
            BearyColors.surface1.setFill()
            UIRectFill(circle)
            if let image, image.size.width > 0, image.size.height > 0 {
                let factor = side / min(image.size.width, image.size.height)
                let width = image.size.width * factor
                let height = image.size.height * factor
                image.draw(in: CGRect(x: (side - width) / 2, y: (side - height) / 2, width: width, height: height))
            } else {
                let text = String(name.prefix(1)) as NSString
                let attributes: [NSAttributedString.Key: Any] = [.font: BearyDynamicType.captionFont(),
                                                                .foregroundColor: BearyColors.ink]
                let bounds = text.size(withAttributes: attributes)
                text.draw(at: CGPoint(x: (side - bounds.width) / 2, y: (side - bounds.height) / 2),
                          withAttributes: attributes)
            }
        }.withRenderingMode(.alwaysOriginal)
    }

    @objc func hideMentionBar() {
        mentionQueryRange = nil
        mentionEdit = nil
        mentionNames = []
        for sub in mentionStackView.arrangedSubviews {
            mentionStackView.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }
        guard !mentionBar.isHidden else { return }
        mentionBar.isHidden = true
        refreshTransientBarContainer()
    }

    /// 工具栏 @ 钮：在光标处插入 @（前字非空白时补空格保查询成立），
    /// 随即走打 @ 同一套 updateMentionBar 弹人物浮条；选中插入
    /// @名字 并关联、没建档打全名出新建 chip，均与打 @ 路径一致。
    @objc func didTapMentionTool() {
        guard textView.markedTextRange == nil else { return }
        textView.becomeFirstResponder()
        let ns = (textView.attributedText?.string ?? "") as NSString
        let cursor = min(max(textView.selectedRange.location, 0), ns.length)
        var prefix = "@"
        if cursor > 0 {
            let before = ns.substring(with: NSRange(location: cursor - 1, length: 1))
            if before.rangeOfCharacter(from: .whitespacesAndNewlines) == nil {
                prefix = " @"
            }
        }
        textView.insertText(prefix)
        updateMentionBar()
    }

    @objc func didTapMentionChip(_ sender: UIButton) {
        guard textView.markedTextRange == nil,
              mentionNames.indices.contains(sender.tag),
              let range = mentionQueryRange else { return }
        let name = mentionNames[sender.tag]
        let ns = (textView.attributedText?.string ?? "") as NSString
        guard range.location >= 0, range.location + range.length <= ns.length,
              ns.substring(with: NSRange(location: range.location, length: 1)) == "@" else {
            hideMentionBar()
            return
        }
        guard mentionOriginIsCurrent, let edit = mentionEdit, edit.active,
              edit.revision == BearyPeopleStore.currentPeopleNameRevision,
              mentionStackView.arrangedSubviews.contains(where: { $0 === sender }),
              currentMentionQuery()?.range == range, composerOriginAccountId == edit.scope.accountId else {
            hideMentionBar()
            return
        }
        if !BearyPeopleStore.displayedPeople(in: BearyPeopleStore.currentExposure()).contains(where: { $0.name == name }),
           BearyPeopleStore.addPerson(name: name, edit: edit) == nil { hideMentionBar(); return }
        hideMentionBar()
        textView.becomeFirstResponder()
        textView.selectedRange = range
        textView.insertText("@\(name) ")
    }

    func handleMentionReturnKey() -> Bool {
        guard textView.markedTextRange == nil, !mentionBar.isHidden,
              let first = mentionStackView.arrangedSubviews.first as? UIButton else {
            return false
        }
        didTapMentionChip(first)
        return true
    }
}
