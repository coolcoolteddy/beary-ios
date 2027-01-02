import UIKit

// ===== 时间线抽屉：压在时间线下面 =====
// 2026-12-11 新形态（Li 定，按预览 v5 第 2 项）：抽屉压在时间线下面，
// 时间线右滑露出抽屉、无遮罩；左滑或点时间线收回。
// 结构：抽屉视图沉在 Chrome 内容下面（宿主插到底层，见 BearyChromeDrawer）；
// 面板静止在抽屉位不动，进度只通知宿主把内容（顶栏＋各页）右移面板宽。
// 头行：只有「整理」纯文字（左上，24pt 粗体圆体），不再放关闭钮；关闭靠面板左滑、
// 内容左滑、点时间线、顶栏菜单钮。
// 内容（2026-12-13 Li 定 v8）：日记本最顶部横向排列（封面＋名称＋篇数，
// 新建同排，点本进本内日记）；标签竖向全部列出单选（全部＋每标签一行，
// 点选关抽屉回时间线筛选）；暗格／收藏／回收站竖向列表分组卡
// （有冲突副本时多一行「冲突副本」，本地优先 P0-4）。
// 合集／日常笺中间层与草稿箱入口已去掉（草稿功能与数据保留）。
// 选中态（2026-12-15 Li 定预览 v3）：日记本／标签选中只在文字下加
// 品牌橙手绘波浪线（粗线、2–3 个缓波、长度跟文本宽），图标与文字
// 回普通色，标签行不再画右侧勾。
// 手势：打开由宿主（Chrome）的左边缘 pan 驱动（begin／update／finish 三段）；
// 关闭由面板上的左滑 pan、宿主内容上的左滑 pan、点时间线触发；1:1 跟手，
// 滑过抽屉宽 1/3 或一甩即完成，不够先快后慢滑回；减动效时位移瞬时到位、内容淡入不缩放不模糊。
// 约束：部署目标 iOS 15.0、Swift 5.0——只用闭包回调，不用 async/await。

/// 时间线抽屉度量（裸数值一律收这里，不散落各处）。
private enum BearyTimelineDrawerMetrics {
    /// 面板宽：窄屏 320pt；iPad 上限 340pt；均不超过屏宽 80%。
    static let phoneWidth: CGFloat = 320
    static let padWidth: CGFloat = 340
    static let widthRatio: CGFloat = 0.8
    /// 跟手完成阈值：滑过抽屉宽 1/3 即开／关（开比关容易，见 SCOPE §5）。
    static let completionThreshold: CGFloat = 1.0 / 3.0
    /// 一甩即开／关的松手速度（pt/s）。
    static let flickVelocity: CGFloat = 500
    /// 标题行高（与顶栏 60pt 同高，标题落在与顶栏 logo 行同一高度）。
    static let headerHeight: CGFloat = 60
    // Beary-Tabs positions title after the status safe area plus the paper margin.
    static let headerTopMargin: CGFloat = 8
    /// 内容行高（44pt 命中目标之上，留 8pt 余量）。
    static let rowHeight: CGFloat = 52
    /// 标签行高（2026-12-13 Li 定收紧版：行距 46，命中不低于 44）。
    static let tagRowHeight: CGFloat = 46
    /// 日记本横排格宽（封面同宽，纵横比与合集页旧口径一致 4:3 高）。
    static let bookCellWidth: CGFloat = 64
    static let bookCoverAspectRatio: CGFloat = 4.0 / 3.0
    static let bookSpineWidth: CGFloat = 7
    static let bookSpineAlpha: CGFloat = 0.14
    static let bookSpineLineWidth: CGFloat = 1
    static let bookSpineLineAlpha: CGFloat = 0.25
    /// 复用封面认书脊子视图的 tag（防 reload 重复叠书脊）。
    static let bookSpineTag = 7101
    static let createPlusSize: CGFloat = 24
    static let dashLineWidth: CGFloat = 1
    static let dashLineAlpha: CGFloat = 0.5
    static let dashPattern: [NSNumber] = [6, 4]
    /// 分组卡与内容左右边距（与标题左 16 对齐）。
    static let sideMargin: CGFloat = BearySpace.lg
    /// 选中波浪线（2026-12-15 Li 定预览 v3）：线宽约 4pt 圆头、
    /// 整条 2.5 个缓波、微歪不均匀；高含线宽与振幅余量。
    static let wavyLineWidth: CGFloat = 4
    static let wavyHeight: CGFloat = 10
    static let wavyAmplitude: CGFloat = 1.7
    static let wavyTilt: CGFloat = 1
    /// 进度下限（关）／上限（开）。
    static let progressClosed: CGFloat = 0
    static let progressOpen: CGFloat = 1
    /// 落位弹簧（Li 2026-12-14 定 v6，与 Muse 定参）：response 0.38、
    /// dampingRatio 0.92，高阻尼近无过冲；初速按松手速度匹配（相对
    /// 剩余距离的倍率），上限 springVelocityCap 防快甩失控。
    static let springResponse: CGFloat = 0.38
    static let springDampingRatio: CGFloat = 0.92
    static let springVelocityCap: CGFloat = 4
    /// 弹簧刚度／阻尼（mass=1，由 response 与 dampingRatio 换算）。
    static var springStiffness: CGFloat { pow(2 * CGFloat.pi / springResponse, 2) }
    static var springDamping: CGFloat { 2 * springDampingRatio * sqrt(springStiffness) }
    /// 内容缩放（Li 2026-12-14 定 v6，参照 Threads 负一屏）：关着
    /// 0.92、全开 1.0，左中锚点随进度变大；减动效不缩放。
    static let contentScaleClosed: CGFloat = 0.92
    /// 内容真模糊（2026-12-18 Li 定重做）：强度与拖动进度线性
    /// 1:1，fraction = 上限 × (1−p)，p=0.25/0.5/0.75 时约
    /// 0.49/0.33/0.16。开/关同一直线、双向对称、从第一帧起
    /// 渐渐变，无幂次陡降、无阈值、无阶梯门限。不叠清晰层、
    /// 不发光。减动效不模糊。
    static let blurMaxFraction: CGFloat = 0.65
    /// 模糊 scrub 动画器时长（只作 fractionComplete 刻度，不真跑）。
    static let blurScrubDuration: TimeInterval = 1
}

/// 时间线抽屉（压在时间线下面）：面板＋头行＋内容行，面板自身不动，
/// 进度由宿主把内容右移来呈现。
final class BearyTimelineDrawerViewController: UIViewController, UIGestureRecognizerDelegate {

    /// 抽屉标题（Li 定 2026-12-07：写「整理」，走 xcstrings key
    /// timeline.drawer.title；后续改标题只改 catalog 值，或由调用方
    /// 给 drawerTitle 赋值，label 文本随之更新，不用改本文件）。
    var drawerTitle: String = NSLocalizedString("timeline.drawer.title", comment: "") {
        didSet { titleLabel.text = drawerTitle }
    }

    /// 抽屉是否处于打开态（打开中途跟手时也算打开，避免重复触发）。
    private(set) var isOpen = false

    /// 打开完成／关闭完成时通知宿主（宿主据此同步入口状态）。
    var onOpenStateChanged: ((Bool) -> Void)?

    /// 进度变化时通知宿主（宿主据此平移内容＋交界柔影；交互跟手时每帧调一次，
    /// 动画时在动画块内调一次、与内容位移动画同拍）。
    var onProgressChanged: ((CGFloat) -> Void)?

    /// 回收站行点按（宿主接线：打开回收站页；与时间线旧 pill 同口径，
    /// 本文件只定义回调，不做页面跳转）。
    var onOpenTrash: (() -> Void)?
    /// 日记本点按（宿主接线：打开本内日记页；与 onOpenTrash 同口径）。
    /// 第二参为封面飞入载荷（冻结横排后截的快照；全部格/截不到为 nil，
    /// 宿主降级纯视差）。
    var onOpenBook: ((BearyDiaryBookFilter, BearyBookCoverFlight?) -> Void)?

    /// 标签单选（保持抽屉，宿主同步时间线筛选；nil 为取消筛选）。
    var onSelectTagFilter: ((String?) -> Void)?

    /// Switching the shelf scope also switches its tags; the virtual
    /// uncategorized shelf is not the ordinary all-diary timeline.
    var onSwitchBook: ((BearyDiaryBookScope) -> Void)?

    /// 当前选中的筛选标签（宿主打开抽屉前同步进来，点选时本文件更新）。
    var selectedTagFilter: String?

    /// Current virtual or named shelf. Only the drawer's tag scope follows
    /// it; the independent unfiltered timeline is unchanged.
    var currentBookScope: BearyDiaryBookScope = .uncategorized

    /// 已归档行点按（宿主接线：打开已归档列表；与 onOpenTrash 同口径，
    /// 本文件只定义回调，不做页面跳转）。
    var onOpenArchived: (() -> Void)?

    /// 收藏行点按（宿主接线：打开收藏列表；与 onOpenTrash 同口径，
    /// 本文件只定义回调，不做页面跳转）。
    var onOpenFavorites: (() -> Void)?


    /// 当前面板宽（窄屏 320／iPad 上限 340／不超过屏宽 80%；
    /// 两栏宽下跟随左栏宽 splitListWidth，2026-12-20 分栏收口，
    /// 左栏宽变更变基后自动跟随，内容列与宿主位移同宽）。
    var drawerWidth: CGFloat {
        let boundsWidth = view.bounds.width
        guard boundsWidth > BearyTimelineDrawerMetrics.progressClosed else {
            return BearyTimelineDrawerMetrics.phoneWidth
        }
        if BearyDesktop.isSplitLayout(boundsWidth) {
            return BearyDesktop.splitListWidth
        }
        let cap: CGFloat
        if UIDevice.current.userInterfaceIdiom == .pad {
            cap = BearyTimelineDrawerMetrics.padWidth
        } else {
            cap = BearyTimelineDrawerMetrics.phoneWidth
        }
        return min(boundsWidth * BearyTimelineDrawerMetrics.widthRatio, cap)
    }

    private var progress: CGFloat = BearyTimelineDrawerMetrics.progressClosed
    /// 落位动画器与代次：新落位打断旧落位时停在当前呈现值，
    /// 旧完成回调凭代次作废，不误藏视图／误移焦点。
    private var settleAnimator: UIViewPropertyAnimator?
    private var settleGeneration = 0
    /// 在跑落位的起／终进度：打断时按 fractionComplete（暂停后为
    /// 视觉进度）把 progress 同步到呈现值，剩余距离才算得准。
    private var settleStartProgress: CGFloat = BearyTimelineDrawerMetrics.progressClosed
    private var settleTargetProgress: CGFloat = BearyTimelineDrawerMetrics.progressClosed
    private var interactiveStartProgress: CGFloat = BearyTimelineDrawerMetrics.progressClosed
    /// 交互打开会话是否在途：begin 成功才置真，finish／程序化开合清掉。
    /// 已开时 begin 被拒、会话不成立，update／finish 一律不碰进度，
    /// 防旧基线把已开的抽屉算跳回。
    private var interactiveOpenActive = false
    private var closePanStartProgress: CGFloat = BearyTimelineDrawerMetrics.progressOpen

