import UIKit
import PhotosUI

// O-2 拆分：评论区搭建＋加载/渲染/发送/键盘（自 BearyDetailViewController.swift 纯搬移，零行为变化）

/// Process-lifetime receipts make a retired controller unable to start
/// the same durable text intent again on a newly opened detail page.
private enum BearyCommentProcessSends {
    enum State: Equatable { case sending, failed, confirmed }
    struct Receipt {
        let owner: BearyDiaryLock.MutationIdentity
        var identity: BearyCommentRetryIdentity
        let hadImage: Bool
        let hadAnchor: Bool
        let ordinary: Bool
        var retained: Bool {
            BearyCommentReceiptRetentionPolicy.retains(ordinary: ordinary,
                ownerUnchanged: owner.retainsLocalCommentReceipt, writeAuthorized: owner.active)
        }
        var state: State
        var token: UUID
        var pending: BearyCommentSendAttempt?
    }
    static var receipts: [String: Receipt] = [:]
    final class WeakPage {
        weak var value: BearyDetailViewController?
        init(_ value: BearyDetailViewController) { self.value = value }
    }
    static var pages: [String: WeakPage] = [:]

    static func register(_ page: BearyDetailViewController) {
        guard let entryID = page.entry.id else { return }
        pages = pages.filter { $0.value.value != nil }
        pages[entryID] = WeakPage(page)
        retireOrdinaryPendingIfProtected(page.entry)
    }
    private static let cleanupObservers: [NSObjectProtocol] = {
        let center = NotificationCenter.default
        return [center.addObserver(forName: BearyLocalClearDurableState.didBeginNotification, object: nil, queue: .main) { _ in
                    receipts.removeAll()
                },
                center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
                    // Sensitive receipts retire even before the reveal observer.
                    receipts = receipts.filter { _, value in value.ordinary && value.retained }
                },
                center.addObserver(forName: BearyAPI.authEpochDidChange, object: nil, queue: .main) { _ in
                    receipts.removeAll()
                },
                center.addObserver(forName: BearyDiaryLock.revealClearedNotification, object: nil, queue: .main) { _ in
                    receipts = receipts.filter { _, value in value.ordinary && value.retained }
                }]
    }()

    static func prune() {
        _ = cleanupObservers
    }

    static func retireOrdinaryPendingIfProtected(_ entry: Entry) {
        guard let id = entry.id, entry.isFaceLocked || entry.isArchived else { return }
        receipts = receipts.filter { _, value in
            !(value.ordinary && value.pending?.entryID == id)
        }
    }

    static func failed(entryID: String) -> Receipt? {
        prune()
        return receipts.values.filter { $0.state == .failed && $0.pending?.entryID == entryID && $0.retained }
            .min { $0.identity.createdAt < $1.identity.createdAt }
    }

    static func key(entryID: String, stamp: BearyCommentDraftStamp) -> String {
        BearyCrypto.sha256Hex(entryID + "\u{0}" + (stamp.revision ?? "legacy")
            + "\u{0}" + (stamp.text ?? ""))
    }

    static func lookup(_ key: String) -> Receipt? {
        prune()
        guard let receipt = receipts[key] else { return nil }
        guard receipt.retained else { receipts.removeValue(forKey: key); return nil }
        return receipt
    }

    static func finish(_ attempt: BearyCommentSendAttempt, confirmed: Bool, verifiedHash: String?) -> Bool {
        guard var receipt = lookup(attempt.processKey), receipt.token == attempt.token,
              receipt.state == .sending else { return false }
        receipt.state = confirmed ? .confirmed : .failed
        if confirmed { receipt.pending = nil }
        receipt.identity = receipt.identity.retainingPreparedHash(verifiedHash, page: attempt.page,
            versions: attempt.versions) ?? receipt.identity
        receipts[attempt.processKey] = receipt
        return true
    }
}

final class BearyCommentSendAttempt {
    let access: BearyDiaryLock.CommentAccess
    let sourceEntry: Entry
    let token = UUID()
    let processKey: String
    let page: UUID
    let versions: BearyCommentInputVersions
    let entryID: String
    let rawText: String
    let image: UIImage?
    let anchor: BearyAnnotationAnchor?
    let draftStamp: BearyCommentDraftStamp
    let identity: BearyCommentRetryIdentity

    init(access: BearyDiaryLock.CommentAccess, page: UUID, versions: BearyCommentInputVersions,
         entryID: String, rawText: String, image: UIImage?, anchor: BearyAnnotationAnchor?,
         draftText: String?, draftRevision: String?, identity: BearyCommentRetryIdentity, sourceEntry: Entry? = nil) {
        self.access = access
        self.sourceEntry = sourceEntry ?? access.original
        self.page = page
        self.versions = versions
        self.entryID = entryID
        self.rawText = rawText
        self.image = image
        self.anchor = anchor
        let stamp = BearyCommentDraftStamp(text: draftText, revision: draftRevision)
        self.draftStamp = stamp
        self.processKey = BearyCommentProcessSends.key(entryID: entryID, stamp: stamp)
        self.identity = identity
    }
}

/// 评论配图无障碍元素：与图内重试钮并列暴露（图本身作元素会把重试钮
/// 吞掉）；激活与点按手势走同一开灯箱入口。
private final class BearyCommentImageAccessibilityElement: UIAccessibilityElement {
    var onActivate: (() -> Void)?
    override func accessibilityActivate() -> Bool {
        guard let onActivate = onActivate else { return false }
        onActivate()
        return true
    }
}

private final class BearyCommentImageView: UIImageView {
    // The image itself owns its size. The stack fills the row, not the photo.
    // Resolve again on every image change (local, blur-up, cache or retry).
    override var image: UIImage? {
        didSet {
            if image?.size != oldValue?.size { invalidateIntrinsicContentSize() }
        }
    }

    override var intrinsicContentSize: CGSize {
        guard let size = image?.size, size.width.isFinite, size.height.isFinite,
              size.width > 0, size.height > 0 else {
            return CGSize(width: 96, height: 96)
        }
        let scale = min(1, 144 / max(size.width, size.height))
        // Keep thin panoramas tappable. AspectFit leaves the spare area clear.
        return CGSize(width: max(44, size.width * scale), height: max(44, size.height * scale))
    }

    private var imageAccessibilityElement: BearyCommentImageAccessibilityElement?
    var onActivate: (() -> Void)? {
        didSet { imageAccessibilityElement?.onActivate = onActivate }
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        imageAccessibilityElement?.accessibilityFrameInContainerSpace = bounds
    }
    func configureAccessibility(retryButton: UIView?) {
        let element = BearyCommentImageAccessibilityElement(accessibilityContainer: self)
        element.accessibilityTraits = [.button, .image]
        element.accessibilityLabel = NSLocalizedString("detail.comments.image_accessibility_label", comment: "")
        element.onActivate = onActivate
        element.accessibilityFrameInContainerSpace = bounds
        imageAccessibilityElement = element
        accessibilityElements = retryButton.map { [element, $0] } ?? [element]
    }
}

/// polish-p2-15: comment row carrying identity + content signature for reuse.
/// 切片 3：身份改字符串 key（本地 uuid／legacy-<服务端 id>），
/// 删除钮与配图引用留行上，渲染时按序回填 tag 下标。
private final class BearyCommentRowView: UIStackView {
    var commentKey: String = ""
    var signature: String = ""
    /// 删行淡出代次：删→撤销→再删时旧 completion 不摘新淡出行。
    var deleteFadeGeneration = 0
    var deleteButton: UIButton?
    var commentTextStack: UIStackView?
    /// 左滑跟手状态：.began 呈现偏移基线、起手是否已露出红桶、
    /// 拖动期锁正文宽的临时约束（红桶溢出右缘跟入，不挤正文跳版）。
    var swipeStartOffset: CGFloat = 0
    var swipeStartAlpha: CGFloat = 0
    var swipeWasRevealed = false
    var swipeTextWidthConstraint: NSLayoutConstraint?
    var commentImageView: UIImageView?
    var commentTimeLabel: UILabel?
    var commentContentLabel: UILabel?
}

/// 评论行展示项：本地记录与未迁旧服务端行统一成一份排序渲染。
private struct BearyCommentDisplayItem {
    var key: String
    var content: String
    var createdAt: Int64
    var imageHash: String?
    var legacyNote: BearyAPI.DiaryNote?
    /// 锚点失效降级文末时留的原句引用；其余为 nil。
    var quote: String? = nil
}


/// 评论区块空态（2026-12-17 Li 选 A＋小物件漂浮，再轻一点、小物件去色）：
/// 官方 icon_comment 落暖色圆底居中，下方一句文案；圆外三件官方小物件
/// （铅笔／星芒／小星）全走中性灰半透明、尺寸收小、离圆稍远，轻轻漂浮。
/// 比整页空态更轻，不抢正文；无副文无按钮，装饰不单独停靠，文案作
/// 无障碍元素。漂浮位移 ≤4pt、往返周期 3.2–4.0 秒错相位；减动效、
/// 离页、退后台、整组隐藏时冻结在静态位，有评论整组消失。
final class BearyCommentsEmptyView: UIView {

    private struct FloatingSpec {
        let iconName: String
        let size: CGFloat
        let offsetX: CGFloat
        let offsetY: CGFloat
        let alpha: CGFloat
        let duration: TimeInterval
        let delay: TimeInterval
        let driftX: CGFloat
    }

    private static let floatingSpecs: [FloatingSpec] = [
        FloatingSpec(iconName: "icon_edit", size: 14, offsetX: -38, offsetY: -14,
                     alpha: 0.30, duration: 1.6, delay: 0, driftX: 1.5),
        FloatingSpec(iconName: "icon_sparkles", size: 13, offsetX: 38, offsetY: -16,
                     alpha: 0.26, duration: 1.8, delay: 0.45, driftX: -1.5),
        FloatingSpec(iconName: "icon_star_fill", size: 10, offsetX: 36, offsetY: 18,
                     alpha: 0.32, duration: 2.0, delay: 0.9, driftX: 1),
    ]

    private var floatingViews: [UIImageView] = []
    private var pageVisible = false

    override var isHidden: Bool {
        didSet { refreshFloatingAnimation() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        build()
        NotificationCenter.default.addObserver(
            self, selector: #selector(floatingEnvironmentChanged),
            name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(floatingEnvironmentChanged),
            name: Notification.Name.NSProcessInfoPowerStateDidChange, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(floatingEnvironmentChanged),
            name: UIApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(floatingEnvironmentChanged),
            name: UIApplication.willResignActiveNotification, object: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    private func build() {
        let circleDiameter: CGFloat = 44
        let iconCircle = UIView()
        iconCircle.translatesAutoresizingMaskIntoConstraints = false
        iconCircle.backgroundColor = BearyColors.surface1Warm
        iconCircle.layer.cornerRadius = circleDiameter / 2
        iconCircle.layer.masksToBounds = true
        iconCircle.isAccessibilityElement = false
        let iconView = UIImageView(
            image: BearyIconImages.image(named: "icon_comment", pointSize: 24))
        iconView.translatesAutoresizingMaskIntoConstraints = false
        // 中心图标与整页空态同色（Li 2026-12-20 定：空态物件保持现行，评论区图标颜色改成和别的一样）。
        iconView.tintColor = BearyColors.ink
        iconView.contentMode = .scaleAspectFit
        iconView.isAccessibilityElement = false
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = BearyDynamicType.captionFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.gray
        label.textAlignment = .center
        label.numberOfLines = 0
        label.text = NSLocalizedString("detail.comments.empty_hint", comment: "")
        // 空态居中（Li 2026-12-20 批准预览）：评论区最小高 320，
        // 图标＋文案整组在区内居中，不再贴标题下；首条评论出现时
        // renderComments 的 setHidden 塌高同动画，区高收回列表高。
        let contentStack = UIStackView(arrangedSubviews: [iconCircle, label])
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.axis = .vertical
        contentStack.alignment = .center
        contentStack.spacing = BearySpace.md
        addSubview(contentStack)
        iconCircle.addSubview(iconView)
        // 320 下限降 999：栈内隐藏塌高时不与零高打架；==320 低优先
        // 定高，大字号文案长高时下限与上下边距不等式放行增长。
        let minHeight = heightAnchor.constraint(greaterThanOrEqualToConstant: 320)
        minHeight.priority = UILayoutPriority(999)
        let preferredHeight = heightAnchor.constraint(equalToConstant: 320)
        preferredHeight.priority = .defaultHigh
        var constraints: [NSLayoutConstraint] = [
            minHeight,
            preferredHeight,
            contentStack.centerXAnchor.constraint(equalTo: centerXAnchor),
            contentStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            contentStack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: BearySpace.sm),
            contentStack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -BearySpace.sm),
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            iconCircle.widthAnchor.constraint(equalToConstant: circleDiameter),
            iconCircle.heightAnchor.constraint(equalToConstant: circleDiameter),
            iconView.centerXAnchor.constraint(equalTo: iconCircle.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: iconCircle.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 24),
            iconView.heightAnchor.constraint(equalToConstant: 24),
        ]
        for spec in Self.floatingSpecs {
            let floating = UIImageView(
                image: BearyIconImages.image(named: spec.iconName, pointSize: spec.size))
            floating.translatesAutoresizingMaskIntoConstraints = false
            // 小物件去色（Li 定）：全走中性灰半透明，不用品牌橙／暖金。
            floating.tintColor = BearyColors.gray
            floating.alpha = spec.alpha
            floating.contentMode = .scaleAspectFit
            floating.isUserInteractionEnabled = false
            floating.isAccessibilityElement = false
            addSubview(floating)
            floatingViews.append(floating)
            constraints += [
                floating.centerXAnchor.constraint(
                    equalTo: iconCircle.centerXAnchor, constant: spec.offsetX),
                floating.centerYAnchor.constraint(
                    equalTo: iconCircle.centerYAnchor, constant: spec.offsetY),
                floating.widthAnchor.constraint(equalToConstant: spec.size),
                floating.heightAnchor.constraint(equalToConstant: spec.size),
            ]
        }
        NSLayoutConstraint.activate(constraints)
    }

    /// 详情页出现／离开时由控制器告知：离页即冻结，回页再漂。
    func setPageVisible(_ visible: Bool) {
        pageVisible = visible
        refreshFloatingAnimation()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        refreshFloatingAnimation()
    }

    @objc private func floatingEnvironmentChanged() {
        refreshFloatingAnimation()
    }

    private var ancestorsHidden: Bool {
        var ancestor = superview
        while let view = ancestor {
            if view.isHidden { return true }
            ancestor = view.superview
        }
        return false
    }

    /// 显隐／挂窗／前后台／减动效任一变化后重估：条件不齐就停在静态位，
    /// 不留半截动画；齐了才（重新）起漂，重复调用不叠动画。
    func refreshFloatingAnimation() {
        for (index, floating) in floatingViews.enumerated() {
            floating.layer.removeAllAnimations()
            floating.transform = .identity
            floating.alpha = Self.floatingSpecs[index].alpha
        }
        guard pageVisible, window != nil, !isHidden, !ancestorsHidden,
              UIApplication.shared.applicationState == .active,
              BearyMotion.allowsPersistentAnimation else { return }
        for (index, floating) in floatingViews.enumerated() {
            let spec = Self.floatingSpecs[index]
            UIView.animate(withDuration: spec.duration, delay: spec.delay,
                           options: [.curveEaseInOut, .autoreverse, .repeat,
                                     .allowUserInteraction],
                           animations: {
                floating.transform = CGAffineTransform(
                    translationX: spec.driftX, y: -3)
            })
        }
    }
}

extension BearyDetailViewController {

    // MARK: - 详情页评论（2026-12-06 Li 定：只给自己写，不做社交评论；v1 不做编辑；切片 3 本地化）

