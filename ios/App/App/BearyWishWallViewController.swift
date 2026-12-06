import UIKit

// ===== 功能许愿墙（2026-10-29 补缺第 21 项；进 100 包）=====
// 产品口径（Li 2026-10-29 定）：仅 Plus 会员可发起许愿（服务端校验，App 侧只隐藏
// 发起钮）；所有登录用户可赞成 / 反对，游客只看不能投；每人每条一票、可改投、
// 再点同票取消；列表按净赞成（赞成减反对）降序（服务端排好，App 不再重排）；
// 管理员可标记“已完成”。投票走即时反馈口径：点按瞬间改数与选中态，服务端回包
// 对齐，失败回滚 + 摇头 + toast + warning 震动（与 10-29 即时性总口径同款）。
// 界面：全屏 modal + fadeRise（同反馈页）；左上文字「关闭」15pt 墨字、标题 17；
// iPad 内容列 600 居中（顶栏与内容列同宽，P2-17 口径）；动效只走 transform /
// opacity，新行入场错峰、已有行不重播；首载走骨架行（第 9 题）；组件走 iOS 系统
// 组件，图标只用官方包（本页无主图标，状态 pill 纯文字）。
// 后端状态：本文件对应接口（GET /beary/api/wishes、POST /beary/api/wishes、
// POST /beary/api/wishes/:id/vote、POST /beary/api/wishes/:id/status）已于
// 2026-10-29 部署上线；接口失败时本页走失败态（重试钮），不编造假数据。

// MARK: - 行视图（纯代码行：标题 / 已完成静态结果 / 详情 / 发起人时间 / 两票钮＋净赞成 / 状态 pill）

private final class WishRowView: UIView {
    private let titleLabel = UILabel()
    private let detailLabel = UILabel()
    private let metaLabel = UILabel()
    private let netLabel = UILabel()
    /// 任务 9：已完成行的静态结果（“赞成 N · 反对 M · 净赞成 ±K”），接在标题行
    /// （含「已完成」pill）下方；仅已完成时显形，未完成时隐藏不占位。
    private let doneResultLabel = UILabel()
    // 任务 9：投票区只剩一行 voteRow；净赞成窄屏收起（隐藏）不再换行到第二行，
    // 收起态由 layoutSubviews 的 updateNetCollapse 判定（取代 08 的换行行）。
    private var voteRow: UIStackView!
    private var isNetCollapsed = false
    private let donePill = UILabel()
    // 展开/收起钮：视觉仍为 13pt 文字固有高，热区由 BearyHit44Button 的 point(inside:) 向外扩到 44pt（不改约束、不改文案）。
    private let expandButton = BearyHit44Button(type: .system)
    private var isDetailExpanded = false
    private var detailFullText = ""
    private var detailOverflow = false
    // 审计第 13 项：溢出结果缓存——键为内容＋字体＋可用宽度，三者都不变时
    // layoutSubviews 不再重复跑 boundingRect 量文字，只复用上次结果。
    private var cachedOverflowText: String?
    private var cachedOverflowFontName: String?
    private var cachedOverflowFontSize: CGFloat = 0
    private var cachedOverflowWidth: CGFloat = 0
    private var cachedOverflowResult = false
    private var hasCachedOverflow = false
    private let upButton = BearyButton.make(style: .secondaryOutline(.compact), title: "赞成")
    private let downButton = BearyButton.make(style: .secondaryOutline(.compact), title: "反对")
    private var isDoneRow = false
    /// 乐观更新·许愿发起：临时行（发送中）标识——行半透明＋票钮禁用＋
    /// meta 行显示“发送中”而非时间；由 configure(isPending:) 设置。
    private(set) var isPendingRow = false
    /// 临时行透明度（与已确认行区分；非字号／间距／圆角／时长，不走样式 token）。
    static let pendingRowAlpha: CGFloat = 0.6
    /// 审计八轮第 3 项：上次票数——票数淡变只在数值真变时播；只比整数，
    /// 不读按钮标题，与 #1302 的 setVoteTitle（attributed 标题）不冲突。
    private var lastVoteCounts: (up: Int, down: Int)?
    private let doneButton = BearyButton.make(style: .secondaryOutline(.compact), title: "标记已完成")
    var onUp: (() -> Void)?
    var onDown: (() -> Void)?
    var onMarkDone: (() -> Void)?
    var isAdminRow = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = BearyColors.surface1
        layer.cornerRadius = BearyCorners.single
        titleLabel.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 15, weight: .semibold))
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.ink
        titleLabel.numberOfLines = 0
        detailLabel.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 13))
        detailLabel.adjustsFontForContentSizeCategory = true
        detailLabel.textColor = BearyColors.gray
        detailLabel.numberOfLines = 3
        metaLabel.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 12))
        metaLabel.adjustsFontForContentSizeCategory = true
        metaLabel.textColor = BearyColors.gray
        metaLabel.numberOfLines = 0
        // 15：净赞成缩为操作行末尾的辅助文字——弱化为 12 灰字（与作者时间弱信息行同档），
        // 不再独占一行；文案本身（“净赞成 ±N”）不变，见 configure。
        // 审计视觉 12：净票数走 numberFont（12 semibold 等宽数字），票数变化时不抖。
        netLabel.font = BearyDynamicType.numberFont()
        netLabel.adjustsFontForContentSizeCategory = true
        netLabel.textColor = BearyColors.gray
        // 任务 9：已完成静态结果行——与作者时间同档的 12 灰字弱信息行，只读不点。
        doneResultLabel.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 12))
        doneResultLabel.adjustsFontForContentSizeCategory = true
        doneResultLabel.textColor = BearyColors.gray
        doneResultLabel.numberOfLines = 0
        doneResultLabel.isHidden = true
        // 28：donePill 文字与底色均走动态色（文字 BearyColors.deepGreenText，底色经
        // BearyColors.alpha 重解，不再硬编码绿值与 alpha 底）；公开 pill 橙色
        // 不在本文件，绝不动。固定 56×18 容器配 cappedFont 上限 14（31），
        // 14pt 行高约 17pt 不撑破 18pt 高，3 字在 56 宽内不截断。
        donePill.font = BearyDynamicType.cappedFont(for: UIFont.systemFont(ofSize: 12, weight: .semibold), maximumPointSize: 14)
        donePill.adjustsFontForContentSizeCategory = true
        donePill.textColor = BearyColors.deepGreenText
        donePill.backgroundColor = BearyColors.alpha(BearyColors.green, 0.12)
        donePill.layer.cornerRadius = 9
        donePill.clipsToBounds = true
        donePill.textAlignment = .center
        donePill.text = "已完成"
        upButton.addTarget(self, action: #selector(upTapped), for: .touchUpInside)
        downButton.addTarget(self, action: #selector(downTapped), for: .touchUpInside)
        upButton.addTarget(self, action: #selector(voteTouchDown), for: .touchDown)
        downButton.addTarget(self, action: #selector(voteTouchDown), for: .touchDown)
        doneButton.addTarget(self, action: #selector(doneTapped), for: .touchUpInside)
        // P1-17（已改）：展开钮、完成钮与两票钮均补通用按压反馈；
        // 两票钮点按瞬间给 light（与点赞同款），成功分支不再另补，防双震；
        // 失败三件套（摇头＋warning＋toast）不动。
        // 29：详情展开钮——超三行时才出现，点按原位展开/收起，不新增二级页面；
        // 未超三行时隐藏（见 layoutSubviews 的 updateExpandVisibility）。
        expandButton.setTitle("展开", for: .normal)
        expandButton.setTitleColor(BearyColors.ink, for: .normal)
        expandButton.titleLabel?.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 13))
        expandButton.titleLabel?.adjustsFontForContentSizeCategory = true
        expandButton.contentHorizontalAlignment = .leading
        expandButton.isHidden = true
        expandButton.addTarget(self, action: #selector(expandTapped), for: .touchUpInside)
        expandButton.bearyAddPressFeedback()
        doneButton.bearyAddPressFeedback()
        upButton.bearyAddPressFeedback()
        downButton.bearyAddPressFeedback()
        // 15：净赞成进操作行末尾——弹性 spacer 把它顶到行末，赞成/反对钮本身不动；
        // spacer 抗拉伸与抗压缩均最低，窄屏先压 spacer，不挤按钮与净赞成文案。
        let voteSpacer = UIView()
        voteSpacer.setContentHuggingPriority(UILayoutPriority(1), for: .horizontal)
        voteSpacer.setContentCompressionResistancePriority(UILayoutPriority(1), for: .horizontal)
        voteRow = UIStackView(arrangedSubviews: [upButton, downButton, voteSpacer, netLabel])
        voteRow.axis = .horizontal
        voteRow.spacing = 8
        voteRow.alignment = .center
        // 15：标题与 donePill 放同一横向容器——pill 占 56 宽时标题只剩剩余宽换行，
        // 首行不再被右上角悬浮 pill 盖住；未完成时 pill 隐藏，stack 自动不占位，标题回满宽。
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        donePill.setContentHuggingPriority(.required, for: .horizontal)
        donePill.setContentCompressionResistancePriority(.required, for: .horizontal)
        let titleRow = UIStackView(arrangedSubviews: [titleLabel, donePill])
        titleRow.axis = .horizontal
        titleRow.spacing = 8
        titleRow.alignment = .top
        // 任务 9：已完成静态结果行接在标题行下方；竖向栈减一层——换行行已删，
        // 净赞成窄屏收起（隐藏）不再单列；作者时间 metaLabel 仍为单独弱信息行。
        let stack = UIStackView(arrangedSubviews: [titleRow, doneResultLabel, detailLabel, expandButton, metaLabel, voteRow, doneButton])
        stack.axis = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),
            donePill.widthAnchor.constraint(equalToConstant: 56),
            donePill.heightAnchor.constraint(equalToConstant: 18),
            upButton.heightAnchor.constraint(greaterThanOrEqualToConstant: BearyButtonStyle.secondaryOutline(.compact).height),
            downButton.heightAnchor.constraint(greaterThanOrEqualToConstant: BearyButtonStyle.secondaryOutline(.compact).height),
            doneButton.heightAnchor.constraint(greaterThanOrEqualToConstant: BearyButtonStyle.secondaryOutline(.compact).height),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func upTapped() { onUp?() }
    @objc private func downTapped() { onDown?() }

    @objc private func voteTouchDown() {
        // 审计动效组：高频触发点按下时先 prepare，确认/失败反馈低延迟。
        BearyHaptics.prepareVote()
    }
    @objc private func doneTapped() { onMarkDone?() }

    @objc private func expandTapped() {
        // P2-10 / jump6-4：展开收起以本行标题为锚点——先落定旧布局，再切状态，
        // 高度与滚动偏移放在同一个动画里走，标题屏幕位置不动；内容缩短导致
        // 锚点位置无法保留时，偏移按合法范围平滑调整，不瞬时钳制。
        // 减动效时全部瞬时落位。
        isDetailExpanded.toggle()
        let expanding = isDetailExpanded
        var enclosingScroll: UIScrollView?
        var current: UIView? = superview
        while let view = current {
            if let scroll = view as? UIScrollView { enclosingScroll = scroll; break }
            current = view.superview
        }
        // 先落定旧布局，再读锚点：标题在滚动内容里的 y 减去当前偏移 = 屏幕位置。
        if let scroll = enclosingScroll { scroll.layoutIfNeeded() } else { superview?.layoutIfNeeded() }
        let anchorViewportY: CGFloat? = {
            guard let scroll = enclosingScroll else { return nil }
            let titleFrame = titleLabel.convert(titleLabel.bounds, to: scroll)
            return titleFrame.minY - scroll.contentOffset.y
        }()
        detailLabel.layer.removeAllAnimations()
        updateExpandVisibility()
        // 布局与偏移同进一个动画：高度平滑过渡，下方各行跟着走，不再瞬间落位；
        // 偏移在动画内写到钳制后的目标值，被钳制时标题平滑滑到可保留的位置。
        let applyAnchorOffset: () -> Void = {
            guard let scroll = enclosingScroll, let viewportY = anchorViewportY else { return }
            let titleFrame = self.titleLabel.convert(self.titleLabel.bounds, to: scroll)
            let minY = -scroll.contentInset.top
            let maxY = max(scroll.contentSize.height - scroll.bounds.height + scroll.contentInset.bottom, minY)
            scroll.contentOffset = CGPoint(x: scroll.contentOffset.x, y: min(max(titleFrame.minY - viewportY, minY), maxY))
        }
        guard BearyMotion.animated(true) else {
            if let scroll = enclosingScroll { scroll.layoutIfNeeded() } else { superview?.layoutIfNeeded() }
            applyAnchorOffset()
            detailLabel.alpha = 1
            detailLabel.transform = .identity
            return
        }
        if expanding {
            detailLabel.alpha = 0
            detailLabel.transform = CGAffineTransform(translationX: 0, y: 4)
        }
        UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut], animations: {
            if let scroll = enclosingScroll { scroll.layoutIfNeeded() } else { self.superview?.layoutIfNeeded() }
            applyAnchorOffset()
            if expanding {
                self.detailLabel.alpha = 1
                self.detailLabel.transform = .identity
            }
        }, completion: nil)
    }

    /// 29：布局落定后量详情是否超三行——行宽取行宽减左右 16 内边距（label 帧未稳时
    /// 亦可用），超三行才显展开钮；展开态行数 0、文案“收起”，收起态行数 3、文案“展开”。
    /// 仅在取值变化时改属性，避免 layoutSubviews 内改布局引发循环。
    override func layoutSubviews() {
        super.layoutSubviews()
        updateExpandVisibility()
        updateNetCollapse()
    }

    /// 任务 9：投票区宽度不足时净赞成直接收起（隐藏），不再换行占第二行——
    /// 两票钮各带自家票数，净数可由两数相减得出，窄屏收起不丢信息；单行最少
    /// 需要两票钮 + 净数 + 三处 8 间距（spacer 可压到 0）；仅在收起态变化时
    /// 改属性，避免 layoutSubviews 内改布局引发循环。
    private func updateNetCollapse() {
        let availWidth = bounds.width - 32
        guard availWidth > 0 else { return }
        let needed = upButton.intrinsicContentSize.width
            + downButton.intrinsicContentSize.width
            + netLabel.intrinsicContentSize.width
            + 8 * 3
        let shouldCollapse = needed > availWidth
        guard shouldCollapse != isNetCollapsed else { return }
        isNetCollapsed = shouldCollapse
        netLabel.isHidden = shouldCollapse
    }

    private func updateExpandVisibility() {
        guard !detailLabel.isHidden, !detailFullText.isEmpty else {
            if !expandButton.isHidden { expandButton.isHidden = true }
            return
        }
        if isDetailExpanded {
            if detailLabel.numberOfLines != 0 { detailLabel.numberOfLines = 0 }
            if expandButton.isHidden { expandButton.isHidden = false }
            if expandButton.title(for: .normal) != "收起" { expandButton.setTitle("收起", for: .normal) }
            detailOverflow = true
            return
        }
        let availWidth = bounds.width - 32
        guard availWidth > 0, let font = detailLabel.font else { return }
        // 内容、字体、可用宽度三者与上次一致时直接复用溢出结果，不再量文字；
        // 任一输入变了才重新算（字体按 fontName + pointSize 比，动态字号变化也命中）。
        let overflow: Bool
        if hasCachedOverflow, cachedOverflowText == detailFullText,
           cachedOverflowFontName == font.fontName,
           cachedOverflowFontSize == font.pointSize,
           cachedOverflowWidth == availWidth {
            overflow = cachedOverflowResult
        } else {
            let rect = (detailFullText as NSString).boundingRect(
                with: CGSize(width: availWidth, height: CGFloat.greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: font], context: nil)
            let lines = Int(ceil(rect.height / max(font.lineHeight, 1)))
            overflow = lines > 3
            cachedOverflowText = detailFullText
            cachedOverflowFontName = font.fontName
            cachedOverflowFontSize = font.pointSize
            cachedOverflowWidth = availWidth
            cachedOverflowResult = overflow
            hasCachedOverflow = true
        }
        if overflow != detailOverflow { detailOverflow = overflow }
        if detailLabel.numberOfLines != 3 { detailLabel.numberOfLines = 3 }
        if expandButton.isHidden != !overflow { expandButton.isHidden = !overflow }
        if overflow, expandButton.title(for: .normal) != "展开" { expandButton.setTitle("展开", for: .normal) }
    }

    /// 只改文案与选中态，不重播入场动效（已有行更新口径）。
    func configure(item: BearyAPI.WishItem, isAdmin: Bool, isPending: Bool = false) {
        isPendingRow = isPending
        alpha = isPending ? Self.pendingRowAlpha : 1
        titleLabel.text = item.title ?? ""
        // 29：详情文本变化时展开态复位（投票等仅改文案的 configure 不重置展开态）。
        let newDetail = item.detail ?? ""
        if newDetail != detailFullText {
            detailFullText = newDetail
            isDetailExpanded = false
            detailOverflow = false
            // 文本换了，旧溢出缓存失效，下次布局按新内容重新量。
            hasCachedOverflow = false
            cachedOverflowText = nil
            expandButton.isHidden = true
            // P2-10：文本换了，展开淡入动效的残态（alpha/位移）一并清掉，不留半透明行。
            detailLabel.layer.removeAllAnimations()
            detailLabel.alpha = 1
            detailLabel.transform = .identity
        }
        detailLabel.text = newDetail
        detailLabel.isHidden = newDetail.isEmpty
        let author = item.authorName ?? NSLocalizedString("emote.posters.fallback_display_name", comment: "")
        let time = item.createdAt.map { BearyVisibilityText.diaryAbsoluteTimeString(publishedAtMs: $0) ?? BearyDiaryCardCell.feedTimeString(ms: $0) } ?? ""
        // 乐观更新·许愿发起：临时行尚未落库，没有可信时间，meta 行显示“发送中”。
        metaLabel.text = isPending ? "\(author) · \(NSLocalizedString("wish.create.sending", comment: ""))" : (time.isEmpty ? author : "\(author) · \(time)")
        let up = item.upCount ?? 0
        let down = item.downCount ?? 0
        let net = up - down
        let voteChanged = lastVoteCounts == nil || lastVoteCounts?.up != up || lastVoteCounts?.down != down
        lastVoteCounts = (up, down)
        let newNetText = "净赞成 \(net >= 0 ? "+" : "")\(net)"
        fadeVoteCount(on: netLabel, changed: voteChanged) { self.netLabel.text = newNetText }
        // 变基衔接：main 的 configure 已改走 setVoteTitle（attributed 标题＋无障碍标签），
        // 淡变闭包里继续调它，不用 plain setTitle，避免丢掉 numberFont 与「赞成 N 票」读法。
        fadeVoteCount(on: upButton, changed: voteChanged) { self.setVoteTitle(self.upButton, name: "赞成", count: up) }
        fadeVoteCount(on: downButton, changed: voteChanged) { self.setVoteTitle(self.downButton, name: "反对", count: down) }
        setVoteSelected(upButton, selected: item.myVote == 1)
        setVoteSelected(downButton, selected: item.myVote == -1)
        let done = item.status == "done"
        isDoneRow = done
        donePill.isHidden = !done
        // 任务 9：已完成即闭环——灰掉的投票按钮整行去掉，改由一行静态结果
        // （赞成 N · 反对 M · 净赞成 ±K）接在「已完成」状态下方；未完成时
        // 投票行照常显示，两票钮各带自家票数。静态行只读，点按无反应。
        doneResultLabel.text = "赞成 \(up) · 反对 \(down) · 净赞成 \(net >= 0 ? "+" : "")\(net)"
        doneResultLabel.isHidden = !done
        voteRow.isHidden = done
        // 扫 bug 定版第 6 项：投票不再有在途禁用——在途时票钮保持可点，
        // configure 只按已完成态禁用，不把在途行提前解开/锁住。
        // 乐观更新·许愿发起：临时行无服务端 id，票与标记完成都不可点
        //（误发会打到不存在的 id 上）；确认后重配即恢复。
        upButton.isEnabled = !done && !isPending
        downButton.isEnabled = !done && !isPending
        doneButton.isHidden = !(isAdmin && !done && !isPending)
    }

    /// 审计八轮第 3 项（规范 §6）：票数变化时 0.18s opacity 交叉淡变
    /// （BearyMotion.localStateDuration，点赞数同款 transitionCrossDissolve）；
    /// 数值未变、减动效开、或视图未进窗口时直设终值。
    private func fadeVoteCount(on view: UIView, changed: Bool, assign: @escaping () -> Void) {
        guard changed, !UIAccessibility.isReduceMotionEnabled, view.window != nil else {
            assign()
            return
        }
        UIView.transition(with: view, duration: BearyMotion.localStateDuration, options: .transitionCrossDissolve, animations: assign)
    }

    /// 投票选中态走按钮公共样式（BearyButton.applyVoteSelected）；本处只转发，不再各写一套颜色。
    /// 第 25 轮 75：applyVoteSelected 只改颜色，读屏看不到选中态——同步 isSelected
    /// 与 .selected trait，读屏读作「赞成 N 票，已选择」/「反对 N 票，已选择」。
    private func setVoteSelected(_ button: BearyButton, selected: Bool) {
        button.applyVoteSelected(selected)
        button.isSelected = selected
        if selected {
            button.accessibilityTraits.insert(.selected)
        } else {
            button.accessibilityTraits.remove(.selected)
        }
    }

    /// 审计视觉 13：按钮标题只留操作名，计数另起一段走 numberFont 等宽数字；
    /// 计数段不写死前景色，跟随按钮 titleColor（选中态 applyVoteSelected 改色后仍生效）；
    /// 无障碍读作「赞成 N 票」/「反对 N 票」，计数随 configure 实时更新。
    private func setVoteTitle(_ button: BearyButton, name: String, count: Int) {
        let nameFont = button.titleLabel?.font ?? BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 14, weight: .semibold))
        let title = NSMutableAttributedString(string: name, attributes: [.font: nameFont])
        // 第 25 轮 5：票数为 0 时不拼数字及其前导空格，只显示操作名；
        // 读屏标签仍保留票数（「赞成 0 票」照常可读）。
        if count > 0 {
            title.append(NSAttributedString(string: " \(count)", attributes: [.font: BearyDynamicType.numberFont()]))
        }
        button.setAttributedTitle(title, for: .normal)
        button.accessibilityLabel = "\(name) \(count) 票"
    }

    /// 拒绝摇头（transform 平移关键帧，不动布局；与即时性总口径的拒绝动效同款）。
    /// 22(a)：补减动效早退——与标准 playDenyShake 一致，减动效时只跳视觉抖动；
    /// 本处调用点（voteTapped 失败分支）已另给 warning 震动，shake 本身不补震动/音效。
    func shake() {
        BearyIconMotion.denyShake(on: self, key: "wish-row-shake")
    }
}