    private let panelView = UIView()
    /// 失活（控制中心／通知中心／来电，未进后台）后模糊 animator
    /// 可能已被系统丢弃内部 effect 动画：只标可疑，回 active 时
    /// 失效重建（失活当下重建会被再次挂起）。
    private var blurAnimatorSuspect = false
    /// 左滑关闭手势挂全宽背景层、靠 delegate 按 x 门控在内容列内
    /// （见 gestureRecognizer(_:shouldReceive:)）：挂缩放中的
    /// contentView 会让开合途中命中区随 scale 收缩、边缘抓不到。
    private var closePanRecognizer: UIPanGestureRecognizer?
    /// 内容容器（头行＋主体）：缩放／减动效淡入只作用它，面板底色
    /// 静止不缩，右缘不露缝。
    private let contentView = UIView()
    /// 真模糊层（盖内容、scrub 强度随进度消退，见 applyContentEffect）。
    private let blurView = UIVisualEffectView(effect: nil)
    private var blurAnimator: UIViewPropertyAnimator?
    /// animator 未建（未上屏）时暂存的强度，建好即补写，不丢首帧。
    private var pendingBlurFraction: CGFloat = BearyTimelineDrawerMetrics.progressClosed
    /// 落位期间逐帧把模糊强度对齐呈现缩放（fractionComplete 不是
    /// 可插值属性，动画块里直写会跳变，靠 displayLink 跟呈现值）。
    private var blurDisplayLink: CADisplayLink?
    /// 本次打开会话的模糊 animator 是否已重建：交互打开在 begin 重建，
    /// 落位 open 不再重复重建（中途换 animator 有跳帧风险）；关闭清掉。
    private var blurAnimatorFreshForSession = false
    /// 本次打开会话是否已安排／完成内容刷新：交互打开与落位打开共用，
    /// 防 begin 与 open 各全量 reload 一次吃首帧；关闭清掉。
    private var contentReloadedForSession = false
    /// 延后刷新代次：关闭／新会话递增，旧 async 刷新作废。
    private var contentReloadGeneration = 0
    /// 减动效点按打开淡入中：layout 触发的 applyProgress 不重置 alpha。
    private var reduceMotionFading = false
    private let headerView = UIView()
    private let titleLabel = UILabel()
    private let bodyView = UIView()
    private let scrollView = UIScrollView()
    /// 日记本横排滚动（makeBooksSection 重建时更新；点本冻结防封面漂移）。
    private weak var booksScrollView: UIScrollView?
    private let contentStack = UIStackView()
    private var accountId = -1
    private var books: [BearyDiaryBook] = []
    private var bookSelectionOwner: BearyBookmarkProjection.Owner?
    private var bookSelectionRows: [(scope: BearyDiaryBookScope, button: BearyHit44Button,
                                     wavy: BearyDrawerWavyUnderlineView, count: UILabel, title: String)] = []
    // A display census and strict tag projection have different visibility rules.
    // Serialize these scans instead of holding two full archives at once.
    private let projectionQueue = DispatchQueue(label: "beary.drawer.projections", qos: .userInitiated)
    private var countWork: DispatchWorkItem?
    private var countGeneration = 0
    private var tagWork: DispatchWorkItem?
    /// 日记本封面按本 id 复用：reloadContent 全量重建格子时封面视图
    /// 本体不重建，景深预览/neutral/海报淡入不重来（打开抽屉异动根因）。
    private var coverViewCache: [String: BearyDiaryBookCoverView] = [:]
    /// 封面动效冻结态：抽屉揭露/关闭过渡期冻结，落位打开后解除；
    /// 初始关着即冻结，关着不空转陀螺仪。
    private var coverMotionSuspended = true

    private func setCoverMotionSuspended(_ suspended: Bool) {
        coverMotionSuspended = suspended
        for coverView in coverViewCache.values {
            coverView.setMotionSuspended(suspended)
        }
    }
    private var contentWidthConstraint: NSLayoutConstraint!