    func buildComments() {
        commentsSectionStack.translatesAutoresizingMaskIntoConstraints = false
        commentsSectionStack.axis = .vertical
        commentsSectionStack.spacing = BearySpace.md
        commentsSectionStack.alignment = .fill
        commentsTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        // 评论变轻（2026-12-15 Li 定）：「评论」标题降级为 13 semibold
        // 灰，不再与正文标题抢层级。
        commentsTitleLabel.font = BearyDynamicType.captionSemiboldFont()
        commentsTitleLabel.textColor = BearyColors.gray
        commentsTitleLabel.text = NSLocalizedString("detail.comments.title", comment: "")
        commentsListStack.translatesAutoresizingMaskIntoConstraints = false
        commentsListStack.axis = .vertical
        commentsListStack.spacing = BearySpace.md
        // 评论区块空态在 BearyCommentsEmptyView 内自建（暖圆＋一句文案＋
        // 中性灰小物件漂浮）；此处只挂进评论区栈，显隐在 renderComments。
        commentsEmptyView.translatesAutoresizingMaskIntoConstraints = false
        BearyButton.configureRetryInline(commentsRetryButton,
                                         title: NSLocalizedString("profile.modules.load_failed_retry", comment: ""),
                                         font: BearyDynamicType.secondaryFont(),
                                         color: BearyColors.gray,
                                         alignment: .leading)
        commentsRetryButton.isHidden = true
        commentsRetryButton.addTarget(self, action: #selector(commentsRetryTapped), for: .touchUpInside)
        commentsRetryButton.bearyAddPressFeedback()
        commentsSectionStack.addArrangedSubview(commentsTitleLabel)
        commentsSectionStack.addArrangedSubview(commentsEmptyView)
        commentsSectionStack.addArrangedSubview(commentsRetryButton)
        commentsSectionStack.addArrangedSubview(commentsListStack)
        // 评论区与日记间的分割线：回应行下方、评论标题上方，全站 divider 色、
        // 0.5pt（2026-12-20 Li 定脆式；位置靠回应行高占满一行保证不穿加号）。
        bodyStack.addArrangedSubview(commentSectionDividerView)
        bodyStack.setCustomSpacing(BearySpace.xxl, after: commentSectionDividerView)
        bodyStack.addArrangedSubview(commentsSectionStack)
        buildCommentReplyBar()
    }

    /// 底部悬浮回复条：输入框＋发送箭头，不加头像（2026-12-06 Li 定）。
    /// 发图钮（2026-12-09 Li 定加上；2026-12-11 Li 定收进输入框里）：编辑器图片钮
    /// 同款 icon_image 24pt，收进输入胶囊左侧、与发送钮同款贴输入框底部对齐；
    /// 文字从图标后开始；单张，选完在胶囊内左上出 56 缩略图预览（可移除），
    /// 点发送时压缩落盘拿哈希再建本地评论；GIF 钮仍不加。
    /// 输入框按搜索框口径（2026-12-06 Li 定）：capped 16、灰占位；底色
    /// 2026-12-16 Li 定改官方液态玻璃，2026-12-20 Li 选 A 版去 tint
    /// （中性 tint 与页面同色把胶囊压得比背景还黑）；主路径无 tint
    /// 玻璃，回退路径（低版本/减透明度）合成系统填充色。
    /// 胶囊底色是独立一层，包住预览区＋输入行＋发送钮（2026-12-16 Li 定
    /// 图片与发送都进胶囊）：没图一行高 44、圆角半高 22；有图胶囊长高，
    /// 发送钮贴胶囊右下与输入行对齐。条本身不另画底色＋分隔线。
    /// 多行自适应（2026-12-06 Li 定 Threads 式）：字少时 50 高一行，字多了
    /// 框向上抬高、随内容长高，最多 5 行封顶、再多框内滚动；发送钮贴输入框
    /// 底部右边对齐。私信输入框 updateInputTextViewHeight 同款口径。
    /// UITextView 没有 BearySearchField 工厂：字号/颜色/占位按工厂同款手写
    /// （capped 16、墨色字、灰占位），占位用盖在框内的 label（私信同款）；
    /// 回车改换行（单行时回车发送随 UITextField 一起去掉），发送只走纸飞机钮。
    /// 长度行为：发送钮在胶囊内右下，没字没图时藏起、文字用满宽；有字或
    /// 有图时出现、文字右内边距收窄让开钮位（见 updateCommentSendButton）。
    func buildCommentReplyBar() {
        commentReplyBar.translatesAutoresizingMaskIntoConstraints = false
        commentReplyBar.backgroundColor = .clear
        // r7 test05：cappedFont 内部会再走一次 UIFontMetrics.scaledFont——
        // 传已缩放过的字体（fieldFont() 本身就是 scaledFont 的产物）会在
        // scaledFontForFont:maximumPointSize: 里抛异常，详情页打开即崩
        // （SIGABRT，见 r7 xcresult 两份 ips，pid 9988）。
        // 传原始字体（同文件游客提示条同款），capped 16 口径不变。
        let commentFont = BearyDynamicType.cappedFont(for: UIFont.systemFont(ofSize: 16)) // beary-lint: allow（cappedFont 内再缩放，传已缩放字体会崩，须传原始字体）
        BearyCapsuleTextInput.configure(textView: commentInputTextView,
                                        placeholderLabel: commentPlaceholderLabel,
                                        placeholder: NSLocalizedString("detail.comments.placeholder", comment: ""),
                                        font: commentFont,
                                        verticalPad: commentInputVerticalPad,
                                        leftInset: commentInputTextLeftInset)
        // 胶囊底色抽到独立层（包预览＋输入＋发送），输入框本身透明；
        // clipsToBounds 必须开：工厂关了 masksToBounds，文字长过 5 行封顶高
        // 时字会画出框外压到评论区（2026-12-16 Li 截图实证），开裁剪后
        // 超出部分在框内滚动。
        commentInputTextView.backgroundColor = .clear
        commentInputTextView.layer.cornerRadius = 0
        commentInputTextView.clipsToBounds = true
        commentCapsuleBackgroundView.translatesAutoresizingMaskIntoConstraints = false
        // 本处是真正承载控件的玻璃，不是不可交互的纯背景。只有宿主启用命中，
        // 其它通过 BearyGlass 创建的顶栏等独立背景仍保留不拦触摸的旧约定。
        commentCapsuleBackgroundView.isUserInteractionEnabled = true
        // 玻璃形状走 cornerConfiguration（layer 圆角只作低版本回退）；
        // maximumRadius 封顶半高：带图/多行长高后圆角仍是 22，不随高涨成大药丸。
        commentCapsuleBackgroundView.layer.cornerRadius = Self.commentInputSingleLineHeight / 2
        if #available(iOS 26.0, *) {
            commentCapsuleBackgroundView.cornerConfiguration = .capsule(maximumRadius: Double(Self.commentInputSingleLineHeight / 2))
        }
        commentInputTextView.delegate = self
        // 正文选字菜单「批注」走同一 delegate（editMenuForTextIn）；
        // 漏设则长按只有系统菜单、无批注入口。
        bodyLabel.delegate = self
        commentInputTextView.isScrollEnabled = true
        commentInputTextView.returnKeyType = .default
        commentInputTextView.accessibilityLabel = NSLocalizedString("detail.comments.input_accessibility_label", comment: "")
        commentPlaceholderTopConstraint = commentPlaceholderLabel.topAnchor.constraint(equalTo: commentInputTextView.topAnchor, constant: commentInputVerticalPad)
        commentPlaceholderTrailingConstraint = commentPlaceholderLabel.trailingAnchor.constraint(lessThanOrEqualTo: commentInputTextView.trailingAnchor, constant: -commentInputTextRightInset)
        NSLayoutConstraint.activate([
            commentPlaceholderTopConstraint,
            commentPlaceholderLabel.leadingAnchor.constraint(equalTo: commentInputTextView.leadingAnchor, constant: commentInputTextLeftInset),
            commentPlaceholderTrailingConstraint,
        ].compactMap { $0 })
        commentInputHeightConstraint = commentInputTextView.heightAnchor.constraint(equalToConstant: Self.commentInputSingleLineHeight)
        commentInputHeightConstraint?.isActive = true
        commentSendButton.translatesAutoresizingMaskIntoConstraints = false
        // 发送钮默认隐藏，打字或选图才出现（见 updateCommentSendButton）。
        commentSendButton.isHidden = true
        commentSendButton.setImage(BearyFeedIconCache.image(named: "icon_send", pointSize: 24), for: .normal)
        commentSendButton.tintColor = BearyColors.ink
        commentSendButton.accessibilityLabel = NSLocalizedString("detail.comments.send", comment: "")
        commentSendButton.addTarget(self, action: #selector(commentSendTapped), for: .touchUpInside)
        // 发图钮：编辑器图片钮同款 icon_image 24pt＋Hit44，钉输入框左侧。
        commentImageButton.translatesAutoresizingMaskIntoConstraints = false
        commentImageButton.setImage(BearyFeedIconCache.image(named: "icon_image", pointSize: 24), for: .normal)
        commentImageButton.tintColor = BearyColors.ink
        commentImageButton.accessibilityLabel = NSLocalizedString("detail.comments.add_image", comment: "")
        commentImageButton.addTarget(self, action: #selector(commentImageTapped), for: .touchUpInside)
        // 待发配图预览区：胶囊内左上 56 缩略图＋压图角的移除小圆；无图时
        // 高 0 不占位（见 updateCommentImagePreview）。
        commentImagePreviewContainer.translatesAutoresizingMaskIntoConstraints = false
        commentImagePreviewContainer.isHidden = true
        commentImagePreviewImageView.translatesAutoresizingMaskIntoConstraints = false
        commentImagePreviewImageView.contentMode = .scaleAspectFit
        commentImagePreviewImageView.clipsToBounds = true
        commentImagePreviewImageView.layer.cornerRadius = BearyCorners.single
        commentImageRemoveButton.translatesAutoresizingMaskIntoConstraints = false
        commentImageRemoveButton.setImage(BearyFeedIconCache.image(named: "icon_close", pointSize: 12), for: .normal)
        // 移除钮视觉是压图角的 20 深色小圆＋白 ×，热区由 Hit44 扩到 44。
        let removeBadgeSize: CGFloat = 20
        commentImageRemoveButton.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        commentImageRemoveButton.layer.cornerRadius = removeBadgeSize / 2
        commentImageRemoveButton.tintColor = .white
        commentImageRemoveButton.accessibilityLabel = NSLocalizedString("detail.comments.remove_image", comment: "")
        commentImageRemoveButton.isHidden = true
        commentImageRemoveButton.addTarget(self, action: #selector(commentImageRemoveTapped), for: .touchUpInside)
        commentImagePreviewContainer.addSubview(commentImagePreviewImageView)
        // 移除钮挂回复条层（不挂预览区）：压图角时 Hit44 热区上半截伸出
        // 预览区顶边，挂区内会被父视图 hitTest 截掉。
        commentImagePreviewHeightConstraint = commentImagePreviewContainer.heightAnchor.constraint(equalToConstant: 0)
        commentReplyBar.addSubview(commentCapsuleBackgroundView)
        // Apple UIKit 的 UIGlassEffect 交互附着在真正的 contentView 上。
        // UITextView 仍直接接收系统文本触摸，不能用覆层拦截或模拟选字手势。
        let capsuleContentView = commentCapsuleBackgroundView.contentView
        capsuleContentView.addSubview(commentImagePreviewContainer)
        capsuleContentView.addSubview(commentInputTextView)
        capsuleContentView.addSubview(commentSendButton)
        capsuleContentView.addSubview(commentImageButton)
        // 移除钮保留在外层，避免胶囊上缘截掉既有 44pt 热区。
        commentReplyBar.addSubview(commentImageRemoveButton)
        view.addSubview(commentReplyBar)
        commentReplyBarBottomConstraint = commentReplyBar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
        // 胶囊左右留边加大（2026-12-15）：条边距 16→20，胶囊总
        // 内缩 32（条 20＋框内 12），与正文列 16 拉开一档。
        commentReplyBarNarrowLeading = commentReplyBar.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 20)
        commentReplyBarNarrowTrailing = commentReplyBar.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -20)
        commentReplyBarWideWidth = commentReplyBar.widthAnchor.constraint(equalToConstant: BearyDesktop.columnWidth)
        commentReplyBarWideCenterX = commentReplyBar.centerXAnchor.constraint(equalTo: view.centerXAnchor)
        commentReplyBarWideWidth?.isActive = false
        commentReplyBarWideCenterX?.isActive = false
        NSLayoutConstraint.activate([
            commentSendButton.widthAnchor.constraint(equalToConstant: 24),
            commentSendButton.heightAnchor.constraint(equalToConstant: 24),
            // 发送钮进胶囊右下（2026-12-16 Li 定）：右距与发图钮左距同为 12。
            commentSendButton.trailingAnchor.constraint(equalTo: commentCapsuleBackgroundView.trailingAnchor, constant: -BearySpace.md),
            // 发送钮贴输入框底部右边对齐（多行时跟最后一行走，不居中）：钮高 24、
            // 单行框高 44 时底缘 −10 正好让钮中心落在单行文字中心上。
            commentSendButton.bottomAnchor.constraint(equalTo: commentInputTextView.bottomAnchor, constant: -10),
            // 发图钮收进输入胶囊左侧（图标左 12，文字从图标后开始，见
            // commentInputTextLeftInset），与发送钮同款贴输入框底部对齐。
            commentImageButton.widthAnchor.constraint(equalToConstant: 24),
            commentImageButton.heightAnchor.constraint(equalToConstant: 24),
            commentImageButton.leadingAnchor.constraint(equalTo: commentInputTextView.leadingAnchor, constant: BearySpace.md),
            commentImageButton.bottomAnchor.constraint(equalTo: commentInputTextView.bottomAnchor, constant: -10),
            // 胶囊底色层：左右各内缩 12、上下各 8，包住预览＋输入＋发送。
            commentCapsuleBackgroundView.leadingAnchor.constraint(equalTo: commentReplyBar.leadingAnchor, constant: BearySpace.md),
            commentCapsuleBackgroundView.trailingAnchor.constraint(equalTo: commentReplyBar.trailingAnchor, constant: -BearySpace.md),
            commentCapsuleBackgroundView.topAnchor.constraint(equalTo: commentReplyBar.topAnchor, constant: BearySpace.sm),
            commentCapsuleBackgroundView.bottomAnchor.constraint(equalTo: commentReplyBar.bottomAnchor, constant: -BearySpace.sm),
            // 预览区钉胶囊顶（无图时高 0 不占位），底贴输入框顶；
            // 缩略图 56 钉预览区左上（距胶囊左/上各 12），移除小圆压右上角。
            commentImagePreviewContainer.topAnchor.constraint(equalTo: commentCapsuleBackgroundView.topAnchor),
            commentImagePreviewContainer.leadingAnchor.constraint(equalTo: commentCapsuleBackgroundView.leadingAnchor),
            commentImagePreviewContainer.trailingAnchor.constraint(equalTo: commentCapsuleBackgroundView.trailingAnchor),
            commentImagePreviewContainer.bottomAnchor.constraint(equalTo: commentInputTextView.topAnchor),
            commentImagePreviewHeightConstraint,
            commentImagePreviewImageView.topAnchor.constraint(equalTo: commentImagePreviewContainer.topAnchor, constant: BearySpace.md),
            commentImagePreviewImageView.leadingAnchor.constraint(equalTo: commentImagePreviewContainer.leadingAnchor, constant: BearySpace.md),
            commentImagePreviewImageView.widthAnchor.constraint(equalToConstant: 56),
            commentImagePreviewImageView.heightAnchor.constraint(equalToConstant: 56),
            commentImageRemoveButton.widthAnchor.constraint(equalToConstant: 20),
            commentImageRemoveButton.heightAnchor.constraint(equalToConstant: 20),
            commentImageRemoveButton.centerXAnchor.constraint(equalTo: commentImagePreviewImageView.trailingAnchor, constant: -2),
            commentImageRemoveButton.centerYAnchor.constraint(equalTo: commentImagePreviewImageView.topAnchor, constant: 2),
            // 输入框满胶囊宽：图标与发送钮叠在框上层，文字内边距让开两钮。
            commentInputTextView.leadingAnchor.constraint(equalTo: commentCapsuleBackgroundView.leadingAnchor),
            commentInputTextView.trailingAnchor.constraint(equalTo: commentCapsuleBackgroundView.trailingAnchor),
            commentInputTextView.bottomAnchor.constraint(equalTo: commentCapsuleBackgroundView.bottomAnchor),
            commentReplyBarBottomConstraint,
            commentReplyBarNarrowLeading,
            commentReplyBarNarrowTrailing,
        ].compactMap { $0 })
        // 按压/回弹交给官方 UIGlassEffect；不添加 transform 或触摸跟踪手势。
        // 保留原生文本选字、长按放大镜和键盘，以及低版本的系统毛玻璃。
        BearyMotion.setHidden(true, on: commentReplyBar)
        restoreCommentDraft()
        updateCommentSendButton()
        updateCommentInputHeight()
    }

    /// 辅助功能设置变化只更新现有宿主材质：不重建层级、不丢正在
    /// 输入的文字/选区/首响应者；透明度降级用同一工厂既有配方。
    @objc func commentGlassAccessibilityChanged() {
        let appearance = BearyGlass.effectView(
            interactive: !UIAccessibility.isReduceMotionEnabled,
            capsule: true,
            fallbackFill: .secondarySystemFill)
        // 清除旧回退填色，再复用工厂的系统材质/实色口径。
        commentCapsuleBackgroundView.effect = appearance.effect
        commentCapsuleBackgroundView.backgroundColor = appearance.backgroundColor
        commentCapsuleBackgroundView.contentView.backgroundColor = appearance.contentView.backgroundColor
        commentCapsuleBackgroundView.clipsToBounds = appearance.clipsToBounds
        if #available(iOS 26.0, *) {
            commentCapsuleBackgroundView.cornerConfiguration = .capsule(maximumRadius: Double(Self.commentInputSingleLineHeight / 2))
        }
    }

    // MARK: - 评论草稿（opt-A19：离开详情再回来，输入条文字还在）

    private var commentDraftKey: String? {
        guard let entryId = entry.id, !entryId.isEmpty else { return nil }
        return "beary.commentDraft." + entryId
    }

    private var commentDraftRevisionKey: String? {
        entry.id.map { "beary.commentInputReceipt.revision." + BearyCrypto.sha256Hex($0) }
    }

