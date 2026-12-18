import UIKit

// 快照预览（2026-11-14 Li 定版，照截图改成底部弹窗两层中的预览层；
// 原「快照对比」页替换为本页：不再并排对比新旧版，只展示快照文字内容）。
// 标题「快照预览」，副行「时间 · 保存成功」；正文为快照文字（标题有则占首行，
// 与恢复写回的 title＋content 同款——服务端恢复同时写回两者）；
// 提示「请先核对快照内容。恢复前会先备份现在的文字，恢复后需手动保存。」；
// 底部橙色满宽钮「恢复到编辑器」。
// 恢复语义（与截图注文一致）：点按钮不直接写库，只把快照文字载入编辑器、
// 手动保存才落盘；保存时服务端 PUT 先把恢复前版本存为快照（既有口径），
// 故恢复前备份有兜底、不调 POST restore（它会直接写库，等于自动保存）。
// 星标能力保留：右上角星形钮，已星标实心金星、未星标空心灰星
// （与收藏实心金／空心墨同口径，图标表状态），沿用原 star 接口。

final class BearySnapshotPreviewViewController: UIViewController, BearySystemSheetSizing {
    var onStarChanged: ((Int, Bool) -> Void)?
    /// 离线待同步账（批3支11）：离线失败传目标态记账，成功／非离线
    /// 失败回滚传 nil 销账；列表页落盘，下次对账重放。
    var onStarPending: ((Int, Bool?) -> Void)?
    var onRestoreToEditor: ((BearyEntrySnapshot) -> Void)?

    private let entryId: String
    private var snapshot: BearyEntrySnapshot
    /// 打开弹窗时冻结的当前版文字（标题＋正文同 displayText 口径）；
    /// nil＝拿不到当前版（冲突副本原篇已暗格／上锁／删除），只显快照原文不对比。
    private let frozenCurrentText: String?
    /// 后台 diff 结果缓存：动态字号重排只重渲染、不重算。
    private var diffResult: BearySnapshotDiff.Result?
    private var diffWorkItem: DispatchWorkItem?
    private var diffGeneration = 0
    /// 跨线程取消标记（锁保护）：后台引擎只读它，不直读主线程的代次变量。
    private let diffCancelLock = NSLock()
    private var diffCancelledFlag = false
    private func setDiffCancelled(_ value: Bool) {
        diffCancelLock.lock(); diffCancelledFlag = value; diffCancelLock.unlock()
    }
    private func isDiffCancelled() -> Bool {
        diffCancelLock.lock(); defer { diffCancelLock.unlock() }
        return diffCancelledFlag
    }
    /// 渲染后每段在正文中的区间（点按命中用），与 diffResult.segments 同序。
    private var segmentRanges: [NSRange] = []
    /// 已展开的折叠删除段下标。
    private var expandedCollapsed: Set<Int> = []

    private var starRequestInFlight = false

    private let titleLabel = UILabel()
    private let starButton = UIButton(type: .system)
    private let subtitleLabel = UILabel()
    private let summaryLabel = UILabel()
    private let contentTextView = UITextView()
    private let pinnedCard = UIView()
    private let pinnedTextView = UITextView()
    private let pinnedCloseButton = UIButton(type: .system)
    private let noteLabel = UILabel()
    private var summaryHeightConstraint: NSLayoutConstraint?
    private var pinnedHeightConstraint: NSLayoutConstraint?
    private let restoreButton = BearyButton.make(style: .primaryPill(.orange), title: NSLocalizedString("snapshot.restore", comment: ""))
    private var textHeightConstraint: NSLayoutConstraint?

    /// 量高缓存（快照弹窗卡顿根因，见 updateTextHeight / updatePreferredContentSize）：
    /// viewDidLayoutSubviews 每轮布局都会进，高度动画期间也会反复进；
    /// 正文固定、只随宽度变，宽度没变时不再反复整篇排版、整树量高。
    private var lastTextMeasuredWidth: CGFloat = -1
    private var lastMeasuredWidth: CGFloat = -1
    private var lastMeasuredTextHeight: CGFloat = -1
    private var lastMeasuredSafeAreaBottom: CGFloat = -1
    private var lastFittingHeight: CGFloat = 0