// MARK: - 列表页

final class BearyWishWallViewController: UIViewController, UIScrollViewDelegate {
    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()
    private let createButton = BearyButton.make(style: .primaryPill(.ink), title: NSLocalizedString("wish.create.page_name", comment: ""))
    private let wishEmptyStateView = BearyStateView()
    // P2-18：失败态迁入已有 BearyStateView（不新建组件）；空态走新增的
    // wishEmptyStateView（同样不传 iconName，不强迫空态套同一插图）。
    // 首载加载态改骨架行（第 9 题，见 wishSkeletonRows），不再走 StateView 转圈。
    private let wishStateView = BearyStateView()

    /// 首载骨架行：showWishSkeletonRows 建 3 行放进 contentStack 末尾（与真实行同位）；
    /// 成功／失败／快照回填都经 removeWishSkeletonRows 摘掉，不进 rowViews。
    private var wishSkeletonRows: [UIView] = []

    // 下拉刷新：通知页同款自定义下拉头，复用 #2044 的实现（固定高 116、
    // 手指行程 ×0.48 阻尼、32pt 官方刷新图标），不用系统 UIRefreshControl。
    /// 自定义下拉指示器图标（32pt 官方刷新图标、灰色；平时 alpha 0，
    /// 下拉时淡入＋跟随旋转，刷新中常亮连续旋转）。
    private lazy var pullIconView = BearyRefreshIconView()

    /// 自定义下拉指示器（通知页同款）：固定高 116、藏在表内容上方
    /// （content y=-116..0），指示高按手指行程 ×0.48 阻尼（上限 116），
    /// 不拦截触摸；刷新中改固定 84 高。
    private lazy var pullView: UIView = {
        let pull = UIView()
        pull.backgroundColor = BearyColors.bg
        pull.isUserInteractionEnabled = false
        pull.frame = CGRect(x: 0, y: -116, width: 0, height: 116)
        pull.addSubview(pullIconView)
        NSLayoutConstraint.activate([
            pullIconView.centerXAnchor.constraint(equalTo: pull.centerXAnchor),
            pullIconView.bottomAnchor.constraint(equalTo: pull.bottomAnchor, constant: -14),
            pullIconView.widthAnchor.constraint(equalToConstant: 32),
            pullIconView.heightAnchor.constraint(equalToConstant: 32),
        ])
        return pull
    }()