    /// Preserve the existing draft string format. Its companion revision
    /// protects same-text edits by a different presentation from an old ACK.
    func persistCommentDraft() {
        commentDraftContextReady = false
        guard let key = commentDraftKey, let revisionKey = commentDraftRevisionKey,
              bookmarkEntryOwner == BearyBookmarkStore.currentOwner(), isAuthor else { return }
        let text = commentInputTextView.text ?? ""
        BearyLocalClearDurableState.withLocalMutation(commentDraftClearTicket) {
            let defaults = UserDefaults.standard
            if text.isEmpty {
                defaults.removeObject(forKey: key)
            } else {
                defaults.set(text, forKey: key)
            }
            defaults.set(commentInputVersions.text.uuidString, forKey: revisionKey)
            commentDraftStamp = BearyCommentDraftStamp(text: text.isEmpty ? nil : text,
                                                       revision: commentInputVersions.text.uuidString)
            commentDraftContextReady = defaults.string(forKey: key) == commentDraftStamp?.text
                && defaults.string(forKey: revisionKey) == commentDraftStamp?.revision
        }
    }

    func registerCommentDraftPresentation() { BearyCommentProcessSends.register(self) }

    private func restoreCommentDraft() {
        guard let key = commentDraftKey else { return }
        registerCommentDraftPresentation()
        let defaults = UserDefaults.standard
        let stamp = BearyCommentDraftStamp(text: defaults.string(forKey: key),
            revision: commentDraftRevisionKey.flatMap { defaults.string(forKey: $0) })
        commentDraftStamp = stamp
        commentDraftContextReady = true
        if let draft = stamp.text, !draft.isEmpty { commentInputTextView.text = draft }
        if let revision = stamp.revision,
           let version = UUID(uuidString: revision) {
            commentInputVersions.text = version
        }
    }

    func markCommentDraftContextChanged() {
        guard !commentApplyingSendReceipt, let key = commentDraftKey,
              let revisionKey = commentDraftRevisionKey else { return }
        let defaults = UserDefaults.standard
        let current = BearyCommentDraftStamp(text: defaults.string(forKey: key), revision: defaults.string(forKey: revisionKey))
        // Every changed photo/anchor gets an independent intent, even if
        // an old page cannot overwrite another page's current text.
        let previous = commentDraftStamp
        commentInputVersions.text = UUID()
        let raw = commentInputTextView.text ?? ""
        let fresh = BearyCommentDraftStamp(text: raw.isEmpty ? nil : raw,
                                          revision: commentInputVersions.text.uuidString)
        commentDraftContextReady = false
        guard previous == current else {
            commentDraftStamp = fresh
            return
        }
        persistCommentDraft()
    }

    private func promptCommentDraftRefresh() {
        let entryID = entry.id
        let page = commentPresentation
        BearyToast.show(in: view, message: NSLocalizedString("detail.comments.draft_changed", comment: ""),
                       actionTitle: NSLocalizedString("detail.comments.refresh_draft", comment: "")) { [weak self] in
            guard let self, self.entry.id == entryID, self.commentPresentation == page,
                  self.bookmarkEntryOwner == BearyBookmarkStore.currentOwner(), self.isAuthor,
                  self.commentInputTextView.markedTextRange == nil,
                  BearyLocalClearDurableState.acceptsLocalMutation(self.commentDraftClearTicket),
                  BearyDiaryLock.CommentAccess(self.entry) != nil,
                  let key = self.commentDraftKey, let revisionKey = self.commentDraftRevisionKey else { return }
            let defaults = UserDefaults.standard
            self.commentDraftStamp = BearyCommentDraftStamp(text: defaults.string(forKey: key),
                                                             revision: defaults.string(forKey: revisionKey))
            self.commentInputTextView.text = self.commentDraftStamp?.text ?? ""
            // Explicit reload preserves the selected photo/anchor and creates
            // a new combined draft intent.
            self.markCommentDraftContextChanged()
            self.updateCommentInputHeight()
            self.updateCommentSendButton()
        }
    }

    private static func retireConfirmedCommentDraft(_ attempt: BearyCommentSendAttempt) -> Bool {
        retireConfirmedCommentDraft(entryID: attempt.entryID, rawText: attempt.rawText, stamp: attempt.draftStamp,
                                   version: attempt.versions.text, owner: attempt.access.owner)
    }

    private static func retireConfirmedCommentDraft(entryID: String, rawText: String, stamp: BearyCommentDraftStamp,
                                                    version: UUID, owner: BearyDiaryLock.MutationIdentity) -> Bool {
        guard owner.active else { return false }
        if let live = BearyCommentProcessSends.pages[entryID]?.value,
           live.viewIfLoaded?.window != nil,
           live.commentDraftStamp == stamp,
           live.commentInputTextView.markedTextRange != nil { return false }
        return BearyLocalClearDurableState.withLocalMutation(owner.clear) {
            guard owner.active else { return false }
            let defaults = UserDefaults.standard
            let key = "beary.commentDraft." + entryID
            let revisionKey = "beary.commentInputReceipt.revision." + BearyCrypto.sha256Hex(entryID)
            let current = BearyCommentDraftStamp(text: defaults.string(forKey: key), revision: defaults.string(forKey: revisionKey))
            guard stamp.stillOwns(current, rawText: rawText, version: version) else { return false }
            defaults.removeObject(forKey: key)
            defaults.set(UUID().uuidString, forKey: revisionKey)
            return true
        } ?? false
    }

    /// 评论区显隐与加载：仅作者本人可见；别人不拉数据、整区隐藏不占位。
    /// 切片 3 本地化：读本地 store 即时渲染，游客（-1 桶）与只留
    /// 本机篇同样可用（本地存、外发过滤）；登录态且篇目曾在服务端
    /// （非 localOrigin）且未整篇迁完时，单篇拉旧服务端评论
    /// fallback 显示并迁移。加载键含看者 id，账号切换后同一篇重拉。
    func updateCommentsSection() {
        guard isAuthor, let entryId = entry.id, !entryId.isEmpty else {
            comments = []
            legacyComments = []
            commentsLoadedKey = nil
            commentProjectionProof = nil
            commentsLoadFailed = false
            renderComments()
            BearyMotion.setHidden(true, on: commentsSectionStack)
            BearyMotion.setHidden(true, on: commentSectionDividerView)
            BearyMotion.setHidden(true, on: commentReplyBar)
            commentKeyboardInset = 0
            commentReplyBarBottomConstraint?.constant = 0
            applyCommentBottomInsets()
            return
        }
        BearyMotion.setHidden(false, on: commentsSectionStack)
        BearyMotion.setHidden(false, on: commentSectionDividerView)
        BearyMotion.setHidden(false, on: commentReplyBar)
        // 刚登录时游客评论先并入账号桶再读，不等同步腿跑到才显示。
        if BearyCommentLocal.accountId > 0 {
            _ = BearyProfileAssetsStore.adoptGuestCommentsIfNeeded(
                accountId: BearyCommentLocal.accountId)
        }
        let viewerId = BearyCommentLocal.accountId
        let loadKey = entryId + "|" + String(viewerId)
        if commentsLoadedKey != loadKey {
            commentsLoadedKey = loadKey
            legacyComments = []
            commentsLoadFailed = false
        }
        reloadLocalComments(entryId: entryId)
        renderComments()
        applyCommentBottomInsets()
    }

    /// 本地评论重读＋旧 fallback 去重（已映射的旧行不再显示，
    /// 本地行已接替）。同步到达／迁移进度／本地增删后都走这里。
    func reloadLocalComments(entryId: String) {
        let owner = BearyBookmarkStore.currentOwner()
        let accountId = owner.accountId
        if commentProjectionProof?.owner != owner || commentProjectionProof?.entryId != entryId
            || !BearyLocalClearDurableState.acceptsLocalMutation(commentProjectionProof?.clear) {
            legacyComments = []
        }
        guard isAuthor, entry.id == entryId else {
            comments = []
            legacyComments = []
            commentProjectionProof = nil
            commentsLoadFailed = false
            return
        }
        let proof = CommentProjectionProof(owner: owner, entryId: entryId)
        let projection = BearyProfileAssetsStore.detailCommentRead(entryId: entryId, accountId: accountId)
        guard owner == BearyBookmarkStore.currentOwner(), isAuthor, entry.id == entryId else {
            comments = []
            legacyComments = []
            commentProjectionProof = nil
            commentsLoadFailed = false
            return
        }
        comments = projection.records
        commentProjectionProof = proof
        commentsLoadFailed = !projection.isComplete
        if accountId > 0, !legacyComments.isEmpty {
            let mapping = BearyProfileAssetsStore.commentMigrationMapping(accountId: accountId)
            legacyComments.removeAll { mapping[String($0.id)] != nil }
        }
    }

    /// profile-assets 记录／字节变化：评论可能刚同步到（或图字节
    /// 刚到、占位可换真图），重读本地并渲染；渲染签名幂等，
    /// 无变化不重建行。
    @objc func handleProfileAssetsChanged() {
        guard isAuthor, let entryId = entry.id, !entryId.isEmpty else {
            updateCommentsSection()
            return
        }
        reloadLocalComments(entryId: entryId)
        renderComments()
    }

    /// 文末评论行：旧评论与无锚直写就是评论、留文末评论区，不迁移
    /// 成批注；段下批注已插进正文不重复列，唯锚点失效的批注降级
    /// 到这里并留原句引用。旧到新排序。
    var hasCurrentCommentProjection: Bool {
        guard isAuthor, let proof = commentProjectionProof else { return false }
        return proof.entryId == entry.id && proof.owner == BearyBookmarkStore.currentOwner()
    }

    private var commentPlacement: BearyCommentPlacement {
        BearyCommentPlacement(
            records: comments,
            appliedRanges: annotationLayoutItems.map { ($0.uuid, $0.annotationRange) },
            appliedTextLength: bodyLabel.isHidden ? nil : bodyLabel.attributedText?.length)
    }

    private var commentDisplayItems: [BearyCommentDisplayItem] {
        guard hasCurrentCommentProjection else { return [] }
        return commentDisplayItems(placement: commentPlacement,
                                   baseText: detailBodyAttributedText(entry.content ?? "").string)
    }

    private func commentDisplayItems(placement commentPlacement: BearyCommentPlacement,
                                     baseText: String) -> [BearyCommentDisplayItem] {
        guard hasCurrentCommentProjection,
              BearyLocalClearDurableState.acceptsLocalMutation(commentProjectionProof?.clear) else { return [] }
        var items = commentPlacement.footerRecords.map { record -> BearyCommentDisplayItem in
            // Suppress a footer row only when its annotation is present in
            // the applied body. A resolved but unplaced note keeps its quote.
            let quote = record.anchor.flatMap { anchor -> String? in
                if record.imageHash == nil { return anchor.selectedText }
                return anchor.resolve(in: baseText) == nil ? anchor.selectedText : nil
            }
            return BearyCommentDisplayItem(
                key: record.uuid, content: record.content,
                createdAt: record.createdAt, imageHash: record.imageHash,
                legacyNote: nil, quote: quote)
        }
        items += legacyComments.filter { $0.content.nonBlank != nil || $0.imageKey.nonBlank != nil || $0.imageUrl.nonBlank != nil }.map {
            BearyCommentDisplayItem(
                key: "legacy-\($0.id)", content: $0.content,
                createdAt: Int64($0.createdAt), imageHash: nil, legacyNote: $0)
        }
        return items.sorted { a, b in
            if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
            return a.key < b.key
        }
    }

    /// polish-p2-15: signature of everything a row renders; equal means reuse.
    private func commentRowSignature(item: BearyCommentDisplayItem) -> String {
        let local = commentLocalImages[item.key].map { String(describing: ObjectIdentifier($0)) } ?? ""
        // 本地图字节到没到进签名：同步到达后行重建、占位换真图。
        let hashPart = item.imageHash.map {
            $0 + (BearyProfileAssetsStore.hasAssetData(forHash: $0) ? "|1" : "|0")
        } ?? ""
        // Signed URLs rotate per fetch; with a key they do not change the image.
        let legacy = item.legacyNote
        let urlPart = legacy.map {
            ($0.imageKey?.isEmpty ?? true) ? ($0.imageUrl ?? "") + ($0.thumbUrl ?? "") : ($0.imageKey ?? "")
        } ?? ""
        return [item.content, item.quote ?? "", String(item.createdAt), hashPart, urlPart, local,
                entry.diaryTimeZone.identifier, traitCollection.preferredContentSizeCategory.rawValue,
                String(traitCollection.userInterfaceStyle.rawValue)].joined(separator: "\u{1}")
    }

    func renderComments() {
        renderComments(immediateCommentKey: nil)
    }

    private func renderComments(immediateCommentKey: String?) {
        // Body-only and trait updates can run after the projected owner
        // retires. Refresh from a current authorized entry before publishing.
        if !BearyLocalClearDurableState.acceptsLocalMutation(commentProjectionProof?.clear) {
            commentProjectionProof = nil
        }
        if !hasCurrentCommentProjection, isAuthor, let id = entry.id, !id.isEmpty {
            reloadLocalComments(entryId: id)
        }
        if !hasCurrentCommentProjection
            || !BearyLocalClearDurableState.acceptsLocalMutation(commentProjectionProof?.clear) {
            comments = []
            legacyComments = []
            commentProjectionProof = nil
        }
        // Commit the inline body before deriving which records remain in
        // the footer. Both surfaces now use the same actual placement.
        refreshBodyAnnotations()
        // polish-p2-15: reuse rows by key when signature unchanged; only
        // added/changed rows are built, removed rows leave the stack.
        // Snapshot the actual applied ranges once for both rows and the empty state.
        let commentPlacement = self.commentPlacement
        let items = commentDisplayItems(placement: commentPlacement, baseText: annotationBaseText)
        commentRowKeys = items.map { $0.key }
        var existing: [String: BearyCommentRowView] = [:]
        for view in commentsListStack.arrangedSubviews {
            if let row = view as? BearyCommentRowView, existing[row.commentKey] == nil {
                existing[row.commentKey] = row
            }
        }
        var desired: [UIView] = []
        var used: Set<ObjectIdentifier> = []
        for (index, item) in items.enumerated() {
            if let row = existing[item.key], row.signature == commentRowSignature(item: item),
               !used.contains(ObjectIdentifier(row)) {
                desired.append(row)
                used.insert(ObjectIdentifier(row))
            } else {
                desired.append(makeCommentRow(item: item, index: index))
            }
        }
        let desiredIds = Set(desired.map { ObjectIdentifier($0) })
        for view in commentsListStack.arrangedSubviews where !desiredIds.contains(ObjectIdentifier(view)) {
            // 删行淡出＋收高同钟（旧写法直接摘行、下方行瞬跳）；
            // 已在淡出中的行不重播，等其完成回调摘除。撤销重加时
            // desired 含该行、走下方复位，完成回调凭 commentRowKeys
            // 认出已回来而不摘。
            if BearyMotion.animated(true), view.window != nil, !view.isHidden {
                view.isUserInteractionEnabled = false
                let rowView = view as? BearyCommentRowView
                let rowKey = rowView?.commentKey
                rowView?.deleteFadeGeneration += 1
                let fadeGeneration = rowView?.deleteFadeGeneration ?? 0
                UIView.animate(withDuration: BearyMotion.normal, delay: 0,
                               options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction],
                               animations: {
                    view.alpha = 0
                    view.isHidden = true
                    self.commentsListStack.layoutIfNeeded()
                }, completion: { [weak self] _ in
                    guard let self = self else { return }
                    if let rowView = rowView, rowView.deleteFadeGeneration != fadeGeneration {
                        return
                    }
                    if let rowKey = rowKey, self.commentRowKeys.contains(rowKey), !view.isHidden {
                        view.alpha = 1
                        view.isUserInteractionEnabled = true
                        return
                    }
                    self.commentsListStack.removeArrangedSubview(view)
                    view.removeFromSuperview()
                })
            } else if view.isHidden, view.alpha < 1 {
                // 淡出在途且仍不在 desired：完成回调负责摘除。
                continue
            } else {
                commentsListStack.removeArrangedSubview(view)
                view.removeFromSuperview()
            }
        }
        // 撤销把淡出中的行加回来：复位可见与透明度，不等完成回调。
        for row in desired where row.isHidden && row.alpha < 1 {
            (row as? BearyCommentRowView)?.deleteFadeGeneration += 1
            row.layer.removeAllAnimations()
            row.isHidden = false
            row.alpha = 1
            row.isUserInteractionEnabled = true
        }
        let preexistingIds = Set(commentsListStack.arrangedSubviews.map { ObjectIdentifier($0) })
        for (index, row) in desired.enumerated() {
            if index < commentsListStack.arrangedSubviews.count,
               commentsListStack.arrangedSubviews[index] === row {
                continue
            }
            commentsListStack.insertArrangedSubview(row, at: index)
            let arrivesWithFlight = immediateCommentKey != nil
                && (row as? BearyCommentRowView)?.commentKey == immediateCommentKey
            if !preexistingIds.contains(ObjectIdentifier(row)), !arrivesWithFlight {
                BearyLabelFade.fadeIn(row, duration: BearyMotion.normal)
            }
        }
        // 删除钮／配图 tag 回填当前下标（复用行位置可能已变）。
        for (index, view) in desired.enumerated() {
            guard let row = view as? BearyCommentRowView else { continue }
            row.deleteButton?.tag = index
            row.commentImageView?.tag = index
            row.commentTimeLabel?.tag = index
        }
        BearyMotion.setHidden(items.isEmpty, on: commentsListStack, animated: immediateCommentKey == nil)
        // 全部是段下批注时文末无行：不显评论空态误读，
        // 标题与输入栏保留（评论区定版保留）。
        BearyMotion.setHidden(
            !items.isEmpty || commentsLoadFailed || !hasCurrentCommentProjection
                || !commentPlacement.inlineIDs.isEmpty,
            on: commentsEmptyView, animated: immediateCommentKey == nil)
        commentsEmptyView.refreshFloatingAnimation()
        BearyMotion.setHidden(!commentsLoadFailed, on: commentsRetryButton)
        commentsRetryButton.isEnabled = !commentsLoading
    }

