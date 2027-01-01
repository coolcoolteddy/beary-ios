// BearyDetailViewController.swift
//
// 日记详情页（批 B，2026-10-30 首页布局重做，单独 PR，不合入、不构建）。
// 全屏页（盖住底栏，fadeRise 进场，与 App 全屏页同款），顶栏只剩左上文字“关闭”；
// 版式骨架照搬首页日记卡片 BearyDiaryCardCell（mode=.feed），唯一有意偏离是
// 标题放开换行（首页单行截断；详情是全文页）与正文全文不折叠（首页折叠钮不出现）。
// 单层内容列（#213 保留）：栏宽 ＜632 时安全区宽−32（竖屏安全区横向 inset 为 0，393 宽即 361pt 不变），栏宽 ≥632 时 600 居中。
// 列内（2026-11-05 日记布局统一，与卡片同一套；2026-12-06 Li 定：
// 详情页头行只留时间一行，不要头像昵称）：@ 行 12 粗体橙 + 13 图标
// 在时间行上方（有 @ 才显）；时间行 13 灰（日期＋时分）；标题 18 粗体
// （放开换行）→正文 17（行距 lineHeight×0.36），标题与正文同左缘、同宽，
// 左右与内容列齐平。
// 引用卡（BearyQuoteCardView，viewer 实时判定）；横向 216 图片条（间距 8、圆角 12、
// 宽按宽高比 0.55–2.22 倍高夹取、无尺寸默认 280、无图高 0）；回应在下方流式 chip 行（BearyEmoteFlowView + 34 虚线 + 钮，
// 仅熊脸 key 显示，服务端数据不动）；篇末一条 2pt 全宽线收尾。
// 右上角 ⋯ 钮 21pt 灰色（28 框、44 热区，挂顶栏、与返回钮同一中心线；
// 头行不再给 ⋯ 留位，正文栈右缩进恒 0）；
// 编辑／删除走长按系统上下文菜单（C6 同款，卡片内无 ⋯ 钮，关闭钮保留）。
// 纵向间距（头行 + 正文栈，2026-11-05 ChatGPT 间距跟进）：@→时间 4、
// 时间→标题 6、头行→正文栈 12、标题→正文 12、正文→图片 14、
// 图片→引用 12、引用→定位 12、定位→回应行 14、
// 正文栈底→底线 16、底线下 24 留白；头行顶：无 @ 行 16、有 @ 行 17。
// 旧详情口径的差异（本批改掉）：心情／天气／@ 不再用 faint 底 chip 行（天气
// 进定位行、@ 独占首行）；操作行不再左置四钮（回应钮删除、收藏去中文标签、
// 分享非公开隐藏时留 21pt 槽位占位）；回应不再用“回应”标题 + “写回应…”实心钮；
// 可见性不再用盒装 pill（锁／地球图标 + pill 行已删，图标即切换钮本身）。
// 不变：失败态（清为无正文居中提示）／占位态（私密占位优先于失败态，拉黑／举报
// 钉死占位）／dwell／引用 viewer 实时判定／回应快连点代次守卫／
// 先行反馈失败回滚＋拒绝动效；未登录只读全文与图片，互动点按走登录门。
// 动画只走 transform／opacity；数字文案只动数字本身（只 setTitle，不重建行）；
// 新交互面禁用 tap 高亮与焦点描边。

import UIKit
import Photos
import QuickLook

final class BearyDetailViewController: UIViewController, QLPreviewControllerDataSource {
    let responsePicker = BearyBearResponse.Picker()
    let responseVaultAccess: BearyDiaryVaultGate.DetailAccess?
    let lockMenu = BearyDiaryLock.LockMenu()


