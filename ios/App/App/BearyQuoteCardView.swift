import UIKit

// ===== BearyQuoteCardView 共享引用卡（B 批卡片合并）=====
// 来源二合一：首页的独立 BearyFeedQuoteView（F11 lite 卡：左侧 3pt 线、
// surface2 底、圆角 8、15px 引号图标、日期行内末位、42px 缩略图条
// flex 分配、gone/locked/加载失败三态）＋个人主页 cell 内 quoteContainer
// 手写卡（同款 surface2 底、9/12 内边距、15px 图标、13 正文、42px 缩略图、
// 日期、gone 两文案）。统一后两页视觉以 Feed 卡为准（个人主页侧圆角
// 12→8、补左侧线，内边距与字号一字不动）；个人主页侧的 gone 卡点按仍
// 透传（allowGoneTap，控制器弹提示），首页侧 gone 卡点按仍无动作。
// 缩略图池化：两页原实现各有缺口——首页每 configure 新建一批缩略图视图
// （旧下载无视图可取消）、个人主页 #70 已池化；本视图内置 quoteThumbPool，
// clear/configure 复用视图起新图（bearySetImage 先取消该视图在途任务），
// 池化口径与 94 包主图 9 槽位同款（上限 9 张，池按需增长、不预建）。
// 部署目标 iOS 15.0、Swift 5.0——只用闭包回调，不用 async/await，不用 if-let 简写。

/// A2：引用展开态的视图外存储——广场卡片与详情页共用同一份键。
/// 键 = 宿主日记 ID + 引用稳定 ID：换 cell 实例、引用异步重拉后 configure
/// 再查同一键，展开态不丢。只记“已展开”（展开单向，无收起），键按最近
/// 展开排序、只留最近 64 个，防无界增长。hostId/quoteId 任一为空时不建
/// 键（不记、不查），调用方仍走旧的同实例 keepExpanded 口径；失效占位
/// 由调用方在 gone/locked 终态分支显式 forget——加载中/加载失败/仅好友
/// 待确认占位不忘，异步重拉回来仍恢复展开。
enum BearyQuoteExpandState {
    static let maxKeptKeys = 64
    private static var expandedKeys: [String] = []

    static func key(hostId: String?, quoteId: String?) -> String? {
        guard let hostId = hostId, !hostId.isEmpty,
              let quoteId = quoteId, !quoteId.isEmpty else { return nil }
        return "\(hostId)|\(quoteId)"
    }

    static func isExpanded(key: String?) -> Bool {
        guard let key = key else { return false }
        return expandedKeys.contains(key)
    }

    static func markExpanded(key: String?) {
        guard let key = key else { return }
        expandedKeys.removeAll { $0 == key }
        expandedKeys.append(key)
        if expandedKeys.count > maxKeptKeys {
            expandedKeys.removeFirst(expandedKeys.count - maxKeptKeys)
        }
    }

    static func forget(key: String?) {
        guard let key = key else { return }
        expandedKeys.removeAll { $0 == key }
    }
}

final class BearyQuoteCardView: UIView, UIGestureRecognizerDelegate {

    /// F2：引用卡点按（gone/locked 时首页 cell 侧不动作；加载失败时走 onRetryTapped）。
    var onTapped: (() -> Void)?
    var onRetryTapped: (() -> Void)?
    /// 高度变化时通知宿主重算（审计第十轮第 4 项）：卡片只改自身状态，
    /// 行高归宿主的表/滚动容器，卡片不猜外层高度。animated=true 只用于
    /// 用户点展开，宿主把行高/布局与卡内展开收进同一次 motion.normal 事务；
    /// 展开钮显隐翻转传 false，滚动/复用期间只落终高、不播动画。
    var onExpansionChanged: ((_ animated: Bool) -> Void)?
    /// 个人主页口径：gone 卡点按仍透传给控制器（弹“已删除/还没公开”提示），
    /// 首页保持 false（gone 卡点按无动作）。
    var allowGoneTap = false
    private var isLoadFailedState = false
    /// 占位态标志（115 批去重用）：showGone 置 true、clear() 清掉；点按守卫凭它
    /// 而不再凭 goneRowStack 是否可见——已删除卡去重后占位行整行隐藏，守卫仍须拦住点按。
    private var isGoneState = false
    private(set) var isLocalLockPlaceholder = false
    private(set) var quoteRenderIdentity = UUID()