    @objc func commentsRetryTapped() {
        guard let entryId = entry.id else { return }
        commentsLoadFailed = false
        reloadLocalComments(entryId: entryId)
        renderComments()
    }

    /// 旧评论配图 URL：优先服务端回包的签名链接（image_url／thumb_url，23–24 小时有效），
    /// 低数据模式／离线时优先 thumb，否则优先原图。无签名链接时退回 key 现算
    ///（BearyImageURLs.imageURL，同日记图口径）。本地评论图走哈希伪 URL。
    private func commentImageURL(for item: BearyCommentDisplayItem) -> URL? {
        if let hash = item.imageHash {
            return BearyCommentLocal.imageURL(hash: hash)
        }
        guard let note = item.legacyNote else { return nil }
        if BearyConnectivity.isConstrained || BearyConnectivity.isOffline {
            if let thumb = note.thumbUrl, let url = URL(string: thumb) { return url }
            if let full = note.imageUrl, let url = URL(string: full) { return url }
        } else {
            if let full = note.imageUrl, let url = URL(string: full) { return url }
            if let thumb = note.thumbUrl, let url = URL(string: thumb) { return url }
        }
        guard let key = note.imageKey, !key.isEmpty else { return nil }
        return BearyImageURLs.imageURL(key: key, thumb: BearyImageLoader.shared.shouldUseThumbnailOnly(forKey: key))
    }

    fileprivate func makeCommentRow(item: BearyCommentDisplayItem, index: Int) -> UIView {
        let row = BearyCommentRowView()
        row.commentKey = item.key
        row.signature = commentRowSignature(item: item)
        row.axis = .horizontal
        row.spacing = BearySpace.sm
        row.alignment = .top
        let textStack = UIStackView()
        textStack.axis = .vertical
        textStack.spacing = BearySpace.xs
        textStack.alignment = .fill
        // 评论行原样保留（正文墨色＋下方灰色时间）；唯锚点失效降级
        // 的批注用段下同款（原句引用＋橙色时间＋灰色内容）以示区别。
        let contentLabel = UILabel()
        // 评论变轻（2026-12-15 Li 定）：正文字小一号 17→15
        // （secondaryFont，动态字号跟随），日期小字 15→13。
        contentLabel.font = BearyDynamicType.secondaryFont()
        contentLabel.adjustsFontForContentSizeCategory = true
        contentLabel.textColor = BearyColors.ink
        contentLabel.numberOfLines = 0
        if let quote = item.quote, !quote.isEmpty {
            let annotationFont = BearyDynamicType.secondaryFont()
            let commentParagraph = NSMutableParagraphStyle()
            commentParagraph.lineSpacing = BearyDynamicType.bodyLineSpacing(for: annotationFont)
            commentParagraph.lineBreakMode = .byWordWrapping
            let rowText = NSMutableAttributedString(
                string: "\u{201C}" + quote + "\u{201D}\n",
                attributes: [
                    .font: annotationFont,
                    .foregroundColor: BearyColors.deepOrangeText,
                    .paragraphStyle: commentParagraph,
                ])
            rowText.append(NSAttributedString(
                string: annotationTimeString(createdAtMs: item.createdAt) + " ",
                attributes: [
                    .font: annotationFont,
                    .foregroundColor: BearyColors.deepOrangeText,
                    .paragraphStyle: commentParagraph,
                ]))
            rowText.append(NSAttributedString(
                string: item.content,
                attributes: [
                    .font: annotationFont,
                    .foregroundColor: BearyColors.gray,
                    .paragraphStyle: commentParagraph,
                ]))
            contentLabel.attributedText = rowText
        } else {
            contentLabel.font = BearyDynamicType.secondaryFont()
            contentLabel.textColor = BearyColors.ink
            let commentParagraph = NSMutableParagraphStyle()
            commentParagraph.lineHeightMultiple = BearyDynamicType.bodyLineHeightMultiple
            contentLabel.attributedText = NSAttributedString(string: item.content, attributes: [
                .font: BearyDynamicType.secondaryFont(),
                .foregroundColor: BearyColors.ink,
                .paragraphStyle: commentParagraph,
            ])
        }
        let timeLabel = UILabel()
        timeLabel.font = BearyDynamicType.captionFont()
        timeLabel.adjustsFontForContentSizeCategory = true
        timeLabel.textColor = BearyColors.gray
        timeLabel.text = BearyLocalizedDate.slashDateTimeString(from: Date(millisecondsSince1970: item.createdAt), timeZone: entry.diaryTimeZone)
        timeLabel.isHidden = item.quote != nil || item.createdAt <= 0
        textStack.addArrangedSubview(contentLabel)
        // 配图（2026-12-09 Li 定）：单张，日记图片条同款——模糊占位＋淡入
        // （bearyFeedLoadImage blurUp）、失败亮重试钮；本地评论图走
        // 哈希伪 URL，加载器拦截只读本机，未同步模糊占位不亮重试、
        // 文本照常显示；乐观行先画本地原图；旧 fallback 行走签名链接。
        let hasImage = item.imageHash != nil || commentImageURL(for: item) != nil
        if hasImage || commentLocalImages[item.key] != nil {
            let imageView = BearyCommentImageView()
            imageView.translatesAutoresizingMaskIntoConstraints = false
            imageView.contentMode = .scaleAspectFit
            imageView.clipsToBounds = true
            imageView.layer.cornerRadius = BearyCorners.single
            imageView.isUserInteractionEnabled = true
            imageView.tag = index
            imageView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(commentAttachedImageTapped(_:))))
            imageView.onActivate = { [weak self, weak imageView] in
                self?.openCommentImage(item: item, imageView: imageView)
            }
            let imageRow = UIView()
            imageRow.addSubview(imageView)
            imageView.setContentHuggingPriority(.defaultHigh, for: .horizontal)
            imageView.setContentHuggingPriority(.defaultHigh, for: .vertical)
            imageView.setContentCompressionResistancePriority(UILayoutPriority(999), for: .vertical)
            NSLayoutConstraint.activate([
                imageView.leadingAnchor.constraint(equalTo: imageRow.leadingAnchor),
                imageView.trailingAnchor.constraint(lessThanOrEqualTo: imageRow.trailingAnchor),
                imageView.topAnchor.constraint(equalTo: imageRow.topAnchor),
                imageView.bottomAnchor.constraint(equalTo: imageRow.bottomAnchor),
            ])
            textStack.addArrangedSubview(imageRow)
            row.commentImageView = imageView
            var commentRetryButton: UIView?
            if let localImage = commentLocalImages[item.key] {
                imageView.image = localImage
            } else if let url = commentImageURL(for: item) {
                let retryButton = bearyFeedRetryButton(target: self, action: #selector(commentImageRetryTapped(_:)))
                commentRetryButton = retryButton
                imageView.addSubview(retryButton)
                NSLayoutConstraint.activate([
                    retryButton.centerXAnchor.constraint(equalTo: imageView.centerXAnchor),
                    retryButton.centerYAnchor.constraint(equalTo: imageView.centerYAnchor),
                ])
                bearyFeedLoadImage(into: imageView, url: url, retryButton: retryButton, blurUp: !(BearyConnectivity.isConstrained || BearyConnectivity.isOffline))
            }
            imageView.configureAccessibility(retryButton: commentRetryButton)
        }
        textStack.addArrangedSubview(timeLabel)
        let deleteButton = BearyHit44Button(type: .custom)
        deleteButton.setImage(BearyFeedIconCache.image(named: "icon_trash", pointSize: 20), for: .normal)
        deleteButton.tintColor = BearyColors.destructiveText
        // 删除钮读屏名不读 [mood:]/[gif:] 记号原文，先净化再截 30 字。
        let commentSummary = BearyText.accessibilityPlainText(item.content.trimmed)
        deleteButton.accessibilityLabel = commentSummary.isEmpty
            ? NSLocalizedString("detail.comments.delete", comment: "")
            : String(format: NSLocalizedString("detail.comments.delete_accessibility_label", comment: ""), String(commentSummary.prefix(30)))
        deleteButton.tag = index
        deleteButton.addTarget(self, action: #selector(commentDeleteButtonTapped(_:)), for: .touchUpInside)
        deleteButton.bearyAddPressFeedback()
        NSLayoutConstraint.activate([
            deleteButton.widthAnchor.constraint(equalToConstant: 24),
            deleteButton.heightAnchor.constraint(equalToConstant: 24),
        ])
        row.deleteButton = deleteButton
        // 红桶不常显（2026-12-15 Li 定）：默认藏起不占位；左滑
        // 露出、长按直接进删除确认，VoiceOver 走自定义动作。
        // 动作挂恒可见的内容行：时间行在降级批注（quote）与无时间
        // （createdAt<=0）两分支隐藏，挂它动作会随隐藏不可达；
        // 纯图评论内容行为空串仍是可见元素，动作照样可达。删除仍走
        // 确认 sheet＋撤销 toast，数据口径不变。
        deleteButton.isHidden = true
        row.commentTextStack = textStack
        row.addArrangedSubview(textStack)
        row.addArrangedSubview(deleteButton)
        row.isUserInteractionEnabled = true
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(commentRowLongPressed(_:)))
        row.addGestureRecognizer(longPress)
        let swipe = UIPanGestureRecognizer(target: self, action: #selector(commentRowSwiped(_:)))
        swipe.name = "commentSwipe"
        swipe.delegate = self
        row.addGestureRecognizer(swipe)
        timeLabel.isAccessibilityElement = true
        contentLabel.isAccessibilityElement = true
        let commentKey = item.key
        contentLabel.accessibilityCustomActions = [
            UIAccessibilityCustomAction(
                name: NSLocalizedString("detail.comments.delete", comment: "")
            ) { [weak self] _ in
                guard let self = self else { return false }
                self.confirmDeleteComment(key: commentKey)
                return true
            }
        ]
        timeLabel.tag = index
        row.commentTimeLabel = timeLabel
        row.commentContentLabel = contentLabel
        return row
    }

    /// 评论行长按：进删除确认（与左滑露出红桶点按同路）。
    @objc func commentRowLongPressed(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began,
              let row = gesture.view as? BearyCommentRowView else { return }
        confirmDeleteComment(key: row.commentKey)
    }

    /// 评论行左滑：1:1 跟手露出红桶（右滑收回）；只认横向主导的
    /// 拖动，纵向滚动不抢（delegate 方向判定见下）。松手按距离
    /// （过半）或速度（快甩）判定，落位弹簧带松手初速度。
    @objc func commentRowSwiped(_ gesture: UIPanGestureRecognizer) {
        guard let row = gesture.view as? BearyCommentRowView,
              let deleteButton = row.deleteButton,
              let textStack = row.commentTextStack else { return }
        let revealWidth = (deleteButton.bounds.width > 0 ? deleteButton.bounds.width : 24) + row.spacing
        let translation = gesture.translation(in: row.superview ?? row)
        switch gesture.state {
        case .began:
            // 落位弹簧未跑完又抓：整行偏移、正文宽、红桶透明度都以
            // 呈现值为基线接续。落位动画同时驱动子视图的 frame 与
            // 红桶 alpha，只停整行会让子视图继续朝终位跑、与新拖
            // 打架，故抓取时递归停掉全部子视图动画，再按呈现值
            // 锁正文宽布局，画面停在手指抓到的那一帧继续跟手。
            let presentedTx = row.layer.presentation()?.transform.m41 ?? row.transform.tx
            let presentedTextWidth = textStack.layer.presentation()?.bounds.width ?? textStack.bounds.width
            let presentedAlpha: CGFloat
            let childAnimationKeys = (deleteButton.layer.animationKeys() ?? [])
                + (textStack.layer.animationKeys() ?? [])
            let settleInFlight = childAnimationKeys.contains {
                $0 == "opacity" || $0.hasPrefix("position") || $0.hasPrefix("bounds")
            }
            if settleInFlight, let deletePresentation = deleteButton.layer.presentation() {
                presentedAlpha = CGFloat(deletePresentation.opacity).clampedToUnit
            } else if deleteButton.isHidden {
                presentedAlpha = presentedTx > 0
                    ? (1 - presentedTx / revealWidth).clampedToUnit
                    : (-presentedTx / revealWidth).clampedToUnit
            } else {
                presentedAlpha = presentedTx > 0
                    ? (1 - presentedTx / revealWidth).clampedToUnit
                    : 1
            }
            row.layer.removeAllAnimations()
            var pendingSubviews = row.subviews
            while let subview = pendingSubviews.popLast() {
                subview.layer.removeAllAnimations()
                pendingSubviews.append(contentsOf: subview.subviews)
            }
            row.swipeStartOffset = presentedTx
            row.swipeStartAlpha = presentedAlpha
            row.swipeWasRevealed = !deleteButton.isHidden
            row.transform = CGAffineTransform(translationX: presentedTx, y: 0)
            // 锁呈现正文宽再亮红桶：静止隐藏时红桶溢出右缘随行
            // 跟入，落位中途抓取时正文停在呈现宽，两者都不跳版；
            // 松手落位时解约束，布局弹簧从呈现宽续跑到终宽。
            row.swipeTextWidthConstraint?.isActive = false
            row.swipeTextWidthConstraint = nil
            let lockWidth = presentedTextWidth > 0 ? presentedTextWidth : textStack.bounds.width
            if lockWidth > 0 {
                let widthConstraint = textStack.widthAnchor.constraint(equalToConstant: lockWidth)
                widthConstraint.isActive = true
                row.swipeTextWidthConstraint = widthConstraint
            }
            deleteButton.isHidden = false
            deleteButton.alpha = presentedAlpha
            row.layoutIfNeeded()
        case .changed:
            let rawOffset = row.swipeStartOffset + translation.x
            let offset: CGFloat
            if row.swipeStartOffset > 0 || (row.swipeWasRevealed && row.swipeStartOffset >= 0) {
                offset = min(max(rawOffset, 0), revealWidth)
            } else {
                offset = min(max(rawOffset, -revealWidth), 0)
            }
            // alpha 从抓取呈现值起随位移增减：静止起手与旧公式
            // 等值，落位中途抓取时首帧不跳到公式值。
            deleteButton.alpha = (row.swipeStartAlpha - (offset - row.swipeStartOffset) / revealWidth).clampedToUnit
            row.transform = CGAffineTransform(translationX: offset, y: 0)
        case .ended, .cancelled, .failed:
            let rawOffset = row.swipeStartOffset + translation.x
            let offset = min(max(rawOffset, -revealWidth), revealWidth)
            let velocityX = gesture.velocity(in: row.superview ?? row).x
            let reveal: Bool
            if gesture.state != .ended {
                reveal = row.swipeWasRevealed && row.swipeStartOffset >= 0
            } else if velocityX < -500 {
                reveal = true
            } else if velocityX > 500 {
                reveal = false
            } else if offset <= -revealWidth / 2 {
                reveal = true
            } else if offset >= revealWidth / 2 {
                reveal = false
            } else {
                reveal = row.swipeWasRevealed && row.swipeStartOffset >= 0
            }
            let springVelocity = BearySheetDrag.restoreSpringVelocity(velocity: velocityX, offset: offset)
            let settle = {
                row.swipeTextWidthConstraint?.isActive = false
                row.swipeTextWidthConstraint = nil
                deleteButton.isHidden = !reveal
                deleteButton.alpha = reveal ? 1 : 0
                row.transform = .identity
                self.view.layoutIfNeeded()
            }
            if UIAccessibility.isReduceMotionEnabled || view.window == nil {
                settle()
                deleteButton.alpha = 1
            } else {
                UIView.animate(withDuration: BearyMotion.normal, delay: 0,
                               usingSpringWithDamping: BearyMotion.springDamping,
                               initialSpringVelocity: springVelocity,
                               options: [.beginFromCurrentState, .allowUserInteraction],
                               animations: settle, completion: { finished in
                    // 中途被抓停动画时 completion 以 finished=false
                    // 回调，此时 alpha 已由新拖接管，不许写回 1 打架。
                    if finished {
                        deleteButton.alpha = 1
                    }
                })
            }
        default:
            break
        }
    }