    /// 硬件键盘 ⌘↩ 发送评论（只在评论输入条聚焦时生效，不误发草稿）。
    override var keyCommands: [UIKeyCommand]? {
        [UIKeyCommand(input: "\r", modifierFlags: .command, action: #selector(sendCommentWithKeyboardShortcut))]
    }

    @objc private func sendCommentWithKeyboardShortcut() {
        guard commentInputTextView.isFirstResponder else { return }
        commentSendTapped()
    }

    // MARK: - 回调（容器 SceneDelegate 接线）

    /// 详情关闭后：列表定位回该卡（各页 guarded scroll，只滚已在列表里的 id，绝不插入）。
    var onDismissed: ((String) -> Void)?
    /// 本人菜单：编辑 → 容器先关详情再弹编辑器。
    var onEdit: ((Entry) -> Void)?
    /// 快照预览「恢复到编辑器」→ 容器先关详情再弹编辑器（快照文字预填，手动保存）。
    var onRestoreSnapshotToEditor: ((Entry, BearyEntrySnapshot) -> Void)?
    /// 本人菜单：删除 → 容器先关详情再走确认删除流程。
    var onDelete: ((Entry) -> Void)?
    /// 隐私页变化 → 容器刷新时间线；放进暗格后容器关详情（本篇已离时间线）。
    var onVaultChanged: ((Entry) -> Void)?
    /// 本次隐私 sheet 打开时本篇是否已在暗格（presentVaultSheet 记）：
    /// 容器据此决定关不关详情——新移入才关，已在暗格只改同步范围不关
    /// （关了会把隐私 sheet 一起收掉，pending 副本提示没处看）。
    var vaultSheetOpenedArchived = false
    /// 菜单置顶变化 → 容器刷新时间线置顶模型（置顶区 ↔ 日期分区）。
    var onPinChanged: ((Entry) -> Void)?
    /// 上锁变化 → 容器刷新时间线（上锁不离时间线，只换模糊＋小锁；详情不关页）。
    var onLockChanged: ((Entry, Entry) -> Void)?
    /// 引用卡点按 → 容器先关详情再走 gotoEntry（防 modal 叠 modal）。
    var onQuoteTapped: ((String) -> Void)?
    /// 标签 chip 点按 → 容器走统一标签路由（presentTagPage 自成 modal）。
    var onOpenTag: ((String) -> Void)?
    /// 游客态互动点按 → 容器弹登录提示。
    var onRequireLogin: (() -> Void)?
    /// 两栏右栏内嵌时的关闭路由（2026-12-18）：非 nil 表示本页是
    /// 容器 child 而非 modal，全部 dismiss 改走容器摘除右栏；
    /// modal 呈现时为 nil，dismiss 走系统原路。
    var onCloseRequest: (() -> Void)?

    override func dismiss(animated flag: Bool, completion: (() -> Void)? = nil) {
        responsePicker.leave()
        lockMenu.leave()
        if let onCloseRequest = onCloseRequest {
            onCloseRequest()
            completion?()
        } else {
            super.dismiss(animated: flag, completion: completion)
        }
    }

    // MARK: - 状态

    var entry: Entry {
        didSet {
            if oldValue.id != entry.id || oldValue.updatedAt != entry.updatedAt { paperVoiceAbsentFor = nil }
            lockMenu.leave()
            retireCommentWork()
            editPaper?.checkReveal()
        }
    }
    var editPaper: BearyDetailEditPaper?
    /// 置顶在途去重（同篇重复点按只发一次请求；时间线 pinBusy 同款口径）。
    var pinBusy = false
    /// 内联 GIF 覆盖层（正文＋标题各一）：按 label 实际排版贴动画 GIF；
    /// 详情页滚动出屏后仍播（只按页显隐，不跟滚动），长按 GIF 弹「添加表情」。
    let bodyGIFOverlay = BearyInlineGIFOverlay()
    let titleGIFOverlay = BearyInlineGIFOverlay()
    let bodyMoodOverlay = BearyInlineMoodOverlay()
    let titleMoodOverlay = BearyInlineMoodOverlay()
    /// 本地桶篇：authorId 为本地哨兵 -1 的篇就在本机（游客写的、
    /// 登录并入前留下的），不分登录态都归本机所有。
    var isLocalBucketEntry: Bool {
        entry.authorId == SessionManager.localAccountId
    }

    /// 本地桶命中缓存（entry id → 是否在单桶里）：isAuthor 被评论／
    /// 菜单／附件多处高频读，查盘只做一次；补拉整体替换 entry 后
    /// 由 update(with:) 清缓存重查，防旧 false 钉死。
    var localBucketAuthorCache: [String: Bool] = [:]

    /// 作者身份不快照：登录后按当前账号重算（本人篇的 ⋯ 菜单、
    /// 评论／批注才跟得上新身份）。单桶口径（2026-12-22）：日记
    /// 不认账号、在本地桶里即本人——存量篇 authorId 可能是旧号、
    /// isMine 可能是旧会话的 nil／false，游客／切号下只比账号会把
    /// 评论与 ⋯ 整组藏掉（Li 真机）。占位篇恒非作者；不在本地桶
    /// 的残留篇仍只认 isMine／-1／当前账号，不放行。
    var isAuthor: Bool {
        guard entry.placeholder != true else { return false }
        if entry.isMine == true || isLocalBucketEntry { return true }
        if let authorId = entry.authorId,
           let viewerId = SessionManager.shared.currentUser?.id,
           authorId == viewerId { return true }
        guard let entryId = entry.id, !entryId.isEmpty else { return false }
        if let cached = localBucketAuthorCache[entryId] { return cached }
        let hit = Self.localStoredEntry(
            id: entryId, createdAt: entry.createdAt,
            tzName: entry.tzName, authorId: entry.authorId) != nil
        localBucketAuthorCache[entryId] = hit
        return hit
    }

    /// R22-A1：详情落盘桶——进页时按当时账号钉住，不跟随后来的切号走；
    /// 旧账号回包已由容器复核丢弃，此处再钉一次桶，防写盘时账号已变。
    let snapshotBucket: String
    var navigationThrottle = TapThrottle()
    var lastNavigationAt: Date?
    var lastImageViewerAt: Date?
    /// 回应串行提交器（每次点按都落地、带代次、过期回包丢弃；
    /// 在途点按只记最新意图，回包后按意图补发）。
    let emoteSubmitter = BearyEmoteSerialSubmitter()
    /// 回应是否在途（补拉合并守卫用：有在途请求时护乐观字段）。
    var isEmoteBusy: Bool { emoteSubmitter.isBusy }

    /// 回应点按门（2026-12-06 本地优先收窄）：回应只给自己的日记贴，
    /// 详情页上全是自己的日记——有 id 即可贴，不再按公开／仅好友／互关设门。
    var canPostEmote: Bool {
        !(entry.id ?? "").isEmpty
    }
    var dwellStart: Date?
    var dwellReported = false
    var dismissedFired = false
    var chipKeys: [String] = []
    /// 审计三轮第三批 26：上次 renderEmotes 渲染的排序后签名（key:count:mine 串），
    /// 相等即无变化、直接返回，不重建 chip；nil 表示尚未渲染过一次。
    var renderedEmoteSignature: String?
    /// 详情页重做（2026-10-30 预览定版，Li 点头）：单层内容列，两分支互斥。
    /// 栏宽 ＜632：leading = view 安全区 leading＋16、trailing = view 安全区 trailing−16
    /// （required 等式，宽 = 安全区宽−32；竖屏横向 inset 为 0，393 宽即 361pt 不变），不靠 centerX＋
    /// 不等式护栏、不靠 750 优先级补丁等式，内容内在宽不再反推列宽。
    /// 栏宽 ≥632：宽 600 居中（谓词与编辑器共用）。两组约束只激活一组，切换时在
    /// viewDidLayoutSubviews 里整组开关，状态不变不开关，避免布局循环。
    var columnNarrowLeading: NSLayoutConstraint?
    var columnNarrowTrailing: NSLayoutConstraint?
    var columnWideWidth: NSLayoutConstraint?
    var columnWideCenterX: NSLayoutConstraint?
    var columnIsWide = false

    // MARK: - 视图

    let scrollView: UIScrollView = {
        let scroll = UIScrollView()
        scroll.scrollsToTop = true
        scroll.keyboardDismissMode = .interactive
        return scroll
    }()
    let contentColumnView = UIView()
    /// 头行栈（2026-12-06 Li 定：详情页不要头像昵称）：只放 @ 行、时间行、
    /// 标题；正文一律在下方的 bodyStack 全宽排布。
    /// 头行顶：@ 行藏时 16、显时 17（见 updateDiaryStackSpacing）。
    let headerStack = UIStackView()
    /// 批 B 正文栈：正文、图片条、引用卡、位置行、操作行、
    /// 回应行一律全宽（左右与内容列齐平）。
    let bodyStack = BearyPassThroughStackView()
    var headerStackTopConstraint: NSLayoutConstraint?
    /// 标题行零高约束：标题藏时用 required 把它压到 0 高（卡片 #1443 同款：
    /// 隐藏行仍占约 12pt 高会把头行往下顶）。
    var titleZeroHeightConstraint: NSLayoutConstraint?
    /// 正文栈顶：头行底 + 6（紧贴时间行／标题下方，取规范标题→正文档 6；
    /// 原 16 有标题／14 无标题，见规范 §3；该槽位改动须走规范同步）。
    /// 一条 required ≥ 约束定下限。
    var bodyStackTopFromHeaderConstraint: NSLayoutConstraint?
    // 返回钮：icon_back 图标钮、顶栏高 60（2026-12-17 Li 定与全站统一，
    // 玻璃圆 44 在栏内上下各留 8）；
    // Hit44 扩热区，视觉不动。
    let closeButton = BearyGlassButton.navCircle(type: .custom)
    /// 页标题位常驻日期时间（2026-12-17 Li 定：日期时间挪到页标题，
    /// 进页就显、不等滚动；正文顶部不再重复日期行）。含星期；
    /// 编辑于只进本标签无障碍文案。字号走页标题档 20 bold（2026-12-17
    /// Li 定，与其他页标题同档）；顶栏固定 60 属固定高容器，字体走
    /// cappedFont 封顶 20（样式§11），长日期在左右玻璃圆之间最多缩到
    /// 0.8（约 16pt 仍可读），再长中段截断保日期头与时间尾，
    /// 不压返回／••• 钮。
    /// 无日期或占位／失败态隐藏且不进无障碍树，不挡触摸。
    let topCenterLabel: UILabel = {
        let lb = UILabel()
        lb.translatesAutoresizingMaskIntoConstraints = false
        lb.font = BearyDynamicType.cappedFont(for: UIFont.systemFont(ofSize: 17, weight: .semibold))
        lb.adjustsFontForContentSizeCategory = true
        lb.adjustsFontSizeToFitWidth = true
        lb.minimumScaleFactor = 0.8
        lb.baselineAdjustment = .alignCenters
        lb.textColor = BearyColors.ink
        lb.textAlignment = .center
        lb.numberOfLines = 1
        lb.lineBreakMode = .byTruncatingMiddle
        lb.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        lb.isHidden = true
        lb.isUserInteractionEnabled = false
        lb.isAccessibilityElement = false
        return lb
    }()
    /// @ 行：首页 recipientRow 同款（13 图标 + 12 粗体橙，间距 5）；纯文本展示。
    /// 112 视觉扫查：@ 行文案是“@名”，图标须用 icon_at（编辑器 @ 钮、草稿箱 @ chip、
    /// 消息页 @ 角标同款）；此前误用 icon_mail 信封（系统信件图标），与 @ 语义不符。
    let recipientIconView: UIImageView = BearyIconImageView.make(
        image: BearyFeedIconCache.image(named: "icon_at", pointSize: 13),
        tintColor: BearyColors.ink)
    let recipientLabel: UILabel = {
        let lb = UILabel()
        lb.translatesAutoresizingMaskIntoConstraints = false
        // 113：底数 12 粗体不动，只加 scaledFont + adjusts（#322/#324 同款做法）。
        lb.font = BearyDynamicType.smallBoldFont()
        lb.adjustsFontForContentSizeCategory = true
        lb.textColor = BearyColors.ink
        lb.numberOfLines = 1
        return lb
    }()
    lazy var recipientRow: UIStackView = {
        let st = UIStackView(arrangedSubviews: [recipientIconView, recipientLabel])
        st.translatesAutoresizingMaskIntoConstraints = false
        st.axis = .horizontal
        st.spacing = BearySpace.iconTextGap
        st.alignment = .center
        st.isHidden = true
        return st
    }()
    let weatherImageView: UIImageView = BearyIconImageView.make(isHidden: true)
    /// 天气图标的 15×15 盒：图标在盒内居中；盒与气温标签同在左下角天气行。
    /// （原在作者行 timeLabel 旁做基线对齐，2026-11-10 移入正文区下面的天气行，
    /// 盒改为固定 15 高，不再与 timeLabel 等高。）
    let weatherWrapLabel: UILabel = {
        let lb = UILabel()
        lb.translatesAutoresizingMaskIntoConstraints = false
        lb.font = BearyDynamicType.secondaryFont()
        lb.adjustsFontForContentSizeCategory = true
        lb.isHidden = true
        return lb
    }()
    /// 详情天气动态图标覆盖层（卡片落点行同款；底层静态图作 fallback）。
    var weatherEmoteView: BearyEmoteView?
    /// 详情定位行气温（卡片同款口径：有后端 temperature_c 且有天气类型才显，
    /// 无值隐藏、不留空位；详情此前只显天气图标、气温丢了，卡片/详情不一致）。
    let weatherTempLabel: UILabel = {
        let lb = UILabel()
        lb.translatesAutoresizingMaskIntoConstraints = false
        lb.font = BearyDynamicType.secondaryFont()
        lb.adjustsFontForContentSizeCategory = true
        lb.textColor = BearyColors.gray
        lb.numberOfLines = 1
        lb.isHidden = true
        lb.setContentHuggingPriority(.required, for: .horizontal)
        lb.setContentCompressionResistancePriority(.required, for: .horizontal)
        return lb
    }()
    /// 详情中文天气名（BearyText.weatherNames：晴／多云／阴……；无 key 或查不到
    /// 映射时隐藏、不留空位，与气温同款 13pt 动态字号灰字）。
    let weatherNameLabel: UILabel = {
        let lb = UILabel()
        lb.translatesAutoresizingMaskIntoConstraints = false
        lb.font = BearyDynamicType.secondaryFont()
        lb.adjustsFontForContentSizeCategory = true
        lb.textColor = BearyColors.gray
        lb.numberOfLines = 1
        lb.isHidden = true
        lb.setContentHuggingPriority(.required, for: .horizontal)
        lb.setContentCompressionResistancePriority(.required, for: .horizontal)
        return lb
    }()
    let readingTime: UILabel = {
        let label = UILabel()
        label.font = BearyDynamicType.secondaryFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.gray
        label.isAccessibilityElement = true
        return label
    }()
    let readingMood = UILabel()
    lazy var readingMeta: UIStackView = {
        let space = UIView()
        space.setContentHuggingPriority(UILayoutPriority(1), for: .horizontal)
        let row = UIStackView(arrangedSubviews: [readingTime, weatherGroup, readingMood, space])
        row.spacing = BearySpace.sm
        row.alignment = .center
        return row
    }()

    /// 天气组（图标、天气名、气温，
    /// 仍是独立一组，三个子视图各自显隐、全藏时整组不占位）。
    lazy var weatherGroup: UIStackView = {
        let st = UIStackView(arrangedSubviews: [weatherWrapLabel, weatherNameLabel, weatherTempLabel])
        st.translatesAutoresizingMaskIntoConstraints = false
        st.axis = .horizontal
        st.spacing = BearySpace.tightGap
        st.alignment = .center
        return st
    }()
    /// 右上角 ⋯ 钮：时间线 moreButton 同款图标，帧 44×44、图标居中，
    /// 挂顶栏右上角、与返回钮同一中心线（2026-11-12 Li 定：从作者行挪上来）；
    /// 作者行不再给 ⋯ 留位。套液态玻璃圆与左上返回钮同款
    /// （2026-12-14 Li 定：三点加上液态玻璃圆套着）。
    let moreButton = BearyGlassButton.navCircle(type: .custom)
    /// The fixed top-right marker uses the original cancellation action.
    let bookmarkButton = BearyHit44Button(type: .custom)
    var titleBeforeBookmark: NSLayoutConstraint?
    private var bookmarkProjectionObservation: BearyBookmarkStore.Observation?
    let bookmarkEntryOwner: BearyBookmarkProjection.Owner

    /// 正文只读可选中文本框（批注改版：长按选字加批注）；名沿用
    /// bodyLabel，覆盖层／阅读锚点等引用不改名。
    let bodyLabel: BearyAnnotationBodyTextView = BearyFusionLayout.makeView { BearyAnnotationBodyTextView(frame: .zero, textContainer: $0) }
    let bookPaper = BearyBookPaperView(frame: .zero)
    private var activeBookPaper: BearyBookPaperStyle = .none

    @objc func refreshBookPaperStyle() {
        let owner = BearyBookmarkStore.currentOwner()
        guard owner == bookmarkEntryOwner, entry.isContentExposable, !entry.isSample,
              entry.isMine != false, !BearyDiaryLock.isLockedUnrevealed(entry: entry),
              !bodyStack.isHidden, let id = entry.id else {
            activeBookPaper = .none
            bookPaper.apply(style: .none, lineHeight: 30, firstBaseline: 0, miniature: false)
            return
        }
        activeBookPaper = BearyDiaryBookStore.paperStyle(forEntryId: id, accountId: owner.accountId) ?? .none
        updateBookPaperGeometry()
    }

    private func updateBookPaperGeometry() {
        guard activeBookPaper != .none, !bodyStack.isHidden, !entry.isPlaceholder,
              !BearyDiaryLock.isLockedUnrevealed(entry: entry) else {
            bookPaper.apply(style: .none, lineHeight: 30, firstBaseline: 0, miniature: false)
            return
        }
        let text = bodyLabel.attributedText
        let font = (text?.length ?? 0) > 0
            ? (text?.attribute(.font, at: 0, effectiveRange: nil) as? UIFont ?? BearyDynamicType.scaledFont(for: .systemFont(ofSize: 18)))
            : BearyDynamicType.scaledFont(for: .systemFont(ofSize: 18))
        let bodyRect = bodyLabel.convert(bodyLabel.bounds, to: contentColumnView)
        let headerRect = headerStack.convert(headerStack.bounds, to: contentColumnView)
        let frame = CGRect(x: 0, y: 0, width: contentColumnView.bounds.width,
                           height: max(headerRect.maxY, bodyRect.maxY))
        if bookPaper.frame != frame { bookPaper.frame = frame }
        bookPaper.apply(style: activeBookPaper, lineHeight: max(font.lineHeight, font.pointSize * 1.72),
            firstBaseline: bodyRect.minY + bodyLabel.textContainerInset.top + font.ascender, miniature: false)
    }
    /// 智能算法汇总（2026-12-22）：正文下方一行派生结果，关时隐藏。
    let smartCalcLabel: UILabel = {
        let lb = UILabel()
        lb.numberOfLines = 0
        lb.isHidden = true
        return lb
    }()
    /// 批注手绘线覆盖层（盖正文、扩进页边距、不挡触摸）。
    let annotationLineOverlay = BearyAnnotationLineView()
    /// 选字点「批注」后待发送的锚点；发送或放弃即清。
    var pendingAnnotationAnchor: BearyAnnotationAnchor? {
        didSet { commentInputVersions.anchor = UUID(); cancelCommentPicker() }
    }
    /// 段下批注版面凭据与已插入批注行范围（最终串坐标）。
    var annotationLayoutItems: [BearyAnnotationLayoutItem] = []
    var annotationInsertedRanges: [NSRange] = []
    /// 未插入批注行的基础渲染纯文本（锚点坐标系）。
    var annotationBaseText: String = ""
    /// 上次正文批注渲染签名：无变化不重设富文本，保住选字状态。
    var annotationRenderSignature: BearyAnnotationInputs?
    var annotationAppliedLength: Int?
    /// 审计 P2-12：详情补标题行（卡片同款 18 粗体，空标题不占位）。
    /// 审计 P1-1（推翻 P2-12 单行决定，仅详情标题这一处）：标题自然换行，
    /// 不再单行截断；时间线日历 FLIP 例外不动。
    let titleLabel: UILabel = {
        let lb = UILabel()
        lb.translatesAutoresizingMaskIntoConstraints = false
        lb.font = BearyDynamicType.detailReadingTitleFont()
        lb.adjustsFontForContentSizeCategory = true
        lb.textColor = BearyColors.ink
        lb.numberOfLines = 0
        lb.lineBreakMode = .byCharWrapping
        lb.isHidden = true
        return lb
    }()
    /// 视频日记播放区（第一媒体位，图片条之前）：封面＋播放钮＋时长角标，
    /// 点按用系统播放器播签名 URL；无 video_key/video_url 时隐藏（见 renderVideo）。
    let videoPlayerView = BearyVideoPlayerView()
    /// 语音日记播放区（视频区之后）：共用播放条，播本地录音文件；
    /// 语音库里无该篇录音时隐藏（见 renderVoice）。
    let voicePlayerView = BearyVoicePlayerView()
    // nil before render, for a resolved file (including failed player binding), or after replacement.
    var paperVoiceAbsentFor: String?
    /// 转录入口行（录音条下固定一行，与编辑器同款；无录音时隐藏）。
    let transcriptRowView = BearyTranscriptRowView()

    /// 横向 216 图片条：首页 imagesScrollView + imagesStack 同款（间距 8、
    /// 高只由 imageHeightConstraint 驱动：216 有图 / 0 无图；9 只槽位复用）。
    let imagesScrollView: UIScrollView = {
        let sv = UIScrollView()
        sv.translatesAutoresizingMaskIntoConstraints = false
        sv.showsHorizontalScrollIndicator = false
        sv.delaysContentTouches = false
        sv.scrollsToTop = false
        sv.isHidden = true
        return sv
    }()
    let imagesStack: UIStackView = {
        let st = UIStackView()
        st.translatesAutoresizingMaskIntoConstraints = false
        st.axis = .horizontal
        st.spacing = BearySpace.sm
        st.alignment = .fill
        st.distribution = .fill
        return st
    }()
    var imageHeightConstraint: NSLayoutConstraint?
    /// 图片区占位（2026-12-15 轮播撑满屏宽）：占位在 bodyStack 里
    /// 撑高／定间距，imagesScrollView 作 contentColumnView 子视图
    /// 钉占位上下、左右按档切换列宽／屏宽（见 Layout buildImages）。
    let imageStripPlaceholder = UIView()
    var imageStripColumnLeading: NSLayoutConstraint?
    var imageStripColumnTrailing: NSLayoutConstraint?
    var imageStripBleedLeading: NSLayoutConstraint?
    var imageStripBleedTrailing: NSLayoutConstraint?
    /// 当前是否撑满屏宽（只轮播档为真，含轮播单图；九宫格／默认
    /// 横列恒假、走列宽，2026-12-16 Li 纠正单图误撑满）。
    var imageStripFullBleed = false
    /// 当前是否完整显示（撑满档或单图：fit＋暖底＋统一高＋槽恒条宽）。
    var imageStripFitDisplay = false
    /// 图片条本应显示（占位态整藏时靠它恢复，不重跑 renderImages）。
    var imageStripShouldShow = false
    var imageSlotHeightConstraints: [NSLayoutConstraint] = []
    var imageSlots: [UIImageView] = []
    var imageSlotWidthConstraints: [NSLayoutConstraint] = []
    var imageSlotRetryButtons: [BearyFeedRetryButton] = []
    /// 实况覆盖层与长按手势（卡片同款：平时隐藏、长按播实况、点按进灯箱不动）。
    var imageSlotLiveViews: [BearyLivePhotoView] = []
    var imageSlotLivePresses: [UILongPressGestureRecognizer?] = []

    /// 图片条捏合拼图：双指捏合把间距 8 → 0、圆角 12 → 0（图贴在一起且无圆角），张开恢复 8 / 12。
    /// 只动 imagesStack.spacing 与槽位圆角，不动槽宽/高，不缩放单张图；灯箱自带的
    /// 单图捏合缩放不在此改动范围。状态机见共享 BearyImageStripPinch（BearyDiaryCardCell.swift）。
    let stripPinch = BearyImageStripPinch()

    /// 轮播圆点行（图片排版第三档）：放进 bodyStack、紧贴图片条下方；
    /// 只在轮播档多图时显，隐藏时栈自动塌掉不占位。
    lazy var carouselDotsView = BearyImageCarouselDotsView()

    /// 图片轮播控制器（卡片／详情／时间线同款，状态机见 BearyDiaryCardCell.swift 顶部）。
    let imageCarousel = BearyImageCarousel()

    /// 内联九宫格（图片排版选九宫格时多图日记直接嵌 3×3 网格，不再走图片条；
    /// 单图不受影响；点格走 inlineGridCellTapped，与图片条同款分发）。
    /// 九宫格入口 pill 已随设置里的图片排版行删掉（2026-12-07 Li 定）。
    lazy var inlineGridView: BearyInlineImageGridView = {
        let view = BearyInlineImageGridView()
        view.isHidden = true
        view.onCellTapped = { [weak self] index, frame, thumbnail in
            self?.inlineGridCellTapped(index: index, frame: frame, thumbnail: thumbnail)
        }
        return view
    }()
    /// 批 E 详情位置行：官方 icon_location 13 灰 + 位置文案；公开篇作者本人
    /// 也只看区级（与他人视角一致），不再另附提示行。无位置/他人视角无区级/
    /// 公开篇无区级时整组隐藏，不留空行（与卡片同口径）。
    let detailLocationIconView: UIImageView =
        BearyIconImageView.make(image: BearyLocationIcon.image(pointSize: 13))
    let detailLocationLabel: UILabel = {
        let lb = UILabel()
        lb.translatesAutoresizingMaskIntoConstraints = false
        // 扫查组：此前裸 13pt，大字号下位置行不跟随；单行截断，栈高自适应。
        lb.font = BearyDynamicType.secondaryFont()
        lb.adjustsFontForContentSizeCategory = true
        lb.textColor = BearyColors.gray
        lb.numberOfLines = 1
        lb.lineBreakMode = .byTruncatingTail
        return lb
    }()
    /// 行尾吸收富余宽度，保持地址靠左。
    let detailLocationTrailingSpacer: UIView = {
        let v = UIView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.isUserInteractionEnabled = false
        v.setContentHuggingPriority(UILayoutPriority(1), for: .horizontal)
        v.setContentCompressionResistancePriority(UILayoutPriority(1), for: .horizontal)
        return v
    }()
    /// 无地址时整行收起。
    lazy var detailLocationLineRow: UIStackView = {
        let st = UIStackView(arrangedSubviews: [detailLocationIconView, detailLocationLabel, detailLocationTrailingSpacer])
        st.translatesAutoresizingMaskIntoConstraints = false
        st.axis = .horizontal
        st.spacing = BearySpace.xs
        st.alignment = .center
        return st
    }()
    lazy var detailLocationStack: UIStackView = {
        let st = UIStackView(arrangedSubviews: [detailLocationLineRow])
        st.translatesAutoresizingMaskIntoConstraints = false
        st.axis = .vertical
        st.spacing = BearySpace.xs
        st.isHidden = true
        return st
    }()
    /// 标签行（chip 视觉同时间线／卡片：高 28、surface2 底、gray 字色；
    /// BearyHit44Button 扩命中到 44、容器透传扩区；无标签时整行隐藏、
    /// 不占位）。落点 = 位置行之后、操作行之前。
    lazy var detailTagsStack: UIStackView = {
        let st = UIStackView()
        st.translatesAutoresizingMaskIntoConstraints = false
        st.axis = .horizontal
        st.spacing = BearySpace.sm
        st.alignment = .center
        return st
    }()
    /// 标签行高度约束（28pt 视觉高）：只在有标签时启用；无标签时停用，
    /// 让 bodyStack 把隐藏的整行压为 0（与卡片同款口径）。
    lazy var detailTagsScrollViewHeightConstraint: NSLayoutConstraint = {
        detailTagsScrollView.heightAnchor.constraint(greaterThanOrEqualToConstant: 28)
    }()
    lazy var detailTagsScrollView: BearyTimelineTagsScrollView = {
        let sv = BearyTimelineTagsScrollView()
        sv.translatesAutoresizingMaskIntoConstraints = false
        sv.showsHorizontalScrollIndicator = false
        sv.scrollsToTop = false
        sv.isHidden = true
        sv.addSubview(detailTagsStack)
        NSLayoutConstraint.activate([
            detailTagsStack.topAnchor.constraint(equalTo: sv.contentLayoutGuide.topAnchor),
            detailTagsStack.bottomAnchor.constraint(equalTo: sv.contentLayoutGuide.bottomAnchor),
            detailTagsStack.leadingAnchor.constraint(equalTo: sv.contentLayoutGuide.leadingAnchor),
            detailTagsStack.trailingAnchor.constraint(equalTo: sv.contentLayoutGuide.trailingAnchor),
            detailTagsStack.heightAnchor.constraint(greaterThanOrEqualToConstant: 28),
            sv.heightAnchor.constraint(equalTo: detailTagsStack.heightAnchor).withPriority(.defaultHigh),
        ])
        return sv
    }()
    let quoteView = BearyQuoteCardView(frame: .zero)
    let emoteFlowView = BearyEmoteFlowView()
    var emoteFlowHeight: NSLayoutConstraint?
    /// 详情页评论（2026-12-06 Li 定：只给自己写，不做社交评论；v1 不做编辑）。
    /// 仅作者本人可见（isAuthor），别人没有入口也不拉数据。
    let commentsSectionStack = UIStackView()
    /// 评论区与日记间的分割线（2026-12-11 Li 定：回应行下方、「评论」标题上方，
    /// 不穿加号）：App 标准 line 色、0.5pt hairline；随评论区同显隐（非作者时整区藏、线也藏）。
    let commentSectionDividerView = BearyDividerView.make()
    let commentsTitleLabel = UILabel()
    let commentsListStack = UIStackView()
    /// 评论区块空态（2026-12-17 Li 选 A＋小物件漂浮，再轻一点、
    /// 小物件去色）：暖色圆底官方 comment 图标居中＋一句文案＋三件
    /// 中性灰小物件轻轻漂浮，无评论时显、有评论即藏；高度自适应。
    let commentsEmptyView = BearyCommentsEmptyView()
    /// 评论加载失败重试行：失败时替代空态文案，点按重拉，不许装作没评论。
    let commentsRetryButton = BearyHit44Button(type: .system)
    let commentInputTextView = UITextView()
    let commentPlaceholderLabel = UILabel()
    let commentSendButton = BearyHit44Button(type: .custom)
    /// 评论发图钮（2026-12-09 Li 定加上；2026-12-06「输入条上不放图片/GIF 钮」
    /// 的限制随之取消，GIF 钮仍不加）：编辑器图片钮同款 icon_image 24pt，收进
    /// 输入胶囊左侧、与发送钮同款贴输入框底部对齐；单张。
    let commentImageButton = BearyHit44Button(type: .custom)
    /// 待发配图预览区（胶囊内左上）：56 缩略图＋压图角的移除钮；无图时高 0、不占位。
    let commentImagePreviewContainer = UIView()
    let commentImagePreviewImageView = UIImageView()
    let commentImageRemoveButton = BearyHit44Button(type: .custom)
    /// 待发送的配图原图（选完先存本地，点发送时压缩落盘再建评论）。
    var commentPendingImage: UIImage? {
        didSet { commentInputVersions.image = UUID(); cancelCommentPicker() }
    }
    var commentInputVersions = BearyCommentInputVersions()
    let commentDraftClearTicket = BearyLocalClearDurableState.captureLocalMutation()
    var commentSendAttempt: BearyCommentSendAttempt?
    var commentDraftStamp: BearyCommentDraftStamp?
    var commentDraftContextReady = true
    var commentApplyingSendReceipt = false
    var commentPresentation = UUID()
    weak var activeCommentPicker: UIViewController?
    var commentPickerAccess: BearyDiaryLock.CommentAccess?

    func cancelCommentPicker() {
        activeCommentPicker = nil
        commentPickerAccess?.cancel()
        commentPickerAccess = nil
    }

    func retireCommentWork() {
        cancelCommentSendFlight()
        commentPresentation = UUID()
        cancelCommentPicker()
        if let attempt = commentSendAttempt {
            attempt.access.cancel()
            commentSendAttempt = nil
            commentSending = false
            if isViewLoaded { updateCommentSendButton() }
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        responsePicker.presenterWillDisappear()
        lockMenu.leave()
        // An owned fullscreen picker temporarily covers this page.
        if isBeingDismissed || isMovingFromParent || navigationController?.isBeingDismissed == true
            || activeCommentPicker == nil || presentedViewController !== activeCommentPicker {
            retireCommentWork()
        }
    }
    var commentImagePreviewHeightConstraint: NSLayoutConstraint?
    /// 乐观行的本地配图（key 为评论 uuid；字节落盘后改走哈希伪
    /// URL 加载并清掉，未同步到本机的图走模糊占位）。
    var commentLocalImages: [String: UIImage] = [:]
    /// 底部悬浮回复条（2026-12-06 Li 定 Threads 式：输入框＋发送箭头贴底，
    /// 不加头像；2026-12-09 Li 定加发图钮，GIF 钮仍不加；键盘顶起时底约束跟键盘顶边走）。
    let commentReplyBar = UIView()
    /// 输入胶囊玻璃层：官方液态玻璃包住预览区＋输入行＋发送钮
    /// （2026-12-16 Li 定图片与发送都进胶囊、胶囊改液态玻璃不自绘）。
    /// 2026-12-20 Li 选 A 版：无 tint 玻璃（与返回玻璃圆同材质）——
    /// 中性 tint 是 bg 色 52%，浮在同色页面上压掉玻璃亮度、胶囊比
    /// 背景还黑；低版本／减透明度回退 secondarySystemFill 保对比。
    /// 输入框本身透明；交互玻璃由系统驱动，减弱动态效果时静态呈现。
    let commentCapsuleBackgroundView = BearyGlass.effectView(
        interactive: !UIAccessibility.isReduceMotionEnabled,
        capsule: true,
        fallbackFill: .secondarySystemFill)
    /// 输入框高度约束：跟内容走（空态一行、上限 5 行，见 updateCommentInputHeight）。
    var commentInputHeightConstraint: NSLayoutConstraint?
    /// 占位顶距约束：字号变时跟上下内边距一起刷新（见 updateCommentInputHeight）。
    var commentPlaceholderTopConstraint: NSLayoutConstraint?
    /// 占位右距约束：发送钮出现时收窄让位（见 updateCommentSendButton）。
    var commentPlaceholderTrailingConstraint: NSLayoutConstraint?
    /// 评论输入框单行高（2026-12-15 Li 定胶囊压扁：50→44）。
    static let commentInputSingleLineHeight: CGFloat = 44
    /// 输入框单行上下内边距：单行时框高 44、文字垂直居中（(44 − 行高) / 2）。
    var commentInputVerticalPad: CGFloat {
        let lineHeight = (commentInputTextView.font ?? BearyDynamicType.fieldFont()).lineHeight
        return max(BearySpace.sm, (Self.commentInputSingleLineHeight - lineHeight) / 2)
    }
    /// 评论输入框文字左内边距：发图钮收进胶囊后，文字从图标后开始
    /// （图标左 12＋图标 24＋间距 8）；占位与 textContainerInset 同值。
    var commentInputTextLeftInset: CGFloat { BearySpace.md + BearySpace.xxl + BearySpace.sm }
    /// 评论输入框文字右内边距：恒留发送钮位（钮右距 12＋钮 24＋间距 8）。
    /// 发送钮默认隐藏、打字/选图才出现（2026-12-16 Li 定），内边距不随
    /// 显隐切换，文字不跳位、不重排。
    var commentInputTextRightInset: CGFloat { BearySpace.md + BearySpace.xxl + BearySpace.sm }
    var commentReplyBarBottomConstraint: NSLayoutConstraint?
    var commentReplyBarNarrowLeading: NSLayoutConstraint?
    var commentReplyBarNarrowTrailing: NSLayoutConstraint?
    var commentReplyBarWideWidth: NSLayoutConstraint?
    var commentReplyBarWideCenterX: NSLayoutConstraint?
    /// 键盘与滚动区底边的实际遮挡高（编辑资料页同款口径）；底边总内边距 =
    /// 键盘遮挡 + 回复条高 + 16，滑到底最后一行评论不被条盖住。
    var commentKeyboardInset: CGFloat = 0
    /// 本地评论（切片 3：读 BearyProfileAssetsStore 评论集合，
    /// 旧到新；游客／只留本机篇同样本地可用）。
    var comments: [BearyCommentSyncRecord] = []
    /// 未迁完的旧服务端评论（fallback 显示，迁一条少一条；
    /// 已映射的不进此列，防与本地行重复）。
    var legacyComments: [BearyAPI.DiaryNote] = []
    /// 当前渲染的评论行身份序（本地 uuid／legacy-<id>），
    /// 删除钮与配图点按凭 tag 下标回查。
    var commentRowKeys: [String] = []
    var commentsLoadedKey: String?
    // The applied comment rows belong to this exact diary and session.
    // A later body/theme render may not republish a retired owner.
    struct CommentProjectionProof {
        let clear = BearyLocalClearDurableState.captureLocalMutation()
        let owner: BearyBookmarkProjection.Owner
        let entryId: String
    }
    var commentProjectionProof: CommentProjectionProof?
    /// 旧评论拉取失败（本地行照常显示，重试行只重试旧拉取）。
    var commentsLoadFailed = false
    /// 评论加载代次（opt-A16）：每次旧拉取自增，回包只认最新代次，
    /// 换号／重试时旧回包不覆盖新结果。
    var commentsLoadSeq = 0
    /// 旧评论拉取在途（opt-A16）：重试行在途禁用，防连点叠发。
    var commentsLoading = false
    /// 带图评论落盘在途（opt-A13）：期间发送／发图／移除全守卫，
    /// 连点不重复落盘、不重复发。
    var commentSending = false
    /// 删除后延迟踢同步腿的待办（撤销窗口内不外发墓碑，
    /// 窗口内撤销才是真撤销；见评论区删除逻辑）。
    var commentDeleteKickWorkItem: DispatchWorkItem?
    /// 回应行末 + 钮：首页 feedAddButton 同款（34 虚线圆、16 + 号、灰色），
    /// 复用一个实例挂进 emoteFlowView，不随 renderEmotes 重建。
    var emoteAddButton: BearyDiaryCardDashedAddButton?
    /// 审计 P2-18（详情部分）：详情占位迁入已有 BearyStateView，不新建组件；
    /// 无插图（iconName 为 nil 时图标圆整行隐藏），不强迫所有空态用相同插图。
    /// 失败态与占位共用本视图布局，一并受益（P1-2），不另起一套。
    let placeholderStateView = BearyStateView()

    /// 展示审计 G4-14：失败提示改 toast（见 showStaleBanner），标题上方不再
    /// 常驻横幅；staleBannerRetrying 只拦重试连点。
    var staleBannerRetrying = false

    var imageKeys: [String] = []

    /// 进详情时时间线卡的图片位置（轮播页码／横列偏移）：容器 present 前填，
    /// renderImages 首轮消费后清（重渲染不回跳用户已滑到的页）；
    /// 非时间线来源不填，详情照旧从首图打开。
    var pendingInitialImagePage: Int?
    var pendingInitialImageStripOffset: CGFloat?
    /// 详情图片位置变化上报（轮播切页／横列横滚）：容器接回同步时间线卡，
    /// 返回时源／目标同图、共享转场飞得起来，落点也是同一张。
    var onImageStripPositionChanged: ((Int, CGFloat) -> Void)?

    init(entry: Entry) {
        self.entry = entry
        self.bookmarkEntryOwner = BearyBookmarkStore.currentOwner()
        self.responseVaultAccess = BearyDiaryVaultGate.detailAccess(for: entry)
        // R22-A1：落盘桶按进页时账号钉住（let 属性须在 super.init 前初始化）。
        self.snapshotBucket = BearyDetailCache.bucket()
        super.init(nibName: nil, bundle: nil)
        // 传入的 entry 来自服务端数据，即回应确认态初值。
        emoteSubmitter.reset(baseline: entry.emotes ?? [])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - 生命周期

    override func viewDidLoad() {
        super.viewDidLoad()
        // 详情闪退诊断（2026-10-30）：进页链路审计未找到可复现的强制解包陷阱，
        // 故在进页关键点留诊断埋点（设置页诊断日志可见）：若真机崩在 present
        // 之后、viewDidLoad 之前，日志里只有 present、无 viewDidLoad；若崩在
        // 渲染之后，日志里有 rendered。埋点只写日志，不改 UI 与业务。
        DiagFile.mark("detail.viewDidLoad id=\(entry.id ?? "?")")
        view.backgroundColor = BearyColors.bg
        view.bearyInstallTapToDismissKeyboard()
        buildLayout()
        contentColumnView.insertSubview(bookPaper, at: 0)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshBookPaperStyle),
            name: BearyDiaryBookStore.paperStyleDidChange, object: nil)
        if entry.placeholder == true {
            showPlaceholder(visibility: entry.visibility)
        } else {
            renderAll()
            // 单篇快照：进页只记浏览（卡片/已拉数据都算看过的内容），弱网 id 直达
            // 时先显这份旧正文；旧快照的确认时间与正文一字不动。
            markDetailSnapshotViewed()
        }
        DiagFile.mark("detail.rendered id=\(entry.id ?? "?")")
        // 登录后原页刷新：登录成功后按补拉路径重拉本篇，
        // 拿回登录态的点赞／收藏／回应状态，原位替换操作栏、不丢阅读位置。
        NotificationCenter.default.addObserver(self, selector: #selector(handleUserChangedNotification), name: .bearyUserDidChange, object: nil)
        bookmarkProjectionObservation = BearyBookmarkStore.Observation { [weak self] projection in
            self?.refreshBookmarkButton(projection: projection)
        }
        // 图片排版切档时重绘图片区（设置里改完当场生效，含老日记）。
        NotificationCenter.default.addObserver(self, selector: #selector(handleImageLayoutChanged), name: BearyImageLayout.didChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(commentKeyboardWillShow(_:)), name: UIResponder.keyboardWillShowNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(commentKeyboardWillChangeFrame(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(commentKeyboardWillHide(_:)), name: UIResponder.keyboardWillHideNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(commentGlassAccessibilityChanged), name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(commentGlassAccessibilityChanged), name: UIAccessibility.reduceTransparencyStatusDidChangeNotification, object: nil)
        // 评论记录／字节同步到达时刷新评论区（新评论落行、未同步
        // 图占位换真图）；本地增删也走同一广播，渲染幂等。
        NotificationCenter.default.addObserver(self, selector: #selector(handleProfileAssetsChanged), name: BearyProfileAssetsStore.changedName, object: nil)
        // 暗格重锁（2026-12-09 暗格）：暗格日记的详情页切后台即关，回来须重新
        // 走 Face ID 门（暗格列表页同款）；非暗格篇不处理。
        NotificationCenter.default.addObserver(self, selector: #selector(handleVaultWillResignActive), name: UIApplication.willResignActiveNotification, object: nil)
    }

    /// 暗格详情页切后台即关（回来重新验证才进暗格）；非暗格篇不关。
    /// 注意：Face ID 弹框本身不经过这里——验证在进暗格列表前完成，
    /// 详情页打开时不弹验证，不会误关。
    @objc private func handleVaultWillResignActive() {
        guard entry.isArchived else { return }
        dismiss(animated: false, completion: nil)
    }

    deinit {
        NotificationCenter.default.removeObserver(self, name: .bearyUserDidChange, object: nil)
        NotificationCenter.default.removeObserver(self, name: BearyImageLayout.didChangeNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: UIApplication.willEnterForegroundNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: UIResponder.keyboardWillShowNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: UIResponder.keyboardWillHideNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: UIAccessibility.reduceTransparencyStatusDidChangeNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: BearyProfileAssetsStore.changedName, object: nil)
        // commentDeleteKickWorkItem 不取消：离开详情页后墓碑仍须
        // 在撤销窗口后外发（work item 不持有本页）。
    }

    /// 顶栏日期标题绑打开进度（Li 2026-12-21 复合动效减一层：
    /// 去标题上升，只留 alpha）：p 为关闭进度（0 落位→1 关闭），
    /// alpha=1-p。打开渐显，右滑返回渐隐，同一条路反向；由转场
    /// 控制器在进／退场动画块内设终值、拖动中直写当前值（见
    /// BearyEdgeDismissController.onApplyTitleProgress），不再自播
    /// 定长动画。transform 不再写位移（只清旧残留）。减动效直接
    /// 终态。返回钮与 ••• 不同绑。
    func applyTitleProgress(_ p: CGFloat) {
        if UIAccessibility.isReduceMotionEnabled {
            topCenterLabel.alpha = 1
            topCenterLabel.transform = .identity
            return
        }
        let clamped = p.clampedToUnit
        topCenterLabel.alpha = 1 - clamped
        topCenterLabel.transform = .identity
    }

    /// 复位弹簧未跑完又开拖：先把标题呈现 alpha 冻结写回模型
    /// 再摘动画，防跳回模型终值闪现；随后控制器按基线进度直写。
    /// 标题已去上升，transform 只清残留不冻结位移。
    func freezeTitleProgress() {
        guard let presentation = topCenterLabel.layer.presentation() else { return }
        let alpha = presentation.opacity
        topCenterLabel.layer.removeAllAnimations()
        topCenterLabel.alpha = CGFloat(alpha)
        topCenterLabel.transform = .identity
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        editPaper?.checkReveal()
        refreshBookmarkButton()
        refreshBookPaperStyle()
        // 无动画进页（animated:false）不走转场控制器，标题直接终态，
        // 防同一详情实例曾被拖走后重现时残留半透明。
        if !animated {
            applyTitleProgress(0)
        }
    }

    /// Keep the shared owner-bound projection, changing only visibility.
    func refreshBookmarkButton(projection: BearyBookmarkProjection = BearyBookmarkStore.currentProjection()) {
        let bookmarked = projection.owner == bookmarkEntryOwner && projection.contains(entry.id)
        bookmarkButton.isHidden = !bookmarked
        titleBeforeBookmark?.isActive = bookmarked
    }

    @objc func bookmarkTapped() {
        BearyBookmarkStore.perform(false, entry: entry, owner: bookmarkEntryOwner, in: self)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if DiaryStamp.enabled, !bodyStack.isHidden, !entry.isPlaceholder { renderAttachments() }
        registerCommentDraftPresentation()
        updateCommentSendButton()
        if let editPaper, !editPaper.finishReturn() { return }
        // 内联 GIF：入页即播（覆盖层按页显隐，不跟滚动）。
        bodyGIFOverlay.setVisible(true)
        titleGIFOverlay.setVisible(true)
        bodyMoodOverlay.setVisible(true)
        titleMoodOverlay.setVisible(true)
        commentsEmptyView.setPageVisible(true)
        refreshGIFOverlays()
        // 停留计时：只在首次出现时起计；其上再弹灯箱／picker 后回页不重置。
        if dwellStart == nil && !dwellReported {
            dwellStart = Date()
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if DiaryStamp.enabled { stampBoard.reset() }
        BearyShareImageOptionsViewController.hostDidDisappear(self)
        // 内联 GIF：离页即停（其上弹灯箱／picker 回页时 viewDidAppear 再起播）。
        bodyGIFOverlay.setVisible(false)
        titleGIFOverlay.setVisible(false)
        bodyMoodOverlay.setVisible(false)
        titleMoodOverlay.setVisible(false)
        commentsEmptyView.setPageVisible(false)
        // 只在详情本身被 dismiss 时上报与回调（其上弹灯箱／picker 不触发）。
        guard isBeingDismissed else { return }
        // 视频离页即停（其上弹系统播放器时本页 viewDidDisappear 不走本分支，
        // isBeingDismissed 为 false，播放不受影响）。
        videoPlayerView.stopPlayback()
        // 语音离页即停（本页内嵌播放条，离页即停）。
        voicePlayerView.stopPlayback()
        reportDwell()
        if !dismissedFired, let entryId = entry.id, !entryId.isEmpty {
            dismissedFired = true
            onDismissed?(entryId)
        }
    }

    /// 深浅切换：小地球图标走 template +
    /// 动态灰 tint，系统自动跟随，无需重设；心情播放器内部自带 trait 重刷。
    /// 但正文内联心情附件的深浅变体仍需控制器重建：主题切换时正文末尾
    /// 心情附件需换深浅变体，否则旧心情图停留在旧色貌。
    // 深浅与字号档位变化合一（#435 与 #421 各加了一个同名 override，
    // Swift 不允许多个，合为一个）：深浅变时重建正文内联心情附件的
    // 深浅变体；字号档/粗体字变时按卡片同款判定重建标题/正文富文本，
    // 重建前后按 contentOffset 比例保滚动位（见 Render 扩展）。
    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard isViewLoaded else { return }
        let richTextChanged = BearyDynamicType.richTextTraitsChanged(
            previous: previousTraitCollection, current: traitCollection)
        let appearanceChanged = traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection)
        if richTextChanged || appearanceChanged {
            renderReadingMood()
        }
        if richTextChanged {
            rebuildRichTextPreservingScroll()
        }
        if commentsSectionStack.superview != nil, richTextChanged || appearanceChanged {
            if hasCurrentCommentProjection {
                renderComments()
            } else {
                updateCommentsSection()
            }
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateBookPaperGeometry()
        if DiaryStamp.enabled { stampBoard.layout() }
        // 详情重做：两分支互斥整组开关（状态不变不开关，避免布局循环）。
        // 仅 iPad 且窗宽 ≥821、栏宽 ≥632 用 600 居中，其余用安全区宽−32；切换时重算一次。
        // 宽窄切换排在轮播同步之前：切换这一遍条框还是旧宽，轮播
        // 同步跳过一遍，下一遍布局按新条宽（600 列）算槽宽与
        // 统一高，不先按屏宽撑满一帧再收回。
        let wantWide = BearyDesktop.centerDiary(in: view, paneWidth: view.bounds.width)
        let columnSwitched = wantWide != columnIsWide
        if columnSwitched {
            columnIsWide = wantWide
            columnNarrowLeading?.isActive = !wantWide
            columnNarrowTrailing?.isActive = !wantWide
            columnWideWidth?.isActive = wantWide
            columnWideCenterX?.isActive = wantWide
            commentReplyBarNarrowLeading?.isActive = !wantWide
            commentReplyBarNarrowTrailing?.isActive = !wantWide
            commentReplyBarWideWidth?.isActive = wantWide
            commentReplyBarWideCenterX?.isActive = wantWide
            updateImageStripBleedConstraints()
        }
        // 轮播档：条宽变了（旋转／iPad 居中切换）同步槽宽与偏移。
        if !columnSwitched { imageCarousel.syncLayout() }
        // 横列档首显偏移待落位：renderImages 时内容尺寸未落位留下的
        // pending，在此内容尺寸就绪后钳制落位一次（消费后清）。
        if !imageCarousel.isActive, inlineGridView.isHidden,
           let pendingOffset = pendingInitialImageStripOffset,
           imagesScrollView.bounds.width > 0, imagesScrollView.contentSize.width > 0 {
            pendingInitialImageStripOffset = nil
            pendingInitialImagePage = nil
            let maxOffset = max(0, imagesScrollView.contentSize.width - imagesScrollView.bounds.width)
            imagesScrollView.setContentOffset(CGPoint(x: max(0, min(maxOffset, pendingOffset)), y: 0), animated: false)
        }
        // 单图完整显示档无轮播控制器：条宽变时槽宽／统一高同公式跟走。
        if !columnSwitched, imageStripFitDisplay, !imageCarousel.isActive, imagesScrollView.bounds.width > 0 {
            let width = imagesScrollView.bounds.width
            if let firstWidth = imageSlotWidthConstraints.first, firstWidth.constant != width {
                firstWidth.constant = width
                if imageStripFullBleed {
                    updateFullWidthMediaHeight(page: 0, width: width)
                } else {
                    let height = BearyImageStrip.carouselHeight(pageWidth: width)
                    imageHeightConstraint?.constant = height
                    for heightConstraint in imageSlotHeightConstraints { heightConstraint.constant = height }
                }
            }
        }
        // 内联 GIF 覆盖层：label 宽变或文本重建后跟帧刷新（签名未变时内部短路，不重载）。
        refreshGIFOverlays()
        // 输入框宽变了（旋转／iPad 居中切换）按新宽重算多行高度（私信同款）。
        updateCommentInputHeight()
        // 批注手绘线覆盖层跟正文框走（宽变／旋转后重画）。
        layoutAnnotationLineOverlay()
        // 回应行高每次布局都结算（只在值变时写约束，不成环）：行高不只随宽变，
        // chip／+ 钮增减也变；旧「宽没变就跳过」会让行高停在初始值，34pt 加号
        // 溢出、评论分隔线穿过加号中心（2026-12-11 截图实证）。
        settleEmoteFlowHeight()
    }

    /// 附件区容器（图片条之后、引用卡之前）：标题＋每文件一行，见 buildAttachments。
    let detailAttachmentsStack = UIStackView()
    /// 附件行容器（标题之下的纵向栈，渲染时只重建这里，标题不动）。
    let detailAttachmentRowsStack = UIStackView()
    /// 附件区标题（「附件」，灰色小字；无附件时随整区隐藏）。
    let detailAttachmentsTitleLabel = UILabel()
    /// 附件区当前列（renderAttachments 从 sidecar 读回的单源事实；预览数据源同读这里）。
    let stampBoard = StampBoard()
    var detailAttachments: [BearyDiaryAttachment] = []
    var attachmentReadRevision: UUID?

    /// 回复条实测高（未布局时按版式值算：上下各 8＋输入框单行高）。
    var commentReplyBarHeight: CGFloat {
        let measured = commentReplyBar.bounds.height
        return measured > 0 ? measured : BearySpace.sm * 2 + Self.commentInputSingleLineHeight
    }

    /// 2026-11-05 Li 定（推翻 2026-10-29「失败清内容」）：后台补齐失败时
    /// 保留已显示的卡片旧内容，只给轻提示。
    /// 第 22 轮 C2：正文仍可读时，失败态留在详情头部（常驻横幅＋重试入口），
    /// 不再只弹 toast；无可读内容（占位）时改页内 BearyStateView 错误态＋
    /// 重试钮（G7 失败态统一，不再只弹 4 秒 toast）。
    /// 页内已因占位转占位时不动（隐私占位优先于失败态）。
    /// B1：详情取数统一裁决——首开补拉与手动重试共用（与 routeFetchedEntry 同口径）。
    /// 2026-12-06 本地优先收窄：只开自己的日记——本人即显示，非本人一律占位；
    /// 拉黑／仅好友互关裁决整段删掉。`isMutualFriend` 恒为 false，只留签名供
    /// SceneDelegate 的 switch 编译通过；互关逻辑删除后接线方清理时可删。
    enum DetailFetchDecision {
        case show(Entry, isMutualFriend: Bool)
        case showPlaceholder(Entry)
        case keepContent
    }

    /// B3 补拉基线：发补拉时记下各互动字段的当前值；回包合并时只合并
    /// 补拉期间没有变化的字段——期间已确认的操作（点赞/回应/可见性）
    /// 不再被旧回包覆盖。seq 守卫只拦仍在途的操作，基线补的是“操作先
    /// 成功、旧回包后到”的缺口；不另增代次字段（见 update(with:)）。
    struct SupplementBaseline {
        let emotesSignature: String
        let isPublic: Bool?
        let visibility: String?
        let publishedAt: Int?
    }

    /// 第 22 轮 C3：后台补齐时的阅读锚点——屏上可见的正文块／引用卡／
    /// 图片（记 key）及其相对视口顶的偏移；补齐后布局落定再恢复，读到的
    /// 位置不被上方高度变化顶走。只对实际变化的元素播已有淡入（见各分支
    /// 的 fadeLabel/fadeView），锚点恢复本身不动 alpha、不播动效。
    struct ReadingAnchor {
        let view: UIView
        let key: String?
        let offsetFromVisibleTop: CGFloat
    }
}