    // MARK: - 生命周期

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.isHidden = true
        // 读屏：抽屉打开时焦点留在抽屉内，不读到后面被遮住的 feed。
        view.accessibilityViewIsModal = true
        buildPanel()
        buildHeader()
        buildBody()
        // 同步完成静默重算篇数（只认当前账号；抽屉关着不刷，打开时 reload）。
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleSyncDidComplete(_:)),
            name: .bearySyncDidComplete, object: nil)
        // 清除本机数据：不分账号，抽屉关着也重算篇数/书目，
        // 打开即空态不闪旧数。
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleLocalDataDidClear),
            name: .bearyLocalDataDidClear, object: nil)
        for name in [Notification.Name.bearyUserDidChange, BearyAPI.authEpochDidChange, // local-first: allow local owner invalidation
                     BearyLocalClearDurableState.didBeginNotification, .bearyPeoplePrivacySourcesDidChange,
                     .bearyLocalEntriesDidChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(retireTagGroupSource), name: name, object: nil)
        }

        // 暂停 scrub 的 effect 动画会被系统在进后台时丢弃，旧 animator
        // 写 fraction 不再驱动画面：进后台主动失效，回前台按 pending 重建。
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleDidEnterBackground),
            name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleWillEnterForeground),
            name: UIApplication.willEnterForegroundNotification, object: nil)
        // 失活未进后台（控制中心／通知中心／来电／系统弹窗）同样
        // 可能丢弃暂停 effect 动画，didEnterBackground 覆盖不到：
        // 失活标可疑、回 active 重建。
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleWillResignActive),
            name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleDidBecomeActive),
            name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    @objc private func handleDidEnterBackground() {
        // 进后台走 willEnterForeground 重建，可疑标记清掉防回前台
        // 两条路各重建一次。
        blurAnimatorSuspect = false
        invalidateBlurAnimator()
    }

    @objc private func handleWillEnterForeground() {
        guard !view.isHidden else { return }
        // willEnterForeground 当下状态是 inactive 不是 background，
        // 这条路允许 inactive 重建（didBecomeActive 随后不再重复）。
        rebuildBlurAnimatorFromCurrentProgress(allowInactive: true)
    }

    @objc private func handleWillResignActive() {
        blurAnimatorSuspect = true
    }

    @objc private func handleDidBecomeActive() {
        // 可疑标记或 animator 已不在健康态（prepare 被 window／
        // 状态守卫挡住时标记可能已被清）都要兜底重建。
        guard blurAnimatorSuspect || blurAnimator == nil
            || blurAnimator?.state != .active else { return }
        guard !view.isHidden else {
            // 隐藏态不重建，但失效旧 animator 不留到下次打开误判健康。
            blurAnimatorSuspect = false
            invalidateBlurAnimator()
            return
        }
        rebuildBlurAnimatorFromCurrentProgress()
    }

    /// 深浅切换同理：暂停 animator 捕获的 material 可能停在旧外观，
    /// 失效后可见即按新 trait 重建，关着等下次打开会话重建。
    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle else { return }
        if isViewLoaded, !view.isHidden {
            rebuildBlurAnimatorFromCurrentProgress()
        } else {
            invalidateBlurAnimator()
        }
    }

    @objc private func handleLocalDataDidClear() {
        reloadContent(prepareOnly: !isOpen && !interactiveOpenActive)
    }

    @objc private func handleSyncDidComplete(_ note: Notification) {
        let effectiveAccountId = SessionManager.shared.currentUser?.id ?? -1
        guard note.userInfo?["accountId"] as? Int == effectiveAccountId,
              note.userInfo?["diaryFailed"] as? Bool != true,
              isOpen else { return }
        reloadContent()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        contentWidthConstraint.constant = drawerWidth
        applyProgress()
    }

    // MARK: - 搭建

    private func buildPanel() {
        // 背景层全宽铺满首页下方（Li 2026-12-20 定根治口径）：
        // 抽屉的底不是 320pt 面板、只有内容列是 320pt。首页圆角
        // 切口下自然露出抽屉底与模糊，阴影落在抽屉底上，不另加
        // 补丁垫。背景层静止不滑，进度由宿主右移首页呈现；交界
        // 圆角在首页左缘（宿主按屏幕角裁，见 BearyChromeDrawer）。
        panelView.backgroundColor = BearyColors.bg
        panelView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(panelView)
        NSLayoutConstraint.activate([
            panelView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            panelView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            panelView.topAnchor.constraint(equalTo: view.topAnchor),
            panelView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        // 内容列约束在抽屉宽内（缩放锚点左中，见 applyContentEffect）；
        // 模糊层钉满背景层全宽盖其上，不挡触摸。左滑关闭手势挂
        // 全宽背景层、delegate 按 x 门控在内容列内：挂缩放中的
        // contentView 会让开合途中命中区随 scale 收缩；切口区
        // （x>=抽屉宽）不收、归宿主关闭手势，两路不重叠双驱动。
        contentView.translatesAutoresizingMaskIntoConstraints = false
        panelView.addSubview(contentView)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleClosePan(_:)))
        pan.delegate = self
        closePanRecognizer = pan
        panelView.addGestureRecognizer(pan)
        blurView.translatesAutoresizingMaskIntoConstraints = false
        blurView.isUserInteractionEnabled = false
        blurView.isHidden = true
        panelView.addSubview(blurView)
        contentWidthConstraint = contentView.widthAnchor.constraint(equalToConstant: drawerWidth)
        NSLayoutConstraint.activate([
            contentView.leadingAnchor.constraint(equalTo: panelView.leadingAnchor),
            contentView.topAnchor.constraint(equalTo: panelView.topAnchor),
            contentView.bottomAnchor.constraint(equalTo: panelView.bottomAnchor),
            contentWidthConstraint,
            blurView.leadingAnchor.constraint(equalTo: panelView.leadingAnchor),
            blurView.trailingAnchor.constraint(equalTo: panelView.trailingAnchor),
            blurView.topAnchor.constraint(equalTo: panelView.topAnchor),
            blurView.bottomAnchor.constraint(equalTo: panelView.bottomAnchor),
        ])
        // 模糊 animator 不在此预建：此刻视图 hidden 未上屏，backdrop
        // 未实例化，scrub 可能失效成二值切换；首次用时（已上屏）惰性建。
    }

    private func buildHeader() {
        // 头行：只有「整理」纯文字（左上，24pt 粗体圆体），不再放关闭钮
        // （2026-12-11 新形态：关闭靠左滑／点时间线／菜单钮）。
        headerView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(headerView)
        // 头行高只给下限时约束欠定：下方 body/scroll 是弹性区，
        // solver 会把头行撑到半屏、滚动区挤成零高。
        // 等高 999 钉住常态 60，大字号时 required
        // 的上下不等式仍能把它撑高。
        let headerPreferredHeight = headerView.heightAnchor.constraint(
            equalToConstant: BearyTimelineDrawerMetrics.headerHeight)
        headerPreferredHeight.priority = UILayoutPriority(999)
        headerPreferredHeight.isActive = true
        NSLayoutConstraint.activate([
            headerView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            headerView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            // Anchor to the full-width root's safe area, not the transformed content column.
            headerView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor,
                                            constant: BearyTimelineDrawerMetrics.headerTopMargin),
            // UI 审查二轮第 20 项：最小 60，大标题大字号时随字长高不裁。
            headerView.heightAnchor.constraint(greaterThanOrEqualToConstant: BearyTimelineDrawerMetrics.headerHeight),
        ])
        titleLabel.font = BearyDynamicType.largeTitleFont()
        titleLabel.textColor = BearyColors.ink
        titleLabel.text = drawerTitle
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.numberOfLines = 0
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        // 读屏：标题是抽屉的落点（打开时焦点移到这里，见 open）；
        // 抽屉无可见关闭钮，关闭走自定义动作（标题与每行都有）与
        // 系统 escape 手势（accessibilityPerformEscape）。
        titleLabel.isAccessibilityElement = true
        titleLabel.accessibilityTraits = .header
        titleLabel.accessibilityCustomActions = [makeCloseAccessibilityAction()]
        headerView.addSubview(titleLabel)
        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: BearySpace.lg),
            titleLabel.trailingAnchor.constraint(equalTo: headerView.trailingAnchor, constant: -BearySpace.lg),
            titleLabel.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            titleLabel.topAnchor.constraint(greaterThanOrEqualTo: headerView.topAnchor, constant: BearySpace.sm),
            titleLabel.bottomAnchor.constraint(lessThanOrEqualTo: headerView.bottomAnchor, constant: -BearySpace.sm),
        ])
    }

    private func buildBody() {
        // 内容区可滚动（标签多时整区滚）：日记本横排 →
        // 标签竖列 → 暗格／收藏／回收站分组卡（2026-12-13 Li 定 v8）。
        bodyView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(bodyView)
        NSLayoutConstraint.activate([
            bodyView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            bodyView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            bodyView.topAnchor.constraint(equalTo: headerView.bottomAnchor),
            bodyView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        ])
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.showsVerticalScrollIndicator = false
        bodyView.addSubview(scrollView)
        contentStack.axis = .vertical
        contentStack.spacing = BearySpace.xxl
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(contentStack)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: bodyView.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: bodyView.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: bodyView.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bodyView.safeAreaLayoutGuide.bottomAnchor),
            contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: BearySpace.sm),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -BearySpace.lg),
            contentStack.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor),
            contentStack.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor),
        ])
        // Keep the original owner, default-book seeding and shelf geometry before
        // opening. No archive reads for a drawer that has never been revealed.
        reloadContent(prepareOnly: true)
    }

    /// 重算日记本／标签／篇数并重建内容区（打开抽屉时调用，数据恒新）。
    /// 篇数口径与旧合集页一致：visibleLocalEntries（暗格／上锁篇不计）。
    func reloadContent(prepareOnly: Bool = false) {
        invalidateBookCounts()
        tagWork?.cancel()
        tagGroupLoadGeneration += 1
        let nextAccount = SessionManager.shared.currentUser?.id ?? -1
        let nextOwner = BearyBookmarkStore.currentOwner()
        if accountId != nextAccount || (bookSelectionOwner != nil && bookSelectionOwner != nextOwner) {
            expandedTagParents.removeAll()
            selectedTagFilter = nil
            // The previous book selection must not carry into a new owner.
            if currentBookScope != .uncategorized {
                currentBookScope = .uncategorized
                onSwitchBook?(.uncategorized)
            }
        }
        bookSelectionOwner = nextOwner
        accountId = nextAccount
        // The existing default-book seeder can write. Do not enter it when
        // the catalogue is unavailable or recovery evidence says it is not empty.
        if BearyDiaryBookStore.completeExportState(accountId: accountId) != nil {
            BearyDiaryBookStore.ensureDefaultBooksSeeded(
                accountId: accountId,
                lifeName: NSLocalizedString("books.default.life", comment: ""),
                workName: NSLocalizedString("books.default.work", comment: ""))
        }
        let readableState = BearyDiaryBookStore.completeExportState(accountId: accountId)
        let state = readableState ?? BearyDiaryBookStore.State()
        books = state.books
        let liveBookIds = Set(books.map { $0.id })
        coverViewCache = coverViewCache.filter { liveBookIds.contains($0.key) }
        // Deleted shelves return to the real unassigned bucket, never an
        // invalid named scope or an implicit global tag projection.
        if readableState != nil, case .book(let currentBookId) = currentBookScope,
           !books.contains(where: { $0.id == currentBookId }) {
            currentBookScope = .uncategorized
            selectedTagFilter = nil
            onSwitchBook?(.uncategorized)
        }
        tagRowWavies.removeAll()
        bookSelectionRows.removeAll()
        for arranged in contentStack.arrangedSubviews {
            contentStack.removeArrangedSubview(arranged)
            arranged.removeFromSuperview()
        }
        contentStack.addArrangedSubview(makeBooksSection(readable: readableState != nil))
        let pendingTagSection = makeTagsSection(groups: [], ready: false)
        contentStack.addArrangedSubview(pendingTagSection)
        contentStack.addArrangedSubview(makeGroupCard())
        guard !prepareOnly else { return }
        refreshBookCounts()
        refreshTagGroups(into: pendingTagSection)
    }

    private func invalidateBookCounts() {
        countGeneration += 1
        countWork?.cancel()
        countWork = nil
        for row in bookSelectionRows where row.button.isEnabled {
            row.count.text = "—"
            row.button.accessibilityLabel = row.title
        }
    }

    private func refreshBookCounts() {
        let owner = BearyBookmarkStore.currentOwner()
        guard owner == bookSelectionOwner, UIApplication.shared.isProtectedDataAvailable,
              let clear = BearyLocalClearDurableState.captureLocalMutation(),
              let proof = BearyEntrySyncStore.RowSnapshot.capture(),
              let url = BearyEntrySyncStore.revisionMarkerURL(accountId: owner.accountId),
              let marker = BearyEntrySyncStore.TagMarkerIdentity.capture(url) else { return }
        let generation = countGeneration
        let work = DispatchWorkItem { [weak self] in
            guard self != nil, proof.current(), BearyLocalClearDurableState.acceptsLocalMutation(clear),
                  BearyEntrySyncStore.TagMarkerIdentity.capture(url) == marker else { return }
            let stamp = BearyTimelineViewController.tagFilterBookStamp(accountId: owner.accountId, scope: .uncategorized)
            guard let assignments = BearyDiaryBookStore.completeExportState(accountId: owner.accountId)?.assignments,
                  let counts = BearyLocalClearDurableState.withLocalMutation(clear, {
                      Self.bookCounts(accountId: owner.accountId, assignments: assignments)
                  }) else { return }
            DispatchQueue.main.async {
                guard let self, self.countGeneration == generation, self.isOpen || self.interactiveOpenActive,
                      self.bookSelectionOwner == owner, owner == BearyBookmarkStore.currentOwner(),
                      UIApplication.shared.isProtectedDataAvailable,
                      BearyLocalClearDurableState.acceptsLocalMutation(clear), proof.current(),
                      BearyEntrySyncStore.TagMarkerIdentity.capture(url) == marker,
                      stamp == BearyTimelineViewController.tagFilterBookStamp(accountId: owner.accountId, scope: .uncategorized)
                else { return }
                for row in self.bookSelectionRows where row.button.isEnabled {
                    let count: Int
                    switch row.scope {
                    case .book(let id): count = counts.named[id] ?? 0
                    case .uncategorized: count = counts.uncategorized
                    case .all: continue
                    }
                    let text = NSString.localizedStringWithFormat(NSLocalizedString("books.count", comment: "") as NSString, count) as String
                    row.count.text = text
                    row.button.accessibilityLabel = row.title + "，" + text
                }
            }
        }
        countWork = work
        projectionQueue.async(execute: work)
    }

    // Preserve display normalization, fallback and visibility. A visible legacy
    // row without an id belongs to the unassigned shelf, not a named book.
    nonisolated private static func bookCounts(accountId: Int, assignments: [String: String]) -> (named: [String: Int], uncategorized: Int) {
        var named: [String: Int] = [:]
        var uncategorized = 0
        for entry in BearyDiaryBookStore.visibleLocalEntries(accountId: accountId) {
            if let id = entry.id, let book = assignments[id] {
                named[book, default: 0] += 1
            } else {
                uncategorized += 1
            }
        }
        return (named, uncategorized)
    }

    private func makeSectionHeader(_ text: String) -> UIView {
        let label = UILabel()
        label.font = BearyDynamicType.captionFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.gray
        label.text = text
        label.numberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        label.accessibilityTraits.insert(.header)
        label.translatesAutoresizingMaskIntoConstraints = false
        let wrapper = UIView()
        wrapper.translatesAutoresizingMaskIntoConstraints = false
        wrapper.addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: wrapper.topAnchor),
            label.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor),
            label.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor, constant: BearyTimelineDrawerMetrics.sideMargin),
            label.trailingAnchor.constraint(lessThanOrEqualTo: wrapper.trailingAnchor, constant: -BearyTimelineDrawerMetrics.sideMargin),
        ])
        return wrapper
    }

    // MARK: - 日记本横排

    private func makeBooksSection(readable: Bool) -> UIView {
        let section = UIStackView()
        section.axis = .vertical
        section.spacing = BearySpace.md
        section.addArrangedSubview(makeSectionHeader(NSLocalizedString("books.title", comment: "")))
        let booksScroll = UIScrollView()
        booksScrollView = booksScroll
        booksScroll.showsHorizontalScrollIndicator = false
        booksScroll.translatesAutoresizingMaskIntoConstraints = false
        let row = UIStackView()
        row.axis = .horizontal
        row.spacing = BearySpace.md
        row.alignment = .top
        row.translatesAutoresizingMaskIntoConstraints = false
        booksScroll.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: booksScroll.contentLayoutGuide.topAnchor),
            row.bottomAnchor.constraint(equalTo: booksScroll.contentLayoutGuide.bottomAnchor),
            row.leadingAnchor.constraint(equalTo: booksScroll.contentLayoutGuide.leadingAnchor, constant: BearyTimelineDrawerMetrics.sideMargin),
            row.trailingAnchor.constraint(equalTo: booksScroll.contentLayoutGuide.trailingAnchor, constant: -BearyTimelineDrawerMetrics.sideMargin),
            booksScroll.heightAnchor.constraint(equalTo: row.heightAnchor),
        ])
        row.addArrangedSubview(makeUncategorizedCell(readable: readable))
        for book in books {
            row.addArrangedSubview(makeBookCell(book: book))
        }
        row.addArrangedSubview(makeCreateBookCell())
        section.addArrangedSubview(booksScroll)
        return section
    }

    private func makeCellLabel(text: String, font: UIFont, color: UIColor) -> UILabel {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = font
        label.adjustsFontForContentSizeCategory = true
        label.textColor = color
        label.text = text
        label.numberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        return label
    }

    /// 选中波浪线：贴文字下缘、宽随文字（label 自适应宽，见各格约束）；
    /// 未选中也占位（日记本格高一致，切换选中不跳高），只藏线。
    private func makeWavyUnderline(seedText: String, isSelected: Bool) -> BearyDrawerWavyUnderlineView {
        let wavy = BearyDrawerWavyUnderlineView(seedText: seedText)
        wavy.isHidden = !isSelected
        if isSelected {
            // 行建好插入抽屉后才有 window，下一轮再画入，避免建行时空播。
            DispatchQueue.main.async { [weak wavy] in
                guard let wavy = wavy, wavy.window != nil, !wavy.isHidden else { return }
                wavy.animateDrawIn()
            }
        }
        return wavy
    }

    private func makeBookCell(book: BearyDiaryBook) -> BearyHit44Button {
        let button = BearyHit44Button(type: .custom)
        button.bearyAddPressFeedback()
        button.tag = books.firstIndex(where: { $0.id == book.id }) ?? 0
        let title = book.bearyCoverDisplayName.nonBlank ?? NSLocalizedString("books.title", comment: "")
        button.accessibilityLabel = title
        button.accessibilityHint = NSLocalizedString("collections.book_actions_hint", comment: "")
        button.accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: NSLocalizedString("books.rename", comment: "")) { [weak self] _ in
                guard let self = self else { return false }
                self.presentEditSheet(book: book)
                return true
            },
            UIAccessibilityCustomAction(name: NSLocalizedString("books.delete", comment: "")) { [weak self] _ in
                guard let self = self else { return false }
                self.confirmDelete(book: book)
                return true
            },
            makeCloseAccessibilityAction(),
        ]
        let coverView: BearyDiaryBookCoverView
        if let cached = coverViewCache[book.id] {
            coverView = cached
        } else {
            coverView = BearyDiaryBookCoverView()
            coverViewCache[book.id] = coverView
        }
        coverView.setMotionSuspended(coverMotionSuspended)
        coverView.configure(book: book, accountId: accountId)
        let spine = UIView()
        spine.backgroundColor = BearyColors.alpha(BearyColors.ink, BearyTimelineDrawerMetrics.bookSpineAlpha)
        spine.translatesAutoresizingMaskIntoConstraints = false
        let spineLine = UIView()
        spineLine.backgroundColor = BearyColors.alpha(BearyColors.bg, BearyTimelineDrawerMetrics.bookSpineLineAlpha)
        spineLine.translatesAutoresizingMaskIntoConstraints = false
        if coverView.viewWithTag(BearyTimelineDrawerMetrics.bookSpineTag) == nil {
            spine.tag = BearyTimelineDrawerMetrics.bookSpineTag
            coverView.addSubview(spine)
            coverView.addSubview(spineLine)
            NSLayoutConstraint.activate([
            spine.topAnchor.constraint(equalTo: coverView.topAnchor),
            spine.bottomAnchor.constraint(equalTo: coverView.bottomAnchor),
            spine.leadingAnchor.constraint(equalTo: coverView.leadingAnchor),
            spine.widthAnchor.constraint(equalToConstant: BearyTimelineDrawerMetrics.bookSpineWidth),
            spineLine.topAnchor.constraint(equalTo: coverView.topAnchor),
            spineLine.bottomAnchor.constraint(equalTo: coverView.bottomAnchor),
            spineLine.leadingAnchor.constraint(equalTo: spine.trailingAnchor),
            spineLine.widthAnchor.constraint(equalToConstant: BearyTimelineDrawerMetrics.bookSpineLineWidth),
            ])
        }
        let isCurrent = currentBookScope == .book(book.id)
        if isCurrent { button.accessibilityTraits.insert(.selected) }
        let nameLabel = makeCellLabel(text: title, font: BearyDynamicType.secondaryFont(),
                                      color: BearyColors.ink)
        let wavy = makeWavyUnderline(seedText: book.bearyCoverDisplayName, isSelected: isCurrent)
        let countLabel = makeCellLabel(text: "—", font: BearyDynamicType.captionFont(), color: BearyColors.gray)
        bookSelectionRows.append((.book(book.id), button, wavy, countLabel, title))
        button.addSubview(coverView)
        button.addSubview(nameLabel)
        button.addSubview(wavy)
        button.addSubview(countLabel)
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: BearyTimelineDrawerMetrics.bookCellWidth),
            coverView.topAnchor.constraint(equalTo: button.topAnchor),
            coverView.leadingAnchor.constraint(equalTo: button.leadingAnchor),
            coverView.trailingAnchor.constraint(equalTo: button.trailingAnchor),
            coverView.heightAnchor.constraint(equalTo: coverView.widthAnchor, multiplier: BearyTimelineDrawerMetrics.bookCoverAspectRatio),
            nameLabel.topAnchor.constraint(equalTo: coverView.bottomAnchor, constant: BearySpace.sm),
            nameLabel.leadingAnchor.constraint(equalTo: button.leadingAnchor),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: button.trailingAnchor),
            wavy.topAnchor.constraint(equalTo: nameLabel.bottomAnchor),
            wavy.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            wavy.trailingAnchor.constraint(equalTo: nameLabel.trailingAnchor),
            wavy.heightAnchor.constraint(equalToConstant: BearyTimelineDrawerMetrics.wavyHeight),
            countLabel.topAnchor.constraint(equalTo: wavy.bottomAnchor),
            countLabel.leadingAnchor.constraint(equalTo: button.leadingAnchor),
            countLabel.trailingAnchor.constraint(equalTo: button.trailingAnchor),
            countLabel.bottomAnchor.constraint(equalTo: button.bottomAnchor),
        ])
        button.addTarget(self, action: #selector(bookCellTapped(_:)), for: .touchUpInside)
        button.addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(bookCellLongPressed(_:))))
        return button
    }

    /// A virtual shelf for entries with no assignment. It is not a stored
    /// notebook, cannot be edited/deleted, and reuses the same two-tap route.
    private func makeUncategorizedCell(readable: Bool) -> BearyHit44Button {
        let button = BearyHit44Button(type: .custom)
        button.bearyAddPressFeedback()
        let title = NSLocalizedString("books.uncategorized", comment: "")
        button.accessibilityLabel = readable ? title : title + "，" + NSLocalizedString("common.load_failed", comment: "")
        button.isEnabled = readable
        button.accessibilityCustomActions = [makeCloseAccessibilityAction()]
        let isCurrent = currentBookScope == .uncategorized
        if isCurrent { button.accessibilityTraits.insert(.selected) }
        let cover = UIView()
        cover.backgroundColor = BearyColors.surface1
        cover.layer.cornerRadius = BearyCorners.single
        cover.clipsToBounds = true
        cover.translatesAutoresizingMaskIntoConstraints = false
        let icon = UIImageView(image: BearyIconImages.image(named: "icon_diary", pointSize: BearyTimelineDrawerMetrics.createPlusSize))
        icon.tintColor = BearyColors.ink
        icon.isAccessibilityElement = false
        icon.translatesAutoresizingMaskIntoConstraints = false
        cover.addSubview(icon)
        let nameLabel = makeCellLabel(text: title, font: BearyDynamicType.secondaryFont(),
                                      color: BearyColors.ink)
        let wavy = makeWavyUnderline(seedText: title, isSelected: isCurrent)
        let countLabel = makeCellLabel(text: "—", font: BearyDynamicType.captionFont(), color: BearyColors.gray)
        bookSelectionRows.append((.uncategorized, button, wavy, countLabel, title))
        button.addSubview(cover)
        button.addSubview(nameLabel)
        button.addSubview(wavy)
        button.addSubview(countLabel)
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: BearyTimelineDrawerMetrics.bookCellWidth),
            cover.topAnchor.constraint(equalTo: button.topAnchor),
            cover.leadingAnchor.constraint(equalTo: button.leadingAnchor),
            cover.trailingAnchor.constraint(equalTo: button.trailingAnchor),
            cover.heightAnchor.constraint(equalTo: cover.widthAnchor, multiplier: BearyTimelineDrawerMetrics.bookCoverAspectRatio),
            icon.centerXAnchor.constraint(equalTo: cover.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: cover.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: BearyTimelineDrawerMetrics.createPlusSize),
            icon.heightAnchor.constraint(equalToConstant: BearyTimelineDrawerMetrics.createPlusSize),
            nameLabel.topAnchor.constraint(equalTo: cover.bottomAnchor, constant: BearySpace.sm),
            nameLabel.leadingAnchor.constraint(equalTo: button.leadingAnchor),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: button.trailingAnchor),
            wavy.topAnchor.constraint(equalTo: nameLabel.bottomAnchor),
            wavy.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            wavy.trailingAnchor.constraint(equalTo: nameLabel.trailingAnchor),
            wavy.heightAnchor.constraint(equalToConstant: BearyTimelineDrawerMetrics.wavyHeight),
            countLabel.topAnchor.constraint(equalTo: wavy.bottomAnchor),
            countLabel.leadingAnchor.constraint(equalTo: button.leadingAnchor),
            countLabel.trailingAnchor.constraint(equalTo: button.trailingAnchor),
            countLabel.bottomAnchor.constraint(equalTo: button.bottomAnchor),
        ])
        button.addTarget(self, action: #selector(uncategorizedCellTapped), for: .touchUpInside)
        return button
    }

    @objc private func uncategorizedCellTapped() {
        guard bookSelectionOwner == BearyBookmarkStore.currentOwner() else { reloadContent(); return }
        let accountId = SessionManager.shared.currentUser?.id ?? -1
        guard BearyDiaryBookStore.completeExportState(accountId: accountId) != nil else { reloadContent(); return }
        if currentBookScope == .uncategorized {
            onOpenBook?(.uncategorized, nil)
        } else {
            switchCurrentBook(to: .uncategorized)
        }
    }

    /// 切换当前日记本：标签范围随之重算，已选标签重置回「全部」
    /// （同名标签在不同本互不影响，旧本的选中不得带进新本）。
    private func switchCurrentBook(to scope: BearyDiaryBookScope) {
        guard currentBookScope != scope else { return }
        currentBookScope = scope
        expandedTagParents.removeAll()
        selectedTagFilter = nil
        // Same horizontal row/scroll position, only the selection mark changes.
        for row in bookSelectionRows {
            let selected = row.scope == scope
            row.wavy.isHidden = !selected
            if selected {
                row.button.accessibilityTraits.insert(.selected)
                if row.wavy.window != nil { row.wavy.animateDrawIn() }
            } else {
                row.button.accessibilityTraits.remove(.selected)
            }
        }
        // Remove old scope before telling the host. Late replies are fenced by
        // generation/owner/bookStamp and cannot refill this placeholder.
        replaceTagGroupSource(animateScopeChange: true)
        onSwitchBook?(scope)
    }

    private func makeCreateBookCell() -> BearyHit44Button {
        let button = BearyHit44Button(type: .custom)
        button.bearyAddPressFeedback()
        button.accessibilityLabel = NSLocalizedString("books.create", comment: "")
        button.accessibilityCustomActions = [makeCloseAccessibilityAction()]
        let dashed = BearyDrawerDashedCoverView()
        // 普通 UIView 子视图会吞按钮 touchUpInside：点虚线框曾无任何反应。
        dashed.isUserInteractionEnabled = false
        let plus = UIImageView(image: BearyIconImages.image(named: "icon_plus", pointSize: BearyTimelineDrawerMetrics.createPlusSize))
        plus.tintColor = BearyColors.gray
        plus.translatesAutoresizingMaskIntoConstraints = false
        dashed.addSubview(plus)
        NSLayoutConstraint.activate([
            plus.centerXAnchor.constraint(equalTo: dashed.centerXAnchor),
            plus.centerYAnchor.constraint(equalTo: dashed.centerYAnchor),
            plus.widthAnchor.constraint(equalToConstant: BearyTimelineDrawerMetrics.createPlusSize),
            plus.heightAnchor.constraint(equalToConstant: BearyTimelineDrawerMetrics.createPlusSize),
        ])
        // The dashed cover and plus are sufficient visually. The button keeps
        // its full localized accessibility name and existing creation action.
        button.addSubview(dashed)
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: BearyTimelineDrawerMetrics.bookCellWidth),
            dashed.topAnchor.constraint(equalTo: button.topAnchor),
            dashed.leadingAnchor.constraint(equalTo: button.leadingAnchor),
            dashed.trailingAnchor.constraint(equalTo: button.trailingAnchor),
            dashed.heightAnchor.constraint(equalTo: dashed.widthAnchor, multiplier: BearyTimelineDrawerMetrics.bookCoverAspectRatio),
            dashed.bottomAnchor.constraint(equalTo: button.bottomAnchor),
        ])
        button.addTarget(self, action: #selector(createBookCellTapped), for: .touchUpInside)
        return button
    }

    @objc private func bookCellTapped(_ sender: BearyHit44Button) {
        guard bookSelectionOwner == BearyBookmarkStore.currentOwner() else { reloadContent(); return }
        guard sender.tag < books.count else { return }
        let book = books[sender.tag]
        if currentBookScope == .book(book.id) {
            let flight = captureCoverFlight(from: sender)
            onOpenBook?(.book(book), flight)
        } else {
            switchCurrentBook(to: .book(book.id))
        }
    }

    /// 封面飞入捕获：先冻结横排＋纵滚（停惯性、防漂移）与抽屉交互，
    /// 再截封面快照（含书脊子视图）并记 window 源帧。面板静止无
    /// transform，冻结后源帧不再变；景深层被快照定格，落地切回
    /// 本内页 live 封面。截不到返回 nil 并立即解冻（降级纯视差）。
    /// 解冻走载荷 onFinished（转场完成/减动效降级时宿主保证调用）。
    private func captureCoverFlight(from button: BearyHit44Button) -> BearyBookCoverFlight? {
        guard !UIAccessibility.isReduceMotionEnabled,
              let coverView = button.subviews.first(where: { $0 is BearyDiaryBookCoverView }) else { return nil }
        freezeScrolling(true)
        view.isUserInteractionEnabled = false
        view.layoutIfNeeded()
        guard let snapshot = coverView.snapshotView(afterScreenUpdates: false) else {
            freezeScrolling(false)
            view.isUserInteractionEnabled = true
            return nil
        }
        let sourceFrame = coverView.convert(coverView.bounds, to: nil)
        return BearyBookCoverFlight(snapshot: snapshot, sourceFrameInWindow: sourceFrame, sourceView: coverView, targetView: nil) { [weak self, weak coverView] in
            coverView?.alpha = 1
            self?.freezeScrolling(false)
            self?.view.isUserInteractionEnabled = true
        }
    }

    /// 冻结/解冻抽屉两层滚动：关 pan 手势停减速惯性，isScrollEnabled
    /// 锁 offset；解冻恢复。幂等。
    private func freezeScrolling(_ frozen: Bool) {
        for scroll in [scrollView, booksScrollView].compactMap({ $0 }) {
            if frozen {
                scroll.panGestureRecognizer.isEnabled = false
                scroll.panGestureRecognizer.isEnabled = true
                scroll.setContentOffset(scroll.contentOffset, animated: false)
            }
            scroll.isScrollEnabled = !frozen
        }
    }

    @objc private func bookCellLongPressed(_ sender: UILongPressGestureRecognizer) {
        guard sender.state == .began,
              let button = sender.view as? BearyHit44Button,
              button.tag < books.count else { return }
        confirmBookMenu(book: books[button.tag])
    }

    @objc private func createBookCellTapped() {
        presentEditSheet(book: nil)
    }

    private func presentEditSheet(book: BearyDiaryBook?) {
        // 日记本免费默认本外 1 本、Plus 不限：超额只冻结新建，存量本照常。
        // 计数只数默认本外的本（extraBookCount），默认两本不占额。
        if book == nil,
           BearyDiaryBookStore.extraBookCount(in: books,
                                              lifeName: NSLocalizedString("books.default.life", comment: ""),
                                              workName: NSLocalizedString("books.default.work", comment: ""))
               >= BearyPlusGate.freeDiaryBookLimit,
           !BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser) {
            BearyPlusGate.presentPlusPage(from: self)
            return
        }
        // 不再 presented 非空就静默 return 吞点按：BearySystemSheet.present
        // 自走呈现链顶、退场中补弹；链顶已是编辑 sheet 时才拦连点叠弹。
        guard !(BearyPlusGate.topPresenter(from: self) is BearyDiaryBookEditViewController) else { return }
        let sheet = BearyDiaryBookEditViewController(book: book)
        sheet.onSaved = { [weak self] _ in
            self?.reloadContent()
        }
        BearySystemSheet.present(sheet, from: self)
    }

    /// 长按本书：重命名／删除／取消（删本只解除归类，不删日记）。
    private func confirmBookMenu(book: BearyDiaryBook) {
        BearyConfirmSheet.show(from: self,
                               title: book.bearyCoverDisplayName.nonBlank ?? NSLocalizedString("books.title", comment: ""),
                               message: nil,
                               actions: [
                                BearyConfirmSheet.Action(title: NSLocalizedString("books.rename", comment: ""), style: .default) { [weak self] in
                                    self?.presentEditSheet(book: book)
                                },
                                BearyConfirmSheet.Action(title: NSLocalizedString("books.delete", comment: ""), style: .destructive) { [weak self] in
                                    self?.confirmDelete(book: book)
                                },
                                BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel),
                               ])
    }

    private func confirmDelete(book: BearyDiaryBook) {
        BearyConfirmSheet.show(from: self,
                               title: NSLocalizedString("books.delete_title", comment: ""),
                               message: NSLocalizedString("books.delete_message", comment: ""),
                               actions: [
                                BearyConfirmSheet.Action(title: NSLocalizedString("books.delete", comment: ""), style: .destructive) { [weak self] in
                                    guard let self = self else { return }
                                    let accountId = SessionManager.shared.currentUser?.id ?? -1
                                    guard BearyDiaryBookStore.deleteBook(accountId: accountId, bookId: book.id) else {
                                        BearyToast.show(in: self.view, message: NSLocalizedString("common.operation_failed_retry", comment: ""))
                                        return
                                    }
                                    self.reloadContent()
                                },
                                BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel),
                               ])
    }

    // MARK: - 标签竖列单选

    private var expandedTagParents = Set<String>()

    private var tagGroupLoadGeneration = 0

    private func refreshTagGroups(into placeholder: UIView, animateScopeChange: Bool = false) {
        let owner = BearyBookmarkStore.currentOwner()
        guard bookSelectionOwner == owner,
              let clear = BearyLocalClearDurableState.captureLocalMutation(),
              let proof = BearyEntrySyncStore.RowSnapshot.capture() else { return }
        tagGroupLoadGeneration += 1
        let generation = tagGroupLoadGeneration
        let scope = currentBookScope
        let work = DispatchWorkItem { [weak self, weak placeholder] in
            guard self != nil, placeholder != nil, proof.current(), BearyLocalClearDurableState.acceptsLocalMutation(clear) else { return }
            let bookStamp = BearyTimelineViewController.tagFilterBookStamp(accountId: owner.accountId, scope: scope)
            let assignments: [String: String]? = scope == .all ? [:]
                : BearyDiaryBookStore.completeExportState(accountId: owner.accountId)?.assignments
            let projection = assignments.flatMap { _ in BearyTagStats.strictProjection(accountId: owner.accountId, proof: proof) }
            let tagEntries: [(id: String, tags: [String])] = (projection?.entries ?? []).compactMap { entry in
                guard let id = entry.id, let assignments,
                      scope.contains(entryId: id, assignments: assignments) else { return nil }
                return (id, entry.tags ?? [])
            }
            let groups = projection?.complete == true ? BearyTagPath.groups(tagEntries) : []
            DispatchQueue.main.async {
                guard let self, let placeholder, self.tagGroupLoadGeneration == generation,
                      self.currentBookScope == scope, self.bookSelectionOwner == owner,
                      BearyBookmarkStore.currentOwner() == owner,
                      BearyLocalClearDurableState.acceptsLocalMutation(clear), proof.current(),
                      bookStamp == BearyTimelineViewController.tagFilterBookStamp(accountId: owner.accountId, scope: scope),
                      let index = self.contentStack.arrangedSubviews.firstIndex(of: placeholder) else { return }
                self.tagRowWavies.removeAll()
                self.contentStack.removeArrangedSubview(placeholder)
                placeholder.removeFromSuperview()
                let admit: () -> Bool = { [weak self] in
                    guard let self, self.tagGroupLoadGeneration == generation else { return false }
                    guard self.currentBookScope == scope, self.bookSelectionOwner == owner,
                          BearyBookmarkStore.currentOwner() == owner,
                          BearyLocalClearDurableState.acceptsLocalMutation(clear), proof.current(),
                          bookStamp == BearyTimelineViewController.tagFilterBookStamp(accountId: owner.accountId, scope: scope)
                    else { self.retireTagGroupSource(); return false }
                    return true
                }
                let section = self.makeTagsSection(groups: groups, ready: projection?.complete == true, admit: admit)
                self.contentStack.insertArrangedSubview(section, at: index)
                if animateScopeChange, projection?.complete == true, BearyMotion.animated(true),
                   !UIAccessibility.isReduceMotionEnabled, UIView.areAnimationsEnabled {
                    section.alpha = 0.25
                    section.transform = CGAffineTransform(translationX: 0, y: -3)
                    UIView.animate(withDuration: BearyMotion.micro, delay: 0, options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState]) {
                        section.alpha = 1
                        section.transform = .identity
                    }
                }
            }
        }
        tagWork = work
        projectionQueue.async(execute: work)
    }

    @objc private func retireTagGroupSource() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.retireTagGroupSource() }
            return
        }
        invalidateBookCounts()
        if isOpen || interactiveOpenActive { refreshBookCounts() }
        replaceTagGroupSource(animateScopeChange: false)
    }

    private func replaceTagGroupSource(animateScopeChange: Bool) {
        tagWork?.cancel()
        tagGroupLoadGeneration += 1
        guard contentStack.arrangedSubviews.count > 1 else { return }
        let old = contentStack.arrangedSubviews[1]
        contentStack.removeArrangedSubview(old)
        old.removeFromSuperview()
        tagRowWavies.removeAll()
        // The new scope heading is visible even while its verified tags are pending.
        // Never keep an earlier book's tag names, selected state or counts.
        let sameOwner = bookSelectionOwner == BearyBookmarkStore.currentOwner()
        let placeholder = sameOwner
            ? makeTagsSection(groups: [], ready: false) : UIView()
        contentStack.insertArrangedSubview(placeholder, at: 1)
        if sameOwner, viewIfLoaded?.window != nil, isOpen || interactiveOpenActive {
            refreshTagGroups(into: placeholder, animateScopeChange: animateScopeChange)
        }
    }

    private func makeTagsSection(groups: [BearyTagPath.Group], ready: Bool = true,
                                 admit: (() -> Bool)? = nil) -> UIView {
        let section = UIStackView()
        section.axis = .vertical
        // 标签行间不另加间距：基准行距即行高 46（Li 定收紧版）；
        // 标题下保留 8pt 间隔，见下方 setCustomSpacing。
        section.spacing = 0
        let headerText: String
        let bookName: String?
        switch currentBookScope {
        case .all: bookName = nil
        case .uncategorized: bookName = NSLocalizedString("books.uncategorized", comment: "")
        case .book(let id): bookName = books.first(where: { $0.id == id })?.bearyCoverDisplayName
        }
        if let bookName {
            headerText = String(format: NSLocalizedString("timeline.drawer.tags.book", tableName: "BookDrawer", comment: ""), bookName)
        } else {
            headerText = NSLocalizedString("timeline.drawer.tags.all", tableName: "BookDrawer", comment: "")
        }
        let clear = BearyHit44Button(type: .custom)
        clear.setImage(BearyIconImages.image(named: "icon_close", pointSize: 16), for: .normal)
        clear.tintColor = BearyColors.gray
        clear.accessibilityLabel = NSLocalizedString("common.clear", comment: "")
        let hitWidth = clear.widthAnchor.constraint(equalToConstant: 44)
        hitWidth.priority = .defaultHigh
        hitWidth.isActive = true
        clear.isHidden = true
        let owner = bookSelectionOwner
        let scope = currentBookScope
        clear.addAction(UIAction { [weak self, weak clear] _ in
            guard let self, let clear, self.fallbackTagClear === clear,
                  owner == BearyBookmarkStore.currentOwner(), self.currentBookScope == scope,
                  self.selectedTagFilter != nil else { return }
            self.selectedTagFilter = nil
            self.animateTagSelection(nil)
            self.onSelectTagFilter?(nil)
        }, for: .touchUpInside)
        fallbackTagClear = clear
        let header = UIStackView(arrangedSubviews: [makeSectionHeader(headerText), clear])
        header.alignment = .center
        section.addArrangedSubview(header)
        section.setCustomSpacing(BearySpace.sm, after: header)
        // No duplicate All row; the selected tag itself cancels on retap.
        for group in groups {
            let parent = makeTagRow(tag: group.name, count: group.aggregateCount,
                                    showsChevron: group.children.isEmpty, admit: admit)
            guard !group.children.isEmpty else {
                section.addArrangedSubview(parent)
                continue
            }
            let key = BearyTagPath.key(group.name)
            let children = UIStackView()
            children.axis = .vertical
            for child in group.children {
                children.addArrangedSubview(makeTagRow(tag: child.name, count: child.count,
                    displayTitle: BearyTagPath.components(child.name)?.child, indented: true, admit: admit))
            }
            let selectedChild = group.children.contains { $0.name == selectedTagFilter }
            children.isHidden = !(expandedTagParents.contains(key) || selectedChild)
            let disclosure = BearyHit44Button(type: .custom)
            disclosure.bearyAddPressFeedback()
            disclosure.widthAnchor.constraint(equalToConstant: 44).isActive = true
            disclosure.setImage(BearyIconImages.image(named: children.isHidden
                ? "icon_chevron_right" : "icon_chevron_down", pointSize: 16), for: .normal)
            disclosure.accessibilityLabel = NSLocalizedString(children.isHidden
                ? "tag.expand_children" : "tag.collapse_children", comment: "")
            disclosure.tintColor = BearyColors.gray
            disclosure.addAction(UIAction { [weak self, weak children, weak disclosure] _ in
                guard let self, let children, let disclosure, admit?() == true else { return }
                let expand = children.isHidden
                if expand { self.expandedTagParents.insert(key) }
                else { self.expandedTagParents.remove(key) }
                children.isHidden = !expand
                self.refreshFallbackTagClear()
                disclosure.setImage(BearyIconImages.image(named: expand
                    ? "icon_chevron_down" : "icon_chevron_right", pointSize: 16), for: .normal)
                disclosure.accessibilityLabel = NSLocalizedString(expand
                    ? "tag.collapse_children" : "tag.expand_children", comment: "")
            }, for: .touchUpInside)
            let row = UIStackView(arrangedSubviews: [parent, disclosure])
            row.axis = .horizontal
            section.addArrangedSubview(row)
            section.addArrangedSubview(children)
        }
        refreshFallbackTagClear()
        if groups.isEmpty && ready {
            let hint = UILabel()
            hint.font = BearyDynamicType.captionFont()
            hint.adjustsFontForContentSizeCategory = true
            hint.textColor = BearyColors.gray
            hint.text = NSLocalizedString("collections.tags_empty", comment: "")
            hint.translatesAutoresizingMaskIntoConstraints = false
            let hintWrapper = UIView()
            hintWrapper.translatesAutoresizingMaskIntoConstraints = false
            hintWrapper.addSubview(hint)
            NSLayoutConstraint.activate([
                hint.topAnchor.constraint(equalTo: hintWrapper.topAnchor),
                hint.bottomAnchor.constraint(equalTo: hintWrapper.bottomAnchor),
                hint.leadingAnchor.constraint(equalTo: hintWrapper.leadingAnchor, constant: BearyTimelineDrawerMetrics.sideMargin),
                hint.trailingAnchor.constraint(lessThanOrEqualTo: hintWrapper.trailingAnchor, constant: -BearyTimelineDrawerMetrics.sideMargin),
            ])
            section.addArrangedSubview(hintWrapper)
        }
        return section
    }

    /// 标签行波浪线注册表（reloadContent 重建时清空）：点选当下
    /// 新选行波浪线画入、旧选行藏线；建行本身不播（makeWavyUnderline
    /// 对已选行下一轮画入）。图标恒普通色，选中只靠波浪线。
    private var tagRowWavies: [(tag: String, wavy: BearyDrawerWavyUnderlineView,
        button: BearyHit44Button, indicator: UIImageView, showsChevron: Bool)] = []

    // A deleted/renamed tag, collapsed parent or incomplete projection can
    // remove the selected row. Keep a single non-disclosing way to clear it.
    private weak var fallbackTagClear: BearyHit44Button?

    private func refreshFallbackTagClear() {
        guard let selectedTagFilter else { fallbackTagClear?.isHidden = true; return }
        let visible = tagRowWavies.contains {
            $0.tag == selectedTagFilter && $0.button.superview?.isHidden == false
        }
        fallbackTagClear?.isHidden = visible
    }

    private func animateTagSelection(_ next: String?) {
        refreshFallbackTagClear()
        for row in tagRowWavies {
            let selected = row.tag == next
            row.wavy.isHidden = !selected
            row.indicator.image = BearyIconImages.image(named: selected ? "icon_close" : "icon_chevron_right", pointSize: 16)
            row.indicator.isHidden = !selected && !row.showsChevron
            if selected {
                row.button.accessibilityTraits.insert(.selected)
                row.button.accessibilityHint = NSLocalizedString("common.clear", comment: "")
                if row.wavy.window != nil { row.wavy.animateDrawIn() }
            } else {
                row.button.accessibilityTraits.remove(.selected)
                row.button.accessibilityHint = nil
            }
        }
    }

    /// 标签行：图标＋名＋篇数；选中波浪线、×，再次点选取消。
    private func makeTagRow(tag: String, count: Int, displayTitle: String? = nil,
                            indented: Bool = false, showsChevron: Bool = true, admit: (() -> Bool)? = nil) -> BearyHit44Button {
        let button = BearyHit44Button(type: .custom)
        button.bearyAddPressFeedback()
        let title = displayTitle ?? tag
        let isSelected = selectedTagFilter == tag
        button.accessibilityLabel = tag + "，" + (NSString.localizedStringWithFormat(NSLocalizedString("books.count", comment: "") as NSString, count) as String)
        if isSelected {
            button.accessibilityTraits.insert(.selected)
            button.accessibilityHint = NSLocalizedString("common.clear", comment: "")
        }
        button.accessibilityCustomActions = [makeCloseAccessibilityAction()]
        let icon = UIImageView(image: BearyIconImages.image(named: "icon_tag", pointSize: BearyTimelineDrawerMetrics.createPlusSize))
        icon.tintColor = BearyColors.ink
        icon.isAccessibilityElement = false
        icon.translatesAutoresizingMaskIntoConstraints = false
        let titleLabel = makeCellLabel(text: title, font: BearyDynamicType.secondaryFont(), color: BearyColors.ink)
        titleLabel.numberOfLines = 0
        titleLabel.lineBreakMode = .byCharWrapping
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        let countLabel = makeCellLabel(
            text: NSString.localizedStringWithFormat(NSLocalizedString("books.count", comment: "") as NSString, count) as String,
            font: BearyDynamicType.captionFont(), color: BearyColors.gray)
        countLabel.numberOfLines = 0
        countLabel.lineBreakMode = .byWordWrapping
        countLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        countLabel.textAlignment = .right
        let wavy = makeWavyUnderline(seedText: title, isSelected: isSelected)
        // 建行不另播：已选行画入由 makeWavyUnderline 下一轮触发；
        // 点选当下的画入/藏线由 tagRowWavies 注册表驱动。
        let indicator = UIImageView(image: BearyIconImages.image(named: isSelected ? "icon_close" : "icon_chevron_right", pointSize: 16))
        indicator.tintColor = BearyColors.gray
        indicator.contentMode = .scaleAspectFit
        indicator.translatesAutoresizingMaskIntoConstraints = false
        indicator.isAccessibilityElement = false
        indicator.isUserInteractionEnabled = false
        indicator.isHidden = !isSelected && !showsChevron
        tagRowWavies.append((tag: tag, wavy: wavy, button: button, indicator: indicator, showsChevron: showsChevron))
        button.addSubview(indicator)
        button.addSubview(icon)
        button.addSubview(titleLabel)
        button.addSubview(countLabel)
        button.addSubview(wavy)
        NSLayoutConstraint.activate([
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: BearyTimelineDrawerMetrics.tagRowHeight),
            icon.leadingAnchor.constraint(equalTo: button.leadingAnchor, constant: BearyTimelineDrawerMetrics.sideMargin + (indented ? BearySpace.lg : 0)),
            icon.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: BearyTimelineDrawerMetrics.createPlusSize),
            icon.heightAnchor.constraint(equalToConstant: BearyTimelineDrawerMetrics.createPlusSize),
            titleLabel.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: BearySpace.md),
            titleLabel.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            titleLabel.topAnchor.constraint(greaterThanOrEqualTo: button.topAnchor, constant: BearySpace.xs),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: countLabel.leadingAnchor, constant: -BearySpace.sm),
            countLabel.widthAnchor.constraint(lessThanOrEqualTo: button.widthAnchor, multiplier: 0.35),
            countLabel.trailingAnchor.constraint(equalTo: indicator.leadingAnchor, constant: -BearySpace.md),
            countLabel.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            countLabel.topAnchor.constraint(greaterThanOrEqualTo: button.topAnchor, constant: BearySpace.xs),
            countLabel.bottomAnchor.constraint(lessThanOrEqualTo: button.bottomAnchor, constant: -BearySpace.xs),
            indicator.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -BearyTimelineDrawerMetrics.sideMargin),
            indicator.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            indicator.widthAnchor.constraint(equalToConstant: 16),
            indicator.heightAnchor.constraint(equalToConstant: 16),
            // Reserve the underline even when hidden, so selection never changes row height.
            wavy.topAnchor.constraint(equalTo: titleLabel.bottomAnchor),
            wavy.bottomAnchor.constraint(lessThanOrEqualTo: button.bottomAnchor, constant: -BearySpace.xs),
            wavy.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            wavy.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor),
            wavy.heightAnchor.constraint(equalToConstant: BearyTimelineDrawerMetrics.wavyHeight),
        ])
        button.addAction(UIAction { [weak self] _ in
            guard let self = self, admit?() == true else { return }
            // Retap the current tag to cancel without a second All row.
            let next: String? = self.selectedTagFilter == tag ? nil : tag
            self.selectedTagFilter = next
            self.animateTagSelection(next)
            self.onSelectTagFilter?(next)
        }, for: .touchUpInside)
        return button
    }

    // MARK: - 暗格／收藏／回收站分组卡

    private func makeGroupCard() -> UIView {
        let card = BearySettingsUI.makeCutoutCardView(cornerRadius: BearyCorners.single)
        card.backgroundColor = BearyColors.surface1
        card.layer.cornerRadius = BearyCorners.single
        card.clipsToBounds = true
        card.translatesAutoresizingMaskIntoConstraints = false
        // 分隔线左缩对齐标题左缘（16 边距＋36 图标容器＋12 间距＝64），
        // 与设置分组卡同法包容器承接缩进、右缘贴卡边，不再全宽穿过图标列。
        func makeGroupDivider() -> UIView {
            let separator = BearyDividerView.make()
            let wrap = UIView()
            wrap.translatesAutoresizingMaskIntoConstraints = false
            wrap.addSubview(separator)
            NSLayoutConstraint.activate([
                separator.topAnchor.constraint(equalTo: wrap.topAnchor),
                separator.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 64),
                separator.trailingAnchor.constraint(equalTo: wrap.trailingAnchor),
                separator.bottomAnchor.constraint(equalTo: wrap.bottomAnchor),
            ])
            return wrap
        }
        let rows: [UIView] = [
            makeGroupRow(iconName: "icon_archive", titleKey: "drawer.archived", action: #selector(didTapArchivedRow)),
            makeGroupDivider(),
            makeGroupRow(iconName: "icon_bookmark", titleKey: "drawer.favorites", action: #selector(didTapFavoritesRow)),
            makeGroupDivider(),
            makeGroupRow(iconName: "icon_trash", titleKey: "timeline.drawer.trash", action: #selector(didTapTrashRow)),
        ]
        let stack = UIStackView(arrangedSubviews: rows)
        stack.axis = .vertical
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.topAnchor),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
        ])
        let wrapper = UIView()
        wrapper.translatesAutoresizingMaskIntoConstraints = false
        wrapper.addSubview(card)
        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: wrapper.topAnchor),
            card.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor),
            card.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor, constant: BearyTimelineDrawerMetrics.sideMargin),
            card.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor, constant: -BearyTimelineDrawerMetrics.sideMargin),
        ])
        return wrapper
    }

    /// 分组卡行：图标＋名称＋chevron（官方手绘包图标，逐个不撞形）。
    /// 图标与设置页统一挖空（Li 2026-12-17 定，只此分组卡三行）：
    /// 保留原 36pt 图标槽、18pt 灰图标；共用卡片底层真镂空，不给槽绘制假底色。
    private func makeGroupRow(iconName: String, titleKey: String, action: Selector) -> BearyHit44Button {
        let button = BearyHit44Button(type: .custom)
        button.bearyAddPressFeedback()
        button.accessibilityLabel = NSLocalizedString(titleKey, comment: "")
        button.accessibilityCustomActions = [makeCloseAccessibilityAction()]
        let icon = BearySettingsUI.makeRowIcon(iconName) { $0.isAccessibilityElement = false }
        let titleLabel = makeCellLabel(text: NSLocalizedString(titleKey, comment: ""), font: BearyDynamicType.secondaryFont(), color: BearyColors.ink)
        let chevron = BearySettingsUI.makeChevron()
        button.addSubview(icon)
        button.addSubview(titleLabel)
        button.addSubview(chevron)
        NSLayoutConstraint.activate([
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: BearyTimelineDrawerMetrics.rowHeight),
            icon.leadingAnchor.constraint(equalTo: button.leadingAnchor, constant: BearySpace.lg),
            icon.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: BearySpace.md),
            titleLabel.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: chevron.leadingAnchor, constant: -BearySpace.sm),
            chevron.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -BearySpace.lg),
            chevron.centerYAnchor.constraint(equalTo: button.centerYAnchor),
        ])
        button.addTarget(self, action: action, for: .touchUpInside)
        return button
    }


    /// 读屏关闭动作（标题与内容行共用）：抽屉 modal 锁焦点、无可见
    /// 关闭钮，读屏用户靠它（或 escape 手势）关抽屉。
    private func makeCloseAccessibilityAction() -> UIAccessibilityCustomAction {
        UIAccessibilityCustomAction(name: NSLocalizedString("timeline.drawer.close", comment: ""), target: self, selector: #selector(closeViaAccessibilityAction))
    }

    @objc private func closeViaAccessibilityAction() -> Bool {
        guard isOpen else { return false }
        close(animated: true)
        return true
    }

    /// 系统 escape 手势（双指 Z）关抽屉。
    override func accessibilityPerformEscape() -> Bool {
        guard isOpen else { return false }
        close(animated: true)
        return true
    }

    @objc private func didTapTrashRow() {
        onOpenTrash?()
    }

    @objc private func didTapArchivedRow() {
        onOpenArchived?()
    }

    @objc private func didTapFavoritesRow() {
        onOpenFavorites?()
    }

    // MARK: - 开／关

    /// 打开抽屉（已打开时 no-op；减动效时 duration 0 瞬时到位）。
    /// hapticOnSettle 只给交互松手落位（Li 2026-12-13 22:26）：动画落停
    /// 且真到位才 selection；菜单钮点按与程序化开关不震。
    func open(animated: Bool, velocity: CGFloat = 0, hapticOnSettle: Bool = false) {
        interactiveOpenActive = false
        if isOpen && progress >= BearyTimelineDrawerMetrics.progressOpen {
            // 已全开早退也要健康校验：打开态失活／后台后 animator
            // 已失效时，早退会把模糊永久留在画面上。
            if (blurAnimatorSuspect || blurAnimator?.state != .active),
               !view.isHidden {
                rebuildBlurAnimatorFromCurrentProgress()
            }
            // A close grab suspends cover motion even without travel.
            // No settle callback follows this already-open early return.
            // Keep a real in-flight settle frozen until its own completion.
            if settleAnimator == nil, !view.isHidden {
                setCoverMotionSuspended(false)
            }
            return
        }
        // 只有从关到开的真过渡才移读屏焦点；交互关闭不够弹回打开态
        // 时焦点本就在抽屉内，不抢。
        let wasOpen = isOpen
        // 揭露过渡期冻结封面景深，落位完成才恢复（neutral 按落位姿态校准）。
        setCoverMotionSuspended(true)
        if wasOpen == false { scheduleContentReloadIfNeeded(animated: animated) }
        isOpen = true
        view.isHidden = false
        view.setNeedsLayout()
        view.layoutIfNeeded()
        if wasOpen == false, !blurAnimatorFreshForSession {
            rebuildBlurAnimatorForOpenSession()
        } else if blurAnimatorSuspect {
            // 交互关闭弹回打开：会话中途失活过，旧 animator 可能
            // 已失效，只 prepare 救不回来，按当前进度重建。
            rebuildBlurAnimatorFromCurrentProgress()
        } else {
            prepareBlurAnimatorIfNeeded()
        }
        animateProgress(to: BearyTimelineDrawerMetrics.progressOpen, animated: animated, velocity: velocity) { [weak self] in
            guard let self = self else { return }
            if hapticOnSettle && self.progress >= BearyTimelineDrawerMetrics.progressOpen {
                BearyHaptics.selection()
            }
            self.onOpenStateChanged?(true)
            if self.isOpen, self.progress >= BearyTimelineDrawerMetrics.progressOpen {
                self.setCoverMotionSuspended(false)
            }
            if wasOpen == false {
                UIAccessibility.post(notification: .screenChanged, argument: self.titleLabel)
            }
        }
    }

    /// 关闭抽屉（已关好时 no-op；交互打开中途取消也走这里滑回并隐藏）。
    /// hapticOnSettle 口径同 open：只给交互松手落位，落停真到位才震。
    func close(animated: Bool, velocity: CGFloat = 0, hapticOnSettle: Bool = false, completion: (() -> Void)? = nil) {
        interactiveOpenActive = false
        // 会话结束清理须在早退之前：交互打开未位移即取消时 isOpen
        // 仍假、progress 在关闭位，早退会把本会话的已重建／已刷新
        // 标志漏到下次打开（跳过重建与刷新）。下次打开重建 animator
        // ＋重新刷新内容；未跑的延后刷新凭代次作废。落位中途被抓取
        // 打断时完成回调不跑，靠下次打开会话重建兜底，不在这里提前
        // 失效（关闭动画还要用模糊）。
        blurAnimatorFreshForSession = false
        contentReloadedForSession = false
        contentReloadGeneration += 1
        countWork?.cancel()
        countGeneration += 1
        tagWork?.cancel()
        tagGroupLoadGeneration += 1
        if !isOpen && progress <= BearyTimelineDrawerMetrics.progressClosed {
            completion?()
            return
        }
        setCoverMotionSuspended(true)
        isOpen = false
        animateProgress(to: BearyTimelineDrawerMetrics.progressClosed, animated: animated, velocity: velocity) { [weak self] in
            guard let self = self else { return }
            if hapticOnSettle && self.progress <= BearyTimelineDrawerMetrics.progressClosed {
                BearyHaptics.selection()
            }
            self.view.isHidden = true
            self.invalidateBookCounts()
            // 隐藏后系统可能丢弃暂停 effect 动画：主动失效，
            // 不留写 fraction 不驱动画面的旧 animator 到下次打开。
            self.invalidateBlurAnimator()
            self.onOpenStateChanged?(false)
            completion?()
        }
    }

    /// 打开会话内容刷新：全量 reload 延到下一 runloop，首帧先跟手／
    /// 起落位，内容在模糊下刷新；瞬时打开（无动画／减动效，无模糊
    /// 遮掩）同步刷新防可见跳变。每会话只刷一次。
    private func scheduleContentReloadIfNeeded(animated: Bool) {
        guard !contentReloadedForSession else { return }
        contentReloadedForSession = true
        guard animated, !UIAccessibility.isReduceMotionEnabled else {
            reloadContent()
            return
        }
        contentReloadGeneration += 1
        let generation = contentReloadGeneration
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.contentReloadGeneration == generation,
                  self.isOpen || self.interactiveOpenActive else { return }
            self.reloadContent()
        }
    }

    /// 交互打开开始（宿主左边缘 pan .began）：记下起播进度、亮出视图。
    func beginInteractiveOpen() {
        guard !isOpen else { return }
        // 落位中途抓取：先停落位动画并把 progress 同步到呈现进度，
        // 起播基线即画面当前值，跟手不跳回终值。
        interruptSettleForGrab()
        setCoverMotionSuspended(true)
        scheduleContentReloadIfNeeded(animated: true)
        interactiveOpenActive = true
        interactiveStartProgress = progress
        view.isHidden = false
        view.setNeedsLayout()
        view.layoutIfNeeded()
        rebuildBlurAnimatorForOpenSession()
        applyProgress()
    }

    /// 交互打开跟手（宿主左边缘 pan .changed）：进度＝起播进度＋手指位移／面板宽。
    func updateInteractiveOpen(translationX: CGFloat) {
        guard interactiveOpenActive else { return }
        let width = drawerWidth
        guard width > BearyTimelineDrawerMetrics.progressClosed else { return }
        progress = min(max(interactiveStartProgress + translationX / width, BearyTimelineDrawerMetrics.progressClosed), BearyTimelineDrawerMetrics.progressOpen)
        applyProgress()
    }

    /// 交互打开松手（宿主左边缘 pan .ended）：滑过 1/3 或一甩即开，不够滑回。
    func finishInteractiveOpen(velocity: CGFloat) {
        guard interactiveOpenActive else { return }
        interactiveOpenActive = false
        if progress > BearyTimelineDrawerMetrics.completionThreshold || velocity > BearyTimelineDrawerMetrics.flickVelocity {
            // 起始为关、落位为开，真改状态才带落位振动；不够滑回不震。
            open(animated: true, velocity: velocity, hapticOnSettle: true)
        } else {
            close(animated: true, velocity: velocity)
        }
    }

    /// 交互打开被系统取消（来电/控制中心打断）：一律回原态（关），
    /// 不按松手阈值提交——与 EdgeDismiss/灯箱取消弹回同口径
    /// （动效叠加修复 2026-12-21 一致性项）。
    func cancelInteractiveOpen() {
        guard interactiveOpenActive else { return }
        interactiveOpenActive = false
        close(animated: true)
    }

    /// 交互关闭被系统取消：一律回原态（开），不提交关闭。
    func cancelInteractiveClose() {
        open(animated: true)
    }

    /// 交互关闭开始（面板左滑／内容左滑的 .began）：记下起播进度。
    func beginInteractiveClose() {
        interactiveOpenActive = false
        // 同 beginInteractiveOpen：落位中途抓取从呈现进度接续。
        interruptSettleForGrab()
        setCoverMotionSuspended(true)
        closePanStartProgress = progress
    }

    /// 停掉在跑的落位动画，progress 同步到呈现进度（与画面同值）：
    /// 落位块内 progress 已写终值，不同步则抓取基线是终值、首帧跟手跳变；
    /// 旧 animator 的 completion 凭代次失效，不误藏视图／不误报状态。
    private func interruptSettleForGrab() {
        settleGeneration += 1
        stopBlurDisplayLink()
        if let running = settleAnimator, running.isRunning {
            running.pauseAnimation()
            if let presented = presentedProgress(),
               !UIAccessibility.isReduceMotionEnabled {
                progress = min(max(presented,
                                   BearyTimelineDrawerMetrics.progressClosed),
                               BearyTimelineDrawerMetrics.progressOpen)
            } else {
                progress = settleStartProgress + (settleTargetProgress - settleStartProgress) * running.fractionComplete
            }
            running.stopAnimation(false)
            running.finishAnimation(at: .current)
        }
        settleAnimator = nil
        applyProgress()
    }

    /// 交互关闭跟手（.changed）：进度＝起播进度＋手指位移／面板宽。
    func updateInteractiveClose(translationX: CGFloat) {
        let width = drawerWidth
        guard width > BearyTimelineDrawerMetrics.progressClosed else { return }
        progress = min(max(closePanStartProgress + translationX / width, BearyTimelineDrawerMetrics.progressClosed), BearyTimelineDrawerMetrics.progressOpen)
        applyProgress()
    }

    /// 交互关闭松手（.ended）：滑回超 1/3 或向左一甩即关，不够弹回打开态。
    func finishInteractiveClose(velocity: CGFloat) {
        if progress < BearyTimelineDrawerMetrics.progressOpen - BearyTimelineDrawerMetrics.completionThreshold || velocity < -BearyTimelineDrawerMetrics.flickVelocity {
            // 起始为开、落位为关，真改状态才带落位振动；不够弹回不震。
            close(animated: true, velocity: velocity, hapticOnSettle: true)
        } else {
            open(animated: true, velocity: velocity)
        }
    }

    // MARK: - 内部

    /// 按当前进度摆内容：面板底色静止，内容缩放＋模糊随进度
    /// （applyContentEffect），再通知宿主平移首页。blurProgress
    /// 只给落位动画块用：块内 progress 已写终值，模糊先停在起值、
    /// 由 displayLink 逐帧对齐呈现缩放，免得直写终值跳变清晰。
    private func applyProgress(blurProgress: CGFloat? = nil) {
        // 落位中 layout 也会调这里且 progress 已是终值：模糊按呈现
        // 缩放取进度，不直写终值跳变（displayLink 同口径逐帧对齐）。
        var effectiveBlurProgress = blurProgress ?? progress
        if blurProgress == nil, settleAnimator?.isRunning == true,
           let presented = presentedProgress() {
            effectiveBlurProgress = presented
        }
        applyContentEffect(blurProgress: effectiveBlurProgress)
        onProgressChanged?(progress)
    }

    /// 呈现缩放反推呈现进度（落位动画中与画面同值）；无呈现层 nil。
    private func presentedProgress() -> CGFloat? {
        guard let presented = contentView.layer.presentation()?.transform.m11 else { return nil }
        let closed = BearyTimelineDrawerMetrics.contentScaleClosed
        let span = BearyTimelineDrawerMetrics.progressOpen - closed
        return (presented - closed) / span
    }

    /// 内容缩放＋真模糊（Li 2026-12-14 定 v6）：scale 0.92→1.0
    /// 左中锚点（contentView 与面板同尺寸，矩阵 tx=(s−1)×宽/2
    /// 即绕左缘中点缩放，不动 anchorPoint 免 Auto Layout 错位）；
    /// 模糊强度上限 0.65、随进度线性消退。减动效：不缩放不模糊，
    /// 内容 alpha 随进度淡入（点按打开另有淡入，见 animateProgress）。
    private func applyContentEffect(blurProgress: CGFloat) {
        let p = min(max(progress, BearyTimelineDrawerMetrics.progressClosed),
                    BearyTimelineDrawerMetrics.progressOpen)
        if UIAccessibility.isReduceMotionEnabled {
            contentView.transform = .identity
            if !reduceMotionFading { contentView.alpha = p }
            setBlurFraction(BearyTimelineDrawerMetrics.progressClosed)
            return
        }
        contentView.alpha = BearyTimelineDrawerMetrics.progressOpen
        let scale = BearyTimelineDrawerMetrics.contentScaleClosed
            + (BearyTimelineDrawerMetrics.progressOpen - BearyTimelineDrawerMetrics.contentScaleClosed) * p
        let width = contentView.bounds.width > BearyTimelineDrawerMetrics.progressClosed
            ? contentView.bounds.width : drawerWidth
        contentView.transform = CGAffineTransform(
            a: scale, b: BearyTimelineDrawerMetrics.progressClosed,
            c: BearyTimelineDrawerMetrics.progressClosed, d: scale,
            tx: (scale - BearyTimelineDrawerMetrics.progressOpen) * width / 2,
            ty: BearyTimelineDrawerMetrics.progressClosed)
        setBlurFraction(blurFraction(forProgress: blurProgress))
    }

    /// 进度→模糊强度：上限×(1−p) 线性，单值函数开/关同一直线，
    /// 拖多少糊多少，全开才归零，无中途硬切。
    private func blurFraction(forProgress p: CGFloat) -> CGFloat {
        let ratio = min(max(BearyTimelineDrawerMetrics.progressOpen - p,
                            BearyTimelineDrawerMetrics.progressClosed),
                        BearyTimelineDrawerMetrics.progressOpen)
        return BearyTimelineDrawerMetrics.blurMaxFraction * ratio
    }

    /// 作废模糊 animator：停掉并清 effect／藏模糊层，下次 prepare
    /// 按 pendingBlurFraction 重建。暂停 scrub 的内部 effect 动画会被
    /// 系统在隐藏／后台／modal／深浅切换时丢弃，丢弃后写
    /// fractionComplete 不再驱动画面且无从检测（state 仍 active、
    /// fraction 读回正常），只能在会话边界主动失效重建。
    private func invalidateBlurAnimator() {
        if let animator = blurAnimator {
            blurAnimator = nil
            if animator.state == .active {
                animator.stopAnimation(true)
            } else if animator.state == .stopped {
                animator.finishAnimation(at: .current)
            }
        }
        blurView.effect = nil
        blurView.isHidden = true
    }

    /// 每次打开会话重建模糊 animator（见 invalidateBlurAnimator）：
    /// 两条打开路径（菜单点按／左边缘跟手）共用同一 progress 与模糊
    /// 公式，会话开始换新 animator 后全程只 scrub 它。
    private func rebuildBlurAnimatorForOpenSession() {
        // 落位中途反向打开时 pending 可能落后呈现值一帧：先按呈现
        // 进度对齐，新 animator 首帧强度与画面同值不跳变。
        if !UIAccessibility.isReduceMotionEnabled, let presented = presentedProgress() {
            pendingBlurFraction = blurFraction(forProgress: presented)
        }
        invalidateBlurAnimator()
        blurAnimatorFreshForSession = true
        prepareBlurAnimatorIfNeeded()
    }

    /// 按当前真实进度失效重建模糊 animator（回前台／回 active／
    /// 深浅切换／弹回／早退健康校验共用）：不盲信 pending——
    /// 落位中途进后台时 pending 可能停在目标或旧值；落位在跑时
    /// 呈现进度与画面同值，优先它，减动效恒清晰。
    private func rebuildBlurAnimatorFromCurrentProgress(allowInactive: Bool = false) {
        let effective: CGFloat
        if UIAccessibility.isReduceMotionEnabled {
            effective = BearyTimelineDrawerMetrics.progressOpen
        } else if settleAnimator?.isRunning == true,
                  let presented = presentedProgress() {
            effective = presented
        } else {
            effective = progress
        }
        pendingBlurFraction = blurFraction(forProgress: effective)
        // 失活当下（控制中心盖着等）重建会被系统再次挂起：只失效
        // 并保留可疑标记，等 didBecomeActive 再重建。回前台那条路
        // 状态同为 inactive，由 allowInactive 放行。
        if !allowInactive,
           UIApplication.shared.applicationState == .inactive {
            invalidateBlurAnimator()
            blurAnimatorSuspect = true
            return
        }
        invalidateBlurAnimator()
        prepareBlurAnimatorIfNeeded()
        setBlurFraction(pendingBlurFraction)
        // prepare 被 window／后台守卫挡住没建成时保留可疑标记，
        // didBecomeActive 兜底重试，不吞掉这次重建。
        blurAnimatorSuspect = blurAnimator == nil
            && !UIAccessibility.isReduceMotionEnabled
    }

    /// 预建模糊 scrub 动画器：首帧拖动时现建会让 effect 从无到有
    /// 跳一帧，装配时先建好暂停，之后只 scrub fractionComplete。
    /// 已有 animator 非 active（被系统停掉／完成）即失效重建。
    private func prepareBlurAnimatorIfNeeded() {
        if let animator = blurAnimator, animator.state != .active {
            BearyLog.debug(tag: "DrawerBlur", message: "animator state \(animator.state.rawValue) fraction \(animator.fractionComplete) progress \(progress), rebuilding")
            invalidateBlurAnimator()
        }
        // 后台只记 pending、不建 animator：后台 layout 触发的
        // applyProgress 若在此重建，新 animator 随即被系统挂起，
        // 回前台 prepare 见已有 animator 只写 fraction，可能写到
        // 已失效的 animator 上。willEnterForeground 时状态为
        // inactive 不是 background，重建不受此守卫影响。
        guard blurAnimator == nil, view.window != nil,
              UIApplication.shared.applicationState != .background else { return }
        blurView.effect = nil
        let animator = UIViewPropertyAnimator(
            duration: BearyTimelineDrawerMetrics.blurScrubDuration, curve: .linear) { [weak self] in
            self?.blurView.effect = UIBlurEffect(style: .systemUltraThinMaterial)
        }
        animator.pauseAnimation()
        blurAnimator = animator
        blurView.isHidden = false
        animator.fractionComplete = pendingBlurFraction
    }

    /// scrub 模糊强度：暂停的 property animator 驱动 effect，
    /// fractionComplete 即强度刻度；真模糊不叠清晰层、不发光。
    /// 每帧直写当前值（无微步门限）；模糊层在抽屉可见期间恒
    /// 不藏，强度 0 即 effect 为空，不靠显隐切换进出画面。
    /// 尚未上屏建不了 animator 时先记 pending，上屏即补写。
    private func setBlurFraction(_ fraction: CGFloat) {
        let clamped = min(max(fraction, BearyTimelineDrawerMetrics.progressClosed),
                          BearyTimelineDrawerMetrics.blurMaxFraction)
        pendingBlurFraction = clamped
        prepareBlurAnimatorIfNeeded()
        guard let animator = blurAnimator else { return }
        blurView.isHidden = false
        animator.fractionComplete = clamped
    }

    /// 落位逐帧对齐模糊：呈现缩放反推呈现进度（与宿主位移同拍，
    /// 不靠 fractionComplete 的时间刻度猜），强度随之消退。
    @objc private func blurDisplayLinkTick() {
        guard settleAnimator?.isRunning == true else {
            stopBlurDisplayLink()
            setBlurFraction(blurFraction(forProgress: progress))
            return
        }
        if let presented = presentedProgress() {
            setBlurFraction(blurFraction(forProgress: presented))
        }
    }

    private func startBlurDisplayLink() {
        stopBlurDisplayLink()
        let link = CADisplayLink(target: self, selector: #selector(blurDisplayLinkTick))
        link.add(to: .main, forMode: .common)
        blurDisplayLink = link
    }

    private func stopBlurDisplayLink() {
        blurDisplayLink?.invalidate()
        blurDisplayLink = nil
    }

    /// 进度动画（Li 2026-12-14 定 v6）：落位弹簧 response 0.38、
    /// dampingRatio 0.92，高阻尼近无过冲；初速匹配松手速度
    /// （相对剩余距离倍率、封顶），快甩跟速、点按从静止起步。
    /// 内容缩放／宿主位移靠 animator 插值同拍，模糊强度由
    /// displayLink 逐帧对齐呈现缩放。减动效瞬时到位，点按打开
    /// 内容淡入（跟手打开 alpha 已随进度，不重播淡入）。
    private func animateProgress(to target: CGFloat, animated: Bool, velocity: CGFloat = 0, completion: (() -> Void)? = nil) {
        // 反向落位同抓取口径：停旧动画、以呈现进度为新起播值。
        interruptSettleForGrab()
        let generation = settleGeneration
        let startProgress = progress
        let distance = abs(target - progress)
        guard animated, !UIAccessibility.isReduceMotionEnabled, distance > BearyTimelineDrawerMetrics.progressClosed else {
            progress = target
            applyProgress()
            if animated, UIAccessibility.isReduceMotionEnabled,
               target >= BearyTimelineDrawerMetrics.progressOpen,
               startProgress <= BearyTimelineDrawerMetrics.progressClosed {
                contentView.alpha = BearyTimelineDrawerMetrics.progressClosed
                reduceMotionFading = true
                UIView.animate(withDuration: BearyMotion.normal, animations: { [weak self] in
                    self?.contentView.alpha = BearyTimelineDrawerMetrics.progressOpen
                }, completion: { [weak self] _ in
                    self?.reduceMotionFading = false
                })
            }
            completion?()
            return
        }
        let width = drawerWidth
        let distancePoints = distance * width
        // 朝目标的松手速度（逆向或无速度为 0，弹簧从静止起步）。
        let towardVelocity: CGFloat = (target > progress) == (velocity > BearyTimelineDrawerMetrics.progressClosed) ? abs(velocity) : BearyTimelineDrawerMetrics.progressClosed
        var initialVelocity = BearyTimelineDrawerMetrics.progressClosed
        if towardVelocity > BearyTimelineDrawerMetrics.progressClosed, distancePoints > BearyTimelineDrawerMetrics.progressClosed {
            initialVelocity = min(towardVelocity / distancePoints,
                                  BearyTimelineDrawerMetrics.springVelocityCap)
        }
        let timing = UISpringTimingParameters(
            mass: BearyTimelineDrawerMetrics.progressOpen,
            stiffness: BearyTimelineDrawerMetrics.springStiffness,
            damping: BearyTimelineDrawerMetrics.springDamping,
            initialVelocity: CGVector(dx: initialVelocity,
                                      dy: BearyTimelineDrawerMetrics.progressClosed))
        // spring timing 下 duration 被忽略、实际时长由刚度／阻尼决定
        // （response 0.38 已换算进刚度），此处传 response 只作占位。
        let animator = UIViewPropertyAnimator(
            duration: BearyTimelineDrawerMetrics.springResponse, timingParameters: timing)
        animator.addAnimations {
            self.progress = target
            self.applyProgress(blurProgress: startProgress)
        }
        animator.addCompletion { [weak self] _ in
            guard let self = self, self.settleGeneration == generation else { return }
            self.settleAnimator = nil
            self.stopBlurDisplayLink()
            self.setBlurFraction(self.blurFraction(forProgress: self.progress))
            completion?()
        }
        settleAnimator = animator
        settleStartProgress = startProgress
        settleTargetProgress = target
        animator.startAnimation()
        startBlurDisplayLink()
    }

    /// 面板左滑关闭（1:1 跟手；滑回超 1/3 或向左一甩即关，不够弹回打开态）。
    /// 位移取在不动的容器 view 坐标系里量（与 BearyEdgeDismiss 同口径）。
    /// 左滑关闭只认内容列内的起手：全宽背景层右区是首页圆角
    /// 切口，归宿主关闭手势，收了会两路双驱动。
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldReceive touch: UITouch) -> Bool {
        guard gestureRecognizer === closePanRecognizer else { return true }
        return touch.location(in: panelView).x < drawerWidth
    }

    @objc private func handleClosePan(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began:
            beginInteractiveClose()
        case .changed:
            updateInteractiveClose(translationX: pan.translation(in: view).x)
        case .ended:
            updateInteractiveClose(translationX: pan.translation(in: view).x)
            finishInteractiveClose(velocity: pan.velocity(in: view).x)
        case .cancelled, .failed:
            cancelInteractiveClose()
        default:
            break
        }
    }
}