    /// 左滑露出的红桶点按：同样先进删除确认。
    @objc func commentDeleteButtonTapped(_ sender: UIButton) {
        guard let row = sender.superview as? BearyCommentRowView,
              row.deleteButton === sender else { return }
        confirmDeleteComment(key: row.commentKey)
    }

    /// 删除确认（2026-12-15 Li 定长按／左滑出删除＋确认）：确认后
    /// 走既有删除逻辑（本地墓碑＋撤销 toast），取消不动数据。
    func confirmDeleteComment(key: String) {
        let owner = BearyBookmarkStore.currentOwner()
        guard isAuthor, hasCurrentCommentProjection, let entryId = entry.id,
              let clearTicket = BearyLocalClearDurableState.captureLocalMutation(),
              commentDisplayItems.contains(where: { $0.key == key }),
              let selected = comments.first(where: { $0.uuid == key && $0.entryId == entryId }) else { return }
        let summary = selected.content.trimmed
        BearyConfirmSheet.show(
            from: self,
            title: NSLocalizedString("detail.comments.delete", comment: ""),
            message: summary.isEmpty ? nil : summary.truncated(to: 60),
            actions: [
                BearyConfirmSheet.Action(title: NSLocalizedString("detail.comments.delete", comment: ""), style: .destructive) { [weak self] in
                    self?.deleteLocalComment(selected, expectedOwner: owner, clearTicket: clearTicket)
                },
                BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel),
            ]
        )
    }

    /// 发送钮显隐与占位显隐同步切换：发送钮在胶囊内右下，默认隐藏，
    /// 打字或选图才淡入＋轻微放大出现，清空/删图后隐藏。文字右内边距
    /// 恒留钮位，显隐不让文字跳位。占位只跟文字走：只选图没写字仍显示。
    /// polish-p2-12：评论浮栏布局变化走微弹簧过渡（发送钮显隐挤压、
    /// 预览行出入、输入长高同口径）；减动效/未进窗口直设终值。
    func animateCommentBarLayout(_ changes: @escaping () -> Void) {
        // Hand off the offset before a real input-height or preview change,
        // including when a quick second reply wraps during the first flight.
        cancelCommentSendFlight()
        guard !UIAccessibility.isReduceMotionEnabled, view.window != nil else {
            changes()
            view.layoutIfNeeded()
            return
        }
        BearyMotion.springAnimate(duration: BearyMotion.micro, options: [.beginFromCurrentState, .allowUserInteraction], animations: {
            changes()
            self.view.layoutIfNeeded()
        })
    }

    func updateCommentSendButton(animated: Bool = true) {
        let hasText = !(commentInputTextView.text ?? "").trimmed.isEmpty
        let hasImage = commentPendingImage != nil
        BearyCommentProcessSends.retireOrdinaryPendingIfProtected(entry)
        let pending = entry.id.flatMap { BearyCommentProcessSends.failed(entryID: $0) }
        let canSend = hasText || hasImage || (pending.map { !$0.ordinary || entry.isContentExposable } ?? false)
        let sendVisibilityChanged = commentSendButton.isHidden == canSend
        // opt-A13：带图上传在途时发送钮禁用降透明，忙碌态可见、连点无效。
        // 忙碌透明度并入 setHidden 的 baseAlpha 单写手：显隐淡化与忙碌
        // alpha 同走一条动画，不再 animateAlpha 同写竞争（藏时 →0 与 →1 打架）。
        commentSendButton.isEnabled = !commentSending
        BearyMotion.setHidden(!canSend, on: commentSendButton,
                              baseAlpha: commentSending ? 0.4 : 1, animated: animated)
        BearyMotion.setHidden(hasText, on: commentPlaceholderLabel, animated: animated)
        // 减动效/离屏时不能沿用上次隐藏的 0.8 模型值；配置只复位缩放，
        // alpha 和显隐仍由上面的 BearyMotion.setHidden 独占。
        if !animated || !BearyMotion.animated(true) || view.window == nil {
            UIView.performWithoutAnimation {
                commentSendButton.layer.removeAnimation(forKey: "transform")
                commentSendButton.transform = .identity
            }
            return
        }
        if sendVisibilityChanged {
            if canSend {
                commentSendButton.transform = CGAffineTransform(scaleX: 0.8, y: 0.8)
                BearyMotion.springAnimate(duration: BearyMotion.micro, options: [.beginFromCurrentState, .allowUserInteraction], animations: {
                    self.commentSendButton.transform = .identity
                })
            } else {
                BearyMotion.springAnimate(duration: BearyMotion.micro, options: [.beginFromCurrentState, .allowUserInteraction], animations: {
                    self.commentSendButton.transform = CGAffineTransform(scaleX: 0.8, y: 0.8)
                })
            }
        }
    }

    /// 待发配图预览区显隐：有图时预览区 76 高（上距 12＋缩略图 56＋与
    /// 输入行间距 8），胶囊随之长高；无图时高 0，胶囊回到一行高
    /// （见 buildCommentReplyBar）。条高变了底内边距同步跟。
    func updateCommentImagePreview(animated: Bool = true) {
        let hasImage = commentPendingImage != nil
        let previewVisibilityChanged = commentImagePreviewContainer.isHidden == hasImage
        commentImagePreviewImageView.image = commentPendingImage
        BearyMotion.setHidden(!hasImage, on: commentImagePreviewContainer, animated: animated)
        // 移除钮挂回复条层不在预览区内，显隐须单独同步。
        BearyMotion.setHidden(!hasImage, on: commentImageRemoveButton, animated: animated)
        commentImagePreviewHeightConstraint?.constant = hasImage ? 76 : 0
        if previewVisibilityChanged && animated {
            animateCommentBarLayout {}
            applyCommentBottomInsets()
        }
    }

    /// 输入框高度跟内容走（私信输入框 updateInputTextViewHeight 同款口径）：
    /// 空态一行 50，随输入长高，到 5 行封顶后框内滚动（isScrollEnabled 已开）。
    /// 只在高度变化时改约束，避免布局往复；长高时若已滑到底，offset 同量跟进、
    /// 最后一行评论钉在原地（不在底部时不碰 offset，阅读位置保留）。
    /// 框高变化后重算滚动区底内边距，最后一行不被条盖住。
    func updateCommentInputHeight(animated: Bool = true) {
        // 字号变了（Dynamic Type）先刷新上下内边距与占位顶距，再量高。
        let verticalPad = commentInputVerticalPad
        if commentInputTextView.textContainerInset.top != verticalPad || commentInputTextView.textContainerInset.bottom != verticalPad {
            commentInputTextView.textContainerInset = UIEdgeInsets(top: verticalPad, left: commentInputTextLeftInset, bottom: verticalPad, right: commentInputTextRightInset)
            commentPlaceholderTopConstraint?.constant = verticalPad
        }
        let width = commentInputTextView.bounds.width
        guard width > 0 else { return }
        let font = commentInputTextView.font ?? BearyDynamicType.fieldFont()
        let insets = commentInputTextView.textContainerInset.top + commentInputTextView.textContainerInset.bottom
        let minHeight = Self.commentInputSingleLineHeight
        let maxHeight = font.lineHeight * 5 + insets
        let fitting = commentInputTextView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let height = min(max(fitting, minHeight), maxHeight)
        guard let constraint = commentInputHeightConstraint, constraint.constant != height else { return }
        let delta = height - constraint.constant
        let maxOffsetBefore = max(0, scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.bottom)
        let atBottom = scrollView.contentOffset.y >= maxOffsetBefore - 1
        constraint.constant = height
        guard animated else { return } // The send receipt settles layout and insets together.
        // polish-p2-12：长高走微弹簧；底内边距与贴底 offset 同动画块落位，
        // 最后一行不跳。减动效直设终值（animateCommentBarLayout 内门控）。
        animateCommentBarLayout {
            // 底内边距按条高增量同步（动画中 bounds 仍是旧帧，
            // applyCommentBottomInsets 读实测高会滞后一拍）。
            if !self.commentReplyBar.isHidden {
                self.scrollView.contentInset.bottom += delta
                self.scrollView.verticalScrollIndicatorInsets.bottom += delta
            }
            if atBottom {
                self.scrollView.contentOffset.y += delta
            }
        }
    }

    @objc func commentSendTapped() {
        guard !commentSending else { return }
        guard let entryId = entry.id, let failed = BearyCommentProcessSends.failed(entryID: entryId),
              let pending = failed.pending else { sendComment(); return }
        guard isAuthor, bookmarkEntryOwner == BearyBookmarkStore.currentOwner(),
              failed.retained, (!failed.ordinary || entry.isContentExposable),
              BearyDiaryLock.CommentAccess(entry) != nil else { return }
        let currentKey = commentDraftStamp.map { BearyCommentProcessSends.key(entryID: entryId, stamp: $0) }
        let hasCurrent = (!(commentInputTextView.text ?? "").trimmed.isEmpty || commentPendingImage != nil)
            && currentKey != pending.processKey
        // Present the same native sheet only for genuine failed sends.
        var actions: [BearyConfirmSheet.Action] = [
            .init(title: NSLocalizedString("detail.comments.retry_previous", comment: ""), handler: { [weak self] in
                self?.retryFailedComment(pending)
            })
        ]
        if hasCurrent {
            actions.append(.init(title: NSLocalizedString("detail.comments.send", comment: ""), handler: { [weak self] in
                guard let self, failed.retained, (!failed.ordinary || self.entry.isContentExposable), self.entry.id == entryId,
                      self.viewIfLoaded?.window != nil else { return }
                self.sendComment()
            }))
        }
        actions.append(.init(title: NSLocalizedString("detail.comments.discard_pending", comment: ""), style: .destructive, handler: { [weak self] in
            guard failed.retained, let receipt = BearyCommentProcessSends.lookup(pending.processKey),
                  receipt.token == pending.token, receipt.state == .failed else { return }
            BearyCommentProcessSends.receipts.removeValue(forKey: pending.processKey)
            self?.updateCommentSendButton()
        }))
        actions.append(.init(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel))
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("detail.comments.pending_title", comment: ""),
                               message: nil, actions: actions)
    }

    private func retryFailedComment(_ pending: BearyCommentSendAttempt) {
        guard !commentSending, entry.id == pending.entryID, isAuthor,
              bookmarkEntryOwner == BearyBookmarkStore.currentOwner(), viewIfLoaded?.window != nil,
              let failed = BearyCommentProcessSends.lookup(pending.processKey),
              failed.token == pending.token, failed.state == .failed,
              (!failed.ordinary || entry.isContentExposable),
              let access = BearyDiaryLock.CommentAccess(entry),
              pending.anchor == nil || access.original.updatedAt == pending.access.original.updatedAt else { return }
        let identity = BearyCommentRetryIdentity(page: commentPresentation, versions: pending.versions,
            uuid: failed.identity.uuid, createdAt: failed.identity.createdAt,
            preparedImageHash: failed.identity.preparedImageHash)
        let attempt = BearyCommentSendAttempt(access: access, page: commentPresentation, versions: pending.versions,
            entryID: pending.entryID, rawText: pending.rawText, image: pending.image, anchor: pending.anchor,
            draftText: pending.draftStamp.text, draftRevision: pending.draftStamp.revision, identity: identity,
            sourceEntry: pending.sourceEntry)
        startCommentSend(attempt)
    }

    /// 发送（切片 3 本地化）：有图时沿现行压缩口径（长边 1600
    /// JPEG）压图、字节先落持久目录验哈希、后建本地记录；落盘
    /// 失败只 toast、文字与待发图都留在条里可重试。
    /// 纯图评论（没写字只有图）也放行，content 为空串。游客与
    /// 只留本机篇同样本地可发（只留本机外发时过滤，不出本机）。
    func sendComment() {
        guard !commentSending, isAuthor, bookmarkEntryOwner == BearyBookmarkStore.currentOwner(),
              let entryId = entry.id, !entryId.isEmpty, commentInputTextView.markedTextRange == nil,
              let access = BearyDiaryLock.CommentAccess(entry) else { return }
        guard commentDraftContextReady else { promptCommentDraftRefresh(); return }
        let rawText = commentInputTextView.text ?? ""
        let text = rawText.trimmed
        guard !text.isEmpty || commentPendingImage != nil else { return }
        cancelCommentPicker()
        let versions = commentInputVersions
        let page = commentPresentation
        let defaults = UserDefaults.standard
        let currentStamp = BearyCommentDraftStamp(text: commentDraftKey.flatMap { defaults.string(forKey: $0) },
            revision: commentDraftRevisionKey.flatMap { defaults.string(forKey: $0) })
        let stamp = commentDraftStamp ?? currentStamp
        let processKey = BearyCommentProcessSends.key(entryID: entryId, stamp: stamp)
        let prior = BearyCommentProcessSends.lookup(processKey)
        let identity = BearyCommentRetryIdentity(page: page, versions: versions,
                                                uuid: UUID().uuidString, createdAt: Int64(Date.nowMs))
        if let prior {
            guard !prior.ordinary || entry.isContentExposable else { return }
            if prior.state == .sending { return }
            if prior.state == .confirmed {
                let newImage = commentPendingImage != nil
                    && (prior.identity.page != page || prior.identity.versions.image != versions.image || !prior.hadImage)
                let newAnchor = pendingAnnotationAnchor != nil
                    && (prior.identity.page != page || prior.identity.versions.anchor != versions.anchor || !prior.hadAnchor)
                if newImage || newAnchor {
                    markCommentDraftContextChanged()
                    promptCommentDraftRefresh()
                    return
                }
                // A detail page restored this exact intent before the old ACK
                // retired its disk stamp. Do not send it again.
                if stamp.stillOwns(stamp, rawText: rawText, version: versions.text),
                   currentStamp != stamp || Self.retireConfirmedCommentDraft(entryID: entryId,
                    rawText: rawText, stamp: stamp, version: versions.text, owner: access.owner) {
                    commentInputTextView.text = ""
                    let freshDisk = BearyCommentDraftStamp(text: commentDraftKey.flatMap { defaults.string(forKey: $0) },
                       revision: commentDraftRevisionKey.flatMap { defaults.string(forKey: $0) })
                    let empty = BearyCommentDraftStamp.afterRetirement(freshDisk)
                    commentInputVersions.text = empty.version
                    commentDraftContextReady = empty.stamp == freshDisk
                    commentApplyingSendReceipt = true
                    if prior.identity.page == page && prior.identity.versions.image == versions.image {
                        commentPendingImage = nil
                    }
                    if pendingAnnotationAnchor != nil, prior.identity.page == page,
                       prior.identity.versions.anchor == versions.anchor { clearPendingAnnotation() }
                    commentApplyingSendReceipt = false
                    commentDraftStamp = empty.stamp
                    updateCommentImagePreview()
                    updateCommentSendButton()
                    updateCommentInputHeight()
                }
                return
            }
            // An existing failed UUID belongs only to its frozen A.
            // Retry is handled by the previous-send action, never by
            // combining that UUID/hash with the current B components.
            if let pending = prior.pending {
                BearyToast.show(in: view, message: NSLocalizedString("detail.comments.pending_title", comment: ""),
                                actionTitle: NSLocalizedString("detail.comments.retry_previous", comment: "")) { [weak self] in
                    self?.retryFailedComment(pending)
                }
            }
            return
        }
        let attempt = BearyCommentSendAttempt(access: access, page: page, versions: versions,
            entryID: entryId, rawText: rawText, image: commentPendingImage, anchor: pendingAnnotationAnchor,
            draftText: stamp.text, draftRevision: stamp.revision, identity: identity)
        startCommentSend(attempt)
    }

    private func startCommentSend(_ attempt: BearyCommentSendAttempt) {
        guard !commentSending, attempt.access.current, entry.id == attempt.entryID else { return }
        let access = attempt.access
        let frozenIdentity = attempt.identity
        let entryId = attempt.entryID
        let text = attempt.rawText.trimmed
        BearyCommentProcessSends.receipts[attempt.processKey] = .init(owner: access.owner, identity: frozenIdentity,
            hadImage: attempt.image != nil || frozenIdentity.preparedImageHash != nil, hadAnchor: attempt.anchor != nil,
            ordinary: attempt.sourceEntry.isContentExposable, state: .sending, token: attempt.token, pending: attempt)
        commentSendAttempt = attempt
        commentSending = true
        updateCommentSendButton()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let sourceCurrent = access.current && BearyEntrySyncStore.matchesCommentSource(attempt.sourceEntry,
                accountId: access.owner.accountId, source: access.source)
            var imageHash: String?
            var imageFailed = false
            if sourceCurrent, (attempt.image != nil || frozenIdentity.preparedImageHash != nil), access.current {
                if let preparedHash = frozenIdentity.preparedImageHash {
                    // Reuse the already verified bytes. A fresh JPEG encode
                    // is not guaranteed byte-identical for the same image.
                    imageHash = BearyLocalClearDurableState.withLocalMutation(access.owner.clear) { () -> String? in
                        guard access.current, let data = BearyProfileAssetsStore.assetData(forHash: preparedHash),
                              access.current,
                              BearyProfileAssetsStore.storeAssetData(data, expectedHash: preparedHash)
                        else { return nil }
                        return preparedHash
                    } ?? nil
                } else if let image = attempt.image {
                    imageHash = BearyImagePrep.jpegData(image).flatMap { data in
                        BearyLocalClearDurableState.withLocalMutation(access.owner.clear) { () -> String? in
                            guard access.current else { return nil }
                            return BearyProfileAssetsStore.storeAssetData(data.data)
                        } ?? nil
                    }
                }
                imageFailed = imageHash == nil
            }
            var record: BearyCommentSyncRecord?
            if sourceCurrent, !imageFailed, access.current,
               BearyEntrySyncStore.matchesCommentSource(attempt.sourceEntry, accountId: access.owner.accountId,
                                                        source: access.source) {
                let expected = BearyCommentSyncRecord(uuid: frozenIdentity.uuid, entryId: entryId, content: text,
                    imageHash: imageHash, createdAt: frozenIdentity.createdAt, deleted: false, anchor: attempt.anchor)
                record = BearyProfileAssetsStore.commitConfirmedUIComment(expected, accountId: access.owner.accountId,
                    clearTicket: access.owner.clear, isAuthorized: { access.current })
            }
            let confirmed = record
            let failedImage = imageFailed
            let verifiedHash = imageHash
            DispatchQueue.main.async {
                let ownsResult = BearyCommentProcessSends.finish(attempt, confirmed: confirmed != nil, verifiedHash: verifiedHash)
                // No late callback can clear a different disk stamp; IME on
                // the still-live original page must also retain its input.
                let composing = self?.commentSendAttempt === attempt
                    && self?.commentInputTextView.markedTextRange != nil
                let retired = ownsResult && confirmed != nil && !composing
                    && Self.retireConfirmedCommentDraft(attempt)
                self?.finishCommentSend(attempt, record: confirmed, imageFailed: failedImage, draftRetired: retired)
                if ownsResult, let live = BearyCommentProcessSends.pages[entryId]?.value, live !== self,
                   live.viewIfLoaded?.window != nil, live.isAuthor,
                   live.bookmarkEntryOwner == BearyBookmarkStore.currentOwner(),
                   BearyDiaryLock.CommentAccess(live.entry) != nil {
                    live.updateCommentSendButton()
                }
                if ownsResult, confirmed != nil, access.owner.active, !attempt.sourceEntry.isDeviceOnly {
                    BearyEntrySync.shared.kickProfileAssetsForCurrentUser()
                }
            }
        }
    }

    /// An ACK retires only its own presentation. Never restore captured
    /// input over live text, and clear only components still owned by it.
    private func finishCommentSend(_ attempt: BearyCommentSendAttempt,
                                   record: BearyCommentSyncRecord?, imageFailed: Bool, draftRetired: Bool) {
        guard commentSendAttempt === attempt else { return }
        commentSendAttempt = nil
        commentSending = false
        guard commentPresentation == attempt.page, entry.id == attempt.entryID,
              bookmarkEntryOwner == BearyBookmarkStore.currentOwner(), isAuthor,
              attempt.access.current, viewIfLoaded?.window != nil else {
            updateCommentSendButton()
            return
        }
        guard let record else {
            BearyToast.show(in: view, message: imageFailed
                ? NSLocalizedString("detail.comments.image_upload_failed", comment: "")
                : NSLocalizedString("common.operation_failed_retry", comment: ""),
                actionTitle: NSLocalizedString("detail.comments.retry_previous", comment: "")) { [weak self] in
                    self?.retryFailedComment(attempt)
                }
            updateCommentSendButton()
            return
        }
        let text = attempt.rawText.trimmed
        let localImage = attempt.image
        let anchor = attempt.anchor
        let entryId = attempt.entryID
        let versions = commentInputVersions
        let defaults = UserDefaults.standard
        let currentStamp = BearyCommentDraftStamp(text: commentDraftKey.flatMap { defaults.string(forKey: $0) },
            revision: commentDraftRevisionKey.flatMap { defaults.string(forKey: $0) })
        let sameDraft = draftRetired
        let clearText = attempt.versions.clearsText(current: versions,
            sameText: (commentInputTextView.text ?? "") == attempt.rawText,
            markedText: commentInputTextView.markedTextRange != nil, sameDraft: sameDraft)
        let clearImage = attempt.versions.clearsImage(current: versions)
            && commentPendingImage === attempt.image && pendingAnnotationAnchor == attempt.anchor
        let settlesFooter = anchor == nil && clearText && clearImage
        let flightStartFrame = settlesFooter
            ? commentCapsuleBackgroundView.convert(commentCapsuleBackgroundView.bounds, to: view)
            : .zero
        if settlesFooter { cancelCommentSendFlight() }
        if clearText {
            commentInputTextView.text = ""
            let empty = BearyCommentDraftStamp.afterRetirement(currentStamp)
            commentInputVersions.text = empty.version
            commentDraftStamp = empty.stamp
            commentDraftContextReady = empty.stamp == currentStamp
        }
        commentApplyingSendReceipt = true
        if clearImage { commentPendingImage = nil }
        if clearText && anchor != nil && versions.anchor == attempt.versions.anchor && pendingAnnotationAnchor == anchor { clearPendingAnnotation() }
        commentApplyingSendReceipt = false
        // A complete ordinary footer receipt settles input state before the flight;
        // no independent input-height spring, opacity transition or offset writer.
        updateCommentImagePreview(animated: !settlesFooter)
        updateCommentSendButton(animated: !settlesFooter)
        updateCommentInputHeight(animated: !settlesFooter)
        BearyHaptics.publishSuccess()
        BearySoundPlayer.play(.publishSuccess)
        if let localImage {
            commentLocalImages[record.uuid] = localImage
            // 本地图只供乐观行首帧：下一轮渲染起改走哈希伪 URL
            // 读本机字节，不长期占内存（签名变化触发行重建）。
            DispatchQueue.main.async { [weak self] in
                self?.commentLocalImages.removeValue(forKey: record.uuid)
            }
        }
        reloadLocalComments(entryId: entryId)
        renderComments(immediateCommentKey: settlesFooter ? record.uuid : nil)
        if settlesFooter {
            UIView.performWithoutAnimation {
                view.layoutIfNeeded()
                applyCommentBottomInsets()
            }
        }
        // 段下批注留在锚定段落处看线落下；文末直写走发送动效：
        // 文字+小图收成卡片从胶囊升到评论区末尾落定，页面同步上滚；
        // 减动效/找不到新行时退回整行淡入＋滚到底。
        if anchor == nil && clearText && clearImage {
            let row = commentsListStack.arrangedSubviews
                .compactMap { $0 as? BearyCommentRowView }
                .first { $0.commentKey == record.uuid }
            if BearyMotion.animated(true), view.window != nil, let row = row,
               flightStartFrame.height > 0 {
                let page = attempt.page
                let original = attempt.sourceEntry
                animateCommentSendFlight(text: text, image: localImage,
                                         startFrame: flightStartFrame, row: row, stillCurrent: { [weak self] in
                    guard let self = self else { return false }
                    return self.commentPresentation == page && self.entry.id == entryId &&
                        self.isAuthor && !self.isBeingDismissed &&
                        self.entry.isFaceLocked == original.isFaceLocked &&
                        self.entry.isArchived == original.isArchived &&
                        self.entry.isDeviceOnly == original.isDeviceOnly
                })
            } else {
                scrollCommentsToBottom()
            }
        }
    }

    @objc func commentImageTapped() {
        guard !commentSending, pendingAnnotationAnchor == nil, isAuthor,
              bookmarkEntryOwner == BearyBookmarkStore.currentOwner(),
              let access = BearyDiaryLock.CommentAccess(entry) else { return }
        cancelCommentPicker()
        commentPickerAccess = access
        var config = PHPickerConfiguration()
        config.selectionLimit = 1
        config.filter = .images
        config.selection = .ordered
        let picker = PHPickerViewController(configuration: config)
        activeCommentPicker = picker
        picker.delegate = self
        view.endEditing(true)
        present(picker, animated: BearyMotion.animated(true))
    }

    @objc func commentImageRemoveTapped() {
        guard !commentSending else { return }
        commentPendingImage = nil
        markCommentDraftContextChanged()
        updateCommentImagePreview()
        updateCommentSendButton()
    }

    @objc func commentImageRetryTapped(_ sender: BearyFeedRetryButton) {
        bearyFeedPerformRetry(sender)
    }

    @objc func commentAttachedImageTapped(_ gesture: UITapGestureRecognizer) {
        guard let imageView = gesture.view as? BearyCommentImageView else { return }
        // 图内重试钮可见时，点在钮上只重试、不开灯箱。
        let location = gesture.location(in: imageView)
        if imageView.subviews.contains(where: { $0 is UIControl && !$0.isHidden && $0.frame.contains(location) }) { return }
        let items = commentDisplayItems
        guard items.indices.contains(imageView.tag) else { return }
        openCommentImage(item: items[imageView.tag], imageView: imageView)
    }

    /// 评论配图开灯箱（点按手势与 VoiceOver 双击共用）：本地图走
    /// 哈希 key 灯箱（加载器只读本机），旧 fallback 走服务端 key，
    /// 都没有时用已加载图走本地图模式；关闭后焦点回配图。
    fileprivate func openCommentImage(item: BearyCommentDisplayItem, imageView: UIImageView?) {
        let originFrame = imageView.map { $0.convert($0.bounds, to: nil) }
        if let hash = item.imageHash {
            presentImageViewer(imageKeys: [hash], startIndex: 0, thumbnail: imageView?.image, originFrame: originFrame) { viewer in
                viewer.focusReturnElement = imageView
            }
        } else if let key = item.legacyNote?.imageKey, !key.isEmpty {
            presentImageViewer(imageKeys: [key], startIndex: 0, thumbnail: imageView?.image, originFrame: originFrame) { viewer in
                viewer.focusReturnElement = imageView
            }
        } else if let image = commentLocalImages[item.key] ?? imageView?.image {
            presentImageViewer(startIndex: 0, localImages: [image], thumbnail: image, originFrame: originFrame) { viewer in
                viewer.focusReturnElement = imageView
            }
        }
    }

    /// 墓碑外发延迟：撤销 toast 动作档 4 秒、VoiceOver 8 秒，
    /// 9 秒后踢腿足够覆盖窗口；连续删除只保留最后一次待办
    /// （一轮腿带全部墓碑）。只留本机篇墓碑本就不外发，照踢无害
    /// （外发集已过滤），不另设门。
    private func scheduleCommentDeleteKick() {
        commentDeleteKickWorkItem?.cancel()
        let workItem = DispatchWorkItem {
            BearyEntrySync.shared.kickProfileAssetsForCurrentUser()
        }
        commentDeleteKickWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 9, execute: workItem)
    }

    /// polish-p2-16：新评论落行后滚到底，最后一行露在回复条上方；
    /// 减动效时直落终值不动画。
    private func scrollCommentsToBottom() {
        view.layoutIfNeeded()
        let bottomOffset = max(0, scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.bottom)
        guard !scrollView.isDragging, !scrollView.isDecelerating, !scrollView.isTracking else { return }
        scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: bottomOffset), animated: BearyMotion.animated(true))
    }

    /// 发送动效（2026-12-16 Li 点头预览）：文字+小图收成一张卡，从胶囊
    /// 位置升到评论区末尾新行处落定，约 0.45 秒轻回弹，页面同步上滚
    /// 让位，键盘不动；卡片底/影同步淡出，新行已在原地。
    private func animateCommentSendFlight(text: String, image: UIImage?,
                                          startFrame: CGRect, row: UIView, stillCurrent: @escaping () -> Bool) {
        guard !scrollView.isDragging, !scrollView.isDecelerating, !scrollView.isTracking else { return }
        let card = BearyCommentFlightCard(frame: startFrame.insetBy(dx: BearySpace.lg, dy: BearySpace.sm))
        card.backgroundColor = BearyColors.surface1
        card.layer.cornerRadius = BearyCorners.single
        BearyShadow.applyRaised(to: card.layer, trait: view.traitCollection)
        card.isUserInteractionEnabled = false
        card.accessibilityElementsHidden = true
        var labelX = BearySpace.lg
        if let image = image {
            let thumb = UIImageView(image: image)
            thumb.contentMode = .scaleAspectFit
            thumb.clipsToBounds = true
            thumb.layer.cornerRadius = BearyCorners.single
            thumb.frame = CGRect(x: BearySpace.md, y: BearySpace.md, width: 56, height: 56)
            card.addSubview(thumb)
            labelX = BearySpace.md + 56 + BearySpace.md
        }
        let label = UILabel()
        label.text = text
        label.font = BearyDynamicType.fieldFont()
        label.textColor = BearyColors.ink
        label.numberOfLines = 3
        label.frame = CGRect(x: labelX, y: BearySpace.sm,
                             width: max(0, card.bounds.width - labelX - BearySpace.lg),
                             height: max(0, card.bounds.height - BearySpace.lg))
        label.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        card.addSubview(label)
        view.addSubview(card)
        view.bringSubviewToFront(card)
        // New row is already in its final visible state. The same display
        // clock drives scroll and overlay geometry; the target is the actual
        // row at its current scroll position, not an assumed terminal frame.
        card.begin(in: view, scroll: scrollView, row: row, stillCurrent: stillCurrent)
    }

    func cancelCommentSendFlight() {
        viewIfLoaded?.subviews.compactMap { $0 as? BearyCommentFlightCard }.forEach { $0.cancel() }
    }

    // 回复条跟键盘走（编辑资料页同款口径：只算键盘与滚动区底边的实际遮挡）：
    // 条底约束上抬遮挡高；滚动区底内边距 = 遮挡 + 条高 + 16，滑到底最后一行
    // 评论不被条盖住；键盘弹起时滚到底，让最新一条评论露在条上方。
    @objc func commentKeyboardWillShow(_ note: Notification) {
        guard commentInputTextView.isFirstResponder,
              let value = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue else { return }
        applyCommentKeyboard(note: note, keyboardFrame: view.convert(value.cgRectValue, from: nil))
    }

    @objc func commentKeyboardWillChangeFrame(_ note: Notification) {
        guard commentInputTextView.isFirstResponder,
              let value = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue else { return }
        applyCommentKeyboard(note: note, keyboardFrame: view.convert(value.cgRectValue, from: nil))
    }

    func applyCommentKeyboard(note: Notification, keyboardFrame: CGRect) {
        // 退场冻结同 commentKeyboardWillHide：转场中帧变化不跟随。
        guard !isBeingDismissed else { return }
        let scrollBottom = scrollView.frame.maxY
        let reachesBottom = keyboardFrame.maxY >= scrollBottom && keyboardFrame.minY < scrollBottom
        let newInset = reachesBottom ? max(0, scrollBottom - keyboardFrame.minY) : 0
        // Keyboard may legitimately move; never keep writing an older flight
        // offset over the system's keyboard transition.
        if abs(newInset - commentKeyboardInset) > 0.5 { cancelCommentSendFlight() }
        commentKeyboardInset = newInset
        // 减动效：不做键盘跟随动画（时长归零直达终位，胶囊位置仍正确）。
        let duration = UIAccessibility.isReduceMotionEnabled ? 0 : ((note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? NSNumber)?.doubleValue ?? BearyMotion.normal)
        let curveValue = (note.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? NSNumber)?.intValue ?? UIView.AnimationCurve.easeInOut.rawValue
        let options = UIView.AnimationOptions(rawValue: UInt(curveValue << 16))
        UIView.animate(withDuration: duration, delay: 0, options: [options, .beginFromCurrentState], animations: {
            self.commentReplyBarBottomConstraint?.constant = -self.commentKeyboardInset
            self.view.layoutIfNeeded()
            self.applyCommentBottomInsets()
            // 批注写作时留在锚定段落处，不滚到底。
            if self.pendingAnnotationAnchor == nil, !self.scrollView.isDragging,
               !self.scrollView.isDecelerating, !self.scrollView.isTracking,
               !self.view.subviews.contains(where: { $0 is BearyCommentFlightCard }) {
                let bottomOffset = max(0, self.scrollView.contentSize.height - self.scrollView.bounds.height + self.scrollView.contentInset.bottom)
                self.scrollView.setContentOffset(CGPoint(x: 0, y: bottomOffset), animated: false)
            }
        })
    }

    @objc func commentKeyboardWillHide(_ note: Notification) {
        cancelCommentSendFlight()
        // 没写字就收键盘＝放弃这次批注，下次直写不误挂锚点。
        if pendingAnnotationAnchor != nil,
           (commentInputTextView.text ?? "").trimmed.isEmpty {
            clearPendingAnnotation()
        }
        // 动效叠加修复（2026-12-21，冻结口径）：退场中冻结回复条
        // 键盘跟随——条随整页右移、键盘独自下滑，不走斜线；
        // 交互退场取消时完成回调再落回无键盘终值。
        if isBeingDismissed {
            transitionCoordinator?.animate(alongsideTransition: nil) { [weak self] context in
                guard let self = self, context.isCancelled else { return }
                self.commentKeyboardInset = 0
                UIView.animate(withDuration: BearyMotion.normal, delay: 0,
                               options: [.curveEaseOut, .beginFromCurrentState]) {
                    self.commentReplyBarBottomConstraint?.constant = 0
                    self.view.layoutIfNeeded()
                    self.applyCommentBottomInsets()
                }
            }
            return
        }
        commentKeyboardInset = 0
        // 减动效：不做键盘跟随动画（时长归零直达终位，胶囊位置仍正确）。
        let duration = UIAccessibility.isReduceMotionEnabled ? 0 : ((note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? NSNumber)?.doubleValue ?? BearyMotion.normal)
        let curveValue = (note.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? NSNumber)?.intValue ?? UIView.AnimationCurve.easeInOut.rawValue
        let options = UIView.AnimationOptions(rawValue: UInt(curveValue << 16))
        UIView.animate(withDuration: duration, delay: 0, options: [options, .beginFromCurrentState], animations: {
            self.commentReplyBarBottomConstraint?.constant = 0
            self.view.layoutIfNeeded()
            self.applyCommentBottomInsets()
        })
    }

    /// 滚动区底内边距唯一写点：键盘遮挡 + 回复条高 + 16（条可见时）。
    func applyCommentBottomInsets() {
        let barReserve: CGFloat = commentReplyBar.isHidden ? 0 : commentReplyBarHeight + BearySpace.md
        let total = commentKeyboardInset + barReserve
        scrollView.contentInset.bottom = total
        scrollView.verticalScrollIndicatorInsets.bottom = total
    }
}