    /// 正文区最高 360pt，超出内部滚动；最少 80pt，空内容也不塌。
    private static let maxTextHeight: CGFloat = 360
    private static let minTextHeight: CGFloat = 80

    init(entryId: String, snapshot: BearyEntrySnapshot, currentTitle: String? = nil, currentContent: String? = nil) {
        self.entryId = entryId
        self.snapshot = snapshot
        // 冻结当前版：弹窗打开后原篇再改也不漂移（标题有则占首行同快照口径）。
        if let currentContent = currentContent {
            self.frozenCurrentText = Self.displayText(title: currentTitle, content: currentContent)
        } else {
            self.frozenCurrentText = nil
        }
        super.init(nibName: nil, bundle: nil)
    }

    deinit { diffWorkItem?.cancel() }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        BearySheetChrome.applyTopCorners(to: view)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.text = NSLocalizedString("snapshot.preview_title", comment: "")
        BearySheetChrome.configureTitle(titleLabel)
        view.addSubview(titleLabel)

        starButton.translatesAutoresizingMaskIntoConstraints = false
        starButton.setImage(BearyIconImages.image(named: snapshot.isStarred ? "icon_star_fill" : "icon_star", pointSize: 24), for: .normal)
        starButton.addTarget(self, action: #selector(starTapped), for: .touchUpInside)
        starButton.bearyAddPressFeedback()
        // 本地冲突副本无服务端 id、不能星标：藏星标钮，不留点了没反应的钮。
        starButton.isHidden = snapshot.id == nil
        refreshStarButton()
        view.addSubview(starButton)

        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        subtitleLabel.font = BearyDynamicType.captionFont()
        subtitleLabel.adjustsFontForContentSizeCategory = true
        subtitleLabel.textColor = BearyColors.gray
        subtitleLabel.text = snapshot.displayDateString.isEmpty ? NSLocalizedString("snapshot.saved", comment: "") : String(format: NSLocalizedString("snapshot.saved_at", comment: ""), snapshot.displayDateString)
        view.addSubview(subtitleLabel)

        // 对比摘要＋图例：diff 算完才显（先显快照原文，算完一次渲染防闪跳）。
        summaryLabel.translatesAutoresizingMaskIntoConstraints = false
        summaryLabel.font = BearyDynamicType.captionFont()
        summaryLabel.adjustsFontForContentSizeCategory = true
        summaryLabel.textColor = BearyColors.gray
        summaryLabel.numberOfLines = 0
        summaryLabel.isHidden = true
        view.addSubview(summaryLabel)

        contentTextView.translatesAutoresizingMaskIntoConstraints = false
        contentTextView.isEditable = false
        contentTextView.isScrollEnabled = true
        contentTextView.backgroundColor = .clear
        contentTextView.textContainerInset = .zero
        contentTextView.textContainer.lineFragmentPadding = 0
        applyContentText()
        // 点按／长按改动段钉住原句卡（长按仅辅助，不与滚动抢：
        // 文本不可选、长按不触发选字）。
        let tap = UITapGestureRecognizer(target: self, action: #selector(contentTapped(_:)))
        tap.cancelsTouchesInView = false
        contentTextView.addGestureRecognizer(tap)
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(contentTapped(_:)))
        longPress.minimumPressDuration = 0.35
        longPress.cancelsTouchesInView = false
        contentTextView.addGestureRecognizer(longPress)
        view.addSubview(contentTextView)

        // 原句钉住卡：点按改动／删除／新增段出现，可滚动、可关闭，
        // 不随松手消失（手指遮字、读不完是按住浮卡的旧问题）。
        pinnedCard.translatesAutoresizingMaskIntoConstraints = false
        pinnedCard.backgroundColor = BearyColors.surface2
        pinnedCard.layer.cornerRadius = BearyCorners.single
        pinnedCard.isHidden = true
        view.addSubview(pinnedCard)
        pinnedTextView.translatesAutoresizingMaskIntoConstraints = false
        pinnedTextView.isEditable = false
        pinnedTextView.backgroundColor = .clear
        pinnedTextView.textContainerInset = .zero
        pinnedTextView.textContainer.lineFragmentPadding = 0
        pinnedTextView.font = BearyDynamicType.secondaryFont()
        pinnedTextView.adjustsFontForContentSizeCategory = true
        pinnedTextView.textColor = BearyColors.ink
        pinnedCard.addSubview(pinnedTextView)
        pinnedCloseButton.translatesAutoresizingMaskIntoConstraints = false
        pinnedCloseButton.setImage(BearyIconImages.image(named: "icon_close", pointSize: 16), for: .normal)
        pinnedCloseButton.tintColor = BearyColors.gray
        pinnedCloseButton.accessibilityLabel = NSLocalizedString("common.close", comment: "")
        pinnedCloseButton.addTarget(self, action: #selector(pinnedCloseTapped), for: .touchUpInside)
        pinnedCloseButton.bearyAddPressFeedback()
        pinnedCard.addSubview(pinnedCloseButton)

        noteLabel.translatesAutoresizingMaskIntoConstraints = false
        noteLabel.font = BearyDynamicType.captionFont()
        noteLabel.adjustsFontForContentSizeCategory = true
        noteLabel.textColor = BearyColors.gray
        noteLabel.numberOfLines = 0
        noteLabel.text = NSLocalizedString("snapshot.restore_note", comment: "")
        view.addSubview(noteLabel)

        restoreButton.translatesAutoresizingMaskIntoConstraints = false
        restoreButton.addTarget(self, action: #selector(restoreTapped), for: .touchUpInside)
        restoreButton.bearyAddPressFeedback()
        view.addSubview(restoreButton)

        let textHeight = contentTextView.heightAnchor.constraint(equalToConstant: Self.minTextHeight)
        textHeightConstraint = textHeight
        let summaryHeight = summaryLabel.heightAnchor.constraint(equalToConstant: 0)
        summaryHeightConstraint = summaryHeight
        let pinnedHeight = pinnedCard.heightAnchor.constraint(equalToConstant: 0)
        pinnedHeightConstraint = pinnedHeight
        NSLayoutConstraint.activate([
            // 顶部留白与旧抓手区等高（抓手顶 10＋高 4＋标题间距 16）：系统抓手占顶区，标题位置不动。
            titleLabel.topAnchor.constraint(equalTo: view.topAnchor, constant: BearySheetChrome.titleTopInset),
            titleLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            // 标题不压星标钮：右界让到星标钮左侧 8pt，长标题截断。
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: starButton.leadingAnchor, constant: -8),

            starButton.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            starButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            starButton.widthAnchor.constraint(equalToConstant: 44),
            starButton.heightAnchor.constraint(equalToConstant: 44),

            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 4),
            subtitleLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            subtitleLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),

            summaryLabel.topAnchor.constraint(equalTo: subtitleLabel.bottomAnchor, constant: 8),
            summaryLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            summaryLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            summaryHeight,

            contentTextView.topAnchor.constraint(equalTo: summaryLabel.bottomAnchor, constant: 16),
            contentTextView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            contentTextView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            textHeight,

            pinnedCard.topAnchor.constraint(equalTo: contentTextView.bottomAnchor, constant: 12),
            pinnedCard.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            pinnedCard.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            pinnedHeight,

            pinnedTextView.topAnchor.constraint(equalTo: pinnedCard.topAnchor, constant: 12),
            pinnedTextView.leadingAnchor.constraint(equalTo: pinnedCard.leadingAnchor, constant: 12),
            pinnedTextView.trailingAnchor.constraint(equalTo: pinnedCloseButton.leadingAnchor, constant: -4),
            pinnedTextView.bottomAnchor.constraint(equalTo: pinnedCard.bottomAnchor, constant: -12),

            pinnedCloseButton.topAnchor.constraint(equalTo: pinnedCard.topAnchor),
            pinnedCloseButton.trailingAnchor.constraint(equalTo: pinnedCard.trailingAnchor),
            pinnedCloseButton.widthAnchor.constraint(equalToConstant: 44),
            pinnedCloseButton.heightAnchor.constraint(equalToConstant: 44),

            noteLabel.topAnchor.constraint(equalTo: pinnedCard.bottomAnchor, constant: 16),
            noteLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            noteLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),

            restoreButton.topAnchor.constraint(equalTo: noteLabel.bottomAnchor, constant: 16),
            restoreButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            restoreButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            restoreButton.heightAnchor.constraint(greaterThanOrEqualToConstant: BearyButtonStyle.primaryPill(.orange).height),
            restoreButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -BearySystemSheet.contentBottomPadding),
        ])
        startDiffIfNeeded()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        // 关弹窗取消后台 diff，不留无主计算。
        diffGeneration += 1
        setDiffCancelled(true)
        diffWorkItem?.cancel()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateTextHeight()
        updatePreferredContentSize()
    }

    /// 字号档变化时量高缓存失效，下一帧按新字号重算。
    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            lastTextMeasuredWidth = -1
            lastMeasuredWidth = -1
            // 大字号实时变化：正文富文本按当前字号重算重赋
            // （标题／副行／提示走 adjustsFontForContentSizeCategory 自动跟随）。
            if diffResult != nil {
                renderDiff()
            } else {
                applyContentText()
            }
        }
    }

    /// 正文区按内容高撑开（上限 360pt 内部滚动），宽/字号档变化时跟帧补齐。
    /// 卡顿根因：此前每轮 viewDidLayoutSubviews 都调 contentTextView.layoutIfNeeded()
    /// 强制整篇 TextKit 排版再读 contentSize，高度动画期间每轮都排一遍；
    /// 正文在 viewDidLoad 后固定、只随宽度变，宽度没变直接跳过。
    private func updateTextHeight() {
        let width = view.bounds.width
        if width == lastTextMeasuredWidth { return }
        lastTextMeasuredWidth = width
        contentTextView.layoutIfNeeded()
        let contentHeight = contentTextView.contentSize.height
        let height = min(max(contentHeight, Self.minTextHeight), Self.maxTextHeight)
        if textHeightConstraint?.constant != height {
            textHeightConstraint?.constant = height
        }
    }

    /// 按当前宽度算内容高，推给系统 sheet 当 detent 高；宽/字号档变化时跟帧补齐。
    /// extraBottomInset 只在进场前（未进窗口、安全区为 0）用调用方的安全区补齐。
    /// 同列表层：只有宽／正文高／底安全区变了才重算 systemLayoutSizeFitting，
    /// 其余布局轮次复用上次量到的高，不再每轮整树量一遍。
    func updatePreferredContentSize(extraBottomInset: CGFloat = 0) {
        let width = view.bounds.width > 0 ? view.bounds.width : 375
        let textHeight = textHeightConstraint?.constant ?? 0
        let safeBottom = view.safeAreaInsets.bottom
        let fittingHeight: CGFloat
        if width == lastMeasuredWidth && textHeight == lastMeasuredTextHeight && safeBottom == lastMeasuredSafeAreaBottom {
            fittingHeight = lastFittingHeight
        } else {
            let target = CGSize(width: width, height: UIView.layoutFittingCompressedSize.height)
            let size = view.systemLayoutSizeFitting(target, withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
            fittingHeight = size.height
            lastMeasuredWidth = width
            lastMeasuredTextHeight = textHeight
            lastMeasuredSafeAreaBottom = safeBottom
            lastFittingHeight = fittingHeight
        }
        let height = ceil(fittingHeight) + extraBottomInset
        let preferred = CGSize(width: width, height: height)
        if preferredContentSize != preferred {
            preferredContentSize = preferred
            BearySystemSheet.refreshDetentsIfNeeded(for: self)
        }
    }

    /// 展示文本：标题（有则）占首行，正文随后（与原对比页同款）。
    private static func displayText(title: String?, content: String) -> String {
        guard let title = title, !title.isEmpty else { return content }
        return content.isEmpty ? title : "\(title)\n\(content)"
    }

    /// 正文富文本按当前字号生成（secondaryFont 走 scaledFont，字号档变了须重算重赋）。
    private func applyContentText() {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineHeightMultiple = BearyDynamicType.bodyLineHeightMultiple
        paragraph.lineBreakMode = .byCharWrapping
        // 快照正文里的 [mood:] 记号走卡片同款渲染（原先纯文本直显，
        // 记号原文会露出来）；行高/断行口径与原来一致。快照不存图片，
        // [gif:] 记号按既有兜底留原文。
        contentTextView.attributedText = BearyText.inlineAttributedText(from: Self.displayText(title: snapshot.title, content: snapshot.content ?? ""), font: BearyDynamicType.secondaryFont(), color: BearyColors.ink, paragraphStyle: paragraph, dark: traitCollection.userInterfaceStyle == .dark, gifImageKeys: nil)
    }


    // MARK: - 与当前版对比（小细节6）

    /// 后台算 diff：正文先显快照原文，算完一次渲染（防闪跳）；
    /// 代次＋取消标记双守，关弹窗／重开不串结果。
    private func startDiffIfNeeded() {
        guard let current = frozenCurrentText else { return }
        let old = Self.displayText(title: snapshot.title, content: snapshot.content ?? "")
        diffGeneration += 1
        setDiffCancelled(false)
        let generation = diffGeneration
        let item = DispatchWorkItem { [weak self] in
            // 取消口径：关弹窗推进代次，引擎周期检查代次即退出。
            let result = BearySnapshotDiff.compute(old: old, new: current,
                                                   isCancelled: { self?.isDiffCancelled() ?? true })
            DispatchQueue.main.async {
                guard let self = self, self.diffGeneration == generation, let result = result else { return }
                self.diffResult = result
                self.renderDiff()
            }
        }
        diffWorkItem = item
        DispatchQueue.global(qos: .userInitiated).async(execute: item)
    }

    /// 按缓存的 diff 结果渲染：动态字号变化只走这里，不重算。
    /// 改动＝橙底纹＋下划线（不只靠颜色）；删除＝灰红删除线；
    /// 新增＝淡显＋下划线；折叠删除＝一行占位，点按展开。
    private func renderDiff() {
        guard let result = diffResult else { return }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineHeightMultiple = BearyDynamicType.bodyLineHeightMultiple
        paragraph.lineBreakMode = .byCharWrapping
        let font = BearyDynamicType.secondaryFont()
        let base: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: BearyColors.ink, .paragraphStyle: paragraph,
        ]
        let attributed = NSMutableAttributedString()
        segmentRanges = []
        for (index, segment) in result.segments.enumerated() {
            let start = attributed.length
            switch segment.kind {
            case .unchanged:
                attributed.append(NSAttributedString(string: segment.newText, attributes: base))
            case .changed:
                let piece = NSMutableAttributedString(string: segment.newText, attributes: base)
                if let range = segment.highlightRangeInNew, range.length > 0 {
                    piece.addAttributes([
                        .backgroundColor: BearyColors.orange.withAlphaComponent(0.85),
                        .foregroundColor: BearyColors.onBrand,
                        .underlineStyle: NSUnderlineStyle.single.rawValue,
                    ], range: range)
                } else {
                    piece.addAttributes([
                        .backgroundColor: BearyColors.orange.withAlphaComponent(0.35),
                        .underlineStyle: NSUnderlineStyle.single.rawValue,
                    ], range: NSRange(location: 0, length: piece.length))
                }
                attributed.append(piece)
            case .added:
                var attrs = base
                attrs[.foregroundColor] = BearyColors.alpha(BearyColors.ink, 0.75)
                attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
                attrs[.underlineColor] = BearyColors.orange
                attributed.append(NSAttributedString(string: segment.newText, attributes: attrs))
            case .deleted:
                var attrs = base
                attrs[.foregroundColor] = BearyColors.alpha(BearyColors.destructiveText, 0.75)
                attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                attributed.append(NSAttributedString(string: segment.oldText, attributes: attrs))
            case .collapsedDeleted:
                if expandedCollapsed.contains(index) {
                    var attrs = base
                    attrs[.foregroundColor] = BearyColors.alpha(BearyColors.destructiveText, 0.75)
                    attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                    attributed.append(NSAttributedString(string: segment.oldText, attributes: attrs))
                } else {
                    var attrs = base
                    attrs[.foregroundColor] = BearyColors.gray
                    attrs[.font] = BearyDynamicType.captionFont()
                    let text = NSString.localizedStringWithFormat(NSLocalizedString("snapshot.diff.collapsed", comment: "") as NSString, segment.collapsedCount) as String
                    attributed.append(NSAttributedString(string: text + "\n", attributes: attrs))
                }
            }
            segmentRanges.append(NSRange(location: start, length: attributed.length - start))
        }
        if result.isNoChange {
            // 无变化空态：正文照显当前版，摘要说清相同。
            attributed.setAttributedString(NSAttributedString(
                string: frozenCurrentText ?? "", attributes: base))
            segmentRanges = []
        }
        contentTextView.attributedText = attributed
        updateSummary(result)
        updateDiffAccessibility(result)
        // 正文高度随对比渲染变化：量高缓存失效，下一帧重算。
        lastTextMeasuredWidth = -1
        lastMeasuredWidth = -1
        view.setNeedsLayout()
    }

    private func updateSummary(_ result: BearySnapshotDiff.Result) {
        if result.isNoChange {
            summaryLabel.text = NSLocalizedString("snapshot.diff.no_change", comment: "")
        } else {
            let counts = String(format: NSLocalizedString("snapshot.diff.summary", comment: ""),
                                result.changedCount, result.addedCount, result.deletedCount)
            summaryLabel.text = counts + " · " + NSLocalizedString("snapshot.diff.legend", comment: "")
        }
        summaryLabel.isHidden = false
        let summaryWidth = max(view.bounds.width - 32, 200)
        summaryLabel.preferredMaxLayoutWidth = summaryWidth
        summaryHeightConstraint?.constant = summaryLabel.sizeThatFits(
            CGSize(width: summaryWidth, height: .greatestFiniteMagnitude)).height
    }

    /// VoiceOver：摘要进标签，改动段给自定义动作逐个查看原句（上限 20）。
    private func updateDiffAccessibility(_ result: BearySnapshotDiff.Result) {
        contentTextView.accessibilityLabel = summaryLabel.text
        var actions: [UIAccessibilityCustomAction] = []
        var ordinal = 0
        for (index, segment) in result.segments.enumerated() where segment.isActionable {
            ordinal += 1
            if ordinal > 20 { break }
            let name = String(format: NSLocalizedString("snapshot.diff.view_change", comment: ""), ordinal)
            actions.append(UIAccessibilityCustomAction(name: name) { [weak self] _ in
                self?.showPinned(forSegmentAt: index)
                return true
            })
        }
        contentTextView.accessibilityCustomActions = actions.isEmpty ? nil : actions
    }

    @objc private func contentTapped(_ gesture: UIGestureRecognizer) {
        if let longPress = gesture as? UILongPressGestureRecognizer, longPress.state != .began { return }
        guard let result = diffResult else { return }
        // 手势点转 textContainer 坐标：加滚动偏移、减内边距（现为零也照减，
        // 以后改 inset 不错位）；点在空白处 glyph 矩形不含点则不命中。
        var point = gesture.location(in: contentTextView)
        point.x += contentTextView.contentOffset.x - contentTextView.textContainerInset.left
        point.y += contentTextView.contentOffset.y - contentTextView.textContainerInset.top
        let layoutManager = contentTextView.layoutManager
        let textContainer = contentTextView.textContainer
        var fraction: CGFloat = 0
        let glyphIndex = layoutManager.glyphIndex(for: point, in: textContainer, fractionOfDistanceThroughGlyph: &fraction)
        guard glyphIndex < layoutManager.numberOfGlyphs else { return }
        let glyphRect = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyphIndex, length: 1), in: textContainer)
        guard glyphRect.insetBy(dx: -4, dy: -4).contains(point) else { return }
        let charIndex = layoutManager.characterIndexForGlyph(at: glyphIndex)
        guard let index = segmentRanges.firstIndex(where: { NSLocationInRange(charIndex, $0) }),
              result.segments[index].isActionable else { return }
        if result.segments[index].kind == .collapsedDeleted, !expandedCollapsed.contains(index) {
            expandedCollapsed.insert(index)
            renderDiff()
            return
        }
        showPinned(forSegmentAt: index)
    }

    /// 钉住原句卡：改动显原句、删除显已删除原文、新增显新增句；
    /// 卡内可滚动、点关闭收起，不随松手消失。
    private func showPinned(forSegmentAt index: Int) {
        guard let result = diffResult, index < result.segments.count else { return }
        let segment = result.segments[index]
        let title: String
        let body: String
        switch segment.kind {
        case .changed:
            title = NSLocalizedString("snapshot.diff.original", comment: "")
            body = segment.oldText
        case .deleted, .collapsedDeleted:
            title = NSLocalizedString("snapshot.diff.deleted", comment: "")
            body = segment.oldText
        case .added:
            title = NSLocalizedString("snapshot.diff.added", comment: "")
            body = segment.newText
        case .unchanged:
            return
        }
        pinnedTextView.text = title + "：" + body.trimmingCharacters(in: .whitespacesAndNewlines)
        pinnedCard.isHidden = false
        // 卡高按内容撑、上限 120 内部滚动。
        let width = max(view.bounds.width - 32 - 68, 200)
        let fitting = pinnedTextView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        pinnedHeightConstraint?.constant = min(max(fitting.height + 24, 48), 120)
        lastMeasuredWidth = -1
        view.setNeedsLayout()
        UIAccessibility.post(notification: .layoutChanged, argument: pinnedTextView)
    }

    @objc private func pinnedCloseTapped() {
        pinnedCard.isHidden = true
        pinnedHeightConstraint?.constant = 0
        lastMeasuredWidth = -1
        view.setNeedsLayout()
    }

    private func refreshStarButton() {
        starButton.setImage(BearyIconImages.image(named: snapshot.isStarred ? "icon_star_fill" : "icon_star", pointSize: 24), for: .normal)
        starButton.tintColor = snapshot.isStarred ? BearyColors.bookmarkGold : BearyColors.gray
        // 动词标签＋selected trait：听得出点按是加还是取消。
        starButton.accessibilityLabel = NSLocalizedString(
            snapshot.isStarred ? "snapshot.star.remove" : "snapshot.star.add", comment: "")
        starButton.accessibilityTraits = snapshot.isStarred ? [.button, .selected] : [.button]
    }

    @objc private func starTapped() {
        guard let snapshotId = snapshot.id, !starRequestInFlight else { return }
        // 乐观更新（2026-11-28 Li 定）：点按即翻色，不等回包；失败翻回＋toast。
        // 回滚留旧值：previousStarred 在内存里现成。按钮在途不再禁用（禁用会把
        // 刚翻过去的星标压暗），二次点按由 starRequestInFlight 挡住。
        let previousStarred = snapshot.isStarred
        // 快照星标长期保留是 Plus 权益：免费不能新加星标；已有星标
        // 可取消，存量星标不自动摘。
        if !previousStarred,
           !BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser) {
            BearyPlusGate.presentPlusPage(from: self)
            return
        }
        let targetStarred = !previousStarred
        snapshot.starred = targetStarred ? 1 : 0
        refreshStarButton()
        onStarChanged?(snapshotId, targetStarred)
        // 本地生成快照（负 id）或非云路线：星标只落本地真源，
        // 正 id 记待同步账待云路对账，不直连服务器（批3 C）。
        let accountId = SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
        if snapshotId < 0 || !BearySyncRouter.allowsBearyServerSync(accountId: accountId) {
            if snapshotId > 0 { onStarPending?(snapshotId, targetStarred) }
            return
        }
        starRequestInFlight = true
        requestStarToggle(snapshotId: snapshotId, previousStarred: previousStarred, retriesLeft: 1)
    }

    /// 星标取反请求：成功以服务端回包的 starred 为准覆盖本地值；
    /// 4xx／业务错误立刻回滚，5xx／网络／超时后台重试一次（重试仍失败再回滚）。
    /// 传输层对本 POST 不重试（uploadMaxRetries = 0），这里的一次是唯一一次重试；
    /// 离线不追试（重试必败）。
    private func requestStarToggle(snapshotId: Int, previousStarred: Bool, retriesLeft: Int) {
        BearyAPI.shared.toggleSnapshotStar(entryId: entryId, snapshotId: snapshotId) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .success(let resp):
                    let starred = (resp.starred ?? 0) == 1
                    self.snapshot.starred = starred ? 1 : 0
                    self.refreshStarButton()
                    self.onStarChanged?(snapshotId, starred)
                    self.onStarPending?(snapshotId, nil)
                    self.starRequestInFlight = false
                case .failure(let error):
                    if retriesLeft > 0 && self.isRetryableStarError(error) {
                        self.requestStarToggle(snapshotId: snapshotId, previousStarred: previousStarred, retriesLeft: retriesLeft - 1)
                        return
                    }
                    if error.isOffline {
                        // 离线不回滚：星标先本地生效、记待同步账，
                        // 下次拉到服务端列表时对账重放（批3支11）。
                        self.onStarPending?(snapshotId, !previousStarred)
                        self.starRequestInFlight = false
                        return
                    }
                    self.snapshot.starred = previousStarred ? 1 : 0
                    self.refreshStarButton()
                    self.onStarChanged?(snapshotId, previousStarred)
                    self.onStarPending?(snapshotId, nil)
                    self.starRequestInFlight = false
                    BearyToast.show(in: self.view, message: BearyRepeatedCopy.operationFailedRetry)
                }
            }
        }
    }

    /// 可重试的星标失败：网络／超时（离线除外）与 5xx；4xx 与业务错误立刻回滚。
    private func isRetryableStarError(_ error: APIError) -> Bool {
        switch error {
        case .network:
            return !error.isOffline
        case .http(let status, _):
            return status >= 500
        case .server(_, let status):
            return (status ?? 0) >= 500
        default:
            return false
        }
    }

    @objc private func restoreTapped() {
        // 不直接写库：只把快照文字载入编辑器，手动保存才落盘（见文件头注释）。
        onRestoreToEditor?(snapshot)
    }
}

// MARK: - 弹出（公告底 sheet 同款容器口径）

extension BearySnapshotPreviewViewController {
    static func show(from presenter: UIViewController, entryId: String, snapshot: BearyEntrySnapshot, currentTitle: String? = nil, currentContent: String? = nil, onStarChanged: ((Int, Bool) -> Void)?, onStarPending: ((Int, Bool?) -> Void)? = nil, onRestoreToEditor: ((BearyEntrySnapshot) -> Void)?) {
        let sheet = BearySnapshotPreviewViewController(entryId: entryId, snapshot: snapshot, currentTitle: currentTitle, currentContent: currentContent)
        sheet.onStarChanged = onStarChanged
        sheet.onStarPending = onStarPending
        sheet.onRestoreToEditor = onRestoreToEditor
        BearySystemSheet.present(sheet, from: presenter)
    }
}