    private var isCustomPullRefreshing = false
    /// 下拉收回动画在途旗：收回动画全程仍持刷新旗，跟随侧不中途重写 pullView.frame。
    private var customPullEndInFlight = false
    /// 一次拖动的 engage 锚点：只锁一次，中途不再凭 offset/inset 阈值清掉。
    private var pullEngageTranslation: CGFloat?
    /// 下拉头拉入高度（指示固定 84 高，CustomPullRefreshController.pullInHeight 同款口径）。
    private static let pullInHeight: CGFloat = 84
    /// r17-C9：快照态提示行——有旧结果且刷新失败时“显示的是上次的数据”；
    /// 确认结果为空时不显、只显空态。
    private let wishStaleLabel: UILabel = {
        let labelValue = UILabel()
        labelValue.translatesAutoresizingMaskIntoConstraints = false
        labelValue.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 13))
        labelValue.adjustsFontForContentSizeCategory = true
        labelValue.textColor = BearyColors.gray
        labelValue.textAlignment = .center
        labelValue.text = NSLocalizedString("common.showing_previous_content", comment: "")
        labelValue.isHidden = true
        return labelValue
    }()
    /// 许愿新建页的 EdgeDismiss 强持有（transitioningDelegate 弱引用）。
    private var wishCreateEdgeDismiss: BearyEdgeDismissController?
    private var wishes: [BearyAPI.WishItem] = []
    private var rowViews: [Int: WishRowView] = [:]
    private var voteGeneration: [Int: Int] = [:] // 每条许愿投票代次，旧回包丢弃用；
    /// 新一轮 04（2026-11-06 Li 改令，取代 2026-10-29“代次取代在途锁”定版）：
    /// 每条愿望写请求串行执行——voteInFlight（同一愿望同时只允许一个写请求）
    /// ＋ votePendingTarget（请求期间只记最后一次点按的绝对值票态，0 = 取消；
    /// 前一请求结束后再提交）。代次仍只守 UI（旧回包不覆盖新点按态），不管顺序。
    /// 注意：pendingVote 是游客登录待重放意图，与串行化无关，不复用。
    private var voteInFlight: Set<Int> = []
    private var votePendingTarget: [Int: Int] = [:]
    /// 2026-11-06（R23 #5）：每条许愿“标记完成”代次，投票 voteGeneration 同款；
    /// 旧回包丢弃用；失败回滚只恢复 status 字段，其余字段以当前显示态为准。
    private var markDoneGeneration: [Int: Int] = [:]
    /// 审计登录杂项：游客投票时存下的待重放意图（wishId, target），登录成功后补投。
    private var pendingVote: (wishId: Int, target: Int)?
    /// 乐观更新·许愿发起（2026-11-28 批第 ⑥ 项）：在途提交的本地登记。
    /// 服务端不接受客户端幂等键（POST /beary/api/wishes 只读 title／detail，
    /// 见 teddy_beary/worker.js 许愿创建 handler），故 clientId 只作本地
    /// 关联键——成功回包按它找到待确认的临时行替换，不随请求发送。
    /// 服务端现有兜底是同作者＋同标题 60 秒窗去重（命中返回既有行），
    /// 5xx／超时重试一次不会重复落库。
    /// 临时行用负 id（服务端 id 为正自增，永不碰撞），只在内存里存在，
    /// 不进磁盘快照；账号切换后旧提交的回包直接丢弃，不写回新账号列表。
    private struct PendingWishSubmission {
        var clientId: UUID
        var tempId: Int
        var item: BearyAPI.WishItem
        var title: String
        var detail: String
        var accountId: Int?
        var retryAttempted: Bool
    }
    private var pendingWishSubmissions: [UUID: PendingWishSubmission] = [:]
    /// 在途临时行的 id 集合（renderWishes 判行是否发送中用）。
    private var pendingTempIds: Set<Int> { Set(pendingWishSubmissions.values.map { $0.tempId }) }
    /// 下一个临时行 id（负数递减；服务端 id 为正自增，永不碰撞）。
    private var nextPendingTempId = -1
    /// 最近一次发起失败后留下的草稿：下次打开新建页时回填，续写再发。
    private var failedWishDraft: (title: String, detail: String)?
    /// 每条许愿最后服务端确认态（共享协议，见 BearyNativeCommon.BearyConfirmedStatesById，
    /// 点赞确认态同款）：成功回包才刷新；最新一代请求失败时回滚到这里，
    /// 不是回滚到本次点按前的中间态（快连点下中间态早已被更新的点按覆盖，回滚到它即错）。
    /// 字典里有 key 即已播种：票以 BearyVoteState 整存，nil 票与“未播种”
    /// 不再混淆（旧三字典＋confirmedSeeded 的写法见 git 历史）。
    private var voteStates = BearyConfirmedStatesById<Int, BearyVoteState>()
    private func seedConfirmedIfNeeded(wishId: Int, item: BearyAPI.WishItem) {
        voteStates.seedIfAbsent(for: wishId, value: BearyVoteState(vote: item.myVote, up: item.upCount ?? 0, down: item.downCount ?? 0))
    }
    private var isLoading = false
    /// 第八轮审计 07：加载在途时又有刷新请求（创建愿望成功、登录后补投），
    /// 旧请求结束后立即补刷一次——否则 guard 直接丢弃，旧回包渲染创建前
    /// 的服务端快照，新愿望不出现，用户不离页重进就看不到。
    private var needsReloadAfterCurrentRequest = false
    /// R13-06：列表请求代次与发起时账号身份——登录后废弃旧访客请求用。
    /// fetchWishes 本身不带账号参数，身份核对只在调用层做：发起时记下
    /// currentUser.id（游客为 nil）与代次；回包时代次或身份对不上即丢弃，
    /// 不得把旧账号的 wishes 与确认态写回；身份变了则立即重拉一次，
    /// 保证当前账号至少完成一次属于自己的列表加载（登录路径的 loadWishes
    /// 曾被 isLoading 拦下时，正是由回包处的重拉补上；不移除 isLoading 门控，
    /// 避免制造重复请求）。
    private var wishListGeneration = 0
    private var wishListAccountId: Int?
    /// 当前账号身份：登录用户为 currentUser.id，游客为 nil。
    private var currentAccountId: Int? { SessionManager.shared.currentUser?.id }
    /// r17-C9：当前列表是否来自磁盘快照（未被新回包确认前）、是否已有新回包确认。
    private var showingCachedWishes = false
    private var wishesFreshConfirmed = false
    /// r17-C9：在途投票的 wish id——回包按 ID 替换时保留这些条目的本地乐观票态。
    private var voteInflight: Set<Int> = []
    /// 审计 26 #34：每条愿望的本地写入版本——投票 / 标记完成每次经服务端
    /// 确认成功都 +1；列表回包合并时与发起时记下的版本比对，版本变了说明
    /// 该条在列表请求发出后又有写操作成功落库，服务端快照早于这次写入，
    /// 本地已确认的票态与 status 不得被旧快照覆盖，确认基线也不得被污染。
    private var wishWriteVersion: [Int: Int] = [:]
    /// 审计 26 #35：串行队列里待发投票请求的结算回调（仅登录补投用）——
    /// 随待发目标一起被更新的点按覆盖；最终结算时由调用方核对确认票
    /// 是否等于补投目标票，相等才提示“已补投”。
    private var votePendingCompletion: [Int: (Bool) -> Void] = [:]
    /// 13：600 上限约束（宽 ≥821 才激活，开关在 viewDidLayoutSubviews；Feed 断点同款）。
    private var colCapConstraints: [NSLayoutConstraint] = []
    /// 116 子页空白守卫（同 BearySettingsSubpages.swift 守卫说明）。
    private let subpageLayoutGuard = BearySubpageLayoutGuard()
    private var topBarView: UIView?
    var onCreated: ((BearyAPI.WishItem) -> Void)?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyColors.bg
        let topBar = UIView()
        topBar.translatesAutoresizingMaskIntoConstraints = false
        let closeButton = BearyHit44Button(type: .system)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        // 全屏页左上角统一左箭头：此前是文字“关闭”，现改 icon_back 图标钮
        // （左上角位置与 44pt 热区不动，行为仍是 closeTapped 关页）。
        closeButton.setTitle(nil, for: .normal)
        closeButton.setImage(BearyIconImages.image(named: "icon_back", pointSize: 24), for: .normal)
        closeButton.tintColor = BearyColors.ink
        closeButton.accessibilityLabel = "返回"
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        closeButton.bearyAddPressFeedback()
        let titleLabel = UILabel()
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.text = "功能许愿墙"
        titleLabel.font = BearyDynamicType.pageTitleFont()
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.ink
        topBar.addSubview(closeButton)
        topBar.addSubview(titleLabel)
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        // 116 后扫查：与广场/个人页同口径——关掉 delaysContentTouches，滚动容器里的点按立即响应，不等滚动判定。
        scrollView.delaysContentTouches = false
        scrollView.delegate = self
        scrollView.addSubview(pullView)
        contentStack.axis = .vertical
        contentStack.spacing = 12
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(contentStack)
        view.addSubview(topBar)
        view.addSubview(scrollView)
        topBarView = topBar
        // 13：Feed 断点模式——600 上限只在宽 ≥821 激活（开关在 viewDidLayoutSubviews），
        // ≤820 时走 == 屏宽-32 的 iPhone 式全宽（左右 16），不再被常驻 600 上限收窄。
        let topBarWidth = topBar.widthAnchor.constraint(equalTo: view.widthAnchor, constant: -32)
        topBarWidth.priority = .defaultHigh
        let topBarCap = topBar.widthAnchor.constraint(lessThanOrEqualToConstant: 600)
        let scrollWidth = scrollView.widthAnchor.constraint(equalTo: view.widthAnchor, constant: -32)
        scrollWidth.priority = .defaultHigh
        let scrollCap = scrollView.widthAnchor.constraint(lessThanOrEqualToConstant: 600)
        colCapConstraints = [topBarCap, scrollCap]
        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            topBar.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            topBarCap,
            topBarWidth,
            topBar.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 16),
            topBar.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -16),
            topBar.heightAnchor.constraint(equalToConstant: 44),
            closeButton.leadingAnchor.constraint(equalTo: topBar.leadingAnchor),
            closeButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            titleLabel.centerXAnchor.constraint(equalTo: topBar.centerXAnchor),
            titleLabel.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            titleLabel.topAnchor.constraint(greaterThanOrEqualTo: topBar.topAnchor, constant: 7),
            titleLabel.bottomAnchor.constraint(lessThanOrEqualTo: topBar.bottomAnchor, constant: -7),
            scrollView.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            scrollView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            scrollCap,
            scrollWidth,
            scrollView.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 16),
            scrollView.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -16),
            contentStack.topAnchor.constraint(equalTo: scrollView.topAnchor, constant: 8),
            contentStack.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor),
            contentStack.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: -16),
            contentStack.widthAnchor.constraint(equalTo: scrollView.widthAnchor),
        ])
        createButton.addTarget(self, action: #selector(createTapped), for: .touchUpInside)
        refreshPlusGate()
        wishEmptyStateView.translatesAutoresizingMaskIntoConstraints = false
        wishEmptyStateView.configure(kind: .empty, title: "还没有愿望", subtitle: BearyPlusGate.hidePlusForLaunch ? nil : "Plus 会员可以发起第一个", iconName: nil, actionTitle: nil)
        wishEmptyStateView.isHidden = true
        // P2-18：失败态的文案与重试动作与旧口径一致（“加载失败”/“重试”），加载态只留转圈、不配文字；
        // 仅承载体换成 BearyStateView；空态走 wishEmptyStateView（见下），不进本视图。
        wishStateView.translatesAutoresizingMaskIntoConstraints = false
        wishStateView.isHidden = true
        contentStack.addArrangedSubview(createButton)
        contentStack.addArrangedSubview(wishStaleLabel)
        contentStack.addArrangedSubview(wishStateView)
        contentStack.addArrangedSubview(wishEmptyStateView)
        NSLayoutConstraint.activate([
            createButton.heightAnchor.constraint(greaterThanOrEqualToConstant: BearyButtonStyle.primaryPill(.ink).height),
        ])
        // r17-C9：冷开进心愿墙先看到上次确认的首屏，再静默刷新。
        restoreCachedWishesIfNeeded()
        loadWishes()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        subpageLayoutGuard.resetForAppearance()
        // 审计登录杂项：本页外获得 / 失去 Plus 后返回，发起钮显隐跟最新 Plus 态
        //（此前只在 viewDidLoad 与游客投票登录回调里刷新，旧态会滞留）。
        refreshPlusGate()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // 13：Feed 同款断点开关（仅 iPad 且宽 ≥821）——状态不变不开关，避免布局循环。
        let wantCap = BearyDesktop.isWide(view.bounds.width)
        for cap in colCapConstraints where cap.isActive != wantCap {
            cap.isActive = wantCap
        }
        // 116 子页空白守卫（同 BearySettingsSubpages.swift 守卫说明）。
        subpageLayoutGuard.applyIfNeeded(page: "功能许愿墙", view: view, topView: topBarView)
        if scrollView.bounds.width > 0 && pullView.frame.width != scrollView.bounds.width {
            pullView.frame.size.width = scrollView.bounds.width
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateCustomPullIndicator()
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        // 自定义下拉触发：手指原始行程满 140pt 松手才刷新。
        let panTranslation = scrollView.panGestureRecognizer.translation(in: scrollView).y
        let fingerRaw = max(0, panTranslation - (pullEngageTranslation ?? panTranslation))
        pullEngageTranslation = nil
        if fingerRaw >= 140 && !isCustomPullRefreshing {
            // 自定义下拉触发（满 140pt 松手）给一次轻触觉；程序触发的刷新不走这里。
            BearyHaptics.press()
            beginCustomPullRefresh()
        }
    }

    /// 改 contentInset.top 或重载顶 offset，都会把阈值顶到手指下面，旧口径
    /// 一清锚点 fingerRaw 即归零、指示高塌掉，图标还没触发就缩回去。
    /// 锚点只在拖动结束清（scrollViewDidEndDragging 与下方 !isDragging 分支）。
    private func updateCustomPullIndicator() {
        if isCustomPullRefreshing {
            return
        }
        if !scrollView.isDragging {
            pullEngageTranslation = nil
            pullView.frame = CGRect(x: 0, y: -116, width: scrollView.bounds.width, height: 116)
            pullIconView.setPullProgress(0)
            return
        }
        let contentRaw = max(0, -(scrollView.contentOffset.y + scrollView.contentInset.top))
        let panTranslation = scrollView.panGestureRecognizer.translation(in: scrollView).y
        if scrollView.contentOffset.y <= -scrollView.contentInset.top && pullEngageTranslation == nil {
            pullEngageTranslation = panTranslation
        }
        let fingerRaw = max(0, panTranslation - (pullEngageTranslation ?? panTranslation))
        let indicatorHeight = min(fingerRaw * 0.48, 116)
        pullView.frame = CGRect(x: 0, y: indicatorHeight - 116 - contentRaw, width: scrollView.bounds.width, height: 116)
        if indicatorHeight <= 0 {
            pullIconView.setPullProgress(0)
        } else {
            let progress = min(1, indicatorHeight / 67.2)
            pullIconView.setPullProgress(progress)
        }
    }

    private func beginCustomPullRefresh() {
        if isCustomPullRefreshing {
            return
        }
        isCustomPullRefreshing = true
        pullIconView.startSpinning()
        // 回程一次到位：先掐断松手后的表减速/回弹（位置不动、仅停掉动量）。
        // 否则表自带物理动画会与下面 easing 动画双路驱动 contentOffset：
        // 先随惯性多下一截、再被拉回 84 位，即“先下降一点再回去”。
        scrollView.setContentOffset(scrollView.contentOffset, animated: false)
        let pullIn = {
            self.scrollView.contentInset.top = Self.pullInHeight
            self.scrollView.scrollIndicatorInsets.top = Self.pullInHeight
            self.scrollView.contentOffset = CGPoint(x: 0, y: -Self.pullInHeight)
            self.pullView.frame = CGRect(x: 0, y: -Self.pullInHeight, width: self.scrollView.bounds.width, height: Self.pullInHeight)
        }
        if UIAccessibility.isReduceMotionEnabled {
            pullIn()
        } else {
            UIView.animate(withDuration: BearyMotion.screen, delay: 0, options: [.curveEaseOut, .beginFromCurrentState], animations: pullIn)
        }
        // 在途时 loadWishes 记 needsReloadAfterCurrentRequest，旧轮结束会补刷一次；
        // 补刷轮的回包才收指示器，不在中途收。
        loadWishes()
    }

    private func endCustomPullRefresh() {
        if !isCustomPullRefreshing || customPullEndInFlight {
            return
        }
        customPullEndInFlight = true
        // 收回动画全程仍持刷新旗：跟随侧不中途重写 pullView.frame。
        // 结束时只收指示器——若刷新在途用户已滑到深处（或仍按住拖动），
        // 不再把 contentOffset 拽回 0 顶部，只复位内边距、藏指示头，留在原位置；
        // 仍停在下拉位的才按旧口径回到 0（指示区须收掉）。
        // 下拉位 = -84（见 beginCustomPullRefresh）；8pt 容差内算仍在下拉位。
        let stillAtPullPosition = !self.scrollView.isDragging
            && self.scrollView.contentOffset.y <= -Self.pullInHeight + 8
        // 动量截断（进入侧同款）：只在仍停在下拉位时——此时收回动画要接管
        // offset；松手后的表减速若还在跑，会与收回 easing 双路驱动
        // contentOffset，图标先往下掉一下再上去；先掐断再播动画。
        // 用户已滑走时 offset 不参与收回动画，不碰他的滚动。
        if stillAtPullPosition {
            scrollView.setContentOffset(scrollView.contentOffset, animated: false)
        }
        let pullOut = {
            self.scrollView.contentInset.top = 0
            self.scrollView.scrollIndicatorInsets.top = 0
            if stillAtPullPosition {
                self.scrollView.contentOffset = CGPoint(x: 0, y: 0)
            }
            self.pullView.frame = CGRect(x: 0, y: -116, width: self.scrollView.bounds.width, height: 116)
        }
        if UIAccessibility.isReduceMotionEnabled {
            pullOut()
            self.isCustomPullRefreshing = false
            self.customPullEndInFlight = false
            self.pullIconView.stopSpinning()
        } else {
            UIView.animate(withDuration: BearyMotion.screen, delay: 0, options: [.curveEaseOut, .beginFromCurrentState], animations: pullOut, completion: { _ in
                self.isCustomPullRefreshing = false
                self.customPullEndInFlight = false
                self.pullIconView.stopSpinning()
            })
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // 117 终态偏离兜底：动画结束后的最终帧再校一次。
        subpageLayoutGuard.applyAfterAppearance(page: "功能许愿墙", view: view, topView: topBarView)
    }

    @objc private func closeTapped() { dismiss(animated: BearyMotion.animated(true), completion: nil) }
    @objc private func retryTapped() { loadWishes() }

    /// App 侧 Plus 门三态（r17-C9）：仅决定发起钮显隐，真正校验在服务端
    ///（plus_until > now 或永久阈值）。判定走统一门 BearyPlusGate（现在全开；
    /// 真实口径为 plus 为 true 或 plusUntil 未过期）。true 已确认是 Plus；
    /// false 已确认不是；nil 未确认——尚未登录、不得直接判非 Plus，须等
    /// /me（见 refreshPlusGate）。
    private func plusState() -> Bool? {
        guard let user = SessionManager.shared.currentUser else { return nil }
        return BearyPlusGate.canUsePlusFeature(user: user)
    }

    /// Plus 门刷新：已确认按结果显隐；未确认时先隐藏发起钮、等一次 /me
    ///（同会话在途时订阅结果，不多发请求），回包后再定。
    private func refreshPlusGate() {
        if let plus = plusState() {
            // 1.0 上线期：发起钮常显（锁住时点按由 createTapped 的 requirePlus
            // 弹 coming-soon）；Plus 上线后：非 Plus 隐藏（原口径）。
            createButton.isHidden = !plus && !BearyPlusGate.hidePlusForLaunch
            return
        }
        createButton.isHidden = true
        guard !isGuest, SessionManager.shared.currentUser != nil else { return }
        SessionManager.shared.refreshMe { [weak self] _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.createButton.isHidden = !(self.plusState() ?? false) && !BearyPlusGate.hidePlusForLaunch
            }
        }
    }

    private var isAdmin: Bool { SessionManager.shared.currentUser?.isAdmin == true }
    private var isGuest: Bool { SessionManager.shared.isGuestMode }

    @objc private func createTapped() {
        // 许愿发起是 Plus 门：1.0 上线期非 Plus 只弹 coming-soon toast；
        // Plus 上线后非 Plus 走原提示文案（仅 Plus 会员可发起许愿）。
        guard BearyPlusGate.requirePlus(user: SessionManager.shared.currentUser, in: view, fallback: {
            BearyToast.show(in: view, message: BearyPlusGate.wishMessage)
        }) else { return }
        let vc = BearyWishCreateViewController()
        vc.modalPresentationStyle = .fullScreen
        // 全站返回手势补齐：许愿新建页此前只有 fadeRise、没有左边缘右滑；改走 EdgeDismiss。
        let wishCreateEdgeDismiss = BearyEdgeDismissController()
        // 审计 19 轮 A4：手势与左上角返回钮走同一退出流程——守卫调下方与
        // closeTapped 同口径的 handleInteractiveDismissRejected：被拒时由
        // 该方法按同一流程处理（提交在途只 toast、有内容弹确认、无内容放行），
        // 不再只拦不问。shouldAllowInteractiveDismiss 只有允许/拒绝两种语义，
        // 返回 false 时手势在 .began 即被拦下，确认由该方法内弹。
        wishCreateEdgeDismiss.shouldAllowInteractiveDismiss = { [weak vc] in
            vc?.handleInteractiveDismissRejected() ?? true
        }
        wishCreateEdgeDismiss.attach(to: vc)
        vc.transitioningDelegate = wishCreateEdgeDismiss
        self.wishCreateEdgeDismiss = wishCreateEdgeDismiss
        // 乐观更新·许愿发起：新建页只交标题／详情＋客户端许愿 ID，
        // 由墙页先插“发送中”临时行、持有在途请求；成功／失败由墙页结算。
        vc.onSubmitWish = { [weak self] title, detail, clientId in
            self?.submitWish(title: title, detail: detail, clientId: clientId)
        }
        // 失败后重开表单续写：上次失败留下的草稿一次消费，回填进新建页。
        if let draft = failedWishDraft {
            vc.initialTitle = draft.title
            vc.initialDetail = draft.detail
            failedWishDraft = nil
        }
        // 117 终态偏离兜底：新建页无守卫，呈现完成时帧偏离就复位（与设置页 helper 同口径）。
        present(vc, animated: BearyMotion.animated(true)) { [weak vc] in
            guard let vc = vc, let window = vc.view.window else { return }
            let bounds = window.bounds
            if vc.view.frame != bounds || !vc.view.transform.isIdentity {
                vc.view.transform = .identity
                vc.view.frame = bounds
                vc.view.setNeedsLayout()
                vc.view.layoutIfNeeded()
            }
        }
    }

    /// 乐观更新·许愿发起：新建页点提交后立即插临时行、关表单，请求由墙页
    /// 持有（新建页已关，不能再由它持有在途请求）。临时行插墙顶并滚到可见。
    private func submitWish(title: String, detail: String, clientId: UUID) {
        let accountId = currentAccountId
        let me = SessionManager.shared.currentUser
        let authorName = (me?.displayName?.isEmpty == false ? me?.displayName : nil) ?? me?.handle.map { "@\($0)" }
        let tempId = nextPendingTempId
        nextPendingTempId -= 1
        let pendingItem = BearyAPI.WishItem(
            id: tempId, authorId: accountId, authorName: authorName, authorAvatar: nil,
            title: title, detail: detail, status: "open",
            upCount: 0, downCount: 0, myVote: nil, createdAt: Int(Date().timeIntervalSince1970 * 1000)
        )
        pendingWishSubmissions[clientId] = PendingWishSubmission(
            clientId: clientId, tempId: tempId, item: pendingItem,
            title: title, detail: detail, accountId: accountId, retryAttempted: false
        )
        wishes.insert(pendingItem, at: 0)
        renderWishes()
        scrollView.setContentOffset(CGPoint(x: 0, y: -scrollView.contentInset.top), animated: BearyMotion.animated(true))
        sendWishCreate(title: title, detail: detail, clientId: clientId)
    }

    /// 乐观更新·许愿发起的结算（只作用于本写点，不改全局 BearyRetryPolicy；
    /// 请求层对许愿 POST 是 0 次重试，见 BearyRetryPolicy.uploadMaxRetries，
    /// 故这里的一次重试就是唯一一次，不会与请求层叠加）。
    /// - 成功：临时行原位换成服务端确认行，再按原口径重拉（以服务端净赞成
    ///   顺序为准；确认态由 loadWishes 成功分支播种），最后透传 onCreated。
    /// - 4xx（含 not_plus／rate_limited／bad wish）：立刻回滚——撤临时行、
    ///   toast、草稿留待重开表单续写。表单已关，字段级错误无法再标框，
    ///   故 bad wish 也走通用回滚口径，不再按字段归因。
    /// - 5xx／超时：后台重试一次（同标题 60 秒窗服务端去重兜底，重发不重复
    ///   落库）；重试仍失败则按 4xx 同款回滚。离线／取消／解析失败不重试。
    private func sendWishCreate(title: String, detail: String, clientId: UUID) {
        BearyAPI.shared.createWish(title: title, detail: detail) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, var submission = self.pendingWishSubmissions[clientId] else { return }
                // 账号已切换：旧提交的回包不得写回新账号列表，直接丢弃
                //（临时行已随新账号的重拉被换掉，或在重拉合并时被账号过滤掉）。
                guard submission.accountId == self.currentAccountId else {
                    self.pendingWishSubmissions.removeValue(forKey: clientId)
                    return
                }
                switch result {
                case .success(let wish):
                    self.pendingWishSubmissions.removeValue(forKey: clientId)
                    if let index = self.wishes.firstIndex(where: { $0.id == submission.tempId }) {
                        self.wishes[index] = wish
                    }
                    self.renderWishes()
                    self.loadWishes()
                    self.onCreated?(wish)
                case .failure(let err):
                    if Self.isRetryableWishSubmitError(err), !submission.retryAttempted {
                        submission.retryAttempted = true
                        self.pendingWishSubmissions[clientId] = submission
                        DispatchQueue.main.asyncAfter(deadline: .now() + BearyRetryPolicy.publishBackoffInitialDelay) { [weak self] in
                            guard let self = self, self.pendingWishSubmissions[clientId] != nil else { return }
                            self.sendWishCreate(title: title, detail: detail, clientId: clientId)
                        }
                        return
                    }
                    self.pendingWishSubmissions.removeValue(forKey: clientId)
                    if let index = self.wishes.firstIndex(where: { $0.id == submission.tempId }) {
                        self.wishes.remove(at: index)
                    }
                    self.failedWishDraft = (title: submission.title, detail: submission.detail)
                    self.renderWishes()
                    BearyToast.show(in: self.view, message: Self.wishSubmitFailureMessage(for: err))
                }
            }
        }
    }

    /// 本乐观写点专用的重试判定：5xx 与超时／连接丢失可重试一次；
    /// 4xx、离线、取消、解析失败立刻回滚。状态码走 APIError 自带的
    /// 第二值（.server 的 status／.http 的 status）。
    private static func isRetryableWishSubmitError(_ error: APIError) -> Bool {
        switch error {
        case .server(_, let status):
            return (status ?? 0) >= 500
        case .http(let status, _):
            return status >= 500
        case .network:
            return error.isTimeoutOrUnknownResult
        default:
            return false
        }
    }

    /// 发起失败 toast 文案（not_plus／rate_limited 沿用旧映射，其余通用）；
    /// 旧三句硬编码中文已迁进 Localizable.xcstrings，不再留字面量。
    private static func wishSubmitFailureMessage(for error: APIError) -> String {
        if case .server(let code, _) = error, code == "not_plus" {
            return NSLocalizedString("wish.create.not_plus", comment: "")
        }
        if case .server(let code, _) = error, code == "rate_limited" {
            return NSLocalizedString("wish.create.rate_limited", comment: "")
        }
        return NSLocalizedString("wish.create.submit_failed", comment: "")
    }

    /// 116 数据填入动效：状态视图由隐藏变可见时只淡入本身（alpha
    /// 0→1、0.18s，不动 transform／布局）；已可见时不重播；减动效或
    /// 未进窗口时直设终值。成功时状态视图直接隐藏、行走已有错峰。
    private func showStateViewFaded() {
        let wasHidden = wishStateView.isHidden
        wishStateView.isHidden = false
        guard wasHidden, !UIAccessibility.isReduceMotionEnabled, wishStateView.window != nil else {
            wishStateView.alpha = 1
            return
        }
        wishStateView.alpha = 0
        UIView.animate(withDuration: BearyMotion.micro, delay: 0, options: [.curveEaseOut, .beginFromCurrentState], animations: {
            self.wishStateView.alpha = 1
        })
    }

    /// 首载骨架行进栈：先摘旧行再建 3 行放进 contentStack 末尾（与真实行同位）；
    /// 重复调用不叠加（代次丢弃后重拉、重试都走这里）。
    private func showWishSkeletonRows() {
        removeWishSkeletonRows()
        wishSkeletonRows = (0..<3).map { makeWishSkeletonRow(index: $0) }
        for row in wishSkeletonRows {
            contentStack.addArrangedSubview(row)
        }
    }

    /// 首载骨架行出栈：成功／失败／快照回填都经这里摘掉；无骨架时是空操作。
    private func removeWishSkeletonRows() {
        guard !wishSkeletonRows.isEmpty else { return }
        for row in wishSkeletonRows {
            row.removeFromSuperview()
        }
        wishSkeletonRows = []
    }

    /// 愿望卡骨架行：与 WishRowView 同几何——surface1 卡片、圆角 single、
    /// 内边距 14/16/14、行距 8：标题条、详情两条、作者时间条、两票钮块＋
    /// 净赞成条；三行按 index 错开条宽。扫光走站内同款 BearySkeletonShimmerView。
    /// 无文字、不冒充真实愿望；骨架行不进读屏（搜索骨架行同款）。
    private func makeWishSkeletonRow(index: Int) -> UIView {
        let card = UIView()
        card.translatesAutoresizingMaskIntoConstraints = false
        card.backgroundColor = BearyColors.surface1
        card.layer.cornerRadius = BearyCorners.single
        card.isAccessibilityElement = false
        card.accessibilityElementsHidden = true

        let titleBar = BearySkeletonShimmerView.bar(height: 16)
        let detailBar1 = BearySkeletonShimmerView.bar(height: 12)
        let detailBar2 = BearySkeletonShimmerView.bar(height: 12)
        let metaBar = BearySkeletonShimmerView.bar(width: 100, height: 12)
        let netBar = BearySkeletonShimmerView.bar(width: 72, height: 12)
        // 两票钮块：与 compact 描边钮同高 36、同圆角 single（BearyButtonStyle 高表）。
        let upBlock = UIView()
        upBlock.backgroundColor = BearySkeletonShimmerView.baseColor()
        upBlock.layer.cornerRadius = BearyCorners.single
        let downBlock = UIView()
        downBlock.backgroundColor = BearySkeletonShimmerView.baseColor()
        downBlock.layer.cornerRadius = BearyCorners.single
        for v in [titleBar, detailBar1, detailBar2, metaBar, netBar, upBlock, downBlock] {
            v.translatesAutoresizingMaskIntoConstraints = false
        }
        let titleFractions: [CGFloat] = [0.55, 0.4, 0.65]
        let detailFractions: [CGFloat] = [0.7, 0.5, 0.6]
        let shimmerView = BearySkeletonShimmerView(blocks: [titleBar, detailBar1, detailBar2, metaBar, netBar, upBlock, downBlock])
        shimmerView.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(titleBar)
        card.addSubview(detailBar1)
        card.addSubview(detailBar2)
        card.addSubview(metaBar)
        card.addSubview(upBlock)
        card.addSubview(downBlock)
        card.addSubview(netBar)
        card.addSubview(shimmerView)
        NSLayoutConstraint.activate([
            titleBar.topAnchor.constraint(equalTo: card.topAnchor, constant: 14),
            titleBar.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            titleBar.widthAnchor.constraint(equalTo: card.widthAnchor, multiplier: titleFractions[index % 3], constant: -32),
            detailBar1.topAnchor.constraint(equalTo: titleBar.bottomAnchor, constant: 8),
            detailBar1.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            detailBar1.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            detailBar2.topAnchor.constraint(equalTo: detailBar1.bottomAnchor, constant: 8),
            detailBar2.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            detailBar2.widthAnchor.constraint(equalTo: card.widthAnchor, multiplier: detailFractions[index % 3], constant: -32),
            metaBar.topAnchor.constraint(equalTo: detailBar2.bottomAnchor, constant: 8),
            metaBar.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            upBlock.topAnchor.constraint(equalTo: metaBar.bottomAnchor, constant: 8),
            upBlock.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            upBlock.widthAnchor.constraint(equalToConstant: 64),
            upBlock.heightAnchor.constraint(equalToConstant: 36),
            downBlock.topAnchor.constraint(equalTo: upBlock.topAnchor),
            downBlock.leadingAnchor.constraint(equalTo: upBlock.trailingAnchor, constant: 8),
            downBlock.widthAnchor.constraint(equalToConstant: 64),
            downBlock.heightAnchor.constraint(equalToConstant: 36),
            netBar.centerYAnchor.constraint(equalTo: upBlock.centerYAnchor),
            netBar.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            upBlock.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14),
            shimmerView.topAnchor.constraint(equalTo: card.topAnchor),
            shimmerView.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            shimmerView.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            shimmerView.bottomAnchor.constraint(equalTo: card.bottomAnchor),
        ])
        return card
    }

    private func loadWishes() {
        guard !isLoading else {
            // 第八轮审计 07：加载在途时不丢弃本次刷新请求，记下来等旧请求
            // 结束后再补刷一次（创建愿望成功、登录后补投都走这里）。
            needsReloadAfterCurrentRequest = true
            return
        }
        isLoading = true
        // R13-06：发起时记录代次与账号身份，供回包时核对。
        wishListGeneration += 1
        wishListAccountId = currentAccountId
        let generation = wishListGeneration
        // 审计 26 #34：发起时记下每条愿望的写入版本，供回包合并时比对——
        // 版本变了说明该条在请求发出后又有写操作成功落库，快照已旧。
        let requestWriteVersions = wishWriteVersion
        // r17-C9：有快照首屏时静默刷新，不盖加载态；无快照时走原有加载态。
        // 重试时先收起旧失败态（失败回包会重显），不让它在刷新期间继续占位。
        if showingCachedWishes {
            wishStateView.isHidden = true
        } else if wishes.isEmpty {
            // 首载改骨架行：无快照首拉出 3 行愿望卡骨架（与真实行同几何，扫光同款
            // BearySkeletonShimmerView）；成功／失败回包时统一摘掉。失败态仍走
            // wishStateView（“加载失败”＋“重试”），不进骨架。
            wishStateView.isHidden = true
            showWishSkeletonRows()
        } else {
            // 已有内容时的后台重拉：仍走原有 StateView 加载态（非首载，不动）。
            wishStateView.configure(kind: .loading, title: nil, subtitle: nil, iconName: nil, actionTitle: nil)
            showStateViewFaded()
        }
        BearyAPI.shared.fetchWishes { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                // R13-06：代次／身份守卫——游客请求在途时登录成功，旧访客回包
                // 直接丢弃，不得把访客版 wishes 与确认态写回、覆盖登录账号
                // 的补投状态；身份已变说明当前账号还欠一次自己的列表加载，
                // 立即重拉一次（登录时那次 loadWishes 被 isLoading 拦下过，
                // 正是由这里补上）；代次对不上但身份没变时只丢弃不重拉。
                guard generation == self.wishListGeneration, self.wishListAccountId == self.currentAccountId else {
                    self.isLoading = false
                    if self.wishListAccountId != self.currentAccountId {
                        self.loadWishes()
                    } else {
                        self.endCustomPullRefresh()
                    }
                    return
                }
                self.isLoading = false
                switch result {
                case .success(let resp):
                    self.wishStateView.isHidden = true
                    self.removeWishSkeletonRows()
                    self.wishesFreshConfirmed = true
                    // 审计登录杂项：与 viewWillAppear 同款，列表成功回包时也刷新 Plus 门。
                    self.refreshPlusGate()
                    let serverWishes = resp.wishes ?? []
                    // jump6-5：先记下当前首个可见愿望的阅读锚点，再替换 wishes；
                    // renderWishes 重排后按该锚点恢复阅读位置，替换快照不顶走当前行。
                    let visibleAnchor = self.captureVisibleWishAnchor()
                    // r17-C9：回包后按 ID 替换——在途投票的条目保留本地乐观票态
                    //（选中态与票数），其余以服务端为准；行按 ID 复用，展开态不丢。
                    var merged: [BearyAPI.WishItem] = []
                    for var server in serverWishes {
                        if let id = server.id, self.voteInflight.contains(id),
                           let localIndex = self.indexOfWish(id) {
                            let local = self.wishes[localIndex]
                            server.myVote = local.myVote
                            server.upCount = local.upCount
                            server.downCount = local.downCount
                        }
                        // 审计 26 #34：写入版本变了，说明该条在列表请求发出后又有
                        // 投票 / 标记完成成功落库，服务端快照早于这次写入——本地已确认
                        // 的票态与 status 不得被旧快照覆盖（在途票沿用上分支的保留）。
                        if let id = server.id, let localIndex = self.indexOfWish(id),
                           (self.wishWriteVersion[id] ?? 0) != (requestWriteVersions[id] ?? 0) {
                            let local = self.wishes[localIndex]
                            server.myVote = local.myVote
                            server.upCount = local.upCount
                            server.downCount = local.downCount
                            server.status = local.status
                        }
                        merged.append(server)
                    }
                    self.wishes = merged
                    for item in self.wishes where item.id != nil && !self.voteInflight.contains(item.id!) {
                        // 审计 26 #34：写入版本变了时确认基线不得用旧快照重播种——
                        // 写成功分支已把确认基线刷新到新值，旧快照会把它污染回旧值，
                        // 之后投票失败回滚就会滚到这个被污染的旧基线。
                        if (self.wishWriteVersion[item.id!] ?? 0) != (requestWriteVersions[item.id!] ?? 0) { continue }
                        self.voteStates.setConfirmed(for: item.id!, value: BearyVoteState(vote: item.myVote, up: item.upCount ?? 0, down: item.downCount ?? 0))
                    }
                    self.showingCachedWishes = false
                    self.wishStaleLabel.isHidden = true
                    // 乐观更新·许愿发起：重拉回包不得吞掉仍在途的临时行——
                    // 只保留属于当前账号的，插回墙顶（最新在前；服务端
                    // 列表本身不动，临时行不进磁盘快照）。
                    let pendingNow = self.pendingWishSubmissions.values
                        .filter { $0.accountId == self.currentAccountId }
                        .sorted { $0.tempId < $1.tempId }
                    for submission in pendingNow {
                        self.wishes.insert(submission.item, at: 0)
                    }
                    self.renderWishes(restoring: visibleAnchor)
                    // 确认结果为空时旧快照失效，下次不再先恢复已撤的愿望；非空则落快照。
                    // 审计第 14 轮 4：快照只存服务端确认数据——在途投票的乐观票数
                    // 只留在内存展示（merged），不进快照；投票失败回滚时快照不被
                    // 旧乐观值污染，下次进页先看到的是服务端确认态。
                    if let accountId = SessionManager.shared.currentUser?.id {
                        if merged.isEmpty {
                            BearyWishWallCache.purge(bucket: "\(accountId)")
                        } else {
                            self.saveWishesSnapshotIfNeeded(items: serverWishes)
                        }
                    }
                case .failure:
                    // 首载失败：骨架先摘，失败态（重试入口）再接上；有快照时列表仍保留。
                    self.removeWishSkeletonRows()
                    // r17-C9：有旧结果且刷新失败时保留快照列表、标“显示的是上次的数据”；
                    // 失败态仍给重试入口（置于快照列表上方），不盖住已有行；无快照时走原有失败态。
                    if self.showingCachedWishes {
                        self.wishStaleLabel.isHidden = false
                        self.wishStateView.configure(kind: .error, title: NSLocalizedString("common.load_failed", comment: ""), subtitle: NSLocalizedString("common.network_seems_slow", comment: ""), iconName: "icon_cloud_off", actionTitle: NSLocalizedString("common.retry", comment: ""), actionIconName: "icon_refresh", onAction: { [weak self] in self?.retryTapped() })
                        self.showStateViewFaded()
                    } else {
                        // P2-18：失败态走 BearyStateView（“加载失败”+“重试”，动作复用 retryTapped）。
                        self.wishStateView.configure(kind: .error, title: NSLocalizedString("common.load_failed", comment: ""), subtitle: NSLocalizedString("common.network_seems_slow", comment: ""), iconName: "icon_cloud_off", actionTitle: NSLocalizedString("common.retry", comment: ""), actionIconName: "icon_refresh", onAction: { [weak self] in self?.retryTapped() })
                        self.showStateViewFaded()
                    }
                }
                // 第八轮审计 07：旧请求结束时若有待补刷的刷新请求，立即再拉一次。
                // 旗先清后调，避免补刷本身在途时又被记下导致循环；成功失败都补刷，
                // 最多多拉一轮（失败再失败时照常显失败态，不再自动重试）。
                if self.needsReloadAfterCurrentRequest {
                    self.needsReloadAfterCurrentRequest = false
                    self.loadWishes()
                } else {
                    self.endCustomPullRefresh()
                }
            }
        }
    }

    /// r17-C9：冷开进心愿墙先看到上次确认的首屏——只有新回包尚未确认时才贴快照。
    private func restoreCachedWishesIfNeeded() {
        guard !isGuest, let accountId = SessionManager.shared.currentUser?.id else { return }
        BearyWishWallCache.load(accountId: accountId, sessionGeneration: SessionManager.shared.currentSessionGeneration) { [weak self] snap in
            guard let self = self, let snap = snap, !snap.items.isEmpty else { return }
            guard self.wishes.isEmpty, !self.wishesFreshConfirmed else { return }
            self.wishes = snap.items.map { $0.toWishItem() }
            for item in self.wishes where item.id != nil {
                self.voteStates.setConfirmed(for: item.id!, value: BearyVoteState(vote: item.myVote, up: item.upCount ?? 0, down: item.downCount ?? 0))
            }
            self.showingCachedWishes = true
            self.wishStateView.isHidden = true
            self.removeWishSkeletonRows()
            self.renderWishes()
        }
    }

    /// r17-C9：最近确认的首屏落盘——标题、状态和票数（按 ID 存）；只存当前账号。
    private func saveWishesSnapshotIfNeeded(items: [BearyAPI.WishItem]) {
        guard let accountId = SessionManager.shared.currentUser?.id, !items.isEmpty else { return }
        let snapItems = items.compactMap { BearyWishWallCache.WishSnapshotItem(item: $0) }
        guard !snapItems.isEmpty else { return }
        BearyWishWallCache.save(accountId: accountId, sessionGeneration: SessionManager.shared.currentSessionGeneration, items: snapItems)
    }

    /// P0-9：按 wish ID 复用行——已有行只 configure 改文案，不重建、不重播入场动效；
    /// 展开态存在行视图自身，复用即保留（仅详情文本变化时 configure 内部复位）；
    /// 仅新增 ID 建行并入场错峰；消失 ID 摘除；顺序变化时同批行先摘后按服务端
    /// 顺序重挂（视图对象不变，展开态与按压态不丢）。服务端顺序即净赞成降序，不重排。
    /// jump6-5：restoring 非空时，重排布局后按锚点 ID 恢复阅读位置（锚点被删
    /// 时取邻近仍存在的愿望）；首贴快照时传 nil，不恢复。
    private func renderWishes(restoring anchor: VisibleWishAnchor? = nil) {
        let oldRows = rowViews
        wishEmptyStateView.isHidden = !wishes.isEmpty
        var newRows: [WishRowView] = []
        var orderedRows: [WishRowView] = []
        for item in wishes {
            guard let id = item.id else { continue }
            let isPending = pendingTempIds.contains(id)
            if let row = oldRows[id] {
                row.configure(item: item, isAdmin: isAdmin, isPending: isPending)
                orderedRows.append(row)
            } else {
                let row = WishRowView()
                row.configure(item: item, isAdmin: isAdmin, isPending: isPending)
                row.onUp = { [weak self] in self?.voteTapped(wishId: id, target: 1) }
                row.onDown = { [weak self] in self?.voteTapped(wishId: id, target: -1) }
                row.onMarkDone = { [weak self] in self?.markDoneTapped(wishId: id) }
                rowViews[id] = row
                orderedRows.append(row)
                newRows.append(row)
            }
        }
        let liveIds = Set(wishes.compactMap { $0.id })
        for (id, row) in oldRows where !liveIds.contains(id) {
            row.removeFromSuperview()
            rowViews.removeValue(forKey: id)
        }
        // 先摘后重挂：栈内固定位（发起钮/stateView/空态）在前，行按服务端顺序跟后；
        // 摘除只脱离栈布局，不销毁视图，故复用行的展开态保留。
        for row in orderedRows { row.removeFromSuperview() }
        for row in orderedRows { contentStack.addArrangedSubview(row) }
        // jump6-5：布局落定后再恢复锚点——新行淡入只动 alpha/transform，
        // 不影响行高与偏移，故恢复放在淡入之前，减动效时同样恢复。
        restoreVisibleWishAnchor(anchor)
        if !BearyMotion.animated(true) { return }
        for (index, row) in newRows.enumerated() {
            row.alpha = 0
            row.transform = CGAffineTransform(translationX: 0, y: 6)
            UIView.animate(withDuration: BearyMotion.normal, delay: min(Double(index) * 0.03, 0.24), options: [.curveEaseOut], animations: {
                row.alpha = row.isPendingRow ? WishRowView.pendingRowAlpha : 1
                row.transform = .identity
            }, completion: nil)
        }
    }

    /// jump6-5：首个可见愿望的阅读锚点——ID、它相对滚动视口的 y、在旧列表里的序号。
    /// 须在 wishes 被新数据替换前调用（行仍挂在旧布局上，帧可读）。
    private typealias VisibleWishAnchor = (id: Int, viewportY: CGFloat, index: Int)

    private func captureVisibleWishAnchor() -> VisibleWishAnchor? {
        guard !wishes.isEmpty else { return nil }
        let visibleRect = CGRect(x: 0, y: scrollView.contentOffset.y, width: scrollView.bounds.width, height: scrollView.bounds.height)
        for (index, item) in wishes.enumerated() {
            guard let id = item.id, let row = rowViews[id] else { continue }
            let frame = row.convert(row.bounds, to: scrollView)
            guard frame.intersects(visibleRect) else { continue }
            return (id: id, viewportY: frame.minY - scrollView.contentOffset.y, index: index)
        }
        return nil
    }

    /// jump6-5：按锚点 ID 恢复阅读位置；锚点已删时取新列表里离原序号最近的愿望。
    /// 瞬时写回偏移——锚点行借此停在原屏幕位置，不跟随重排漂移。
    private func restoreVisibleWishAnchor(_ anchor: VisibleWishAnchor?) {
        guard let anchor = anchor else { return }
        scrollView.layoutIfNeeded()
        var targetId = anchor.id
        if rowViews[targetId] == nil {
            let ids = wishes.compactMap { $0.id }
            guard !ids.isEmpty else { return }
            var best = 0
            var bestDistance = Int.max
            for (i, _) in ids.enumerated() {
                let distance = abs(i - anchor.index)
                if distance < bestDistance { bestDistance = distance; best = i }
            }
            targetId = ids[best]
        }
        guard let row = rowViews[targetId] else { return }
        let frame = row.convert(row.bounds, to: scrollView)
        scrollView.contentOffset = CGPoint(x: scrollView.contentOffset.x, y: BearyScrollAnchor.clampedOffsetY(in: scrollView, rowTop: frame.minY, viewportOffset: anchor.viewportY, contentInset: scrollView.contentInset))
    }

    private func indexOfWish(_ id: Int) -> Int? { wishes.firstIndex { $0.id == id } }

    /// 投票（新一轮 04，2026-11-06 Li 改令，取代 2026-10-29“代次取代在途锁”定版）：
    /// 游客走登录页；登录用户每次点按都立即按最后一次点按渲染（选中态 +
    /// 赞成/反对数点按瞬间就变，不等服务端、不置灰、不禁用票钮）；写请求按愿望
    /// 串行执行——在途时只记最后目标票态，前一请求结束后再提交最新目标（vote:
    /// 1/-1/0，0 = 取消本票），服务端不再收到乱序写入；代次仍只守 UI，过期回包
    /// （含过期失败）直接丢弃，不得覆盖更新的点按态、不得触发回滚；只有最新一代
    /// 回包生效：成功以服务端计数对齐并刷新确认态，失败回滚到最后确认态
    /// （voteStates 确认态）+ 摇头 + toast。
    /// 审计 26 #35：absolute 为 true 时（登录补投）不走 toggle，直接提交目标票态；
    /// onSettled 在本次投票最终结算时回调（成功 true、失败 false），过期回包
    /// 被代次守卫丢弃时不回调。
    private func voteTapped(wishId: Int, target: Int, absolute: Bool = false, onSettled: ((Bool) -> Void)? = nil) {
        if isGuest {
            // 审计登录杂项：投票前先存待重放意图，登录成功后补投并 toast
            //（此前登录后不重放刚才那一票且无提示）。
            pendingVote = (wishId: wishId, target: target)
            presentLoginPage()
            return
        }
        guard let index = indexOfWish(wishId) else { onSettled?(false); return }
        // 乐观更新·许愿发起：临时行（负 id）在途时票钮已禁用；此守卫防
        // 行复用等异常路径把票发给不存在的服务端 id。
        guard !pendingTempIds.contains(wishId) else { onSettled?(false); return }
        let current = wishes[index]
        // 确认态兜底：本条若从未经过列表/新建播种（如行复用路径），
        // 以本次点按前的显示态为确认基线，失败回滚才有可回的态。
        seedConfirmedIfNeeded(wishId: wishId, item: current)
        // 三态票数算法（每次都从当前显示态算增量，故快连点不算错）：
        // 先减掉当前票（赞成 -1 或反对 -1），再加新票；再点同票 = 取消（新票 nil，
        // 只减不加）；赞成↔反对改投 = 一边 -1、另一边 +1；计数下限钳 0。
        // 审计 26 #35：absolute 时新票即目标票，不 toggle——同向票已显示
        // 也要把目标票发给服务端确认（补投），不能算成撤票。
        let newVote: Int? = absolute ? target : ((current.myVote == target) ? nil : target)
        var next = current
        var up = current.upCount ?? 0
        var down = current.downCount ?? 0
        if current.myVote == 1 { up -= 1 }
        if current.myVote == -1 { down -= 1 }
        if newVote == 1 { up += 1 }
        if newVote == -1 { down += 1 }
        next.upCount = max(0, up)
        next.downCount = max(0, down)
        next.myVote = newVote
        wishes[index] = next
        rowViews[wishId]?.configure(item: next, isAdmin: isAdmin)
        // 审计登录杂项：wishDing 不再点按瞬间播（失败才回滚时音效语义与结果
        // 相反），改到服务端成功回包后播放，见下方 success 分支。
        voteGeneration[wishId, default: 0] += 1
        let gen = voteGeneration[wishId] ?? 0
        let sendVote = newVote ?? 0
        // 新一轮 04：写请求按愿望串行——在途时只记最后目标票态，不再发请求；
        // 前一请求结束后再提交最新目标（见 sendVoteRequest 回调）。
        if voteInFlight.contains(wishId) {
            votePendingTarget[wishId] = sendVote
            if let onSettled = onSettled { votePendingCompletion[wishId] = onSettled }
            return
        }
        sendVoteRequest(wishId: wishId, sendVote: sendVote, gen: gen, onSettled: onSettled)
    }

    /// 发一次投票写请求（串行队列的唯一发请求入口）：记在途，回调结束时先清
    /// 在途，再看请求期间有没有新点按——有则提交最后目标票态（旧回包不应用，
    /// 屏幕早已按最后一次点按渲染；新请求带最新代次），无则按代次守卫正常
    /// 处理回包。同一愿望的请求只会按点按顺序依次发出，服务端不再乱序写入。
    /// R22 #8：回包结算顺序——先清在途标记（两套标记都清，本条已不在列表时
    /// 也要结算，否则脏标记永久拦住后续快照确认态）；有待发目标时本次回包是
    /// 中间态，成功只刷新确认态（待发请求失败时回滚到它）、不碰界面、不播
    /// 音效，失败静默，随即发出最新目标。
    private func sendVoteRequest(wishId: Int, sendVote: Int, gen: Int, onSettled: ((Bool) -> Void)? = nil) {
        voteInFlight.insert(wishId)
        voteInflight.insert(wishId)
        // 超 800ms 未确认才给轻量待定态（整行微灰）；800ms 内回包则延迟没触发过。
        if let row = rowViews[wishId] { BearyPendingVisual.begin(for: row) }
        BearyAPI.shared.voteWish(id: wishId, vote: sendVote) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.voteInFlight.remove(wishId)
                // R22 #8：先清快照在途标记——本条已不在列表时也要结算，
                // 否则 voteInflight 脏标记永久拦住后续快照确认态。
                self.voteInflight.remove(wishId)
                // 串行：请求期间又有新点按——只提交最后目标票态。
                if let pending = self.votePendingTarget[wishId] {
                    self.votePendingTarget.removeValue(forKey: wishId)
                    // 审计 26 #35：待发请求的结算回调随目标一起转交——最终结算时
                    // 由调用方核对确认票是否等于补投目标票，相等才提示“已补投”。
                    let pendingCompletion = self.votePendingCompletion.removeValue(forKey: wishId)
                    // R22 #8：中间态成功回包只刷新确认态（待发请求失败时回滚
                    // 到它）、不碰界面、不播音效。
                    if case .success(let resp) = result {
                        var intermediate = self.voteStates.confirmedValue(for: wishId) ?? BearyVoteState(vote: nil, up: 0, down: 0)
                        intermediate.vote = resp.myVote
                        if let up = resp.up { intermediate.up = up }
                        if let down = resp.down { intermediate.down = down }
                        self.voteStates.setConfirmed(for: wishId, value: intermediate)
                        // 审计 26 #34：中间态写请求也已服务端确认，写入版本 +1。
                        self.wishWriteVersion[wishId, default: 0] += 1
                    }
                    // 本次请求已结算，待定态结束；补发的新请求重新 begin，
                    // 不被本次的 end 取消。
                    if let row = self.rowViews[wishId] { BearyPendingVisual.end(for: row) }
                    self.sendVoteRequest(wishId: wishId, sendVote: pending, gen: self.voteGeneration[wishId] ?? gen, onSettled: pendingCompletion ?? onSettled)
                    return
                }
                // 代次守卫（点赞 likeSeq 同款）：已有更新点按时过期回包直接丢弃，
                // 不回滚、不摇头、不弹 toast，屏幕只反映最后一次点按。
                guard let idx = self.indexOfWish(wishId), self.voteGeneration[wishId] == gen else {
                    if let row = self.rowViews[wishId] { BearyPendingVisual.end(for: row) }
                    return
                }
                switch result {
                case .success(let resp):
                    // 审计登录杂项：成功音只在服务端成功回包后播。
                    BearySoundPlayer.play(.wishDing)
                    var confirmed = self.wishes[idx]
                    confirmed.upCount = resp.up ?? confirmed.upCount
                    confirmed.downCount = resp.down ?? confirmed.downCount
                    confirmed.myVote = resp.myVote
                    self.wishes[idx] = confirmed
                    self.voteStates.setConfirmed(for: wishId, value: BearyVoteState(vote: confirmed.myVote, up: confirmed.upCount ?? 0, down: confirmed.downCount ?? 0))
                    self.rowViews[wishId]?.configure(item: confirmed, isAdmin: self.isAdmin)
                    // 审计 26 #34：写请求服务端确认成功，写入版本 +1（列表旧快照不得再覆盖）。
                    self.wishWriteVersion[wishId, default: 0] += 1
                    onSettled?(true)
                case .failure(let error):
                    // 失败回滚口径（点赞同款）：滚到最后服务端确认态，不是本次
                    // 点按前的中间态——快连点下中间态已被更新点按覆盖，滚回去即错。
                    var rolledBack = self.wishes[idx]
                    if let confirmedState = self.voteStates.confirmedValue(for: wishId) {
                        rolledBack.myVote = confirmedState.vote
                        rolledBack.upCount = confirmedState.up
                        rolledBack.downCount = confirmedState.down
                    }
                    self.wishes[idx] = rolledBack
                    self.rowViews[wishId]?.configure(item: rolledBack, isAdmin: self.isAdmin)
                    if case .unauthorized = error {
                        // 401 对齐通用规则（数据同步审阅 c）：只回滚，不摇头、
                        // 不弹 toast——全局 onUnauthorized 已清态并走统一登录门。
                    } else {
                        self.rowViews[wishId]?.shake()
                        BearyHaptics.rejectionWarning()
                        BearyToast.show(in: self.view, message: NSLocalizedString("wish.vote_failed", comment: ""))
                    }
                    onSettled?(false)
                }
                // 结算即结束待定态。
                if let row = self.rowViews[wishId] { BearyPendingVisual.end(for: row) }
            }
        }
    }

    /// 标记完成（R23 #5，投票代次口径同款）：失败只回滚本次改的 status 字段，
    /// 请求期间列表重载 / 票数变化带进来的新字段一律保留；代次守卫丢弃旧回包，
    /// 已有更新标记请求时旧失败不得覆盖新状态、不得弹 toast。
    private func markDoneTapped(wishId: Int) {
        guard let index = indexOfWish(wishId) else { return }
        // 乐观更新·许愿发起：临时行无服务端 id，标记完成不可发（票钮同款守卫）。
        guard !pendingTempIds.contains(wishId) else { return }
        let oldStatus = wishes[index].status
        var next = wishes[index]
        next.status = "done"
        wishes[index] = next
        rowViews[wishId]?.configure(item: next, isAdmin: isAdmin)
        markDoneGeneration[wishId, default: 0] += 1
        let gen = markDoneGeneration[wishId] ?? 0
        BearyAPI.shared.markWishDone(id: wishId) { [weak self] result in
            DispatchQueue.main.async {
                // 代次守卫（投票 voteGeneration 同款）：已有更新标记请求时
                // 旧回包直接丢弃，不回滚、不弹 toast，屏幕只反映最后一次操作。
                guard let self = self, let idx = self.indexOfWish(wishId), self.markDoneGeneration[wishId] == gen else { return }
                switch result {
                case .success:
                    // 审计 26 #34：标记完成服务端确认成功，写入版本 +1（列表旧快照不得再改回未完成）。
                    self.wishWriteVersion[wishId, default: 0] += 1
                case .failure:
                    // 只滚 status：其余字段（票数等）以当前显示态为准，
                    // 请求期间重载 / 票数变化带进来的新值不得被旧快照盖掉。
                    var rolledBack = self.wishes[idx]
                    rolledBack.status = oldStatus
                    self.wishes[idx] = rolledBack
                    self.rowViews[wishId]?.configure(item: rolledBack, isAdmin: self.isAdmin)
                    // 审计视觉 15：标记失败补摇头＋警告震动（toast 已有）；乐观 status＋失败回滚不动（R23 #5 定版）。
                    self.rowViews[wishId]?.shake()
                    BearyHaptics.rejectionWarning()
                    BearyToast.show(in: self.view, message: NSLocalizedString("wish.mark_failed", comment: ""))
                }
            }
        }
    }

    /// 游客投票走登录弹窗（成功后刷新 /me 与列表，失败态不留残页）。
    private func presentLoginPage() {
        let login = BearyLoginSheet.make()
        login.onLoggedIn = { [weak self, weak login] referralText in
            BearyLoginFinish.finish(loginVC: login, referralText: referralText) { [weak self] _, toastText in
                self?.refreshPlusGate()
                // 审计登录杂项：登录成功后补投待重放的那一票；登录页
                // 带来的邀请绑定文案（若有）单独一次 toast。补投提示不在
                // 这里写死——审计 26 #35：只在服务端成功回包后才提示“已补投”
                //（见下方补投回调），失败或愿望不在列表时不提示。补投后重拉列表以服务端为准。
                var messages: [String] = []
                if let toastText = toastText {
                    messages.append(toastText)
                }
                    // refreshMe 失败仍是游客时不补投（voteTapped 会重弹登录页）：
                    // 意图保留，待下次成功登录再重放。
                    if let pending = self?.pendingVote, !(self?.isGuest ?? true) {
                        self?.pendingVote = nil
                        // 审计 26 #35：补投提交绝对目标票态，不走 voteTapped 的 toggle
                        //（同向票已显示时 toggle 会算出撤票）；“已补投”只在服务端成功
                        // 回包、且确认票等于目标票时才提示，失败或愿望不在列表时不提示。
                        self?.voteTapped(wishId: pending.wishId, target: pending.target, absolute: true) { [weak self] success in
                            guard let self = self, success, self.voteStates.confirmedValue(for: pending.wishId)?.vote == pending.target else { return }
                        }
                    }
                    if !messages.isEmpty, let view = self?.view {
                        BearyToast.show(in: view, message: messages.joined(separator: "，"))
                    }
                    self?.loadWishes()
            }
        }
        login.onCancelled = { [weak login] in
            BearyLoginFinish.cancel(loginVC: login)
        }
        login.onGuestMode = { [weak self] in
            // 游客入口：关登录页、进游客态（回许愿墙原地；投票仍按游客口径走登录门）。
            self?.dismiss(animated: BearyMotion.animated(true)) {
                SessionManager.shared.isGuestMode = true
            }
        }
        present(login, animated: BearyMotion.animated(true), completion: nil)
    }
}