/// One short-lived card drives its own geometry and the matching list offset.
private final class BearyCommentFlightCard: UIView {
    private weak var host: UIView?
    private weak var scroll: UIScrollView?
    private weak var row: UIView?
    private var stillCurrent: (() -> Bool)?
    private var link: CADisplayLink?
    private var startedAt: CFTimeInterval = 0
    private var source: CGRect = .zero
    private var initialOffset: CGPoint = .zero

    func begin(in host: UIView, scroll: UIScrollView, row: UIView, stillCurrent: @escaping () -> Bool) {
        self.host = host
        self.scroll = scroll
        self.row = row
        self.stillCurrent = stillCurrent
        source = frame
        initialOffset = scroll.contentOffset
        startedAt = CACurrentMediaTime()
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        self.link = link
        scroll.panGestureRecognizer.addTarget(self, action: #selector(panned(_:)))
        for name in [UIApplication.willResignActiveNotification, BearyAPI.authEpochDidChange,
                     BearyLocalClearDurableState.didBeginNotification, BearyDiaryLock.revealClearedNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(privacyChanged(_:)), name: name, object: nil)
        }
        link.add(to: .main, forMode: .common)
    }

    @objc nonisolated private func privacyChanged(_ notification: Notification) {
        // The notifications are emitted on UI paths; be defensive for a
        // background emitter without retaining a retired detail page.
        if Thread.isMainThread { MainActor.assumeIsolated { cancel() } }
        else { DispatchQueue.main.async { [weak self] in self?.cancel() } }
    }

