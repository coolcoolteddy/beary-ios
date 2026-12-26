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

    /// 44 热区：视觉高 32，上下扩区落在既有上下间距内；横滚区内
    /// 项的扩区按当前滚动偏移换算到容器坐标。
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if super.point(inside: point, with: event) { return true }
        return items.contains { item in
            guard !item.isHidden else { return false }
            let rectInSelf = item.superview === scrollView
                ? CGRect(x: scrollView.frame.minX + item.frame.minX - scrollView.contentOffset.x,
                         y: item.frame.minY, width: item.frame.width, height: item.frame.height)
                : item.frame
            return BearyHit44.expandedRect(for: rectInSelf).contains(point)
        }
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, alpha > 0.01, isUserInteractionEnabled else { return nil }
        for item in items.reversed() where !item.isHidden {
            let itemPoint = convert(point, to: item)
            if item.bounds.contains(itemPoint) {
                return item.hitTest(itemPoint, with: event) ?? item
            }
        }
        // 上下扩区（44 热区）：横向仍须落在项实宽内，防抢横滚手势区。
        for item in items.reversed() where !item.isHidden {
            let rectInSelf = item.superview === scrollView
                ? CGRect(x: scrollView.frame.minX + item.frame.minX - scrollView.contentOffset.x,
                         y: item.frame.minY, width: item.frame.width, height: item.frame.height)
                : item.frame
            if BearyHit44.expandedRect(for: rectInSelf).contains(point) {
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

    // MARK: - 工具栏（左 [模板][图片][相机][语音][引用][文件]、右 [草稿状态组]；

    // 草稿 pill 已随编辑器改版（2026-10-29）移到顶栏发布钮左边，不再在此处；
    // 容器贴键盘上方、不在内容栈里，见 buildLayout；本函数只布容器内部，
    // 分隔线 + 工具行约束不变，工具行左右仍与内容栈边距同宽 16）

    /// 工具栏图标钮五件套（图 → 无障碍名 → 墨色 → 点按 → 按压反馈），5 钮共用；
    /// 图标由调用方传入（均走 BearyIconImages）。
    func configureToolButton(button: UIButton, icon: UIImage?, label: String, action: Selector) {
        button.setImage(icon, for: .normal)
        button.accessibilityLabel = label
        button.tintColor = BearyColors.ink
        button.addTarget(self, action: action, for: .touchUpInside)
        button.bearyAddPressFeedback()
    }

    func buildToolbarRow() {
        let toolRow = UIStackView()
        toolRow.axis = .horizontal
        // 第 7 轮属实项 4：五个工具钮均为 24 视觉 + BearyHit44Button（每侧向外扩 10 至 44 热区），
        // 工具间中心距须 ≥44 才零重叠。原间距 16 → 中心距 24+16=40、重叠 44+44−40=4pt，
        // 重叠带按 hitTest 顺序归后一个钮。现间距 20 → 中心距 24+20=44、重叠 44+44−44=0。
        // 只动本行间距：视觉仍 24、Hit44 定义不动、不改全局样式 token、不收进菜单。
        // 109 的 16 是为挤草稿文案微收的旧值；窄屏文案保全改由 applyDraftStatusToolbarFit
        // 只切文案显隐；D4：间距只在 20 装不下容器时自适应收窄（下限 12），
        // cap 随间距同步收，故不重现热区重叠。
        toolRow.spacing = 20 // beary-lint: allow
        toolRow.alignment = .center
        // P1-26：工具栏图标钮按功能命名（图标本身无文字，VoiceOver 否则无读法）。
        // D-G7：网页 .icon-btn 默认墨色（editor-tools 的 .nb 灰规则不适用这三个钮），工具钮灰改墨。
        // 模板钮：工具栏首位（先选模板再写）。
        configureToolButton(button: templateToolButton, icon: BearyIconImages.image(named: "icon_file_text", pointSize: 24), label: NSLocalizedString("template.composer.tool_label", comment: ""), action: #selector(didTapTemplateTool))
        configureToolButton(button: imageToolButton, icon: BearyIconImages.image(named: "icon_image", pointSize: 24), label: NSLocalizedString("timeline.composer.add_image", comment: ""), action: #selector(didTapAddImage))
        // 相机钮：图片钮右边（2026-12-19 Li 选 A 独立钮）；icon_camera
        // 专表拍照，快照行已换 icon_history 避撞义。无相机设备隐藏，
        // 栈自动收拢、间距算式按可见钮数走（见 applyDraftStatusToolbarFit）。
        configureToolButton(button: cameraToolButton, icon: BearyIconImages.image(named: "icon_camera", pointSize: 24), label: NSLocalizedString("composer.camera.take_photo", comment: ""), action: #selector(didTapCamera))
        cameraToolButton.isHidden = !UIImagePickerController.isSourceTypeAvailable(.camera)
        // 语音日记：图片钮后第 2 位（icon_mic 在官方手绘包内已有），
        // 与图片钮同款 24pt＋Hit44＋按压反馈；点按出「录音／从文件导入」
        // （见 didTapVoice），不走 Plus 门。
        configureToolButton(button: voiceToolButton, icon: BearyIconImages.image(named: "icon_mic", pointSize: 24), label: NSLocalizedString("composer.voice.add", comment: ""), action: #selector(didTapVoice))
        // 文件附件：语音钮后第 3 位（icon_attachment 在官方手绘包内已有），
        // 与图片钮同款 24pt＋Hit44＋按压反馈；收文档／音频／视频（见 didTapAddFile）。
        configureToolButton(button: fileToolButton, icon: BearyIconImages.image(named: "icon_attachment", pointSize: 24), label: NSLocalizedString("attachment.add", comment: ""), action: #selector(didTapAddFile))
        // 六工具常驻顺序：模板 → 图片 → 相机 → 语音 → 引用 → 文件。模板落笔前
        // 锚点、图片最高频前两位不动保肌肉记忆；语音/引用中频居中；
        // 文件最低频放末位。定位/标签在底部元信息行（地址/天气/标签
        // 同行，回显即入口），天气自动显示在元信息行。
        configureToolButton(button: songToolButton, icon: BearyIconImages.image(named: "icon_music", pointSize: 24), label: NSLocalizedString("song.of_day", comment: ""), action: #selector(didTapSongTool))
        configureToolButton(button: quoteToolButton, icon: BearyIconImages.image(named: "icon_quote", pointSize: 24), label: NSLocalizedString("timeline.composer.quote", comment: ""), action: #selector(didTapQuoteTool))
        // @ 人钮（2026-12-23 Li 定）：工具栏末位，官方 icon_at（与卡片/
        // 详情 @ 行同款同义）；点按在光标处插入 @ 并弹人物浮条，
        // 与正文打 @ 同一套逻辑（见 didTapMentionTool）。
        configureToolButton(button: mentionToolButton, icon: BearyIconImages.image(named: "icon_at", pointSize: 24), label: NSLocalizedString("people.title", comment: ""), action: #selector(didTapMentionTool))
        toolbarContainer.translatesAutoresizingMaskIntoConstraints = false
        toolRow.translatesAutoresizingMaskIntoConstraints = false
        for button in [templateToolButton, imageToolButton, cameraToolButton, voiceToolButton, quoteToolButton, fileToolButton, songToolButton, mentionToolButton] {
            button.translatesAutoresizingMaskIntoConstraints = false
            button.widthAnchor.constraint(equalToConstant: 24).isActive = true
            button.heightAnchor.constraint(equalToConstant: 24).isActive = true
        }
        // 容器已由 buildLayout 加到 view 顶栏下方（固定），这里不再进内容栈。
        toolbarContainer.addSubview(toolbarSeparator)
        // 窄屏 5 项之 3：草稿状态独立行（工具栏上方、工具行之上）：文案＋重试钮，
        // 平时隐藏＋0 高（见 setDraftStatusBannerVisible）；任务2 改为补位行——
        // 只在工具行文案放不下（窄屏）时补全文案、level 0 时另带重试钮，
        // 工具行能放下文案时本行不重复文案（见 applyDraftStatusToolbarFit）。
        // 文案与 draftStatusLabel 同源（见 updateDraftStatusLabel），重试只重跑
        // saveDraftNow（见 didTapDraftStatusRetry），不另起保存语义；重试钮只在
        // 写盘失败（level 0）时显示，图片未保存（level 1）时隐藏（见
        // applyDraftStatusToolbarFit，P1-8：重跑保存救不回图，失败图点图片重试）。
        draftStatusBanner.axis = .horizontal
        draftStatusBanner.spacing = BearySpace.sm // beary-lint: allow
        draftStatusBanner.alignment = .center
        draftStatusBanner.translatesAutoresizingMaskIntoConstraints = false
        // P2-12：说明行跟随系统字号（captionFont = 13 regular scaled，规范 §11），
        // 宽度不足时换行、不截尾；横向抗压降到 749（与 draftStatusLabel 同款），
        // 大字号下说明先让宽换行、重试钮（required）另排保全——两者同为 required
        // 时超宽无解、系统任意破一条。横幅高约束显示时即停用（见
        // setDraftStatusBannerVisible），换行可长高。
        draftStatusBannerLabel.font = BearyDynamicType.captionFont()
        draftStatusBannerLabel.adjustsFontForContentSizeCategory = true
        draftStatusBannerLabel.numberOfLines = 0
        draftStatusBannerLabel.lineBreakMode = .byWordWrapping
        draftStatusBannerLabel.setContentCompressionResistancePriority(UILayoutPriority(749), for: .horizontal)
        draftStatusRetryButton.setTitle(NSLocalizedString("common.retry", comment: ""), for: .normal)
        draftStatusRetryButton.setTitleColor(BearyColors.ink, for: .normal)
        // P2-12：重试钮 13 semibold 跟随系统字号（原字号为默认基准）。
        draftStatusRetryButton.titleLabel?.font = BearyDynamicType.buttonSmallFont()
        draftStatusRetryButton.titleLabel?.adjustsFontForContentSizeCategory = true
        draftStatusRetryButton.contentEdgeInsets = UIEdgeInsets(top: 6, left: 10, bottom: 6, right: 10) // beary-lint: allow
        draftStatusRetryButton.accessibilityLabel = NSLocalizedString("composer.draft_save_retry_accessibility", comment: "")
        draftStatusRetryButton.addTarget(self, action: #selector(didTapDraftStatusRetry), for: .touchUpInside)
        draftStatusRetryButton.bearyAddPressFeedback()
        draftStatusRetryButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        draftStatusBanner.addArrangedSubview(draftStatusBannerLabel)
        draftStatusBanner.addArrangedSubview(UIView())
        draftStatusBanner.addArrangedSubview(draftStatusRetryButton)
        draftStatusBanner.isHidden = true
        toolbarContainer.addSubview(draftStatusBanner)
        toolbarContainer.addSubview(toolRow)
        toolRow.addArrangedSubview(templateToolButton)
        toolRow.addArrangedSubview(imageToolButton)
        toolRow.addArrangedSubview(cameraToolButton)
        toolRow.addArrangedSubview(voiceToolButton)
        toolRow.addArrangedSubview(quoteToolButton)
        toolRow.addArrangedSubview(fileToolButton)
        toolRow.addArrangedSubview(songToolButton)
        toolRow.addArrangedSubview(mentionToolButton)
        // v6-6：正文区草稿保存文案组（draftStatusGroup，图标＋文案＋级别逻辑全在 buildStatusRow/
        // updateDraftStatusLabel）挪到工具栏右端（spacer 之后）；109：已保存态文案优先保全、
        // 320 宽兜底只留对勾（见 applyDraftStatusToolbarFit），不再先截断。组本身在 buildStatusRow
        // 里才配好轴向与子项，此处只定它在工具栏里的位置。
        // spacer 唯一弹性项吸 slack；草稿组 required 抗拉/抗压，
        // 「已保存」不被挤截（fit 算式之外再上一道优先级保险）。
        let spacer = UIView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        draftStatusGroup.setContentHuggingPriority(.required, for: .horizontal)
        draftStatusGroup.setContentCompressionResistancePriority(.required, for: .horizontal)
        // 布局跳动批 11＋补修：状态位最小宽槽（对勾 15＋gap 5＋「已保存」文案位），
        // 短文案恒占槽宽、工具行间距与钮位不随状态重排；长文案（图片未保存/
        // 失败）在 applyDraftStatusToolbarFit 判定装得下时向左吃 spacer 展开，
        // 不被槽宽截尾（等宽槽曾把「已保存，图片还没上传完」截成半截且独立行
        // 因判定装得下而不出）；装不下才走独立行补全。
        let draftSlot = draftStatusGroup.widthAnchor.constraint(greaterThanOrEqualToConstant: Self.draftStatusSlotWidth)
        draftSlot.priority = UILayoutPriority(999)
        draftSlot.isActive = true
        toolRow.addArrangedSubview(spacer)
        toolRow.addArrangedSubview(draftStatusGroup)
        // 末钮（文件）后自定义间距 8（file→spacer），不占 toolRow.spacing 的 20。
        toolRow.setCustomSpacing(8, after: mentionToolButton)
        toolRow.setCustomSpacing(0, after: spacer)
        toolbarToolRow = toolRow
        // U3：初始间距 20 同步五钮横向热区 cap（= 间距 / 2 = 10，相邻热区相接不叠）。
        setToolbarToolRowSpacing(toolRow.spacing, in: toolRow)
        // 窄屏 5 项之 3：工具行顶锚两档——独立行隐藏时锚分隔线（原 12 间距），
        // 独立行显示时锚独立行底（8 间距）；两档互斥切换，见
        // setDraftStatusBannerVisible（只在显隐翻转时切换，不成布局环）。
        let toolRowTopToSeparator = toolRow.topAnchor.constraint(equalTo: toolbarSeparator.bottomAnchor, constant: 12)
        toolRowTopToSeparator.isActive = true
        toolbarToolRowTopToSeparatorConstraint = toolRowTopToSeparator
        toolbarToolRowTopToBannerConstraint = toolRow.topAnchor.constraint(equalTo: draftStatusBanner.bottomAnchor, constant: 8)
        let bannerHeight = draftStatusBanner.heightAnchor.constraint(equalToConstant: 0)
        bannerHeight.isActive = true
        draftStatusBannerHeightConstraint = bannerHeight
        NSLayoutConstraint.activate([
            toolbarSeparator.topAnchor.constraint(equalTo: toolbarContainer.topAnchor),
            toolbarSeparator.leadingAnchor.constraint(equalTo: toolbarContainer.leadingAnchor),
            toolbarSeparator.trailingAnchor.constraint(equalTo: toolbarContainer.trailingAnchor),
            draftStatusBanner.topAnchor.constraint(equalTo: toolbarSeparator.bottomAnchor, constant: 8),
            draftStatusBanner.leadingAnchor.constraint(equalTo: toolbarContainer.leadingAnchor),
            draftStatusBanner.trailingAnchor.constraint(equalTo: toolbarContainer.trailingAnchor),
            toolRow.leadingAnchor.constraint(equalTo: toolbarContainer.leadingAnchor),
            toolRow.trailingAnchor.constraint(equalTo: toolbarContainer.trailingAnchor),
            toolRow.bottomAnchor.constraint(equalTo: toolbarContainer.bottomAnchor, constant: -BearySpace.tightGap),
            // 审计三轮第 1 项：工具行高至少 44——此前行高由 24pt 钮撑着只有 24，
            // Hit44 向外扩的 10pt 超出栈边界、命中测试到不了；行高 44 后扩区全在行内，
            // 图标仍 24；第 7 轮属实项 4：工具间距 16→20（见 buildToolbarRow 开头），
            // 窄屏保全逻辑（applyDraftStatusToolbarFit）只切文案显隐，间距只在装不下时自适应收窄（见 D4）。
            toolRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
        // 编辑模式：无草稿流，草稿 pill 与日记本钮同口径隐藏＋宽收 0
        // （见 buildTopBar／refreshDraftPillWidth；旧「可见但点开只
        // toast」是半摆设，已改）；引用钮保留（C6：编辑模式引用可改可删）。
        // 工具栏已不在内容栈里，不再设栈间距（旧 setCustomSpacing 已删）。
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
        BearyTagPicker.show(from: self, selected: selectedTags) { [weak self] tags in
            guard let self = self, tags != self.selectedTags else { return }
            // 选择器删掉的标签同步删正文 #token（点删一致，2026-12-15）。
            let removed = self.selectedTags.filter { old in
                !tags.contains { $0.lowercased() == old.lowercased() }
            }
            let editVersion = self.editorEditVersion
            self.removeHashTokens(forTags: removed)
            self.selectedTags = tags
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
    /// 天气 chip 图标走 icon_wx_*，9 个天气资产已核齐全、无缺款；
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
            let icon = BearyIconImages.image(named: "icon_wx_\(BearyText.weatherStaticKey(for: weather))", pointSize: 15)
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
        dateMetaButton.accessibilityLabel = NSLocalizedString("timeline.date_picker.title", comment: "") + " " + diaryDateDisplayText()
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
        if let first = selectedTags.first {
            tagMetaButton.setTitle(selectedTags.count > 1 ? "\(first) +\(selectedTags.count - 1)" : first, for: .normal)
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

    /// 日期项文案：同年只显月日、跨年带年，格式走地区模板。
    func diaryDateDisplayText() -> String {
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
        let parsed = BearyBeijingDay.parseDayKey(currentDiaryDateKey())
        var comps = DateComponents()
        comps.year = parsed?.year ?? calendar.component(.year, from: Date())
        comps.month = parsed?.month ?? calendar.component(.month, from: Date())
        comps.day = parsed?.day ?? calendar.component(.day, from: Date())
        comps.hour = 12
        let initialDate = calendar.date(from: comps) ?? Date()
        // 上限今天；原篇本就是未来日（导入等）时上限放宽到原篇日
        // （不是当前生效日：先改到过去后仍能选回原未来日，07 一般 9），
        // 只许往回改、不许再往未来推，点完成不误改成今天。
        let originalKey = editingEntry?.createdAt.flatMap {
            BearyBeijingDay.dayKey(ofMs: $0, tzName: editingEntry?.tzName)
        }
        let originalParsed = originalKey.flatMap(BearyBeijingDay.parseDayKey)
        var originalComps = DateComponents()
        if let (year, month, day) = originalParsed {
            originalComps.year = year
            originalComps.month = month
            originalComps.day = day
            originalComps.hour = 12
        }
        let originalDate = originalParsed != nil ? calendar.date(from: originalComps) : nil
        let picker = BearyCalendarDatePickerSheetViewController(
            initialDate: initialDate, maximumDate: max(Date(), originalDate ?? initialDate), timeZone: diaryDateTimeZone)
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
            guard key != scope.diaryDay else { return }
            if self.isEditMode {
                // 原篇无 createdAt 时以今天为原日（与
                // currentDiaryDateKey 的回落同口径）：不能取
                // currentDiaryDateKey，它优先改选值，二次选同一
                // 改选日会被误判选回原日而清掉改选。
                let originalKey = self.editingEntry?.createdAt.flatMap {
                    BearyBeijingDay.dayKey(ofMs: $0, tzName: self.editingEntry?.tzName)
                } ?? self.diaryTodayKey()
                self.selectedDiaryDate = key == originalKey ? nil : key
            } else {
                self.selectedDiaryDate = key == self.diaryTodayKey() ? nil : key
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

    /// 点天气 chip：重试态按存的坐标真重试；其余弹选择器手动选
    /// （识别错可改；自动识别开关在设置里）。
    @objc func didTapWeatherChip() {
        let scope = currentMetadataScope()
        guard acceptsMetadata(scope) else { return }
        if weatherRetryAvailable, let coordinates = weatherRetryCoordinates,
           weatherRetryScope == scope, scope.diaryDay == scope.today {
            invalidateWeatherRequests()
            // User explicitly retries the current admitted coordinate request.
            fetchWeatherWith(latitude: coordinates.latitude, longitude: coordinates.longitude,
                             scope: scope, generation: weatherFetchGeneration, isAutomatic: false)
            return
        }
        if weatherRetryAvailable {
            invalidateWeatherRequests()
            refreshMetaRow()
        }
        metadataPickerGeneration &+= 1
        let pickerGeneration = metadataPickerGeneration
        let sheet = BearyWeatherPickerSheetViewController(selectedKey: selectedWeather.map { BearyText.weatherStaticKey(for: $0) }) { [weak self] key in
            guard let self = self, self.metadataPickerGeneration == pickerGeneration,
                  self.acceptsMetadata(scope) else { return }
            self.metadataPickerGeneration &+= 1
            self.invalidateWeatherRequests()
            self.weatherUserDecided = true
            self.selectedWeather = key
            self.weatherIsAutoFilled = false
            self.automaticWeatherCoordinates = nil
            self.selectedTemperature = nil
            self.metadataDidChange(animated: true)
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
                self.refreshWeatherForLocation(latitude: coordinates.latitude, longitude: coordinates.longitude)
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
            fetchWeatherWith(latitude: latitude, longitude: longitude, scope: scope, generation: generation)
            return
        }
        guard BearyAutoFetch.isLocationEnabled, !locationUserDecided else {
            // A cleared location does not authorize another ambient GPS request.
            if !locationUserDecided {
                fetchWeatherWith(latitude: nil, longitude: nil, scope: scope, generation: generation)
            }
            return
        }
        BearyOneShotLocation.request { [weak self] locationResult in
            DispatchQueue.main.async {
                guard let self = self, self.acceptsWeatherCompletion(scope, generation: generation),
                      self.allowsAmbientMetadata, self.allowsAutomaticWeather,
                      !self.locationUserDecided else { return }
                guard BearyAutoFetch.isLocationEnabled else {
                    self.fetchWeatherWith(latitude: nil, longitude: nil, scope: scope, generation: generation)
                    return
                }
                switch locationResult {
                case .coordinate(let latitude, let longitude, _):
                    self.fetchWeatherWith(latitude: latitude, longitude: longitude, scope: scope, generation: generation)
                case .denied, .unavailable:
                    self.fetchWeatherWith(latitude: nil, longitude: nil, scope: scope, generation: generation)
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

    func reverseGeocodeAndSetCurrentLocation(latitude: Double, longitude: Double, accuracy: Double,
                                             scope: MetadataScope, generation: Int) {
        BearyCurrentPlaceResolver.resolve(latitude: latitude, longitude: longitude, accuracy: accuracy) { [weak self] place in
            DispatchQueue.main.async {
                guard let self = self, self.acceptsLocationCompletion(scope, generation: generation),
                      self.allowsAmbientMetadata, !self.locationUserDecided,
                      self.selectedLocation == nil else { return }
                self.autoLocationFillInFlight = false
                guard BearyAutoFetch.isLocationEnabled else { return }
                if let place {
                    self.reconcileAutomaticWeather(for: place)
                    self.selectedLocation = place
                    self.locationIsAutoFilled = true
                    self.metadataDidChange(animated: true)
                }
                // Even when geocoding returns no place, these current GPS
                // coordinates may still provide the weather suggestion.
                self.refreshWeatherForLocation(latitude: latitude, longitude: longitude)
            }
        }
    }

    /// A new selected coordinate may refresh suggested (not hand-entered)
    /// weather only for today's diary, using the existing automatic switch.
    func refreshWeatherForLocation(latitude: Double, longitude: Double) {
        let scope = currentMetadataScope()
        guard acceptsMetadata(scope), allowsAutomaticWeather else { return }
        invalidateWeatherRequests()
        let generation = weatherFetchGeneration
        pickedLocationWeatherFetchInFlight = true
        fetchWeatherWith(latitude: latitude, longitude: longitude, scope: scope, generation: generation)
    }

    /// 引用面板行天气图标全部停播并摘掉（行重渲染／面板关闭时调）。
    func clearQuoteWeatherEmotes() {
        for overlay in quoteWeatherEmoteViews {
            overlay.stop()
            overlay.removeFromSuperview()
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
    func fetchWeatherWith(latitude: Double?, longitude: Double?, scope: MetadataScope, generation: Int, isAutomatic: Bool = true) {
        guard acceptsMetadata(scope), scope.diaryDay == scope.today,
              weatherFetchGeneration == generation, !weatherUserDecided,
              !isAutomatic || allowsAutomaticWeather else { return }
        beginWeatherPlaceholder(generation: generation)
        BearyAPI.shared.fetchLocalWeather(latitude: latitude, longitude: longitude, isAutomatic: isAutomatic) { [weak self] result in // local-first: allow 天气取数复用既有天气接口，自动开关闸在取数层，坐标 0.1°
            DispatchQueue.main.async {
                guard let self = self, self.acceptsWeatherCompletion(scope, generation: generation) else { return }
                self.pickedLocationWeatherFetchInFlight = false
                self.endWeatherPlaceholder()
                guard !self.weatherUserDecided, !isAutomatic || self.allowsAutomaticWeather else {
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
                                                    error: NSError(domain: "BearyWeather", code: -4, userInfo: nil), scope: scope)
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
                    } else {
                        self.automaticWeatherCoordinates = nil
                    }
                    self.selectedTemperature = fetched.temperature
                    self.metadataDidChange(weatherFade: changed)
                case .failure(let error):
                    self.noteWeatherFetchFailed(latitude: latitude, longitude: longitude, error: error, scope: scope)
                }
            }
        }
    }

    /// 天气取数失败：仅网络失败（URLError，取消类除外）且有坐标时亮重试
    /// chip；非 200/字段缺失等非网络失败静默（重试结果一样，不留死路入口）；
    /// 无坐标的 IP 回落失败保持静默。
    func noteWeatherFetchFailed(latitude: Double?, longitude: Double?, error: Error, scope: MetadataScope) {
        let isNetworkFailure = (error as? URLError).map { $0.code != .cancelled } ?? false
        if isNetworkFailure, let latitude = latitude, let longitude = longitude {
            weatherRetryCoordinates = (latitude: latitude, longitude: longitude)
            weatherRetryScope = scope
            weatherRetryAvailable = true
        } else {
            weatherRetryAvailable = false
            weatherRetryCoordinates = nil
            weatherRetryScope = nil
        }
        refreshMetaRow()
    }

    // MARK: - 状态行（草稿状态；字数圆环已移入工具栏右端）









    func buildStatusRow() {
        // P2-12：工具栏内联状态行同缺陷一并改——captionFont（13 regular scaled，
        // 规范 §11）＋跟随系统字号，宽度不足时换行、不截尾。
        draftStatusLabel.font = BearyDynamicType.captionFont()
        draftStatusLabel.adjustsFontForContentSizeCategory = true
        draftStatusLabel.textColor = BearyColors.deepBlueText
        // 单行不换行：旧版 numberOfLines=0 允许换行，工具行一挤就把
        // 「已保存」挤成竖排三行（2026-12-13 Li 真机实测），且挤窄后
        // intrinsicContentSize 跟着缩水、宽度适配误判装得下永不恢复。
        // 放不下时走 applyDraftStatusToolbarFit 只留对勾/独立行，不竖排。
        draftStatusLabel.numberOfLines = 1
        draftStatusLabel.lineBreakMode = .byTruncatingTail
        draftStatusLabel.setContentCompressionResistancePriority(UILayoutPriority(749), for: .horizontal)
        // 草稿状态组：lvl2 时图标 + 文案 gap 5（网页 draft-status：15×15 对勾 + gap 5，蓝色继承）。
        draftStatusIcon.image = BearyIconImages.image(named: "icon_check", pointSize: 15)
        draftStatusIcon.tintColor = BearyColors.blue
        draftStatusIcon.contentMode = .scaleAspectFit
        draftStatusIcon.translatesAutoresizingMaskIntoConstraints = false
        draftStatusGroup.axis = .horizontal
        draftStatusGroup.spacing = 5 // beary-lint: allow
        draftStatusGroup.alignment = .center
        draftStatusGroup.translatesAutoresizingMaskIntoConstraints = false
        draftStatusGroup.addArrangedSubview(draftStatusIcon)
        draftStatusGroup.addArrangedSubview(draftStatusLabel)
        BearyMotion.setHidden(true, on: draftStatusGroup)
        statusRow.axis = .horizontal
        statusRow.spacing = 10 // beary-lint: allow
        statusRow.alignment = .center
        statusRow.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(statusRow)
        statusRow.addArrangedSubview(statusRowSpacer)
        // v6-6：草稿保存文案组已挪到工具栏右端（buildToolbarRow），不再进状态行；
        // 状态行不再有常驻内容。组内图标／文案／级别逻辑（updateDraftStatusLabel）一字不动。
        NSLayoutConstraint.activate([
            draftStatusIcon.widthAnchor.constraint(equalToConstant: 15),
            draftStatusIcon.heightAnchor.constraint(equalToConstant: 15),
        ])
        // 窄屏 5 项之 4：最低高约束单独存引用——无内容隐藏整行时停用它，
        // 有内容时恢复；不存引用就无法在隐藏态停用，空行塌不掉。
        let statusRowMinHeight = statusRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 18)
        statusRowMinHeight.isActive = true
        statusRowMinHeightConstraint = statusRowMinHeight
        // 窄屏 5 项之 4：建完即按实际内容定显隐与间距——无实际内容时
        // 整行直接隐藏＋间距清零，不留 18＋8＝26pt 空白；编辑模式下调用本函数恢复显隐。
        refreshStatusRowVisibility()
    }

    /// 窄屏 5 项之 4：状态行显隐的唯一口径。状态行当前无常驻内容
    /// （编辑倒计时已删，草稿组已移工具栏），故“有内容”
    /// ＝除弹性 spacer 外有可见 arranged 子项；以后若有新内容进本行，
    /// 本判据自动覆盖，不必再为新项另写显隐。
    /// 无内容：整行隐藏＋最低高约束停用＋后间距清零，三处缺一都会残留空白。
    /// 有内容：整行显示＋最低高恢复＋后间距 8。显隐翻转时重算 sheet 高，
    /// 否则正文区高度不变、空白只是换了位置。引用面板打开时由
    /// setQuotePanelOpen 临时整行隐藏（面板态优先），关闭时经本函数恢复。
    func refreshStatusRowVisibility() {
        let hasVisibleContent = statusRow.arrangedSubviews.contains { $0 !== statusRowSpacer && !$0.isHidden }
        let shouldHide = !hasVisibleContent
        // 间距与最低高约束恒按目标态复核（面板关闭恢复等直接改 isHidden 的
        // 路径可能留下旧间距），显隐本身只在翻转时改、翻转时才重算 sheet 高。
        contentStack.setCustomSpacing(hasVisibleContent ? 8 : 0, after: statusRow)
        statusRowMinHeightConstraint?.isActive = hasVisibleContent
        guard statusRow.isHidden != shouldHide else { return }
        BearyMotion.setHidden(shouldHide, on: statusRow)
        updatePreferredContentSize()
    }

    /// 草稿状态文案跟随保存级别：2 草稿已保存 / 1 文字已保存，图片未保存 / 0 失败红字。
    /// 编辑模式不显示（网页编辑态同款：状态行只留字数）。
    /// animated 为真时，图标与文字在原位淡变 0.18s——只在最新一版落盘
    /// 的回包里传真，平时调用不重播。
    func updateDraftStatusLabel(animated: Bool = false) {
        if isEditMode {
            BearyMotion.setHidden(true, on: draftStatusGroup)
            BearyMotion.setHidden(true, on: draftStatusIcon)
            setDraftStatusBannerVisible(false)
            return
        }
        guard let level = draftStatusLevel else {
            BearyMotion.setHidden(true, on: draftStatusGroup)
            BearyMotion.setHidden(true, on: draftStatusIcon)
            BearyIconMotion.stopSpin(on: draftStatusIcon, key: "bearyDraftSavingSpin")
            setDraftStatusBannerVisible(false)
            return
        }
        // animated 时组与图标直设终值、只留下面图标/文案一层淡变，
        // 不再组淡入×图标淡入×文案淡入父子相乘；平时显隐照常淡化。
        BearyMotion.setHidden(false, on: draftStatusGroup, animated: !animated)
        // D-G14：落盘后停掉保存中转圈、换回对勾图；仅 lvl2 显示图标（lvl1/失败态网页均无图标）。
        BearyIconMotion.stopSpin(on: draftStatusIcon, key: "bearyDraftSavingSpin")
        draftStatusIcon.image = BearyIconImages.image(named: "icon_check", pointSize: 15)
        draftStatusIcon.tintColor = BearyColors.blue
        BearyMotion.setHidden(level != 2, on: draftStatusIcon, animated: !animated)
        if level == 2 {
            // 109：文案缩短为「已保存」（对勾图标已在左侧，合起来即「✓ 已保存」，意思不变），
            // 压缩阻力拉到 required，优先保全文案、不再被左侧图标组与字数圆环挤成「草…」。
            draftStatusLabel.text = NSLocalizedString("composer.voice.saved", comment: "")
            draftStatusLabel.textColor = BearyColors.deepBlueText
            draftStatusLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        } else if level == 1 {
            draftStatusLabel.text = NSLocalizedString("composer.draft_saved_image_uploading", comment: "")
            draftStatusLabel.textColor = BearyColors.deepBlueText
            draftStatusLabel.setContentCompressionResistancePriority(UILayoutPriority(749), for: .horizontal)
        } else {
            draftStatusLabel.text = NSLocalizedString("composer.draft_save_failed", comment: "")
            draftStatusLabel.textColor = BearyColors.destructiveText
            draftStatusLabel.setContentCompressionResistancePriority(UILayoutPriority(749), for: .horizontal)
        }
        // 窄屏 5 项之 3：独立行文案与工具行组同源（级别逻辑、文案、颜色一处定，
        // 这里只同步显示值；显隐由 applyDraftStatusToolbarFit 按级别统一分流）。
        draftStatusBannerLabel.text = draftStatusLabel.text
        draftStatusBannerLabel.textColor = draftStatusLabel.textColor
        applyDraftStatusToolbarFit()
        if animated {
            // A4：最新一版落盘后，图标与文字原位淡变 0.18s（与 :3820/:3847
            // 同款缓动；beginFromCurrentState 使新输入改写状态行时不与淡入打架）。
            // 减动效门控：减动效开时不播淡入，直接落终值 alpha = 1。
            if BearyMotion.animated(true) {
                // 图标只在显示态（lvl2）参与淡变：藏态写 alpha 会污染
                // setHidden 下次显示的基准透明度。
                if level == 2 { draftStatusIcon.alpha = 0 }
                draftStatusLabel.alpha = 0
                draftStatusBannerLabel.alpha = 0
                UIView.animate(withDuration: BearyMotion.micro, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut], animations: {
                    if level == 2 { self.draftStatusIcon.alpha = 1 }
                    self.draftStatusLabel.alpha = 1
                    self.draftStatusBannerLabel.alpha = 1
                })
            } else {
                draftStatusIcon.alpha = 1
                draftStatusLabel.alpha = 1
                draftStatusBannerLabel.alpha = 1
            }
        }
    }

    /// 窄屏 5 项之 3：独立行显隐＋工具行顶锚两档切换。只在翻转时改约束，
    /// 每轮布局重入（viewDidLayoutSubviews → applyDraftStatusToolbarFit）
    /// 同值不重设、不成环；翻转时工具栏高变了，重算 sheet 高。
    func setDraftStatusBannerVisible(_ visible: Bool) {
        // 守门读法：isHidden == visible 恰是“尚未到达目标态”
        // （要显示时当前正隐藏、要隐藏时当前正显示），已到达则直接返回。
        guard draftStatusBanner.isHidden == visible else { return }
        draftStatusBanner.isHidden = !visible
        draftStatusBannerHeightConstraint?.isActive = !visible
        toolbarToolRowTopToSeparatorConstraint?.isActive = !visible
        toolbarToolRowTopToBannerConstraint?.isActive = visible
        updatePreferredContentSize()
    }

    /// 窄屏 5 项之 3：独立行重试入口。口径与 #495 草稿失败留页＋再点关闭重试
    /// 一致：只重跑同一条 saveDraftNow——draftId／clientReq 不换、不另写落盘
    /// 路径、不绕级别判定；成功后完成回调经 updateDraftStatusLabel 刷新级别
    /// （成功则独立行自动收起、回到工具行已保存态），失败仍留页、独立行与
    /// 文案不变。唯一区别是本钮不关闭页面（用户点的是重试，不是关闭）；
    /// #495 的关闭重试路径本身一字不动。
    /// P1-8：本钮只用于写盘失败（level 0，独立行只在该级别显示本钮）——
    /// 图片未保存（level 1）时重跑 saveDraftNow 也救不回图（保存不上传，
    /// key 为空的图仍未上传完），不声称重传图片；失败图点图片重试上传（见 didTapImageItem）。
    @objc func didTapDraftStatusRetry() {
        saveDraftNow()
    }

    /// D4：工具行间距自适应。fixedWidth 是工具行里除 5 段工具间距外的固定总宽
    /// （6×24 图标 + 末钮后间距 8 + 尾部草稿组）；containerWidth 是容器宽。
    /// 20 间距装得下就返回 20；装不下时收窄到刚好装下，下限 12。
    /// 走独立行兜底（见 applyDraftStatusToolbarFit）。
    /// 草稿状态最小宽槽：对勾 15＋gap 5＋文案位 44（「已保存」约 39＋余量）。
    /// 只是下限——长文案/大字号时组宽按实测文案展开（见 applyDraftStatusToolbarFit
    /// 间距算式取 max(槽宽, 实测宽)），槽宽不作截断上限。
    static var draftStatusSlotWidth: CGFloat { 64 } // beary-lint: allow（最小宽槽定版值）

    /// 可见工具钮数：相机钮无相机设备时隐藏，间距段数随之少一段。
    var visibleToolButtonCount: CGFloat { cameraToolButton.isHidden ? 7 : 8 }

    func adaptiveToolbarToolRowSpacing(fixedWidth: CGFloat, containerWidth: CGFloat) -> CGFloat {
        let segments = visibleToolButtonCount - 1
        let available = containerWidth - fixedWidth
        guard available < segments * 20 else { return 20 }
        return max(12, available / segments)
    }

    /// 草稿状态文案实测宽：按当前字体量文字本身，不读
    /// intrinsicContentSize——label 被挤窄过时 intrinsic 会缩水，
    /// 宽度适配据此误判装得下、竖排/截断永不恢复（2026-12-13 实测）。
    func draftStatusLabelTextWidth() -> CGFloat {
        guard let text = draftStatusLabel.text, !text.isEmpty else { return 0 }
        let font = draftStatusLabel.font ?? BearyDynamicType.captionFont()
        return ceil((text as NSString).size(withAttributes: [NSAttributedString.Key.font: font]).width)
    }

    /// D4：尾部草稿组当前实际占宽——隐藏时 0；只留对勾时 15；带文案时 15 + gap 5 + 文案宽。
    func draftStatusGroupWidth() -> CGFloat {
        guard !draftStatusGroup.isHidden else { return 0 }
        if draftStatusLabel.isHidden { return 15 }
        return 15 + 5 + draftStatusLabelTextWidth()
    }

    /// U3：工具行间距与五钮横向热区联动。热区横向扩量 = 间距 / 2 时，
    /// 相邻热区宽 = 24 + 间距 = 中心距，恰好相接、不互叠（间距 20 → 扩 10、
    /// 热区 44；间距 12 → 扩 6、热区 36）。只改热区 cap，不改视觉帧；间距每次变更都经本函数，
    /// cap 与间距同步（cap 赋值不触发布局，可每轮直设）。
    /// D4（2026-11-10，Li 新授权）：间距正常保持 20；仅当工具行在 20 间距下
    /// 装不下容器时才收窄（下限 12），cap 随间距同步收，故不重现第 7 轮的热区重叠。
    func setToolbarToolRowSpacing(_ spacing: CGFloat, in toolRow: UIStackView) {
        if toolRow.spacing != spacing { toolRow.spacing = spacing }
        let cap = max(0, spacing / 2)
        // 热区 cap 只给除末钮外的 4 个钮：末钮右侧是 spacer/状态组（不可点），左侧邻钮已 cap。
        for button in [templateToolButton, imageToolButton, cameraToolButton, voiceToolButton, quoteToolButton, fileToolButton, songToolButton] {
            button.maxSideExpansion = cap
        }
    }

    /// 109：草稿状态在工具栏里的宽度适配（只动 lvl2 文案显隐，不动图标与圆环）。
    /// D4：工具间距正常 20；仅当 20 间距下装不下容器时自适应收窄（下限 12），
    /// 字数环本身永不隐藏；窄屏仍由文案显隐兜底。
    /// 390 宽：容器 358，5×24 图标 + 4 段工具间距 20 + 末钮后间距 8
    /// + 状态组（对勾 15 + gap 5 + 文案约 39）= 约 267，20 间距装得下。
    /// 320 宽：容器 288，只留对勾态 = 5×24 + 4×12 + 8 + 15 = 191 < 288，
    /// 文案再长装不下时草稿状态改走工具栏上方独立行（完整文案、
    /// 不带重试钮），工具行组隐藏。
    /// 文案排不下时兜底只留对勾（文案隐藏），绝不留半截字加省略号；
    /// 宽回升时文案自动恢复（viewDidLayoutSubviews 每轮重算，同值不重设、不成环）。
    /// 窄屏 5 项之 3：全部状态共用本函数分流，不再只有 level 2 走适配、
    /// level 1／0 直接恢复间距任由截断——level 0／1 改走工具栏上方独立行
    /// （完整文案＋重试钮，工具行组同步隐藏、工具行间距按自适应口径），level 2
    /// 一般走下方原口径，只留对勾在最小间距下仍装不下时也改走独立行；
    /// 编辑态／无级别时独立行隐藏、间距按自适应口径。
    func applyDraftStatusToolbarFit() {
        // 工具行改存引用（buildToolbarRow 赋值）；回退旧查找时须跳过独立行
        // （它也是 toolbarContainer 的 UIStackView 子项，first 会误取它）。
        let toolRow: UIStackView
        if let stored = toolbarToolRow {
            toolRow = stored
        } else if let found = toolbarContainer.subviews.first(where: { $0 is UIStackView && $0 !== draftStatusBanner }) as? UIStackView {
            toolRow = found
        } else {
            return
        }
        let width = toolbarContainer.bounds.width
        guard width > 0 else { return }
        // 109-fix：CGFloat(整数算式) + CGFloat 的混合表达式曾让 CI 编译器报
        // “unable to type-check in reasonable time”——改拆成显式 CGFloat 分步算式。
        // 末钮后 custom 间距 8 仍在（file→spacer），算式保留 +8。
        guard let level = draftStatusLevel, !isEditMode else {
            setDraftStatusBannerVisible(false)
            setToolbarToolRowSpacing(adaptiveToolbarToolRowSpacing(fixedWidth: visibleToolButtonCount * 24 + 8 + Self.draftStatusSlotWidth, containerWidth: width), in: toolRow)
            return
        }
        if level == 0 || level == 1 {
            // 任务2：草稿保存反馈放固定位置——文案常驻工具行右端
            // （与“保存中…”/“已保存”同一位置），不再随级别跳到独立行；
            // 独立行只在文案放不下（窄屏）时补全文案，level 0 时另带重试钮。
            // 0/1 级图标隐藏（网页同款），尾部只剩文案宽；放不下时工具行只留空位。
            if draftStatusGroup.isHidden { draftStatusGroup.isHidden = false }
            let labelWidth = draftStatusLabelTextWidth()
            // 5 钮口径：5×24 图标＋4 段工具间距 20＋末钮后间距 8。
            let withoutLabel: CGFloat = visibleToolButtonCount * 24 + (visibleToolButtonCount - 1) * 20 + 8
            let labelFits = width >= withoutLabel + labelWidth
            draftStatusLabel.isHidden = !labelFits
            draftStatusBannerLabel.isHidden = labelFits
            // P1-8：重试钮只用于写盘失败（level 0）。level 1（文字已保存，图片未保存）
            // 时重跑 saveDraftNow 也救不回图（保存不上传，key 为空的图仍未上传完），不露重试钮；
            // 失败图点图片重试上传（见 didTapImageItem），上传中图等传完自动进下一次保存。
            draftStatusRetryButton.isHidden = (level != 0)
            setDraftStatusBannerVisible(level == 0 || !labelFits)
            // 间距按实际占宽算：文案装得下时组宽＝文案宽（可超槽宽，吃 spacer），
            // 装不下文案隐藏、组只剩最小槽宽占位。
            let occupiedWidth = labelFits ? max(Self.draftStatusSlotWidth, labelWidth) : Self.draftStatusSlotWidth
            setToolbarToolRowSpacing(adaptiveToolbarToolRowSpacing(fixedWidth: visibleToolButtonCount * 24 + 8 + occupiedWidth, containerWidth: width), in: toolRow)
            return
        }
        // level 2：文案显隐与分流按最小间距 12 判定——12 下装得下文案就显文案、
        // 间距自适应收窄兜底；只留对勾在 12 下仍装不下时，草稿状态改走独立行。
        let labelWidth = draftStatusLabelTextWidth()
        // 只留对勾态在最小间距下的定宽：5×24 图标 + 4 段工具间距 12 + 末钮后间距 8
        // + 对勾 15；spacer 两侧自定义间距为 0、spacer 本身吸 slack，不进算式。
        let withoutLabel: CGFloat = visibleToolButtonCount * 24 + (visibleToolButtonCount - 1) * 12 + 8 + 15
        if width >= withoutLabel + 5 + labelWidth {
            // 文案在最小间距下装得下：独立行收起，工具行组恢复显示、文案显示，
            // 间距按自适应口径（12…20）收窄兜底。
            setDraftStatusBannerVisible(false)
            if draftStatusGroup.isHidden { draftStatusGroup.isHidden = false }
            if draftStatusLabel.isHidden { draftStatusLabel.isHidden = false }
            // 大字号下「已保存」实测宽可超槽内文案位：间距按实际组宽算，
            // 组向左吃 spacer 展开，不截尾、不溢出容器。
            let occupiedWidth = max(Self.draftStatusSlotWidth, 15 + 5 + labelWidth)
            setToolbarToolRowSpacing(adaptiveToolbarToolRowSpacing(fixedWidth: visibleToolButtonCount * 24 + 8 + occupiedWidth, containerWidth: width), in: toolRow)
        } else if width >= withoutLabel {
            // 只留对勾在最小间距下装得下：独立行收起，工具行组恢复显示、文案隐藏，
            // 间距按自适应口径收窄兜底。
            setDraftStatusBannerVisible(false)
            if draftStatusGroup.isHidden { draftStatusGroup.isHidden = false }
            if !draftStatusLabel.isHidden { draftStatusLabel.isHidden = true }
            setToolbarToolRowSpacing(adaptiveToolbarToolRowSpacing(fixedWidth: visibleToolButtonCount * 24 + 8 + Self.draftStatusSlotWidth, containerWidth: width), in: toolRow)
        } else {
            // 只留对勾在最小间距下仍装不下：草稿状态改走工具栏上方独立行
            // （完整文案、不带重试钮——level 2 不是写盘失败），工具行组隐藏、
            // 不再与图标抢宽；工具行间距仍按自适应口径（只剩图标）。
            draftStatusRetryButton.isHidden = true
            if !draftStatusGroup.isHidden { BearyMotion.setHidden(true, on: draftStatusGroup) }
            setDraftStatusBannerVisible(true)
            setToolbarToolRowSpacing(adaptiveToolbarToolRowSpacing(fixedWidth: visibleToolButtonCount * 24 + 8 + Self.draftStatusSlotWidth, containerWidth: width), in: toolRow)
        }
    }

    // MARK: - 打 # 浮最近标签（2026-12-15 Li 定）

    /// 浮条搭建：进 transientBarStack（工具栏上方浮层，与删图撤销条同栈），
    /// 固定 44 高不跳高；chips 横滚，触控高 44。初始隐藏、不占位。
    func buildTagHashBar() {
        tagHashBar.backgroundColor = BearyColors.surface2
        tagHashBar.layer.cornerRadius = BearyCorners.single
        tagHashBar.layer.masksToBounds = true
        tagHashBar.translatesAutoresizingMaskIntoConstraints = false
        tagHashBar.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true // 专家包 D 组 06-M01/M05：大字号下限长高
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
            tagHashScrollView.bottomAnchor.constraint(equalTo: tagHashBar.bottomAnchor),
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
        loadKnownTagNames()
        buildMentionBar()
    }

    /// 已知标签装载：本地可见日记（暗格/上锁不露名）按篇时间倒序，
    /// 标签首现序即最近使用序；服务端历史（按篇数序）补在后面去重。
    /// 本地读盘走后台队列，回主线程合并，不挡编辑器打开。
    func loadKnownTagNames() {
        let accountId = SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let entries = BearyDiaryBookStore.visibleLocalEntries(accountId: accountId)
                .sorted { ($0.createdAt ?? 0) > ($1.createdAt ?? 0) }
            var names: [String] = []
            var seen = Set<String>()
            for entry in entries {
                for tag in entry.tags ?? [] {
                    let key = tag.lowercased()
                    if !tag.isEmpty, seen.insert(key).inserted { names.append(tag) }
                }
            }
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.mergeKnownTagNames(names)
            }
        }
        // 本地先行（批2 C）：已知标签只认本地可见篇聚合，不再拉
        // 服务器历史补齐（暗格/上锁标签名不经服务器回流）。
    }

    /// 合并已知标签：已有序不动，新名按传入序追加（小写去重）。
    func mergeKnownTagNames(_ names: [String]) {
        var seen = Set(knownTagNames.map { $0.lowercased() })
        for name in names where !name.isEmpty {
            if seen.insert(name.lowercased()).inserted { knownTagNames.append(name) }
        }
    }

    /// 正文变化入口（textViewDidChange 调）：拼音组合中冻结（不更新浮条、
    /// 不重算，选词空格不关条）；落字后更新浮条并派生 token 标签。
    func handleTagHashTextChange() {
        guard textView.markedTextRange == nil else { return }
        updateTagHashBar()
        updateMentionBar()
        // 提交重算时机：光标前一字是空白/标点（刚打完定界），或正文里
        // 已无任何 #token（整 token 删掉）；其余只加不解绑，删半个字
        // 不立即解绑。失焦提交在 textViewDidEndEditing。
        let ns = (textView.attributedText?.string ?? "") as NSString
        let cursor = min(max(textView.selectedRange.location, 0), ns.length)
        var commit = false
        if cursor > 0 {
            let prev = ns.substring(with: NSRange(location: cursor - 1, length: 1))
            if prev.rangeOfCharacter(from: .whitespacesAndNewlines) != nil
                || prev.rangeOfCharacter(from: .punctuationCharacters) != nil {
                commit = true
            }
        }
        if !commit, hashTokenRanges(in: ns as String).isEmpty, !hashTokenTagKeys.isEmpty {
            commit = true
        }
        // 删除缩短不自动选上（删 #工作 成 #工 不切绑）；提交解绑照常。
        let shrank = ns.length < lastTagHashBodyLength
        lastTagHashBodyLength = ns.length
        if commit || !shrank {
            recomputeHashTokenTags(commit: commit)
        }
    }

    /// 浮条显隐与内容：光标在 #查询段内（# 在行首或空白后、段内无
    /// 空白/标点、长 ≤20）且有已知标签才浮；过滤只删选项不重排，
    /// 至多 5 枚。完整打出已有标签名即自动选上并收条（Li 定）。
    func updateTagHashBar() {
        guard let query = currentTagHashQuery(), !knownTagNames.isEmpty else {
            hideTagHashBar()
            return
        }
        let q = query.text.lowercased()
        if !q.isEmpty, knownTagNames.contains(where: { $0.lowercased() == q }) {
            hideTagHashBar()
            return
        }
        let matches = knownTagNames
            .filter { q.isEmpty || $0.lowercased().hasPrefix(q) }
            .prefix(5)
        guard !matches.isEmpty else {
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
            chip.tag = knownTagNames.firstIndex(of: name) ?? 0
            chip.addTarget(self, action: #selector(didTapTagHashChip(_:)), for: .touchUpInside)
            chip.bearyAddPressFeedback()
            chip.translatesAutoresizingMaskIntoConstraints = false
            chip.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            tagHashStackView.addArrangedSubview(chip)
        }
        if tagHashBar.isHidden {
            tagHashBar.isHidden = false
            refreshTransientBarContainer()
        }
    }

    func hideTagHashBar() {
        tagHashQueryRange = nil
        guard !tagHashBar.isHidden else { return }
        tagHashBar.isHidden = true
        refreshTransientBarContainer()
    }

    /// 点 chip：#查询段整段替换为 #标签名（中文后不强加空格，光标停
    /// 标签尾）；走 insertText 合并为一次 Undo，并触发 textViewDidChange
    /// 派生关联。替换前重核查询段仍对得上正文，防浮条过期误替换。
    @objc func didTapTagHashChip(_ sender: UIButton) {
        guard textView.markedTextRange == nil,
              knownTagNames.indices.contains(sender.tag),
              let range = tagHashQueryRange else { return }
        let name = knownTagNames[sender.tag]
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
        guard textView.markedTextRange == nil, !tagHashBar.isHidden,
              let first = tagHashStackView.arrangedSubviews.first as? UIButton else {
            return false
        }
        didTapTagHashChip(first)
        return true
    }

    /// 光标当前 #查询段：从光标往回找 #，段内不许有空白/标点/附件占位，
    /// # 须在行首或空白后；查询长（# 后字数）≤20（标签上限）。
    func currentTagHashQuery() -> (range: NSRange, text: String)? {
        let ns = (textView.attributedText?.string ?? "") as NSString
        let cursor = min(max(textView.selectedRange.location, 0), ns.length)
        guard textView.selectedRange.length == 0, cursor > 0 else { return nil }
        var i = cursor - 1
        while i >= 0, cursor - i <= 21 {
            let ch = ns.substring(with: NSRange(location: i, length: 1))
            if ch == "#" {
                if i > 0 {
                    let before = ns.substring(with: NSRange(location: i - 1, length: 1))
                    guard before.rangeOfCharacter(from: .whitespacesAndNewlines) != nil else { return nil }
                }
                let range = NSRange(location: i, length: cursor - i)
                return (range, ns.substring(with: NSRange(location: i + 1, length: cursor - i - 1)))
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

    /// 正文全部 #token 段（# 在行首或空白后、后跟已知标签名最长匹配）：
    /// 返回 (标签名, token 段含 #)。标点/空白/文末定界，中文紧跟靠
    /// 最长匹配定界（#旅行记事 里已知 旅行 即认旅行）。
    func hashTokenRanges(in body: String) -> [(name: String, range: NSRange)] {
        let candidates = (knownTagNames + selectedTags)
            .sorted { $0.count > $1.count }
        guard !candidates.isEmpty else { return [] }
        let ns = body as NSString
        var result: [(name: String, range: NSRange)] = []
        var i = 0
        while i < ns.length {
            let ch = ns.substring(with: NSRange(location: i, length: 1))
            let atBoundary = i == 0
                || ns.substring(with: NSRange(location: i - 1, length: 1))
                    .rangeOfCharacter(from: .whitespacesAndNewlines) != nil
            if ch == "#", atBoundary {
                var matched: String?
                for name in candidates {
                    let nameRange = NSRange(location: i + 1, length: (name as NSString).length)
                    guard nameRange.location + nameRange.length <= ns.length else { continue }
                    if ns.substring(with: nameRange).lowercased() == name.lowercased() {
                        matched = name
                        break
                    }
                }
                if let name = matched {
                    let length = 1 + (name as NSString).length
                    result.append((name, NSRange(location: i, length: length)))
                    i += length
                    continue
                }
            }
            i += 1
        }
        return result
    }

    /// token 派生重算：派生集 = 正文 token 标签（去重，重复出现删一
    /// 不解绑）。非提交只加（完整打出即选上）；提交时解绑已消失的
    /// token 标签，存量/选择器标签（不在 token 集里）不动。
    func recomputeHashTokenTags(commit: Bool) {
        let body = textView.attributedText?.string ?? ""
        let derived = hashTokenRanges(in: body)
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
        if textView.markedTextRange != nil { textView.unmarkText() }
        hideTagHashBar()
        recomputeHashTokenTags(commit: true)
    }
}

// MARK: - 天气选择器（2026-12-16 Li 定：点天气弹弹窗手动选，自动识别在设置里）

/// 3×3 官方 icon_wx_* 网格＋底部「清除天气」；选中墨边＋对勾，点选即落定收起。
/// 图标整组轻动态（填色描边同变换）：幅度克制，减动效静态，离屏即停。
final class BearyWeatherPickerSheetViewController: UIViewController, BearySystemSheetSizing {
    private let selectedKey: String?
    private let onPick: (String?) -> Void
    private let order = ["sun", "cloud", "cloudy", "rain", "snow", "fog", "thunder", "wind", "night"]
    private var iconViews: [(key: String, view: UIImageView)] = []
    private var lottieOverlays: [String: BearyEmoteView] = [:]
    private let titleLabel = UILabel()

    init(selectedKey: String?, onPick: @escaping (String?) -> Void) {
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
        view.addSubview(title)

        let grid = UIStackView()
        grid.axis = .vertical
        grid.spacing = BearySpace.sm
        // 三行等高：量高有余量时均摊到行，不堆进标题与网格之间成空块
        // （2026-12-17 Li 真机：标题下空一大截）。
        grid.distribution = .fillEqually
        grid.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(grid)
        for row in 0..<3 {
            let rowStack = UIStackView()
            rowStack.axis = .horizontal
            rowStack.spacing = BearySpace.sm
            rowStack.distribution = .fillEqually
            for col in 0..<3 {
                rowStack.addArrangedSubview(makeCell(key: order[row * 3 + col]))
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
        clear.bearyAddPressFeedback()
        view.addSubview(clear)

        NSLayoutConstraint.activate([
            // 顶距走全站标题口径（抓手区＋lg），不锚安全区：安全区顶随
            // 呈现状态变，量高公式对不上就会多出空块。
            title.topAnchor.constraint(equalTo: view.topAnchor, constant: BearySheetChrome.titleTopInset),
            title.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: BearySpace.lg),
            grid.topAnchor.constraint(equalTo: title.bottomAnchor, constant: BearySpace.lg),
            grid.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: BearySpace.lg),
            grid.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -BearySpace.lg),
            clear.topAnchor.constraint(equalTo: grid.bottomAnchor, constant: BearySpace.lg),
            clear.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: BearySpace.lg),
            clear.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -BearySpace.lg),
            clear.heightAnchor.constraint(greaterThanOrEqualToConstant: 52),
            clear.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -BearySpace.lg),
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
        let iconView = UIImageView(image: BearyIconImages.image(named: "icon_wx_\(key)", pointSize: 28))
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
            BearyWeatherLottie.play(weatherKey: entry.key, iconView: entry.view, overlay: &overlay)
            lottieOverlays[entry.key] = overlay
        }
    }

    /// 关闭门控：正常走系统 sheet 动画；减动效时短淡出再无动画关闭，
    /// 不滑动、也不硬切。
    private func dismissPicker() {
        guard UIAccessibility.isReduceMotionEnabled else {
            dismiss(animated: BearyMotion.animated(true))
            return
        }
        UIView.animate(withDuration: BearyMotion.micro, delay: 0,
                       options: [BearyMotion.easeIn, .beginFromCurrentState],
                       animations: { self.view.alpha = 0 },
                       completion: { _ in self.dismiss(animated: false) })
    }

    @objc private func cellTapped(_ sender: UIButton) {
        onPick(order[sender.tag])
        dismissPicker()
    }

    @objc private func clearTapped() {
        onPick(nil)
        dismissPicker()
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
                + BearySpace.lg + 52 + BearySpace.lg,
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

    func updateMentionBar() {
        guard let query = currentMentionQuery() else {
            hideMentionBar()
            return
        }
        let q = query.text
        var names = BearyPeopleStore.people().map { $0.name }
            .filter { q.isEmpty || $0.hasPrefix(q) }
        names = Array(names.prefix(5))
        // 没建档的名字也能 @：最后一枚新建并关联。
        if !q.isEmpty, !names.contains(q) { names.append(q) }
        guard !names.isEmpty else {
            hideMentionBar()
            return
        }
        mentionQueryRange = query.range
        mentionNames = names
        for sub in mentionStackView.arrangedSubviews {
            mentionStackView.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }
        for (idx, name) in names.enumerated() {
            let chip = BearyHit44Button(type: .system)
            BearyPillButton.configureDisplay(chip)
            chip.setTitle("@" + name, for: .normal)
            chip.setTitleColor(BearyColors.ink, for: .normal)
            chip.accessibilityLabel = name
            chip.tag = idx
            chip.addTarget(self, action: #selector(didTapMentionChip(_:)), for: .touchUpInside)
            chip.bearyAddPressFeedback()
            chip.translatesAutoresizingMaskIntoConstraints = false
            chip.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            mentionStackView.addArrangedSubview(chip)
        }
        if mentionBar.isHidden {
            mentionBar.isHidden = false
            refreshTransientBarContainer()
        }
    }

    func hideMentionBar() {
        mentionQueryRange = nil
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
        BearyPeopleStore.addPerson(name: name)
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