/// 选中波浪线（2026-12-15 Li 定预览 v3）：品牌橙粗线圆头，整条
/// 2.5 个缓波，波距／振幅按文字种子微调不均匀，收尾微上扬；
/// 长度由约束跟文本宽，本视图只按 bounds 画。
private final class BearyDrawerWavyUnderlineView: UIView {
    private let lineLayer = CAShapeLayer()
    private let seed: Int

    init(seedText: String) {
        seed = seedText.unicodeScalars.reduce(0) { $0 + Int($1.value) }
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        lineLayer.fillColor = UIColor.clear.cgColor
        lineLayer.lineWidth = BearyTimelineDrawerMetrics.wavyLineWidth
        lineLayer.lineCap = .round
        lineLayer.lineJoin = .round
        updateLineColor()
        layer.addSublayer(lineLayer)
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        lineLayer.frame = bounds
        lineLayer.path = wavyPath().cgPath
    }

    /// 画入：描边从左到右长出来（减动效直达终值）。
    func animateDrawIn() {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        let animation = CABasicAnimation(keyPath: "strokeEnd")
        animation.fromValue = BearyTimelineDrawerMetrics.progressClosed
        animation.toValue = BearyTimelineDrawerMetrics.progressOpen
        animation.duration = BearyMotion.normal
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        lineLayer.add(animation, forKey: "wavyDrawIn")
    }