    @objc private func panned(_ recognizer: UIPanGestureRecognizer) {
        if recognizer.state == .began || recognizer.state == .changed { cancel() }
    }

    @objc private func tick(_ clock: CADisplayLink) {
        guard let host = host, let scroll = scroll, let row = row,
              host.window != nil, row.window === host.window, !row.isHidden,
              UIApplication.shared.applicationState == .active,
              !UIAccessibility.isReduceMotionEnabled, stillCurrent?() == true,
              !scroll.isDragging, !scroll.isDecelerating, !scroll.isTracking else {
            cancel()
            return
        }
        let t = CGFloat(min(1, max(0, (clock.timestamp - startedAt) / 0.45)))
        let remaining = 1 - t
        let progress = 1 - remaining * remaining * remaining
        // A slight spring-like overshoot of the decorative card; scroll
        // remains monotonic and both tracks share the same 450ms clock.
        let cardProgress = progress + 0.025 * sin(.pi * t)
        let bottom = max(0, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
        // This method is the only flight scroll writer; user's pan cancels the
        // link before the next frame and is never disabled or replaced.
        scroll.setContentOffset(CGPoint(x: initialOffset.x, y: initialOffset.y + (bottom - initialOffset.y) * progress), animated: false)
        let target = row.convert(row.bounds, to: host).insetBy(dx: -BearySpace.md, dy: -BearySpace.sm)
        frame = CGRect(x: source.minX + (target.minX - source.minX) * cardProgress,
                       y: source.minY + (target.minY - source.minY) * cardProgress,
                       width: source.width + (target.width - source.width) * cardProgress,
                       height: source.height + (target.height - source.height) * cardProgress)
        alpha = remaining
        if t >= 1 { cancel() }
    }

    func cancel() {
        link?.invalidate()
        link = nil
        NotificationCenter.default.removeObserver(self)
        scroll?.panGestureRecognizer.removeTarget(self, action: #selector(panned(_:)))
        stillCurrent = nil
        if superview != nil { removeFromSuperview() }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil && link != nil { cancel() }
    }
}

// MARK: - 批注（新增功能，评论保留文末）

/// 一条段下批注的版面凭据：选中范围／批注行范围／所在段范围均为
/// 插入批注行后的正文坐标，覆盖层据此取 rect 画手绘线。
struct BearyAnnotationLayoutItem {
    var uuid: String
    var selectedRange: NSRange
    var annotationRange: NSRange
    var paragraphRange: NSRange
    var lane: Int
    var seedText: String
}

/// 正文只读可选中文本框：长按选字走系统菜单（复制／粘贴旁加「批注」，
/// 见 CommentInput 的 editMenuForTextIn）。不滚动（高度随内容，栈内排版）、
/// 无内边距，与原 UILabel 同宽同行距，版面不跳。
final class BearyAnnotationBodyTextView: UITextView {
    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        isEditable = false
        isSelectable = true
        isScrollEnabled = false
        backgroundColor = .clear
        textContainerInset = .zero
        // 形参 textContainer 遮蔽同名属性：裸写 textContainer?. 是对形参
        // （无参构造时为 nil）操作，清零从未生效，正文默认 5pt
        // lineFragmentPadding 让正文整体右移、与标题错列。须写 self.。
        self.textContainer.lineFragmentPadding = 0
        self.textContainer.lineBreakMode = .byWordWrapping
        dataDetectorTypes = []
        tintColor = BearyColors.deepOrangeText
        setContentCompressionResistancePriority(.defaultHigh, for: .vertical)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// 批注手绘线覆盖层：盖在正文上、左右各扩进页边距，不挡触摸。
/// 笔触复用同步缝线画法（BearySyncSeamView.drawHandLine：6pt 步进、
/// sin(dist/14)*0.6 微弯、圆头），叠加批注种子抖动与逐段线宽变化，
/// 小孩手绘的歪扭粗细不均；同条每次一致、不同条不同。
final class BearyAnnotationLineView: UIView {
    weak var textView: UITextView?
    var items: [BearyAnnotationLayoutItem] = [] {
        didSet {
            // No annotations means this transparent, noninteractive overlay
            // has nothing to rasterize, even on a very tall diary.
            if isHidden != items.isEmpty { isHidden = items.isEmpty }
        }
    }
    /// 覆盖层相对正文框的横向扩边（线走页边距不压字）与纵向扩边。
    var sideInset: CGFloat = 14
    /// 纵向扩边须容下段顶横段＋抖动＋线宽：首段段顶线离正文顶
    /// 仅 5pt，扩边太小横段会被覆盖层上沿间歇裁断。
    var topInset: CGFloat = 14

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        isHidden = true
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        setNeedsDisplay()
    }

    /// 字符范围在覆盖层坐标中的首行／末行 rect（正文 inset 为零，
    /// 只补扩边偏移）。
    private func rects(for range: NSRange, in textView: UITextView) -> [CGRect] {
        guard range.length > 0,
              let start = textView.position(
                from: textView.beginningOfDocument, offset: range.location),
              let end = textView.position(from: start, offset: range.length),
              let textRange = textView.textRange(from: start, to: end) else { return [] }
        return textView.selectionRects(for: textRange)
            .map { $0.rect.offsetBy(dx: sideInset, dy: topInset) }
            .filter { $0.width > 0 && $0.height > 0 }
    }

    override func draw(_ rect: CGRect) {
        guard let textView, !items.isEmpty, textView.bounds.width > 0 else { return }
        let textLeft = sideInset
        let textRight = sideInset + textView.bounds.width
        let midX = sideInset + textView.bounds.width / 2
        for item in items {
            let selectedRects = rects(for: item.selectedRange, in: textView)
            let annotationRects = rects(for: item.annotationRange, in: textView)
            let paragraphRects = rects(for: item.paragraphRange, in: textView)
            guard let firstSelected = selectedRects.first,
                  let annotation = annotationRects.first else { continue }
            let union = selectedRects.reduce(firstSelected) { $0.union($1) }
            // 最短路径：选中中心在左半屏线走左侧、右半屏走右侧，
            // 绕段顶与侧边到段下批注行；同段多条车道逐条外移。
            let goesLeft = union.midX <= midX
            // 车道步进 2.5pt、首道离字 4pt，且钳在覆盖层内 7pt
            // 安全边距内：行首／行尾选中时线不贴屏边，多条同段
            // 超出车道宁可贴最外道，也不被屏边裁掉。
            let laneOffset = CGFloat(item.lane) * 2.5
            let laneX = goesLeft
                ? max(7, textLeft - 4 - laneOffset)
                : min(bounds.width - 7, textRight + 4 + laneOffset)
            let paragraphTop = (paragraphRects.first?.minY ?? firstSelected.minY) - 5
            let startX = goesLeft
                ? min(union.maxX, textRight - 2)
                : max(union.minX, textLeft + 2)
            // 终点收进批注行边缘 4pt：底部横段够长，转角才圆得
            // 起来（旧版横段仅约 2pt，必然是直角 L 形）。
            let endX = goesLeft
                ? annotation.minX + 4
                : annotation.maxX - 4
            let points = [
                CGPoint(x: startX, y: paragraphTop),
                CGPoint(x: laneX, y: paragraphTop),
                CGPoint(x: laneX, y: annotation.midY),
                CGPoint(x: endX, y: annotation.midY),
            ]
            drawHandPath(points: points, seedText: item.seedText)
        }
    }

    /// 手绘线：转角先切圆（二次贝塞尔，半径随种子 10~16pt，
    /// 每条不同），再沿曲线每 3pt 采样，垂直方向叠微弯＋种子
    /// 抖动（端点与转角处收小），逐段 stroke 且线宽平滑变化，
    /// 圆头圆角；采样点钳在覆盖层安全边距内不被裁。
    private func drawHandPath(points: [CGPoint], seedText: String) {
        guard points.count > 1 else { return }
        var rng = BearyAnnotationSeededRNG(seedText: seedText)
        // 折线转圆角曲线：每个内拐角退让半径距离起弧。
        var curve: [CGPoint] = [points[0]]
        for index in 1..<points.count {
            let corner = points[index]
            let previous = points[index - 1]
            if index == points.count - 1 {
                curve.append(corner)
                break
            }
            let next = points[index + 1]
            let inLength = hypot(corner.x - previous.x, corner.y - previous.y)
            let outLength = hypot(next.x - corner.x, next.y - corner.y)
            let radius = min(10 + rng.nextUnit() * 6, inLength / 2, outLength / 2)
            guard radius > 1 else {
                curve.append(corner)
                continue
            }
            let arcStart = CGPoint(
                x: corner.x - (corner.x - previous.x) / inLength * radius,
                y: corner.y - (corner.y - previous.y) / inLength * radius)
            let arcEnd = CGPoint(
                x: corner.x + (next.x - corner.x) / outLength * radius,
                y: corner.y + (next.y - corner.y) / outLength * radius)
            curve.append(arcStart)
            let arcSteps = max(3, Int(radius / 3))
            for step in 1..<arcSteps {
                let t = CGFloat(step) / CGFloat(arcSteps)
                let a = (1 - t) * (1 - t)
                let b = 2 * (1 - t) * t
                let c = t * t
                curve.append(CGPoint(
                    x: a * arcStart.x + b * corner.x + c * arcEnd.x,
                    y: a * arcStart.y + b * corner.y + c * arcEnd.y))
            }
            curve.append(arcEnd)
        }
        // 沿曲线采样并叠抖动；总长先算好，抖动在两端收小。
        var lengths: [CGFloat] = []
        var total: CGFloat = 0
        for index in 1..<curve.count {
            let length = hypot(
                curve[index].x - curve[index - 1].x,
                curve[index].y - curve[index - 1].y)
            lengths.append(length)
            total += length
        }
        guard total > 0 else { return }
        var sampled: [CGPoint] = [curve[0]]
        var travelled: CGFloat = 0
        for index in 1..<curve.count {
            let from = curve[index - 1]
            let to = curve[index]
            let length = lengths[index - 1]
            guard length > 0 else { continue }
            let direction = CGPoint(
                x: (to.x - from.x) / length, y: (to.y - from.y) / length)
            let normal = CGPoint(x: -direction.y, y: direction.x)
            var step: CGFloat = 3
            while step < length {
                let dist = travelled + step
                let envelope = min(1, min(dist, total - dist) / 18)
                let wobble = (sin(dist / 14) * 0.6 + rng.nextSigned() * 1.4) * envelope
                sampled.append(clamped(CGPoint(
                    x: from.x + direction.x * step + normal.x * wobble,
                    y: from.y + direction.y * step + normal.y * wobble)))
                step += 3
            }
            travelled += length
            sampled.append(clamped(to))
        }
        BearyColors.deepOrangeText.setStroke()
        var width: CGFloat = 1.9
        for index in 1..<sampled.count {
            width += (1.5 + rng.nextUnit() * 1.1 - width) * 0.35
            let path = UIBezierPath()
            path.lineWidth = width
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.move(to: sampled[index - 1])
            path.addLine(to: sampled[index])
            path.stroke()
        }
    }

    /// 采样点钳进覆盖层安全边距（线宽一半＋余量），不贴边被裁。
    private func clamped(_ point: CGPoint) -> CGPoint {
        CGPoint(
            x: min(max(point.x, 3), max(3, bounds.width - 3)),
            y: min(max(point.y, 3), max(3, bounds.height - 3)))
    }
}

/// 批注种子随机：SplitMix64，种子由批注 uuid＋选中文本哈希，
/// 同一条每次画同一条线，不同条抖动不同。
struct BearyAnnotationSeededRNG {
    private var state: UInt64

    init(seedText: String) {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in seedText.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        state = hash
    }

    mutating func nextUnit() -> CGFloat {
        state = state &+ 0x9e3779b97f4a7c15
        var z = state
        z = (z ^ (z >> 30)) &* 0xbf58476d1ce4e5b9
        z = (z ^ (z >> 27)) &* 0x94d049bb133111eb
        z = z ^ (z >> 31)
        return CGFloat(z % 10000) / 10000
    }

    mutating func nextSigned() -> CGFloat { nextUnit() * 2 - 1 }
}

extension BearyDetailViewController {

    // MARK: - 批注渲染（段下批注＋染色＋手绘线；无锚／失效走文末）

    /// 批注具体时间：同年「12月15日 21:03」、跨年带年份，
    /// 格式随 App 语言档，时区按本篇日记时区。
    func annotationTimeString(createdAtMs: Int64) -> String {
        let date = Date(millisecondsSince1970: createdAtMs)
        var calendar = Calendar.current
        calendar.timeZone = entry.diaryTimeZone
        let sameYear = calendar.component(.year, from: date)
            == calendar.component(.year, from: Date())
        // 日期语言跟 App 语言档，不跟系统（UI133 N45）；中文输出不变。
        let formatter = BearyLocalizedDate.formatter(
            template: sameYear ? "MMMd HH:mm" : "yyyyMMMd HH:mm",
            zhFormat: sameYear ? "M月d日 HH:mm" : "yyyy年M月d日 HH:mm",
            timeZone: entry.diaryTimeZone)
        return formatter.string(from: date)
    }

    /// 一条本地记录是否走段下批注：有锚、无配图、有正文且锚点
    /// 在当前正文里找回得到；其余（旧评论／底部直写／失效／带图）
    /// 走文末评论区。
    func inlineAnnotationRange(
        for record: BearyCommentSyncRecord, baseText: String
    ) -> NSRange? {
        guard let anchor = record.anchor, record.imageHash == nil,
              !record.content.trimmed.isEmpty
        else { return nil }
        return anchor.resolve(in: baseText)
    }

    /// 正文重渲染：基础串＋选中字染品牌橙（深色亮橙／浅色深橙，
    /// deepOrangeText）＋批注行插段下＋手绘线版面凭据。评论加载／
    /// 同步到达／增删／正文变化／深浅切换都走这里，删批注即恢复原色。
    private func displayDiaryBody(_ text: NSAttributedString, excluding annotations: [NSRange] = []) {
        bodyLabel.attributedText = text
        guard let layout = bodyLabel.layoutManager as? BearyFusionLayout else { return }
        let items = BearyFusionRun.units(text.string).filter { run in
            !annotations.contains { NSIntersectionRange(run.range, $0).length > 0 }
        }
        let font = BearyText.effectiveBodyFont(BearyDynamicType.diaryBodyFont(), for: entry.content ?? "")
        layout.display(BearyFusionRun.resolved(items), font: font, dark: traitCollection.userInterfaceStyle == .dark)
    }

    func refreshBodyAnnotations() {
        let author = isAuthor && hasCurrentCommentProjection
            && BearyLocalClearDurableState.acceptsLocalMutation(commentProjectionProof?.clear)
        let signature = BearyAnnotationInputs(
            page: commentPresentation, clear: commentProjectionProof?.clear,
            owner: author ? commentProjectionProof?.owner : nil,
            style: traitCollection.userInterfaceStyle.rawValue,
            category: traitCollection.preferredContentSizeCategory.rawValue,
            legibility: traitCollection.legibilityWeight.rawValue,
            contrast: traitCollection.accessibilityContrast.rawValue,
            indent: BearyEditorPrefs.firstLineIndent, zone: entry.diaryTimeZone.identifier,
            comments: comments)
        let hidden = (entry.content ?? "").isEmpty
        let applied = signature == annotationRenderSignature && bodyLabel.isHidden == hidden
            && annotationAppliedLength != nil && annotationAppliedLength == bodyLabel.attributedText?.length
        // Never extend the shortcut across a lock reveal or hidden presentation.
        guard let base = signature.baseIfNeeded(
            applied: applied, locked: entry.isFaceLocked, visible: !bodyStack.isHidden && !hidden,
            build: { detailBodyAttributedText(entry.content ?? "") }
        ) else { return }
        // The slow path used to validate after constructing the attributed
        // body. Keep that boundary even when an owner retires during a build.
        let publish = author && hasCurrentCommentProjection
            && BearyLocalClearDurableState.acceptsLocalMutation(signature.clear)
            && signature.page == commentPresentation && signature.owner == commentProjectionProof?.owner
        if applied, publish == author, BearyAnnotationInputs.sameText(annotationBaseText, base.string) { return }
        annotationRenderSignature = nil
        defer {
            annotationAppliedLength = bodyLabel.attributedText?.length
            if publish == author { annotationRenderSignature = signature }
        }
        annotationBaseText = base.string
        bodyLabel.isHidden = hidden
        guard publish, !comments.isEmpty, !base.string.isEmpty else {
            displayDiaryBody(base)
            annotationLayoutItems = []
            annotationInsertedRanges = []
            annotationLineOverlay.items = []
            annotationLineOverlay.setNeedsDisplay()
            bodyLabel.accessibilityCustomActions = nil
            return
        }
        let baseText = base.string
        let nsBase = baseText as NSString
        let paragraphs = BearyAnnotationAnchor.paragraphRanges(in: nsBase)

        // 解析全部段下批注并按插入点（锚定段末，跨段取末段）分组；
        // 同段多条按时间堆叠，车道序即组内序。
        struct Resolved {
            var record: BearyCommentSyncRecord
            var range: NSRange
            var insertion: Int
            var paragraph: NSRange
        }
        var resolved: [Resolved] = []
        for record in comments {
            guard let range = inlineAnnotationRange(for: record, baseText: baseText)
            else { continue }
            let lastChar = max(range.location, range.location + range.length - 1)
            let endParagraph = paragraphs.last {
                lastChar >= $0.location && lastChar <= $0.location + $0.length
            } ?? paragraphs[paragraphs.count - 1]
            let startParagraph = paragraphs.first {
                range.location >= $0.location
                    && range.location <= $0.location + $0.length
            } ?? endParagraph
            resolved.append(Resolved(
                record: record, range: range,
                insertion: endParagraph.location + endParagraph.length,
                paragraph: startParagraph))
        }
        guard !resolved.isEmpty else {
            displayDiaryBody(base)
            annotationLayoutItems = []
            annotationInsertedRanges = []
            annotationLineOverlay.items = []
            annotationLineOverlay.setNeedsDisplay()
            bodyLabel.accessibilityCustomActions = nil
            return
        }
        resolved.sort {
            if $0.insertion != $1.insertion { return $0.insertion < $1.insertion }
            if $0.record.createdAt != $1.record.createdAt {
                return $0.record.createdAt < $1.record.createdAt
            }
            return $0.record.uuid < $1.record.uuid
        }

        let mutable = NSMutableAttributedString(attributedString: base)
        // 选中字染色：媒体附件不染色（跨段含内联图时只染文字）。
        for item in resolved {
            var textSubranges: [NSRange] = []
            mutable.enumerateAttribute(
                .attachment, in: item.range, options: []
            ) { value, subrange, _ in
                if value == nil { textSubranges.append(subrange) }
            }
            for subrange in textSubranges {
                mutable.addAttribute(
                    .foregroundColor, value: BearyColors.deepOrangeText,
                    range: subrange)
            }
        }

        // 逐组拼批注行并记录插入长度，插入后坐标统一换算。
        struct LineGroup {
            var insertion: Int
            var lines: [(record: BearyCommentSyncRecord, text: NSAttributedString, lane: Int)] = []
        }
        var groups: [LineGroup] = []
        for item in resolved {
            let lane = groups.last?.insertion == item.insertion
                ? (groups[groups.count - 1].lines.count) : 0
            let line = annotationLineAttributedText(record: item.record, lane: lane)
            if groups.last?.insertion == item.insertion {
                groups[groups.count - 1].lines.append((item.record, line, lane))
            } else {
                groups.append(LineGroup(
                    insertion: item.insertion, lines: [(item.record, line, lane)]))
            }
        }
        var inserted: [(location: Int, length: Int)] = []
        for group in groups.reversed() {
            let block = NSMutableAttributedString()
            for line in group.lines {
                block.append(NSAttributedString(string: "\n"))
                block.append(line.text)
            }
            mutable.insert(block, at: group.insertion)
            inserted.append((group.insertion, block.length))
        }
        inserted.sort { $0.location < $1.location }
        annotationInsertedRanges = inserted.map {
            NSRange(location: $0.location + shift(before: $0.location, inserted: inserted, excludingSelf: true),
                    length: $0.length)
        }
        func finalRange(_ range: NSRange) -> NSRange {
            NSRange(location: range.location + shift(before: range.location, inserted: inserted, excludingSelf: false),
                    length: range.length)
        }

        // 批注行在最终串中的范围：组内逐行累进（每行前一个换行）。
        var annotationRanges: [String: NSRange] = [:]
        for group in groups {
            var cursor = group.insertion
                + shift(before: group.insertion, inserted: inserted, excludingSelf: true)
            for line in group.lines {
                cursor += 1
                annotationRanges[line.record.uuid] = NSRange(
                    location: cursor, length: line.text.length)
                cursor += line.text.length
            }
        }
        var laneByUUID: [String: Int] = [:]
        for group in groups {
            for line in group.lines { laneByUUID[line.record.uuid] = line.lane }
        }
        annotationLayoutItems = resolved.compactMap { item in
            guard let annotationRange = annotationRanges[item.record.uuid]
            else { return nil }
            return BearyAnnotationLayoutItem(
                uuid: item.record.uuid,
                selectedRange: finalRange(item.range),
                annotationRange: annotationRange,
                paragraphRange: finalRange(item.paragraph),
                lane: laneByUUID[item.record.uuid] ?? 0,
                seedText: item.record.uuid + "|" + (item.record.anchor?.selectedText ?? ""))
        }
        displayDiaryBody(mutable, excluding: annotationInsertedRanges)
        annotationLineOverlay.items = annotationLayoutItems
        annotationLineOverlay.setNeedsDisplay()
        // VoiceOver 删除入口：每条段下批注一个自定义动作。
        bodyLabel.accessibilityCustomActions = annotationLayoutItems.map { item in
            let snippet = BearyText.accessibilityPlainText(comments.first { $0.uuid == item.uuid }?
                .anchor?.selectedText
                .replacingOccurrences(of: "\n", with: " ") ?? "")
            return UIAccessibilityCustomAction(
                name: NSLocalizedString("detail.annotation.delete", comment: "")
                    + (snippet.isEmpty ? "" : " - " + String(snippet.prefix(12)))
            ) { [weak self] _ in
                self?.confirmDeleteAnnotation(uuid: item.uuid)
                return true
            }
        }
    }

    /// 插入块对某基础坐标的累计位移。excludingSelf 时不算插入点
    /// 恰等于该坐标的块本身（批注块自身坐标换算用）。
    private func shift(
        before location: Int,
        inserted: [(location: Int, length: Int)],
        excludingSelf: Bool
    ) -> Int {
        inserted.reduce(0) { sum, block in
            let counts = excludingSelf
                ? block.location < location
                : block.location <= location
            return sum + (counts ? block.length : 0)
        }
    }

    /// 批注行：橙色具体时间＋灰色内容，字号次级、车道缩进分层。
    private func annotationLineAttributedText(
        record: BearyCommentSyncRecord, lane: Int
    ) -> NSAttributedString {
        let font = BearyDynamicType.secondaryFont()
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = BearyDynamicType.bodyLineSpacing(for: font)
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.firstLineHeadIndent = CGFloat(lane) * 6
        paragraph.headIndent = CGFloat(lane) * 6
        let line = NSMutableAttributedString(
            string: annotationTimeString(createdAtMs: record.createdAt) + " ",
            attributes: [
                .font: font,
                .foregroundColor: BearyColors.deepOrangeText,
                .paragraphStyle: paragraph,
            ])
        line.append(NSAttributedString(
            string: record.content,
            attributes: [
                .font: font,
                .foregroundColor: BearyColors.gray,
                .paragraphStyle: paragraph,
            ]))
        return line
    }

    /// 覆盖层跟正文框走（左右扩进页边距、顶扩 6pt 容段顶线）。
    func layoutAnnotationLineOverlay() {
        let frame = bodyLabel.bounds.insetBy(
            dx: -annotationLineOverlay.sideInset,
            dy: -annotationLineOverlay.topInset)
        // Content/range updates already invalidate the overlay, as does
        // traitCollectionDidChange. Repeated unrelated layout passes must
        // not redo all three selectionRects queries for every annotation.
        guard annotationLineOverlay.frame != frame else { return }
        annotationLineOverlay.frame = frame
        annotationLineOverlay.setNeedsDisplay()
    }

    /// 选字菜单点「批注」：选中范围（最终串坐标）映射回基础文本
    /// 建锚点，聚焦底部输入框写一句；发送时锚点随记录落盘。
    func beginAnnotation(finalRange: NSRange) {
        var baseLocation = finalRange.location
        for inserted in annotationInsertedRanges where inserted.location < finalRange.location {
            baseLocation -= inserted.length
        }
        let baseRange = NSRange(location: baseLocation, length: finalRange.length)
        guard let anchor = BearyAnnotationAnchor.make(
            text: annotationBaseText, range: baseRange) else { return }
        pendingAnnotationAnchor = anchor
        // 一条输入栏共用：直写是文末评论、选字后写是段下批注。
        // 批注只写一句文字，待发配图先撤下、发图钮暂禁用。
        commentPendingImage = nil
        markCommentDraftContextChanged()
        updateCommentImagePreview()
        updateCommentSendButton()
        commentImageButton.isEnabled = false
        commentImageButton.alpha = 0.3
        let snippet = anchor.selectedText
            .replacingOccurrences(of: "\n", with: " ")
            .trimmed
        commentPlaceholderLabel.text = String(
            format: NSLocalizedString("detail.annotation.pending_placeholder", comment: ""),
            String(snippet.prefix(12)))
        bodyLabel.selectedTextRange = nil
        commentInputTextView.becomeFirstResponder()
    }

    /// 待批注锚点清除（发送完成／键盘收起且没写字）：占位回「写一句……」。
    func clearPendingAnnotation() {
        pendingAnnotationAnchor = nil
        markCommentDraftContextChanged()
        commentImageButton.isEnabled = true
        commentImageButton.alpha = 1
        commentPlaceholderLabel.text = NSLocalizedString(
            "detail.comments.placeholder", comment: "")
    }

    /// 批注删除确认与评论删除同口径：站内底 sheet、红色删除钮，
    /// 说明带批注原文摘要；无底部「取消」，抓手下滑／遮罩点按即取消。
    func confirmDeleteAnnotation(uuid: String) {
        let owner = BearyBookmarkStore.currentOwner()
        guard isAuthor, hasCurrentCommentProjection, let entryId = entry.id,
              let clearTicket = BearyLocalClearDurableState.captureLocalMutation(),
              let record = comments.first(where: { $0.uuid == uuid && $0.entryId == entryId }) else { return }
        let summary = record.content.trimmed
        BearyConfirmSheet.show(
            from: self,
            title: NSLocalizedString("detail.annotation.delete", comment: ""),
            message: summary.isEmpty ? nil : summary.truncated(to: 60),
            actions: [
                BearyConfirmSheet.Action(title: NSLocalizedString("detail.annotation.delete", comment: ""), style: .destructive) { [weak self] in
                    self?.deleteLocalComment(record, expectedOwner: owner, clearTicket: clearTicket)
                },
            ]
        )
    }

    /// 本地批注／评论删除共用：写墓碑立即生效、撤销窗口内恢复、
    /// 同步腿延迟踢（与原文末删除同口径）；重渲染后选中字恢复原色。
    func deleteLocalComment(_ removed: BearyCommentSyncRecord,
                            expectedOwner: BearyBookmarkProjection.Owner,
                            clearTicket: BearyLocalClearDurableState.LocalMutationTicket) {
        let entryId = removed.entryId
        let isAuthorized = { [weak self] in
            guard let self = self else { return false }
            return self.isAuthor && self.hasCurrentCommentProjection && self.entry.id == entryId
                && expectedOwner == BearyBookmarkStore.currentOwner()
                && BearyLocalClearDurableState.acceptsLocalMutation(clearTicket)
        }
        guard isAuthorized() else { return }
        let accountId = expectedOwner.accountId
        let receipt = BearyProfileAssetsStore.removeConfirmedComment(
            removed, accountId: accountId, clearTicket: clearTicket, isAuthorized: isAuthorized)
        guard isAuthorized() else { return }
        guard let receipt else {
            reloadLocalComments(entryId: entryId)
            renderComments()
            BearyToast.show(in: view, message: NSLocalizedString("common.operation_failed_retry", comment: ""))
            return
        }
        reloadLocalComments(entryId: entryId)
        renderComments()
        scheduleCommentDeleteKick()
        BearyToast.show(in: view,
                        message: NSLocalizedString(
                            removed.anchor != nil
                                ? "detail.annotation.deleted"
                                : "detail.comments.deleted", comment: ""),
                        actionTitle: NSLocalizedString("common.undo", comment: "")) { [weak self] in
            guard let self = self, isAuthorized() else { return }
            let restored = BearyProfileAssetsStore.restoreConfirmedComment(receipt, accountId: accountId,
                                                                           isAuthorized: isAuthorized)
            guard isAuthorized() else { return }
            self.reloadLocalComments(entryId: entryId)
            self.renderComments()
            if restored {
                self.scheduleCommentDeleteKick()
            } else {
                BearyToast.show(in: self.view, message: NSLocalizedString("common.operation_failed_retry", comment: ""))
            }
        }
    }
}

// MARK: - PHPickerViewControllerDelegate（评论发图：单张静态图，编辑器选图同款）

extension BearyDetailViewController: PHPickerViewControllerDelegate {
    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        guard picker === activeCommentPicker, let access = commentPickerAccess else {
            picker.dismiss(animated: BearyMotion.animated(true))
            return
        }
        activeCommentPicker = nil
        let page = commentPresentation
        picker.dismiss(animated: BearyMotion.animated(true))
        guard access.current, let result = results.first else { cancelCommentPicker(); return }
        let provider = result.itemProvider
        guard provider.canLoadObject(ofClass: UIImage.self) else {
            cancelCommentPicker()
            BearyToast.show(in: view, message: NSLocalizedString("detail.comments.image_read_failed", comment: ""))
            return
        }
        provider.loadObject(ofClass: UIImage.self) { [weak self] object, _ in
            // No image installation or file writes on this queue.
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let valid = access.current && BearyEntrySyncStore.matchesCommentSource(
                    access.original, accountId: access.owner.accountId, source: access.source)
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.commentPickerAccess === access, self.commentPresentation == page else { return }
                    defer { if self.commentPickerAccess === access { self.cancelCommentPicker() } }
                    guard valid, access.current, !self.commentSending, self.pendingAnnotationAnchor == nil,
                          self.viewIfLoaded?.window != nil, !self.isBeingDismissed, self.isAuthor,
                          self.bookmarkEntryOwner == BearyBookmarkStore.currentOwner() else { return }
                    guard let image = object as? UIImage else {
                        BearyToast.show(in: self.view, message: NSLocalizedString("detail.comments.image_read_failed", comment: ""))
                        return
                    }
                    self.commentPendingImage = image
                    self.markCommentDraftContextChanged()
                    self.updateCommentImagePreview()
                    self.updateCommentSendButton()
                }
            }
        }
    }
}