// MARK: - 发起页（标题必填 + 详情可选两项；服务端再校验 Plus 与长度）

final class BearyWishCreateViewController: UIViewController, UITextViewDelegate {
    private let scrollView = UIScrollView()
    private let titleField = UITextField()
    private let detailView = UITextView()
    private let detailPlaceholder = UILabel()
    private let submitButton = BearyButton.make(style: .primaryPill(.ink), title: NSLocalizedString("wish.create.page_name", comment: ""))
    // 30：长度提示（服务端：标题 1–100、详情 ≤2000）与字段级错误行。
    private let titleCountLabel = UILabel()
    private let detailCountLabel = UILabel()
    private let fieldErrorLabel = UILabel()
    /// 字段级错误行隐藏时压为 0 高（非栈容器里 hidden 仍占约束位，需显式压高才不留空隙）。
    private var fieldErrorHeight: NSLayoutConstraint?
    private static let titleLimit = 100
    private static let detailLimit = BearyCharLimit(2000)
    /// 11 轮审计第 10 项：表单级错误文案（服务端笼统 bad wish 时用，两框均不变红）。
    private static let formErrorText = NSLocalizedString("wishwall.form_error.both", comment: "")
    /// 11 轮审计第 10 项：错误定位拆三类——标题错只标标题框、详情错只标详情框、
    /// 表单级错误只显示错误行。旧的全局 fieldErrorShown 让任一错误都双框变红，
    /// 归因是错的，故拆掉。
    private enum WishFieldError {
        case none
        case title
        case detail
        case form
    }
    private var wishFieldError: WishFieldError = .none
    /// 11：提交锁——锁期间 titleChanged 不得重新启用提交钮；点提交后新建页
    /// 即关，锁只防关页前的连点，在途请求由墙页持有。
    private var isSubmitting = false
    /// 13：600 上限约束（宽 ≥821 才激活，开关在 viewDidLayoutSubviews；与列表页同款）。
    private var colCapConstraints: [NSLayoutConstraint] = []
    /// 17：当前焦点框（键盘弹出时把它滚到可见区）。
    private weak var activeField: UIView?
    /// 117 子页空白守卫：新建页此前无守卫，与列表页同款补上。
    private let subpageLayoutGuard = BearySubpageLayoutGuard()
    private var topBarView: UIView?
    /// 乐观更新·许愿发起：点提交后只把标题／详情＋客户端许愿 ID 交给墙页，
    /// 由墙页先插临时行、持有在途请求；新建页随即关闭，不再等回包。
    /// clientId 是本地关联键（服务端不接受客户端幂等键，见墙页注释）。
    var onSubmitWish: ((String, String, UUID) -> Void)?
    /// 失败后重开表单续写的回填草稿（墙页在失败时记下、打开时一次消费）。
    var initialTitle: String?
    var initialDetail: String?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyColors.bg
        let topBar = UIView()
        topBar.translatesAutoresizingMaskIntoConstraints = false
        let closeButton = BearyHit44Button(type: .system)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        // 全屏页左上角统一左箭头：此前是文字“关闭”，现改 icon_back 图标钮
        // （左上角位置与 44pt 热区不动，行为仍是 closeTapped 关页）。
        closeButton.setTitle(nil, for: .normal)
        closeButton.setImage(BearyIconImages.image(named: "icon_back", pointSize: 24), for: .normal)
        closeButton.tintColor = BearyColors.ink
        closeButton.accessibilityLabel = "返回"
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        closeButton.bearyAddPressFeedback()
        let titleLabel = UILabel()
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.text = "发起许愿"
        titleLabel.font = BearyDynamicType.pageTitleFont()
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.ink
        topBar.addSubview(closeButton)
        topBar.addSubview(titleLabel)
        titleField.translatesAutoresizingMaskIntoConstraints = false
        // 31：44 高单行框配 cappedFont（上限 20，行高不撑破 44 高）；详情框可滚动，
        // 故走 scaledFont（反馈页 160 框同款），超大字号下框内滚动而非截断。
        titleField.font = BearyDynamicType.cappedFont(for: UIFont.systemFont(ofSize: 16))
        titleField.attributedPlaceholder = NSAttributedString(string: NSLocalizedString("wish.create.title_placeholder", comment: ""), attributes: [
            .foregroundColor: BearyColors.gray,
            .font: titleField.font ?? BearyDynamicType.fieldFont(),
        ])
        titleField.adjustsFontForContentSizeCategory = true
        titleField.textColor = BearyColors.ink
        // 审计视觉 10：标题框去系统描边，走 surface2 底＋12 圆角；聚焦走聚焦阴影（见 refreshTitleBorder）。
        // .none 后系统内边距消失，左右各补 12pt 垫片，文字不贴圆角边。
        titleField.borderStyle = .none
        titleField.backgroundColor = BearyColors.surface2
        titleField.layer.cornerRadius = BearyCorners.single
        titleField.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 12, height: 0))
        titleField.leftViewMode = .always
        titleField.rightView = UIView(frame: CGRect(x: 0, y: 0, width: 12, height: 0))
        titleField.rightViewMode = .always
        titleField.addTarget(self, action: #selector(titleChanged), for: .editingChanged)
        detailView.translatesAutoresizingMaskIntoConstraints = false
        detailView.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 15))
        detailView.adjustsFontForContentSizeCategory = true
        detailView.textColor = BearyColors.ink
        // 审计视觉 04：详情框去 1pt 墨色边框，走 surface2 底＋12 圆角；聚焦走聚焦阴影（见 refreshDetailBorder）。
        detailView.backgroundColor = BearyColors.surface2
        detailView.layer.borderWidth = 0
        detailView.layer.cornerRadius = BearyCorners.single
        detailView.delegate = self
        detailPlaceholder.translatesAutoresizingMaskIntoConstraints = false
        detailPlaceholder.text = "补充说明（可选）"
        detailPlaceholder.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 15))
        detailPlaceholder.adjustsFontForContentSizeCategory = true
        detailPlaceholder.textColor = BearyColors.gray
        detailView.addSubview(detailPlaceholder)
        // 30：计数行右对齐、超限变红；字段级错误行默认隐藏，见 submitTapped 的 bad wish 分支。
        for label in [titleCountLabel, detailCountLabel] {
            label.translatesAutoresizingMaskIntoConstraints = false
            label.font = BearyDynamicType.numberFont()
            label.adjustsFontForContentSizeCategory = true
            label.textColor = BearyColors.gray
            label.textAlignment = .right
        }
        titleCountLabel.text = "0/100"
        detailCountLabel.text = Self.detailLimit.countText(for: 0)
        fieldErrorLabel.translatesAutoresizingMaskIntoConstraints = false
        fieldErrorLabel.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 13))
        fieldErrorLabel.adjustsFontForContentSizeCategory = true
        fieldErrorLabel.textColor = BearyColors.destructiveText
        fieldErrorLabel.numberOfLines = 0
        fieldErrorLabel.text = Self.formErrorText
        fieldErrorLabel.isHidden = true
        fieldErrorHeight = fieldErrorLabel.heightAnchor.constraint(equalToConstant: 0)
        fieldErrorHeight?.isActive = true
        submitButton.translatesAutoresizingMaskIntoConstraints = false
        submitButton.addTarget(self, action: #selector(submitTapped), for: .touchUpInside)
        submitButton.isEnabled = false
        submitButton.alpha = 0.4
        // 失败草稿回填：标题／详情一次消费，计数与提交启用态随 titleChanged 刷新。
        if let initialTitle { titleField.text = initialTitle }
        if let initialDetail {
            detailView.text = initialDetail
            detailPlaceholder.isHidden = !initialDetail.isEmpty
        }
        if initialTitle != nil || initialDetail != nil { titleChanged() }
        titleField.addTarget(self, action: #selector(titleFieldDidBegin), for: .editingDidBegin)
        titleField.addTarget(self, action: #selector(fieldDidEnd), for: .editingDidEnd)
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        // 116 后扫查：与广场/个人页同口径——关掉 delaysContentTouches，滚动容器里的点按立即响应，不等滚动判定。
        scrollView.delaysContentTouches = false
        view.addSubview(topBar)
        topBarView = topBar
        view.addSubview(scrollView)
        scrollView.addSubview(titleField)
        scrollView.addSubview(titleCountLabel)
        scrollView.addSubview(detailView)
        scrollView.addSubview(detailCountLabel)
        scrollView.addSubview(fieldErrorLabel)
        scrollView.addSubview(submitButton)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardWillShow), name: UIResponder.keyboardWillShowNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardWillShow), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        // 13：发起页上限统一到 600（原字段/按钮 568），断点开关与列表页同款。
        let topBarWidth = topBar.widthAnchor.constraint(equalTo: view.widthAnchor, constant: -32)
        topBarWidth.priority = .defaultHigh
        let topBarCap = topBar.widthAnchor.constraint(lessThanOrEqualToConstant: 600)
        colCapConstraints.append(topBarCap)
        // 17：表单入滚动容器，底部跟随 keyboardLayoutGuide（键盘弹出时滚动区收缩、
        // 内容可滚；键盘收起时 ≤ 安全区底约束兜底，不致伸到 Home 条下）。
        let scrollBottomToKeyboard = scrollView.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor)
        scrollBottomToKeyboard.priority = .defaultHigh
        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            topBar.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            topBarCap,
            topBarWidth,
            topBar.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 16),
            topBar.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -16),
            topBar.heightAnchor.constraint(equalToConstant: 44),
            closeButton.leadingAnchor.constraint(equalTo: topBar.leadingAnchor),
            closeButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            titleLabel.centerXAnchor.constraint(equalTo: topBar.centerXAnchor),
            titleLabel.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            titleLabel.topAnchor.constraint(greaterThanOrEqualTo: topBar.topAnchor, constant: 7),
            titleLabel.bottomAnchor.constraint(lessThanOrEqualTo: topBar.bottomAnchor, constant: -7),
            scrollView.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.bottomAnchor),
            scrollBottomToKeyboard,
            titleField.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 16),
            titleField.heightAnchor.constraint(equalToConstant: 44),
            titleCountLabel.topAnchor.constraint(equalTo: titleField.bottomAnchor, constant: 4),
            detailView.topAnchor.constraint(equalTo: titleCountLabel.bottomAnchor, constant: 8),
            detailView.heightAnchor.constraint(equalToConstant: 160),
            detailPlaceholder.topAnchor.constraint(equalTo: detailView.topAnchor, constant: 8),
            detailPlaceholder.leadingAnchor.constraint(equalTo: detailView.leadingAnchor, constant: 8),
            detailCountLabel.topAnchor.constraint(equalTo: detailView.bottomAnchor, constant: 4),
            fieldErrorLabel.topAnchor.constraint(equalTo: detailCountLabel.bottomAnchor, constant: 8),
            submitButton.topAnchor.constraint(equalTo: fieldErrorLabel.bottomAnchor, constant: 12),
            submitButton.heightAnchor.constraint(greaterThanOrEqualToConstant: BearyButtonStyle.primaryPill(.ink).height),
            // 内容底含提交钮 +16 边距——键盘顶起后提交钮也可滚到可见区。
            submitButton.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -16),
        ] + fieldColumnConstraints(for: titleField)
          + fieldColumnConstraints(for: titleCountLabel)
          + fieldColumnConstraints(for: detailView)
          + fieldColumnConstraints(for: detailCountLabel)
          + fieldColumnConstraints(for: fieldErrorLabel)
          + fieldColumnConstraints(for: submitButton))
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    /// 审计视觉 04/10：详情框与标题框边框主题刷新——边框色走 bearyDynamicBorderColor
    ///（CGColor 赋值即固化），深浅切换后按当前态（错误／聚焦／普通）重刷两框边框；
    /// 只重刷边框，不动占位 / 计数 / 校验。
    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            refreshTitleBorder()
            refreshDetailBorder()
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        subpageLayoutGuard.resetForAppearance()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // 13：Feed 同款断点开关（仅 iPad 且宽 ≥821）——状态不变不开关，避免布局循环。
        let wantCap = BearyDesktop.isWide(view.bounds.width)
        for cap in colCapConstraints where cap.isActive != wantCap {
            cap.isActive = wantCap
        }
        subpageLayoutGuard.applyIfNeeded(page: NSLocalizedString("wish.create.page_name", comment: ""), view: view, topView: topBarView)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // 117 终态偏离兜底：动画结束后的最终帧再校一次。
        subpageLayoutGuard.applyAfterAppearance(page: NSLocalizedString("wish.create.page_name", comment: ""), view: view, topView: topBarView)
    }

    /// 13：表单字段居中列约束——宽 == 滚动容器 frame 宽-32（defaultHigh，≤820 全宽-32）
    /// + 600 上限（存入 colCapConstraints，仅 iPad 且宽 ≥821 才激活）+ 左右 ≥16 + 居中。
    private func fieldColumnConstraints(for field: UIView) -> [NSLayoutConstraint] {
        let fullWidth = field.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -32)
        fullWidth.priority = .defaultHigh
        let cap = field.widthAnchor.constraint(lessThanOrEqualToConstant: 600)
        colCapConstraints.append(cap)
        return [
            field.centerXAnchor.constraint(equalTo: scrollView.frameLayoutGuide.centerXAnchor),
            cap,
            fullWidth,
            field.leadingAnchor.constraint(greaterThanOrEqualTo: scrollView.frameLayoutGuide.leadingAnchor, constant: 16),
            field.trailingAnchor.constraint(lessThanOrEqualTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -16),
        ]
    }

    /// 是否有未保存内容（标题或详情任一非空）：closeTapped 与边缘右滑共用。
    private var hasUnsavedContent: Bool {
        let hasTitle = !(titleField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasDetail = !detailView.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return hasTitle || hasDetail
    }

    /// 边缘右滑在 .began 被拒时的处理（与 closeTapped 同口径）：
    /// 提交在途只 toast、不弹确认；有未保存内容弹“放弃未保存的改动？”确认，
    /// 确认后离页、取消留页；无内容返回 true，允许手势继续。
    /// internal 而非 private——挂载处 createTapped（另一类）要调它。
    func handleInteractiveDismissRejected() -> Bool {
        guard !isSubmitting else {
            BearyToast.show(in: view, message: NSLocalizedString("wish.submit.submitting", comment: ""))
            return false
        }
        guard hasUnsavedContent else { return true }
        showDiscardConfirm()
        return false
    }

    /// 放弃未保存改动的确认（closeTapped 与边缘右滑共用）：
    /// “继续编辑”留页、“放弃修改”离页。
    private func showDiscardConfirm() {
        BearyConfirmSheet.show(from: self, title: "放弃未保存的改动？", message: nil, actions: [
            BearyConfirmSheet.Action(title: "继续编辑", style: .cancel),
            BearyConfirmSheet.Action(title: "放弃修改", style: .destructive) { [weak self] in
                self?.dismiss(animated: BearyMotion.animated(true), completion: nil)
            },
        ])
    }

    /// P0-13：关闭未保存提示——空内容（标题与详情均空白）直接关；有修改时先弹
    /// 确认，“继续编辑”留页、“放弃修改”才关（编辑资料页“放弃未保存的改动？”同款口径）。
    /// 与边缘右滑共用 hasUnsavedContent／showDiscardConfirm，同一退出流程。
    @objc private func closeTapped() {
        // 提交在途时关闭入口统一为“正在提交，请稍候”：不弹放弃改动确认、
        // 不直接退出——已发出的创建请求无取消路径，退出会让用户误以为已取消、
        // 实际愿望仍在服务端创建成功；等请求结束再按成功／失败结果处理。
        guard !isSubmitting else {
            BearyToast.show(in: view, message: NSLocalizedString("wish.submit.submitting", comment: ""))
            return
        }
        guard hasUnsavedContent else {
            dismiss(animated: BearyMotion.animated(true), completion: nil)
            return
        }
        showDiscardConfirm()
    }

    /// 11 轮审计第 10 项：错误态唯一入口——标题／详情错只标对应输入框并配单字段
    /// 文案；表单级错误只显示错误行（位置不变），两框均不变红；无错时清掉错误行与红边。
    /// 显时松开 0 高约束，隐时压回 0 高，见属性注释。
    private func setWishFieldError(_ error: WishFieldError) {
        wishFieldError = error
        switch error {
        case .none:
            fieldErrorLabel.text = Self.formErrorText
            fieldErrorLabel.isHidden = true
            fieldErrorHeight?.isActive = true
        case .title:
            fieldErrorLabel.text = NSLocalizedString("wishwall.form_error.title", comment: "")
            fieldErrorLabel.isHidden = false
            fieldErrorHeight?.isActive = false
        case .detail:
            fieldErrorLabel.text = NSLocalizedString("wishwall.form_error.detail", comment: "")
            fieldErrorLabel.isHidden = false
            fieldErrorHeight?.isActive = false
        case .form:
            fieldErrorLabel.text = Self.formErrorText
            fieldErrorLabel.isHidden = false
            fieldErrorHeight?.isActive = false
        }
        // 审计视觉 04/10：错误显隐即边框态变化，同步刷新两框边框。
        refreshTitleBorder()
        refreshDetailBorder()
    }

    /// 审计视觉 04/10：输入框边框三态（BearyInputContainer 同款）——仅当错误
    /// 归因到本字段时才画 1pt 红边框并清掉阴影；聚焦走聚焦阴影、边框 0；
    /// 其余态边框 0、无阴影。表单级错误不标任一框。
    private func refreshTitleBorder() {
        if wishFieldError == .title {
            titleField.layer.borderWidth = 1
            titleField.layer.bearyDynamicBorderColor = BearyColors.red
            titleField.layer.shadowOpacity = 0
        } else if activeField === titleField {
            titleField.layer.borderWidth = 0
            BearyShadow.applyFocused(to: titleField.layer)
        } else {
            titleField.layer.borderWidth = 0
            titleField.layer.shadowOpacity = 0
        }
    }

    private func refreshDetailBorder() {
        if wishFieldError == .detail {
            detailView.layer.borderWidth = 1
            detailView.layer.bearyDynamicBorderColor = BearyColors.red
            detailView.layer.shadowOpacity = 0
        } else if activeField === detailView {
            detailView.layer.borderWidth = 0
            BearyShadow.applyFocused(to: detailView.layer)
        } else {
            detailView.layer.borderWidth = 0
            detailView.layer.shadowOpacity = 0
        }
    }

    /// 30：长度提示唯一刷新点——标题/详情计数与超限变红；超限时提交钮禁用
    /// （服务端同限，客户端先拦；超长 400 的 bad wish：表单提交后即关，
    /// 失败统一走墙页回滚＋toast＋草稿回填，不再按字段标框）。
    /// 计数走 numberFont（12 semibold 等宽数字）；数字变化时 0.18s 交叉淡变
    /// （票数 fadeVoteCount／图片序号 updateCounter 同款口径：
    /// BearyMotion.localStateDuration＋transitionCrossDissolve；文字不变、
    /// 减动效开、或未进窗口时直设终值，超限变红随淡变一同落定）。
    private func updateLengthHints() {
        let titleCount = (titleField.text ?? "").utf16.count
        let detailCount = detailView.text.utf16.count
        let titleText = "\(titleCount)/\(Self.titleLimit)"
        let titleColor = titleCount > Self.titleLimit ? BearyColors.destructiveText : BearyColors.gray
        if titleCountLabel.text != titleText {
            if BearyMotion.animated(true), titleCountLabel.window != nil {
                UIView.transition(with: titleCountLabel, duration: BearyMotion.localStateDuration, options: [.transitionCrossDissolve, .allowUserInteraction], animations: {
                    self.titleCountLabel.text = titleText
                    self.titleCountLabel.textColor = titleColor
                })
            } else {
                titleCountLabel.text = titleText
                titleCountLabel.textColor = titleColor
            }
        } else {
            titleCountLabel.textColor = titleColor
        }
        let detailText = Self.detailLimit.countText(for: detailCount)
        let detailColor = Self.detailLimit.isOverLimit(count: detailCount) ? BearyColors.destructiveText : BearyColors.gray
        if detailCountLabel.text != detailText {
            if BearyMotion.animated(true), detailCountLabel.window != nil {
                UIView.transition(with: detailCountLabel, duration: BearyMotion.localStateDuration, options: [.transitionCrossDissolve, .allowUserInteraction], animations: {
                    self.detailCountLabel.text = detailText
                    self.detailCountLabel.textColor = detailColor
                })
            } else {
                detailCountLabel.text = detailText
                detailCountLabel.textColor = detailColor
            }
        } else {
            detailCountLabel.textColor = detailColor
        }
    }

    /// 11：提交钮启用态唯一入口——提交锁期间直接返回，标题变化不得重新启用提交钮。
    @objc private func titleChanged() {
        updateLengthHints()
        setWishFieldError(.none)
        guard !isSubmitting else { return }
        let trimmed = (titleField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let ok = !trimmed.isEmpty && trimmed.utf16.count <= Self.titleLimit && !Self.detailLimit.isOverLimit(detailView.text)
        submitButton.isEnabled = ok
        submitButton.alpha = ok ? 1 : 0.4
    }

    func textViewDidChange(_ textView: UITextView) {
        detailPlaceholder.isHidden = !textView.text.isEmpty
        // 详情变化同样影响提交启用态（超 2000 即禁），复用 titleChanged 的唯一入口。
        titleChanged()
    }

    @objc private func titleFieldDidBegin() {
        activeField = titleField
        refreshTitleBorder()
    }
    @objc private func fieldDidEnd() {
        activeField = nil
        refreshTitleBorder()
        refreshDetailBorder()
    }

    func textViewDidBeginEditing(_ textView: UITextView) {
        activeField = textView
        refreshDetailBorder()
    }
    func textViewDidEndEditing(_ textView: UITextView) {
        activeField = nil
        refreshDetailBorder()
    }

    /// 17：键盘弹出/变框后（keyboardLayoutGuide 已收缩滚动区），下一 runloop 待布局
    /// 完成后再把焦点框滚到可见区，避免按旧 bounds 算错；减动效时瞬时落位。
    @objc private func keyboardWillShow() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, let field = self.activeField else { return }
            self.view.layoutIfNeeded()
            let rect = field.convert(field.bounds, to: self.scrollView)
            self.scrollView.scrollRectToVisible(rect.insetBy(dx: 0, dy: -8), animated: BearyMotion.animated(true))
        }
    }

    /// 乐观更新·许愿发起：校验通过即把标题／详情＋客户端许愿 ID 交给墙页，
    /// 墙页先插“发送中”临时行、持有在途请求；新建页随即关闭，不再等回包。
    /// 成功／失败由墙页结算：成功临时行原位换确认行；失败撤临时行＋toast、
    /// 草稿留待重开表单续写。表单已关，失败不再按字段标框（bad wish 同款）。
    @objc private func submitTapped() {
        guard !isSubmitting, let onSubmitWish else { return }
        let title = (titleField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.utf16.count <= Self.titleLimit, !Self.detailLimit.isOverLimit(detailView.text) else { return }
        let detail = detailView.text ?? ""
        isSubmitting = true
        onSubmitWish(title, detail, UUID())
        dismiss(animated: BearyMotion.animated(true), completion: nil)
    }
}