    private let leftBorderView: UIView = {
        let v = UIView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.backgroundColor = UIColor { t in t.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.22) : UIColor(white: 0, alpha: 0.16) }
        return v
    }()

    // 52 批：lite 卡不带头像名（原 avatarContainer 已删）；引用规则简化
    // （2026-10-31）后“仅你可见”角标随混合态取消而下线，本视图不再有顶部名行。

    /// 正文内联 GIF 覆盖层（卡片/详情/时间线同款）：[gif:] 记号只靠
    /// inlineAttributedText 时只显首帧静图，本层按附件位置贴动画图。
    private let contentGIFOverlay = BearyInlineGIFOverlay()

    private let contentLabel: UILabel = {
        // P3-3：引用正文同款长串断行（字号行高不动）。
        let lb = BearySettingsUI.makeLabel(font: BearyDynamicType.quoteBodyFont(), color: BearyColors.alpha(BearyColors.ink, 0.82), lines: 3, alignment: .natural, lineBreakMode: .byCharWrapping)
        // 展开钮显隐翻转后宿主行高重算前的一帧里，正文不被 textStack
        // 压扁（2026-12-22 真机：两行正文被展开钮压住截断）；999 低于
        // 卡内上下边距的 required 链，不与零高隐藏态冲突。
        lb.setContentCompressionResistancePriority(UILayoutPriority(999), for: .vertical)
        return lb
    }()

    /// 引用规则简化来源行（2026-10-31）：内容上方一行，12px 灰字（比正文 13 小一档），
    /// 格式“引用自 日期”（日期走绝对口径；@handle 已于 2026-12-10 拿掉）。
    /// 可点条件由调用方按 viewer 权限给（sourceTappable）：有权限看原文时点按走 onTapped
    /// 进原日记详情；占位态（已私密/已删除）下只展示、不点按、不泄露正文。
    /// 本行即原尾部日期的归宿：尾部 dateLabel 随之删除，同一卡不再出现两次日期。
    // 审计-编辑器详情：来源行视觉仍为 12pt 单行（约 18pt 高），热区经
    // Hit44 扩至 44（项目内 16pt 复选框、22pt 删图钮同款口径）；可点时
    // 按钮与卡片点按同去向，不改导航，不可用时卡片手势仍可触发。
    private let sourceButton: BearyHit44Button = {
        let btn = BearyHit44Button(type: .system)
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.titleLabel?.font = BearyDynamicType.quoteSourceFont()
        btn.titleLabel?.adjustsFontForContentSizeCategory = true
        btn.titleLabel?.lineBreakMode = .byTruncatingTail
        btn.setTitleColor(BearyColors.gray, for: .normal)
        btn.setTitleColor(BearyColors.gray, for: .disabled)
        btn.contentHorizontalAlignment = .left
        btn.isHidden = true
        return btn
    }()

    private var sourceTappable = false

    /// gone/locked 失效文案：13px 灰字（网页 .quote-card.gone 口径）。
    private let goneLabel: UILabel = {
        let lb = BearySettingsUI.makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.gray, lines: 0, alignment: .natural, lineBreakMode: .byTruncatingTail)
        lb.isHidden = true
        return lb
    }()

    /// D8d：失效态图标（gone 用 beary-quote、locked 用 beary-lock，15px 灰色；加载失败态无图标）。
    private let goneIconView: UIImageView = BearyIconImageView.make()

    private lazy var goneRowStack: UIStackView = {
        let st = UIStackView(arrangedSubviews: [goneIconView, goneLabel])
        st.translatesAutoresizingMaskIntoConstraints = false
        st.axis = .horizontal
        st.spacing = BearySpace.sm
        st.alignment = .top
        st.isHidden = true
        return st
    }()

    private let thumbsScrollView: UIScrollView = {
        let sv = UIScrollView()
        sv.translatesAutoresizingMaskIntoConstraints = false
        sv.showsHorizontalScrollIndicator = false
        sv.isHidden = true
        return sv
    }()

    private let thumbsStack: UIStackView = {
        let st = UIStackView()
        st.translatesAutoresizingMaskIntoConstraints = false
        st.axis = .horizontal
        st.spacing = BearySpace.iconTextGap
        st.alignment = .fill
        st.distribution = .fill
        return st
    }()

    /// 审计-编辑器详情：正文超 3 行时的展开钮（仅展开、不收起；展开后
    /// numberOfLines 置 0，按钮自藏；复用时 clear() 复位）。
    private let expandButton: UIButton = {
        let btn = BearyHit44Button(type: .system)
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.setTitle(NSLocalizedString("wishwall.expand", comment: ""), for: .normal)
        btn.titleLabel?.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 13))
        btn.titleLabel?.adjustsFontForContentSizeCategory = true
        btn.setTitleColor(BearyColors.gray, for: .normal)
        btn.contentHorizontalAlignment = .left
        btn.isHidden = true
        btn.accessibilityLabel = NSLocalizedString("common.expand_full", comment: "")
        return btn
    }()

    private var quoteExpanded = false
    /// 展开瞬间展开钮的淡出快照：真实钮立即 hidden 退出 textStack 布局，
    /// 目标卡高一次定终；快照不占位、不拦截触摸，只随高度动画淡出，
    /// 避免 completion 再 hidden 造成第二次塌高。clear() 负责摘除复位。
    private var expandButtonSnapshot: UIView?

    /// 审计十轮第 5 项：VoiceOver 读屏文案的输入快照——作者名、
    /// 显示中的缩略图数、是否超 3 行；refreshQuoteAccessibility() 由三者
    /// 拼 label，configure 末尾与展开后、布局算出超 3 行后各刷一次。
    private var quoteAuthorText = ""
    private var quoteImageCount = 0
    private var quoteOverflowsThreeLines = false

    /// 审计八轮第 1 项：当前引用 ID——同引用重配时保留展开态的判定键；
    /// clear()（复用／失效占位）不碰它：判定只认 ID 相等，旧 ID 遇新引用
    /// 自然不等即重置，不会串位。
    private var quotePaper: UIView?
    private var currentQuoteId: String?
    /// A2：本次 configure 的视图外展开键（宿主 ID + 引用 ID）；展开时按
    /// 它记入 BearyQuoteExpandState，clear() 不碰它（与 currentQuoteId 同口径）。
    private var currentExpandKey: String?

    private lazy var textStack: UIStackView = {
        let st = UIStackView(arrangedSubviews: [contentLabel, expandButton])
        st.translatesAutoresizingMaskIntoConstraints = false
        st.axis = .vertical
        st.alignment = .fill
        st.distribution = .fill
        // 正文栈只剩 [正文]（日期与缩略图已移到横向行栈，见 rowStack）。
        st.spacing = 6
        return st
    }()

    // 52 批：lite 卡不带头像名（原 avatarContainer 已删）；D8：行栈为横向 flex：
    // [正文栈][44px 首图]（2026-12-22 Li 点头预览：无底色、2pt 左线、无引号图标）。
    private lazy var rowStack: UIStackView = {
        let st = UIStackView(arrangedSubviews: [textStack, thumbsScrollView])
        st.translatesAutoresizingMaskIntoConstraints = false
        st.axis = .horizontal
        st.spacing = BearySpace.sm
        st.alignment = .top
        return st
    }()

    /// 卡片纵向容器：[来源行][正常行][占位行]，隐藏项自动塌掉（来源行隐藏时
    /// 正常行即贴卡顶，不留空位；占位行与正常行互斥显隐，见 showGone/configure）。
    private lazy var contentStack: UIStackView = {
        let st = UIStackView(arrangedSubviews: [sourceButton, rowStack, goneRowStack])
        st.translatesAutoresizingMaskIntoConstraints = false
        st.axis = .vertical
        st.spacing = BearySpace.md
        st.alignment = .fill
        st.distribution = .fill
        return st
    }()

    private var thumbsHeightConstraint: NSLayoutConstraint?
    private var thumbsWidthConstraint: NSLayoutConstraint?
    private var contentTrailingConstraint: NSLayoutConstraint?
    /// 卡外叠加钮（如编辑器引用移除 × 圆）占的右宽：内容栈右内边距在
    /// 12 之外再让出这段，来源行/正文/图条不钻到叠加钮底下。
    /// 默认 0，时间线/详情等无叠加钮的调用方布局不变。宿主布局属性：
    /// 由宿主建视图时设一次，clear()/configure() 不重置（同 allowGoneTap 口径）。
    var reservedTrailingWidth: CGFloat = 0 {
        didSet {
            guard reservedTrailingWidth != oldValue else { return }
            contentTrailingConstraint?.constant = -reservedTrailingWidth
            invalidateThumbsLayoutCache()
            setNeedsLayout()
        }
    }
    /// 缩略图总宽（只显首图 44）；布局时按网页 .quote-thumbs flex:1 分配，
    /// 不再封顶 180，超出部分在条内横向滚动。
    private var thumbsTotalWidth: CGFloat = 0
    /// 引用缩略图池（#70 个人主页池化口径的共享版）：复用视图起新图即先取消
    /// 在途任务；clear 时先取消全部在途加载，视图留池不销毁。
    private var quoteThumbPool: [UIImageView] = []
    /// fixall-cell 5-17“本轮已算”标记：上次算过缩略图条宽时的输入快照。
    /// 审计 15 项第 6 项：缓存键改为内容文本＋字体＋可用宽度——命中判断
    /// 不再先做 sizeThatFits 文本测量；正文自然宽只在键变化后才实测。
    private var lastThumbsLayoutBoundsWidth: CGFloat = -1
    private var lastThumbsLayoutTotalWidth: CGFloat = -1
    private var lastThumbsLayoutContent: String?
    private var lastThumbsLayoutFont: UIFont?

    private func invalidateThumbsLayoutCache() {
        lastThumbsLayoutBoundsWidth = -1
        lastThumbsLayoutTotalWidth = -1
        lastThumbsLayoutContent = nil
        lastThumbsLayoutFont = nil
    }

    /// fixall-cell 5-17：缩略图条宽的唯一计算入口（原 layoutSubviews 内联块抽出）。
    /// 正文自然宽与卡宽无关，configure 时已可算出，此处只在输入
    /// 快照变化时重算；快照未变时直接返回，layoutSubviews 因此不再每轮写约束。
    /// 行内元素现为 [图标][正文栈][图条]（日期已并入顶部来源行，不再占行内宽）。
    private func refreshThumbsWidth() {
        guard thumbsScrollView.isHidden == false, thumbsTotalWidth > 0 else { return }
        let rowWidth = bounds.width - 12 - reservedTrailingWidth
        if rowWidth <= 0 { return }
        // 审计 15 项第 6 项：先用内容文本＋字体＋可用宽度判缓存命中，
        // 命中直接返回，不先做 sizeThatFits；未命中才实测正文自然宽。
        if bounds.width == lastThumbsLayoutBoundsWidth,
           thumbsTotalWidth == lastThumbsLayoutTotalWidth,
           contentLabel.text == lastThumbsLayoutContent,
           contentLabel.font == lastThumbsLayoutFont {
            return
        }
        lastThumbsLayoutBoundsWidth = bounds.width
        lastThumbsLayoutTotalWidth = thumbsTotalWidth
        lastThumbsLayoutContent = contentLabel.text
        lastThumbsLayoutFont = contentLabel.font
        // 正文自然宽（单行实测）与缩略图条按 flex:1 分享剩余空间：
        // 正文短时条带拿剩余全部，正文长时两者对半、正文换行。
        let contentSingleLine = contentLabel.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)).width
        let textNatural = contentSingleLine
        let avail = rowWidth - BearySpace.sm
        if avail <= 0 { return }
        let thumbsWidth: CGFloat
        if textNatural < avail / 2 {
            thumbsWidth = min(thumbsTotalWidth, avail - textNatural)
        } else {
            thumbsWidth = min(thumbsTotalWidth, avail / 2)
        }
        if let current = thumbsWidthConstraint?.constant, abs(current - thumbsWidth) > 0.5 {
            thumbsWidthConstraint?.constant = thumbsWidth
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // fixall-cell 5-17：布局回调只调带缓存守卫的 refreshThumbsWidth，
        // 输入未变时不写约束（原 0.5pt 门限保留在 refresh 内）。
        refreshThumbsWidth()
        refreshExpandButtonVisibility()
        contentGIFOverlay.update()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // 离屏即停播（宿主 cell 复用离树时动画不空转）；入窗后刷新。
        let visible = window != nil
        contentGIFOverlay.setVisible(visible)
        if visible { contentGIFOverlay.update() }
    }

    /// 展开钮显隐翻转后通知宿主重算高度的去抖标记：layoutSubviews 内
    /// 不能同步回调宿主（begin/endUpdates 会重入布局），合并到下一
    /// runloop 只发一次；发完复位，后续真翻转仍可再通知。
    private var expandVisibilityNotifyScheduled = false

    /// 审计-编辑器详情：3 行截断判定——全文实测高超过 3 行封顶高
    /// 2pt 以上才显展开钮；已展开、占位态、正文隐藏时一律藏钮。
    /// 封顶高按 sizeThatFits（numberOfLines=3 的固有高）算，不读
    /// contentLabel.bounds.height：bounds 是当前布局分配到的高，
    /// 宿主行高未含展开钮时它已被压扁，拿它当基准会把两行正文
    /// 误判超限、显钮后又因高度没增继续压扁自锁（2026-12-22
    /// 真机：展开压住第二行、卡底截断）。显隐真翻转时异步通知
    /// 宿主重算行高（与 expandTapped 同一 onExpansionChanged 路），
    /// 按钮的 6pt 间距＋钮高才进得了卡高；判定基准与 bounds 脱钩
    /// 后翻转只由宽/字号/内容变化驱动，不会来回抖。
    private func refreshExpandButtonVisibility() {
        // The editing preview already disables interaction on this shared
        // card. Do not advertise an expansion that it will never accept.
        guard isUserInteractionEnabled else {
            let changed = quoteExpanded || !expandButton.isHidden
            let hadActions = quoteOverflowsThreeLines || changed || accessibilityCustomActions != nil
            quoteExpanded = false
            quoteOverflowsThreeLines = false
            contentLabel.numberOfLines = 3
            expandButton.isHidden = true
            expandButtonSnapshot?.removeFromSuperview()
            expandButtonSnapshot = nil
            if changed { scheduleExpandVisibilityNotify() }
            if hadActions { refreshQuoteAccessibility() }
            return
        }
        if quoteExpanded || rowStack.isHidden || contentLabel.isHidden {
            expandButton.isHidden = true
            return
        }
        guard let text = contentLabel.attributedText, text.length > 0 else {
            expandButton.isHidden = true
            return
        }
        let width = contentLabel.bounds.width
        guard width > 0 else { return }
        let fullHeight = text.boundingRect(
            with: CGSize(width: width, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        ).height
        let threeLineHeight = contentLabel.sizeThatFits(
            CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        ).height
        let overflows = fullHeight > threeLineHeight + 2
        if expandButton.isHidden == overflows {
            expandButton.isHidden = overflows == false
            scheduleExpandVisibilityNotify()
        }
        quoteOverflowsThreeLines = overflows
        // 审计十轮第 5 项：布局算出超 3 行后，读屏 label 补“可展开”并挂展开操作。
        refreshQuoteAccessibility()
    }

    private func scheduleExpandVisibilityNotify() {
        guard expandVisibilityNotifyScheduled == false else { return }
        expandVisibilityNotifyScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.expandVisibilityNotifyScheduled = false
            // 不按 window 守卫：翻转后卡滑出屏再滑回，表行高缓存仍是
            // 旧值且布局不再翻转，丢了这次通知就一直压扁；宿主找不到
            // 表（已复用离树/编辑器无回调）时自会 no-op。
            self.onExpansionChanged?(false)
        }
    }

    @objc private func expandTapped() {
        // 多选态引用卡只作点选面（2026-12-22）：展开/导航/重试全让位，
        // VoiceOver 激活绕过行触摸门，守卫落在本卡全部入口。
        guard isUserInteractionEnabled, !BearyBatchSelectController.isAnyActive else { return }
        guard quoteExpanded == false else { return }
        quoteExpanded = true
        // A2：展开记到视图外存储——换 cell 实例、异步重拉后仍按键恢复。
        BearyQuoteExpandState.markExpanded(key: currentExpandKey)
        // 展开动效与目标高度同一次事务：正文放开行数、真实展开钮立即
        // hidden 退出布局，宿主按最终高做 motion.normal 行高/布局动画，正文随
        // 卡高逐行露出来；钮的视觉淡出走不占位快照，completion 不再改
        // 布局。旧 crossDissolve 只换正文快照、钮 completion 才 hidden，
        // 与宿主先结算的高度分轨，观感是跳高后钮位再塌一次。
        let animated = BearyMotion.animated(true)
        expandButton.isUserInteractionEnabled = false
        if animated, let snapshot = expandButton.snapshotView(afterScreenUpdates: false) {
            snapshot.frame = expandButton.convert(expandButton.bounds, to: self)
            snapshot.isUserInteractionEnabled = false
            addSubview(snapshot)
            expandButtonSnapshot = snapshot
        }
        contentLabel.numberOfLines = 0
        expandButton.isHidden = true
        onExpansionChanged?(animated)
        if let snapshot = expandButtonSnapshot {
            UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction], animations: {
                snapshot.alpha = 0
                snapshot.transform = CGAffineTransform(translationX: 0, y: 4)
            }, completion: { [weak self] _ in
                snapshot.removeFromSuperview()
                if self?.expandButtonSnapshot === snapshot {
                    self?.expandButtonSnapshot = nil
                }
            })
        }
        // 审计十轮第 5 项：展开后读屏 label 刷成“已展开”，撤掉展开操作。
        refreshQuoteAccessibility()
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        // F2：引用卡可点（此前 isUserInteractionEnabled=false 导致点按全被行导航吞掉）。
        isUserInteractionEnabled = true
        let cardTapGesture = UITapGestureRecognizer(target: self, action: #selector(quoteTapped(_:)))
        cardTapGesture.delegate = self
        addGestureRecognizer(cardTapGesture)
        bearyAddRowPressFeedback()
        sourceButton.addTarget(self, action: #selector(sourceTapped), for: .touchUpInside)
        expandButton.addTarget(self, action: #selector(expandTapped), for: .touchUpInside)
        backgroundColor = .clear
        layer.cornerRadius = 0
        clipsToBounds = false
        thumbsScrollView.addSubview(thumbsStack)
        addSubview(leftBorderView)
        addSubview(contentStack)
        let height = thumbsScrollView.heightAnchor.constraint(equalToConstant: 0)
        thumbsHeightConstraint = height
        let thumbsWidth = thumbsScrollView.widthAnchor.constraint(equalToConstant: 0)
        thumbsWidthConstraint = thumbsWidth
        // 引用卡被右列 stack 隐藏时 stack 会将其高度压为 0，内部高度/上下边距用 999，
        // 避免与零高度约束冲突；显示时 999 照常生效。
        let contentTop = contentStack.topAnchor.constraint(equalTo: topAnchor, constant: 6)
        contentTop.priority = UILayoutPriority(999)
        let contentBottom = contentStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6)
        contentBottom.priority = UILayoutPriority(999)
        let contentTrailing = contentStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -reservedTrailingWidth)
        contentTrailingConstraint = contentTrailing
        NSLayoutConstraint.activate([
            leftBorderView.leadingAnchor.constraint(equalTo: leadingAnchor),
            leftBorderView.topAnchor.constraint(equalTo: topAnchor),
            leftBorderView.bottomAnchor.constraint(equalTo: bottomAnchor),
            leftBorderView.widthAnchor.constraint(equalToConstant: 2),
            contentTop,
            contentStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            contentTrailing,
            contentBottom,
            height,
            thumbsWidth,
            goneIconView.widthAnchor.constraint(equalToConstant: 15),
            goneIconView.heightAnchor.constraint(equalToConstant: 15),
            thumbsStack.topAnchor.constraint(equalTo: thumbsScrollView.contentLayoutGuide.topAnchor),
            thumbsStack.bottomAnchor.constraint(equalTo: thumbsScrollView.contentLayoutGuide.bottomAnchor),
            thumbsStack.leadingAnchor.constraint(equalTo: thumbsScrollView.contentLayoutGuide.leadingAnchor),
            thumbsStack.trailingAnchor.constraint(equalTo: thumbsScrollView.contentLayoutGuide.trailingAnchor),
            thumbsStack.heightAnchor.constraint(equalTo: thumbsScrollView.frameLayoutGuide.heightAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 卡内按钮的触摸不进整卡手势：展开/来源钮是 BearyHit44Button，
    /// point(inside:) 把高约 17 的 frame 热区扩到 44，扩区内 hitTest
    /// 命中钮、touch.view 即钮（或其子视图）。旧守卫只查 bounds，
    /// 点在扩区但 frame 外时展开与整卡导航会同时触发，进了详情。
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        var view = touch.view
        while let current = view {
            if current === expandButton || current === sourceButton {
                return false
            }
            if current === self {
                break
            }
            view = current.superview
        }
        return true
    }

    /// F2：gone 态（showGone）首页不触发 onTapped（cell 侧同样守卫，双保险），
    /// 个人主页 allowGoneTap 时透传给控制器弹提示；加载失败态点按走重试；正常卡点按走 onTapped。
    /// 来源行/展开钮由按钮自处理；守卫按 point(inside:) 的 44 热区兜底
    /// （来源钮禁用时 hitTest 跳过它、touch.view 不是钮，仍靠这里拦住
    /// 占位态误导航），不能退回 bounds.contains 的可见框口径。
    @objc private func quoteTapped(_ gesture: UITapGestureRecognizer) {
        guard isUserInteractionEnabled, !BearyBatchSelectController.isAnyActive else { return }
        if sourceButton.isHidden == false {
            let location = gesture.location(in: sourceButton)
            if sourceButton.point(inside: location, with: nil) {
                return
            }
        }
        if expandButton.isHidden == false {
            let location = gesture.location(in: expandButton)
            if expandButton.point(inside: location, with: nil) {
                return
            }
        }
        if isLoadFailedState {
            onRetryTapped?()
            return
        }
        if isGoneState, allowGoneTap == false, !isLocalLockPlaceholder {
            return
        }
        onTapped?()
    }

    /// 来源行点按：仅 sourceTappable 时走 onTapped（即卡片正常点按同一路）；
    /// 占位态下按钮被禁用，点按无动作、不导航、不泄露正文。
    @objc private func sourceTapped() {
        guard isUserInteractionEnabled, !BearyBatchSelectController.isAnyActive else { return }
        if sourceTappable {
            onTapped?()
        }
    }

    /// 来源行文案组装（日期无时返回 nil，调用方据此隐藏整行，不编造）。
    /// deleted 时无可信日期，固定写“引用自已删除的日记”。
    /// 注意：dateText 为 String?，不得直接插值（会原样显示 Optional("...")）。
    /// 日记时区（2026-11-21 v20 §二）：来源行日期按被引篇时区；nil = 设备时区。
    /// 日期走绝对口径（diaryAbsoluteTimeString，feedTimeString 兜底）。
    /// 2026-12-10 昵称清理：@handle 已拿掉——handle 参数仅为调用点兼容保留，
    /// 不再拼进文案（与 lite 卡 authorName/authorAvatar 参数同款口径）。
    private static func sourceRowText(handle: String?, dateMs: Int?, deleted: Bool, timeZone: TimeZone? = nil) -> String? {
        if deleted {
            return NSLocalizedString("diary_card.quote_deleted_source", comment: "")
        }
        let dateText = (dateMs ?? 0) > 0 ? (BearyVisibilityText.diaryAbsoluteTimeString(publishedAtMs: dateMs, timeZone: timeZone) ?? BearyDiaryCardCell.feedTimeString(ms: dateMs!, timeZone: timeZone)) : nil
        if let dateText = dateText {
            return String(format: NSLocalizedString("diary_card.quote_from_date", comment: ""), dateText)
        }
        return nil
    }

    /// 来源行唯一写入口：configure 与 showGone 均走这里，保证两态口径一致。
    /// tappable=false 时按钮禁用（灰字不变，见 .disabled 同色），点按无动作。
    func setSourceRow(handle: String?, dateMs: Int?, tappable: Bool, deleted: Bool, timeZone: TimeZone? = nil) {
        guard let text = BearyQuoteCardView.sourceRowText(handle: handle, dateMs: dateMs, deleted: deleted, timeZone: timeZone) else {
            sourceButton.setTitle(nil, for: .normal)
            sourceButton.isHidden = true
            sourceButton.isEnabled = false
            sourceTappable = false
            return
        }
        sourceButton.setTitle(text, for: .normal)
        sourceButton.isHidden = false
        sourceTappable = tappable
        sourceButton.isEnabled = tappable
    }

    /// 审计-广场（引用卡 VoiceOver）：正常卡整卡为一个 button 元素（子视图
    /// 来源行不再单独聚焦，与“卡片可点”视觉语义一致）；占位/gone 态为
    /// staticText 且不响应激活；加载失败态仍为 button（点按重试）。
    /// 注意：仅设 traits/label 不够——VoiceOver 双击走 accessibilityActivate，
    /// 默认不触发 UITapGestureRecognizer，故下面重写该方法镜像 quoteTapped
    /// 的守卫（失败→重试、占位→不动作、其余→onTapped）。
    private func setQuoteAccessibility(label: String?, isButton: Bool) {
        isAccessibilityElement = true
        accessibilityTraits = isButton && isUserInteractionEnabled ? .button : .staticText
        accessibilityLabel = label
    }

    /// 审计十轮第 5 项：正常卡的 VoiceOver label——作者＋正文摘要（前 100 字，
    /// 与搜索行同口径，超了加 …；正文为空时略过本段）＋图片数（仅显示缩略
    /// 图时，0 张不写）＋展开态（已展开／未展开且超 3 行时“可展开”）＋
    /// 双击查看原文；超 3 行未展开时另挂“展开引用正文”自定义操作，走与
    /// 展开钮同一路。A3：已展开时正文段放全文（折叠态仍为前 100 字摘要，
    /// #1474 文案不动）——整卡独占焦点、正文不独立聚焦，展开后全文只能经
    /// label 读出，否则读屏永远听不到 100 字后的正文。只写正常卡 label，占位／
    /// 加载失败态的 label 仍由 showGone／showLoadFailed 专管（本函数遇那两态
    /// 直接返回）；只写 label 与操作，不碰 traits／isAccessibilityElement（configure 已置）。
    private func refreshQuoteAccessibility() {
        guard isGoneState == false, isLoadFailedState == false else { return }
        var parts: [String] = [NSLocalizedString("diary_card.quote_accessibility", comment: "")]
        if quoteAuthorText.isEmpty == false {
            parts.append(quoteAuthorText)
        }
        if let text = contentLabel.text, text.isEmpty == false {
            if quoteExpanded && isUserInteractionEnabled {
                // A3：已展开时放全文——折叠态的 100 字摘要（#1474）读不到 100 字后的正文。
                parts.append(String(format: NSLocalizedString("diary_card.quote_body_prefix", comment: ""), text))
            } else {
                parts.append(String(format: NSLocalizedString("diary_card.quote_body_prefix", comment: ""), String(text.prefix(100))) + (text.count > 100 ? "…" : ""))
            }
        }
        if quoteImageCount > 0 {
            parts.append(NSString.localizedStringWithFormat(NSLocalizedString("diary_card.quote_image_count", comment: "") as NSString, quoteImageCount) as String)
        }
        if isUserInteractionEnabled {
            if quoteExpanded {
                parts.append(NSLocalizedString("settings.faq.expanded", comment: ""))
            } else if quoteOverflowsThreeLines {
                parts.append(NSLocalizedString("diary_card.quote_expandable", comment: ""))
            }
            parts.append(NSLocalizedString("diary_card.quote_view_original_hint", comment: ""))
        }
        let label = parts.joined(separator: "，")
        if accessibilityLabel != label {
            accessibilityLabel = label
        }
        if isUserInteractionEnabled, quoteExpanded == false, quoteOverflowsThreeLines {
            if accessibilityCustomActions == nil {
                accessibilityCustomActions = [UIAccessibilityCustomAction(name: NSLocalizedString("diary_card.quote_expand_action", comment: ""), target: self, selector: #selector(expandFromAccessibility))]
            }
        } else if accessibilityCustomActions != nil {
            accessibilityCustomActions = nil
        }
    }

    /// 审计十轮第 5 项：读屏自定义操作入口——与展开钮同一路；展开后
    /// refreshQuoteAccessibility() 把 label 刷成“已展开”并撤掉本操作。
    @objc private func expandFromAccessibility() -> Bool {
        guard isUserInteractionEnabled, !BearyBatchSelectController.isAnyActive,
              !quoteExpanded, quoteOverflowsThreeLines, !expandButton.isHidden else { return false }
        expandTapped()
        return quoteExpanded
    }

    override func accessibilityActivate() -> Bool {
        guard isUserInteractionEnabled, !BearyBatchSelectController.isAnyActive else { return false }
        if isLoadFailedState {
            onRetryTapped?()
            return true
        }
        if isGoneState, allowGoneTap == false, !isLocalLockPlaceholder {
            return false
        }
        onTapped?()
        return true
    }

    // Capture the mounted size before replacing the placeholder. A zero width
    // is not evidence of equal height. Never enter table updates from configure.
    private var pendingQuoteResize: (() -> Void)?
    private var quoteResizeQueued = false

    func scheduleQuoteResize(from oldSize: CGSize, ifCurrent: @escaping () -> Bool) {
        let bucket = BearyDiaryCardCell.currentQuoteBucket()
        let generation = BearyDiaryCardCell.quoteFetchGeneration
        pendingQuoteResize = { [weak self] in
            guard let self, !self.isHidden, self.superview != nil,
                  generation == BearyDiaryCardCell.quoteFetchGeneration,
                  bucket == BearyDiaryCardCell.currentQuoteBucket(), ifCurrent() else { return }
            let width = self.bounds.width
            if width > 0, width == oldSize.width, oldSize.height > 0 {
                let fit = self.systemLayoutSizeFitting(
                    CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
                    withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
                if fit.height > 0, fit.height == oldSize.height { return }
            }
            if !self.expandVisibilityNotifyScheduled { self.onExpansionChanged?(false) }
        }
        guard !quoteResizeQueued else { return }
        quoteResizeQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.quoteResizeQueued = false
            let resize = self.pendingQuoteResize
            self.pendingQuoteResize = nil
            resize?()
        }
    }

    func clear() {
        quotePaper?.isHidden = true
        pendingQuoteResize = nil
        quoteExpanded = false
        quoteAuthorText = ""
        quoteImageCount = 0
        quoteOverflowsThreeLines = false
        accessibilityCustomActions = nil
        contentLabel.numberOfLines = 3
        expandButtonSnapshot?.removeFromSuperview()
        expandButtonSnapshot = nil
        expandButton.alpha = 1
        expandButton.isUserInteractionEnabled = true
        expandButton.isHidden = true
        isAccessibilityElement = false
        accessibilityTraits = []
        accessibilityLabel = nil
        contentLabel.attributedText = nil
        contentLabel.text = nil
        contentGIFOverlay.clear()
        sourceButton.setTitle(nil, for: .normal)
        sourceButton.isHidden = true
        sourceButton.isEnabled = false
        sourceTappable = false
        goneLabel.attributedText = nil
        goneLabel.text = nil
        goneLabel.isHidden = true
        goneIconView.image = nil
        goneIconView.isHidden = false
        goneRowStack.isHidden = true
        isLoadFailedState = false
        isGoneState = false
        isLocalLockPlaceholder = false
        quoteRenderIdentity = UUID()
        rowStack.isHidden = false
        // 池化：先取消全部在途缩略图加载，视图离栈留池，不销毁。
        for thumbView in quoteThumbPool {
            thumbView.bearySetImage(url: nil)
        }
        for view in thumbsStack.arrangedSubviews {
            thumbsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        thumbsScrollView.isHidden = true
        thumbsHeightConstraint?.constant = 0
        thumbsWidthConstraint?.constant = 0
        invalidateThumbsLayoutCache()
    }

    /// 失效态：隐藏正常行、显示 15px 图标 + 13px 灰字文案（卡片本身不隐藏）。
    /// gone 用 beary-quote、locked 用 beary-lock（网页 quoteHtml 两分支口径）；调用方按态传图标。
    /// detail 非空时第二行 12px 灰字挂提醒句（引用规则简化：已私密占位卡的
    /// “原日记已转私密，引用内容已隐藏”）；无 detail 时只显主句。
    /// 占位态不显示原日记的来源日期，也不接收来源元数据；普通引用的
    /// 来源日仍走 configure。deleted 仅保留已有专句，不带日期。
    /// 115 批去重：sourceDeleted 时来源行已说清“已删除”，正文重复行
    /// “引用的日记已删除”不再显示（占位行整行隐藏，只留来源行）；点按仍由
    /// isGoneState 拦住，不因行隐藏而误导航。已私密 + 提醒句、未公开口径不动。
    func showGone(message: String, iconName: String = "icon_quote", detail: String? = nil, sourceDeleted: Bool = false, localLockTappable: Bool = false) {
        clear()
        isLocalLockPlaceholder = localLockTappable && !sourceDeleted
        setSourceRow(handle: nil, dateMs: nil, tappable: false, deleted: sourceDeleted)
        isGoneState = true
        if sourceDeleted {
            goneLabel.attributedText = nil
            goneLabel.text = nil
            goneLabel.isHidden = true
            goneIconView.image = nil
            goneIconView.isHidden = true
            goneRowStack.isHidden = true
            rowStack.isHidden = true
            // 审计-广场：已删除占位只剩来源行，VoiceOver 读来源行文案，不可激活。
            setQuoteAccessibility(label: NSLocalizedString("diary_card.quote_deleted_source", comment: ""), isButton: false)
            return
        }
        if let detail = detail, !detail.isEmpty {
            let combined = NSMutableAttributedString(string: message, attributes: [
                .font: BearyDynamicType.secondaryFont(),
                .foregroundColor: BearyColors.gray,
            ])
            combined.append(NSAttributedString(string: "\n" + detail, attributes: [
                .font: BearyDynamicType.captionFont(),
                .foregroundColor: BearyColors.gray,
            ]))
            goneLabel.attributedText = combined
        } else {
            goneLabel.text = message
        }
        goneLabel.isHidden = false
        goneIconView.image = BearyFeedIconCache.image(named: iconName, pointSize: 15)
        goneIconView.isHidden = false
        goneRowStack.isHidden = false
        rowStack.isHidden = true
        // 审计-广场：占位态 VoiceOver 只读文案（+提醒句），staticText、不可激活。
        let goneLabelText = (detail ?? "").isEmpty ? message : "\(message)，\(detail!)"
        setQuoteAccessibility(label: goneLabelText, isButton: isLocalLockPlaceholder)
    }

    /// F3：加载失败态（非 gone）：同样 13px 灰字、无图标，但点按可重试（isLoadFailedState）。
    func showLoadFailed(message: String) {
        clear()
        goneLabel.text = message
        goneLabel.isHidden = false
        goneIconView.isHidden = true
        goneRowStack.isHidden = false
        rowStack.isHidden = true
        isLoadFailedState = true
        // 审计-广场：加载失败可重试，VoiceOver 仍为 button（与点按重试同路）。
        let accessibilityText = isUserInteractionEnabled
            ? NSLocalizedString("diary_card.quote_load_failed_tap_retry", comment: "") : message
        setQuoteAccessibility(label: accessibilityText, isButton: true)
    }

    // D8c：网页 .quote-thumbs 口径为固定 42x42（不按 stripW 算宽），故 strip 宽函数已删；
    // configure 的 dims 参数保留（调用点仍传被引用篇自己的 imgDims），宽不再由它驱动。

    /// iCity：configure 不再接受 showDeliveringPill / publishAt（投递 pill 与倒计时已删）。
    /// 引用规则简化（2026-10-31）：“仅你可见”角标随混合态取消而下线，本函数不再接受
    /// showOnlyYouBadge，调用点亦全部清掉。占位态（showGone）不带日期与缩略图：
    /// clear() 已把日期行与缩略图区藏起，showGone 只显图标 + 占位文案（+ 可选提醒句）。
    func configure(authorName: String, authorAvatar: String?, content: String, images: [String], dims: [String: [Int]]?, createdAt: Int? = nil, allowThumbs: Bool = true, authorHandle: String? = nil, sourceTappable: Bool = false, quoteId: String? = nil, hostId: String? = nil, sourceTimeZone: TimeZone? = nil) {
        // A2：展开态改按宿主 + 引用稳定 ID 查视图外存储——同键跨 cell 实例、
        // 跨异步重拉仍恢复；换引用时键不同自然重置。hostId 未传时（编辑器/
        // 时间线等旧调用点）仍走旧的同实例 keepExpanded 口径，不改其行为。
        // 失效占位（showGone）与复用（clear）仍走重置，保留逻辑只放本函数内。
        let expandKey = BearyQuoteExpandState.key(hostId: hostId, quoteId: quoteId)
        let keepExpanded: Bool
        if expandKey != nil {
            keepExpanded = BearyQuoteExpandState.isExpanded(key: expandKey)
        } else {
            keepExpanded = quoteId != nil && quoteId == currentQuoteId && quoteExpanded
        }
        clear()
        currentQuoteId = quoteId
        if let quoteId, !quoteId.isEmpty {
            let paper = quotePaper ?? BearyPaperFace.install(in: self, id: quoteId)
            quotePaper = paper
            paper.isHidden = false
            paper.alpha = 0.65
            BearyPaperFace.style(paper, id: quoteId)
        }
        currentExpandKey = expandKey
        // 32 注销口径：引用原作者已注销时，来源行与读屏文案统一显“已注销用户”。
        let authorName = bearyDeletedAuthorDisplayName(authorName) ?? authorName
        // 52 批：lite 卡不带头像名——authorName/authorAvatar 参数仅为调用点兼容保留，不再赋值给任何视图。
        // 来源行：handle + 原尾部日期（feedTimeString 口径）并入本行，尾部不再重复显日期。
        setSourceRow(handle: authorHandle, dateMs: createdAt, tappable: sourceTappable, deleted: false, timeZone: sourceTimeZone)
        if content.isEmpty {
            contentLabel.isHidden = true
            contentGIFOverlay.clear()
        } else {
            contentLabel.isHidden = false
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineHeightMultiple = BearyDynamicType.bodyLineHeightMultiple
            // P3-3：引用正文富文本同步按字符断行（字号行高不动）。
            paragraph.lineBreakMode = .byCharWrapping
            // 正文里的 [mood:]/[gif:] 记号走卡片同款渲染（原先纯文本直显，
            // 记号原文会露出来）；行高/断行口径与原来一致。
            // 正文仅表情放大（2026-11-18 Li 定）：1–3 个纯表情时字号 ×2，与卡片/详情同口径。
            contentLabel.attributedText = BearyText.inlineAttributedText(from: content, font: BearyText.effectiveBodyFont(BearyDynamicType.quoteBodyFont(), for: content), color: BearyColors.alpha(BearyColors.ink, 0.82), paragraphStyle: paragraph, dark: traitCollection.userInterfaceStyle == .dark, gifImageKeys: images)
            // 内联 GIF 覆盖层（卡片同款）：无本层时 [gif:] 只显首帧静图。
            contentGIFOverlay.attach(to: contentLabel, gifKeys: images)
        }
        if isUserInteractionEnabled, keepExpanded {
            // 同引用重配：恢复展开态（行数与展开钮随之恢复，不等下一轮布局）。
            quoteExpanded = true
            contentLabel.numberOfLines = 0
            expandButton.isHidden = true
        }
        // D8c：缩略图只当 quote.is_public 或宿主本人时出（allowThumbs 门控）；
        // 与正文同行、只显首图 44x44、圆角 8。
        // 审计-广场：注释原写“圆角 7”与代码 8 不一致，只改注释统一为 8，
        // 圆角数值不动（圆角属样式 token，须对照表定版后才能改）。
        // 条带宽按 flex:1 在布局时分配（见 layoutSubviews），不封顶；超出横向滚动。
        let keys = Array(images.filter { $0.nonBlank != nil }.prefix(1))
        if keys.isEmpty || allowThumbs == false {
            thumbsScrollView.isHidden = true
            thumbsHeightConstraint?.constant = 0
            thumbsWidthConstraint?.constant = 0
            thumbsTotalWidth = 0
        } else {
            thumbsScrollView.isHidden = false
            thumbsHeightConstraint?.constant = 44
            let totalThumbWidth = CGFloat(keys.count) * 44
            thumbsTotalWidth = totalThumbWidth
            thumbsWidthConstraint?.constant = totalThumbWidth
            for (thumbIndex, key) in keys.enumerated() {
                let thumbView: UIImageView
                if thumbIndex < quoteThumbPool.count {
                    thumbView = quoteThumbPool[thumbIndex]
                } else {
                    thumbView = UIImageView()
                    thumbView.translatesAutoresizingMaskIntoConstraints = false
                    thumbView.backgroundColor = BearyColors.surface2
                    thumbView.contentMode = .scaleAspectFill
                    thumbView.clipsToBounds = true
                    thumbView.layer.cornerRadius = BearyCorners.small
                    NSLayoutConstraint.activate([
                        thumbView.widthAnchor.constraint(equalToConstant: 44),
                        thumbView.heightAnchor.constraint(equalToConstant: 44),
                    ])
                    quoteThumbPool.append(thumbView)
                }
                // 复用视图起新图：bearySetImage 先取消该视图在途任务（旧卡
                // 的下载不再串位），再置占位、起新下载；尺寸约束只在建池时
                // 激活一次，不随 configure 累积重复约束。
                if let localImage = BearySampleDiaries.bundledImage(forKey: key) {
                    thumbView.bearySetImage(url: nil)
                    thumbView.image = localImage
                } else {
                    thumbView.bearySetImage(url: BearyImageURLs.imageURL(key: key, thumb: true), placeholder: nil, downsampleToWidth: 44 * UIScreen.main.scale)
                }
                thumbsStack.addArrangedSubview(thumbView)
            }
            // 本轮未复用的池视图离栈（留池供下轮），不残留绘制。
            for surplus in quoteThumbPool.dropFirst(keys.count) {
                surplus.removeFromSuperview()
            }
        }
        // fixall-cell 5-17：父布局前算一次——卡宽已落位时 configure 即把
        // 条宽算到 flex 值，不必等 layoutSubviews；卡宽未落位（0）时
        // refresh 提前返回，仍由 layoutSubviews 首轮算出。
        refreshThumbsWidth()
        // 审计十轮第 5 项：正常卡 VoiceOver 整卡为 button，label 带作者名
        // ＋正文摘要＋图片数＋展开态，由 refreshQuoteAccessibility() 拼；
        // 图片数只计显示中的缩略图（allowThumbs 关时不计，不泄露未展示数）。
        // 2026-12-10 昵称清理：读屏文案同样不带 @handle，与可见来源行一致。
        quoteAuthorText = authorName
        quoteImageCount = (keys.isEmpty || allowThumbs == false) ? 0 : keys.count
        setQuoteAccessibility(label: nil, isButton: true)
        refreshQuoteAccessibility()
    }
}