    /// CGColor 赋值即固化：深浅切换时按当前 trait 重刷品牌橙。
    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle {
            updateLineColor()
        }
    }

    private func updateLineColor() {
        lineLayer.strokeColor = BearyColors.orange.resolvedColor(with: traitCollection).cgColor
    }

    private func wavyPath() -> UIBezierPath {
        let path = UIBezierPath()
        let inset = BearyTimelineDrawerMetrics.wavyLineWidth / 2
        let width = bounds.width - BearyTimelineDrawerMetrics.wavyLineWidth
        guard width > 0 else { return path }
        let centerY = bounds.height / 2
        // 2.5 个缓波＝5 个半波；波距与振幅逐段微差（种子轮换），
        // 不做几何对称的小碎波。
        let fractions: [CGFloat] = [0, 0.18, 0.39, 0.58, 0.79, 1]
        let amplitudes: [CGFloat] = [0, -1, 0.85, -1.15, 0.7, -0.35]
        let shift = seed % amplitudes.count
        var points: [CGPoint] = []
        for index in fractions.indices {
            let amplitude = amplitudes[(index + shift) % amplitudes.count]
                * BearyTimelineDrawerMetrics.wavyAmplitude
            let tilt = -BearyTimelineDrawerMetrics.wavyTilt * fractions[index]
            points.append(CGPoint(x: inset + width * fractions[index],
                                  y: centerY + amplitude + tilt))
        }
        path.move(to: points[0])
        for index in 1..<points.count {
            let peak = points[index]
            if index == points.count - 1 {
                path.addQuadCurve(to: peak, controlPoint: peak)
            } else {
                let mid = CGPoint(x: (peak.x + points[index + 1].x) / 2,
                                  y: (peak.y + points[index + 1].y) / 2)
                path.addQuadCurve(to: mid, controlPoint: peak)
            }
        }
        return path
    }
}

/// 新建日记本格：虚线圆角框（自旧合集页搬入，合集页已删）。
private final class BearyDrawerDashedCoverView: UIView {
    private let borderLayer = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = .clear
        updateBorderColor()
        borderLayer.fillColor = UIColor.clear.cgColor
        borderLayer.lineWidth = BearyTimelineDrawerMetrics.dashLineWidth
        borderLayer.lineDashPattern = BearyTimelineDrawerMetrics.dashPattern
        layer.addSublayer(borderLayer)
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        borderLayer.frame = bounds
        borderLayer.path = UIBezierPath(roundedRect: bounds, cornerRadius: BearyCorners.single).cgPath
    }

    /// CGColor 赋值即固化：深浅切换时按当前 trait 重刷虚线色。
    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle {
            updateBorderColor()
        }
    }

    private func updateBorderColor() {
        borderLayer.strokeColor = BearyColors.alpha(BearyColors.gray, BearyTimelineDrawerMetrics.dashLineAlpha)
            .resolvedColor(with: traitCollection).cgColor
    }
}