// MARK: - 心愿墙首屏磁盘缓存（r17-C9，与 BearyFeedCache 同口径，不新增文件）
//
// 保存当前账号最近确认的首屏标题、状态和票数；按账号分桶，读取时校验
// 账号 id 与会话代次（退出/401/换号后代次推进，旧快照弃用）；退出/401
// 时由 SessionManager 清桶。投票选中态与发布资格按当前会话确认，不进快照。
enum BearyWishWallCache {
    private static let filePrefix = "beary_wish_wall_cache_"

    /// 首屏条目快照（WishItem 本身只有 Decodable，另存可编码形态）。
    struct WishSnapshotItem: Codable {
        var id: Int
        var title: String?
        var detail: String?
        var authorName: String?
        var status: String?
        var upCount: Int
        var downCount: Int
        var myVote: Int?
        var createdAt: Int?

        init?(item: BearyAPI.WishItem) {
            guard let id = item.id else { return nil }
            self.id = id
            self.title = item.title
            self.detail = item.detail
            self.authorName = item.authorName
            self.status = item.status
            self.upCount = item.upCount ?? 0
            self.downCount = item.downCount ?? 0
            self.myVote = item.myVote
            self.createdAt = item.createdAt
        }

        func toWishItem() -> BearyAPI.WishItem {
            BearyAPI.WishItem(
                id: id, authorId: nil, authorName: authorName, authorAvatar: nil,
                title: title, detail: detail, status: status,
                upCount: upCount, downCount: downCount, myVote: myVote, createdAt: createdAt
            )
        }
    }

    struct Snapshot: Codable {
        var savedAt: TimeInterval
        var accountId: Int
        var sessionGeneration: Int
        var items: [WishSnapshotItem]
    }

    private static func fileURL(bucket: String) -> URL? {
        guard let base = FileManager.appSupportDirectory else { return nil }
        return base.appendingPathComponent("\(filePrefix)\(bucket).json")
    }

    private static let ioQueue = DispatchQueue(label: "beary.wishWallCache.io", qos: .utility)

    private static let generationLock = NSLock()
    private static var generations: [String: UInt64] = [:]

    private static func generation(for bucket: String) -> UInt64 {
        generationLock.lock()
        defer { generationLock.unlock() }
        return generations[bucket] ?? 0
    }

    private static func bumpGeneration(for bucket: String) {
        generationLock.lock()
        generations[bucket, default: 0] += 1
        generationLock.unlock()
    }

    /// 读取：账号 id 与会话代次双重校验——任一不符即弃用，不递出旧号/旧会话快照。
    static func load(accountId: Int, sessionGeneration: Int, completion: @escaping (Snapshot?) -> Void) {
        let bucket = "\(accountId)"
        let capturedGeneration = generation(for: bucket)
        ioQueue.async {
            var snap: Snapshot?
            if let url = fileURL(bucket: bucket), let data = try? Data(contentsOf: url) {
                let decoder = JSONDecoder()
                decoder.keyDecodingStrategy = .convertFromSnakeCase
                snap = try? decoder.decode(Snapshot.self, from: data)
            }
            let valid = snap?.accountId == accountId && snap?.sessionGeneration == sessionGeneration
            let result = (capturedGeneration == generation(for: bucket) && valid) ? snap : nil
            DispatchQueue.main.async { completion(result) }
        }
    }

    static func save(accountId: Int, sessionGeneration: Int, items: [WishSnapshotItem]) {
        let bucket = "\(accountId)"
        let snap = Snapshot(savedAt: Date().timeIntervalSince1970, accountId: accountId, sessionGeneration: sessionGeneration, items: items)
        let capturedGeneration = generation(for: bucket)
        ioQueue.async {
            guard capturedGeneration == generation(for: bucket) else { return }
            guard let url = fileURL(bucket: bucket) else { return }
            let encoder = JSONEncoder()
            encoder.keyEncodingStrategy = .convertToSnakeCase
            guard let data = try? encoder.encode(snap) else { return }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    static func purge(bucket: String) {
        bumpGeneration(for: bucket)
        ioQueue.async {
            guard let url = fileURL(bucket: bucket) else { return }
            try? FileManager.default.removeItem(at: url)
        }
    }
}
