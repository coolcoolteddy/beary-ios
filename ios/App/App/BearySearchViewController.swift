import UIKit
import CoreText

// ===== beary 原生搜索页 =====
// 网页对照：~/workspace/teddy_site/beary.html 内 #searchPage（结构、文案、状态口径）
//   与 .srch-* CSS（尺寸见行内注释）；后端对照：~/workspace/teddy_beary/worker.js
//   GET /beary/api/search（见下方“接口对照”）。
// 容器契约：本页只负责搜索与渲染，不含顶栏/底栏分段器（容器 SceneDelegate 侧提供，
//   与其他内容页同口径）；点日记只回调 onOpenEntry，
//   点返回只回调 onBack，跳转与个人主页打开一律由容器接线，本页不 present、不 push、不碰导航。
// 页结构（网页 #searchPage 同口径）：页顶返回行（返回钮 + “搜索”标题，随内容滚出）
//   + 搜索框（sticky：滚出后贴在安全区顶 6px 处）+ 状态区 / 结果区。
//   （2026-10-29 第 21 项：框下“正在搜索…”行已删；搜索进行时只转框内圈，尾行仅用于失败重试。）
// 分区：只有「我的日记」一组。
// 约束：颜色只用 BearyColors；图标只走 icon_* 资产 + BearyIconImages；
//   不新增 UIGlassEffect，不用 SF Symbol；部署目标 iOS 15.0、Swift 5.0——
//   只用闭包回调，不用 async/await，不用 if-let 简写；无 force unwrap；
//   不用裸 id 变量名（条目标识一律叫 entryId、用户标识一律叫 userId）。

// MARK: - 接口对照（本地优先：本页只搜本机 FTS，不再发服务端搜索）
//
//   本页搜索只走 BearyMineSearchIndex（本机 FTS），结果只有「我的日记」一组；
//   服务端 GET /beary/api/search 的公开／用户两条腿本页不再调用。
//   SearchResult 的 users／entries 字段为旧接口遗留，本页不再读取；
//   BearySearchCache.Snapshot.users 仅为旧快照解码兼容保留。
//   - 回调线程：本地 FTS 在后台线程算、回主线程交结果，碰 UI 前必须 DispatchQueue.main.async。

// 113：最近搜索标题行——只扩“清除”热区、不撑高行高：
// BearyHit44Button 的 point(inside:) 已扩到 44，但栈行本身的 hitTest 在点落到
// 行外（与下一行 8pt 间距内）时不会转发；本行重写 point(inside:)/hitTest，
// 把清除钮扩后矩形内的点也认作行内并转发给钮，视觉帧与行高一字不动。
// 行上方的扩出部分仍在父栈 hit 路径之外（容器边界所限），不虚报 44。
final class BearySearchViewController: UIViewController, UITextFieldDelegate, UIScrollViewDelegate {

    // MARK: - 对外 API（容器按此接线，勿改名）

    /// 点返回行：容器负责关闭本页（接线由总协调收尾，本页只留回调）。
    var onBack: (() -> Void)?

    /// 左边缘右滑返回时底层画面显隐：容器在手势开始时亮出首页（滑开的区域
    /// 露出首页而非空底），取消时再藏回；完成时走 onBack → showPage(.home)
    /// 接管显隐，本回调不再补调。未接线时手势照常跟手、只露容器底色。
    var onEdgeSwipeUnderlyingVisibility: ((Bool) -> Void)?

    /// 标签 chip 点按：容器接线（统一标签路由 presentTagPage，与卡片／时间线同路）。
    var onOpenTag: ((String) -> Void)?

    /// 空态 CTA「去写一篇」接线（审查 G16）：搜索无结果时开编辑器（容器接线，见 SceneDelegate.ensureSearchVC）。
    var onCompose: (() -> Void)?

    /// 点日记行：传出整条 Entry，容器即时开页（缓存优先，不再只传 id）。
    init(onOpenEntry: @escaping (Entry) -> Void) {
        self.onOpenEntryHandler = onOpenEntry
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - 状态

    let onOpenEntryHandler: (Entry) -> Void

    /// 搜索防抖走共用 BearyDebouncer（0.25s；与选人搜索同款计时 plumbing）。
    let searchDebouncer = BearyDebouncer(interval: 0.25)
    var navigationThrottle = TapThrottle()
    /// 顶栏透度批：容器最后一次发来的栏态（本页属性内边距不含安全区顶，见 applyHeaderTopInset）。
    var headerTopInsetVisible = false
    var searchFieldToBoxTrailing: NSLayoutConstraint?
    var searchFieldToClearLeading: NSLayoutConstraint?
    // P2-1：600 列口径（与个人主页 isDesktopColumn 同口径：宽 ≥821 才锁 600，
    // 宽 ≤820 走满宽）——上限约束与满宽约束二选一，见 updateColumnLayout。
    var contentStackWidthCap: NSLayoutConstraint?
    var contentStackFullWidth: NSLayoutConstraint?
    var searchSeq: Int = 0
    /// Search intent is not derived from spinner visibility.
    var searchPresentationIntent = BearySearchPresentationIntent()
    var searchPaginationIntent = BearySearchPaginationIntent()
    // Accepted source of rows still displayed while IME/debounce resets
    // pagination; independent of both pending search and bookmark proof.
    var retainedSearchDisplayOwner: BearySearchPresentationIntent.Owner?

    /// A debounce ticket has no actual index lease. Only the current
    /// first-page request or accepted pagination generation may be revoked.
    func cancelOwnedSearchIndexLease() {
        guard let generation = searchPresentationIntent.pending?.indexGeneration
                ?? searchPaginationIntent.indexLease else { return }
        BearyMineSearchIndex.shared.compareAndCancel(expectedGeneration: generation)
    }

    func currentSearchPresentationOwner() -> BearySearchPresentationIntent.Owner {
        BearySearchPresentationIntent.Owner(
            accountId: SessionManager.shared.currentUser?.id,
            sessionGeneration: SessionManager.shared.currentSessionGeneration,
            authEpoch: BearyAPI.shared.authEpoch) // local-first: allow read-only local auth epoch; no request
    }
    /// S10：在途搜索请求（新搜索先取消上一路；searchSeq 保留作第二道防线）。
    var lastQuery: String = ""
    var showingResults: Bool = false
    /// C-P1-6：磁盘快照态——当前结果来自上次搜索的磁盘快照（非新鲜回包）
    /// 时置位，resultsStack 首位亮「上次数据·X 前」横幅；新一轮搜索开始
    /// 即清掉。飞行模式冷启进页靠它看到上次内容。
    var showingSearchSnapshot = false
    var searchSnapshotSavedAt: Date?
    var snapshotStaleBanner: UIView?
    /// T3：切回结果页保留阅读位置——离页（切 tab／进详情）时记下的
    /// scrollView 纵向偏移；切回时 pageDidReturn 按它恢复（±1pt 内不动）。
    var savedResultsOffsetY: CGFloat?
    var searchBoxFocused: Bool = false
    // 88 包 M13：结果区底部常驻尾行（对齐时间线/个人主页尾行形态）。
    // 搜索页自动加载：尾行改复用共享 BearyLoadMoreFooterView（加载中三点、
    // 到底“没有更多了”、失败重试），手动“加载更多”钮已由滑到底自动
    // 预加载取代（见 scrollViewDidScroll）；重试走脚部 onRetry → retryTapped，
    // 翻页重试与整搜重试仍按 searchFooterRetryIsLoadMore 分流。
    let searchFooterRow = UIView()
    let searchLoadMoreFooterView = BearyLoadMoreFooterView()
    var isLoadingMore = false
    var loadMoreFailed = false
    /// 尾行重试当前是翻页重试（true）还是整搜重试（false，见 showFailedStateKeepingResults）。
    var searchFooterRetryIsLoadMore = false
    /// 离线搜索（第二批体验检查第 3 项）：本地 FTS 分页态——本轮已取到的
    /// 本地命中累计（searchLocalMineEntries，含翻页追加）、已消费条数
    /// （searchMineLocalOffset）与是否还有本地下一批
    /// （searchMineLocalHasMore）；searchMineLocalOnly 为真时当前“我的”组
    /// 只来自本设备（服务端还没到或已失败），横幅见 updateLocalOnlyBanner。
    /// ftsMineEntryIds 是本轮本地命中的 id 集：本地命中的本人日记（含已
    /// 公开篇）进“我的”组不走 isPublic 过滤，见 isMineSearchEntry。
    var searchLocalMineEntries: [Entry] = []
    var searchMineLocalOffset: Int = 0
    var searchMineLocalHasMore: Bool = false
    // The accepted result owns its source, independently of query and account tickets.
    var retainedMineSearchSource: BearyMineSearchIndex.PageSourceStamp?
    var needsMineSourceRefresh = false
    var mineSourceRefreshLease: Int?
    var awaitingMineIndexSequence: Int?
    var awaitingMineIndexGeneration: Int?
    var mineIndexCatchUpCompletion: (sequence: Int, indexGeneration: Int, owner: BearySearchPresentationIntent.Owner,
                                    success: Bool, source: BearyMineSearchIndex.PageSourceStamp?)?
    var searchMineLocalOnly: Bool = false
    var ftsMineEntryIds: Set<String> = []
    /// Q9 最近搜索：只存本机 UserDefaults，不走服务端；最多 8 条，新在前、去重。
    /// 按账号分桶：登录时键为 bearyRecentSearches_<uid>；未登录
    /// 一律走独立 local 桶 bearyRecentSearches_local，登录后不并入任何账号桶。
    /// sweep32-3：旧单键 bearyRecentSearches 是改动前未登录的存放键，登录时
    /// 不再把它并入账号桶（旧迁移函数已删）；它只在未登录时一次性并入 local 桶。
    let legacyRecentSearchesKey = "bearyRecentSearches"
    let localRecentSearchesKey = "bearyRecentSearches_local"
    /// 旧游客桶键（本地免登改名前的 bearyRecentSearches_guest）：只作一次性
    /// 迁移来源，不再写入；迁移后旧桶记录按原序并入 local 桶。
    let oldGuestRecentSearchesKey = "bearyRecentSearches_guest"
    var recentSearchesKey: String {
        if let uid = SessionManager.shared.currentUser?.id {
            return "bearyRecentSearches_\(uid)"
        }
        return localRecentSearchesKey
    }
    var recentButtons: [UIButton] = []
    /// A9（第 22 轮）：最近搜索增量刷新用的复用登记——词条行按键复用，
    /// 标题行与展开钮各只建一次；清空时随行一并清掉。
    var recentTermButtons: [String: UIButton] = [:]
    var recentHeaderRow: UIView?
    /// 最近搜索展开/收起钮（复用，不随展开/收起重建）。
    var recentExpandButton: UIButton?
    /// R13 (c)：最近搜索展开态，只影响展示，不改存储。
    var isRecentSearchesExpanded = false

    /// 滚动重测节流步长——日记行默认高 72pt，大字号下只会更高；
    /// 滚动不足一行时不重测。
    let followReorderMinScrollDelta: CGFloat = 72
    /// r11-11：内联 GIF 可见性重测节流步长——一行约 72pt；滚动不足一行
    /// 时可见行集合至多差一行，重测收益小于整批测量成本。
    let gifVisibleRefreshMinScrollDelta: CGFloat = 72
    var entryButtons: [UIButton] = []
    var rowEntryIds: [String] = []
    /// 5-20：行身份 -> 视图映射（同批动画按 key 查表，不按下标配对）。
    var entryRowById: [String: UIButton] = [:]
    var bookmarkPresentationProjection: BearyBookmarkProjection?
    var searchBookmarkDataOwner: BearyBookmarkProjection.Owner?
    var bookmarkPresentationObservation: BearyBookmarkStore.Observation?
    /// 搜索行内联 GIF 覆盖层登记（卡片同款，标题＋正文各一）：建行时登记，
    /// 行摘掉时剪掉（见 clearResultRows／pruneDetachedEntryGIFRows）；
    /// 可见性由 updateVisibleEntryGIFs 按滚动视口驱动（见该函数）。
    var entryGIFRows: [BearySearchEntryGIFRow] = []
    /// 内联 GIF 滚动节流——上次重测可见行时的 contentOffset.y；滚动回调
    /// 只在偏移移动超过一行（gifVisibleRefreshMinScrollDelta）后才重测，
    /// 停稳时强制重测一次（见 scrollViewDidEndDragging／Decelerating）。
    var lastGIFVisibleRefreshOffsetY: CGFloat?
    /// 审计三轮 06：行内容签名（与 entryRowById 同步维护，
    /// clearResultRows 时一并清空）——同关键词重渲复用旧行前先比对签名。
    var entryRowContentSignatures: [String: String] = [:]
    /// 扫 bug 第 9 项：分区头（增量追加的落点锚点）。renderResults
    /// 全量建行时同步登记，clearResultRows 时同步清零；appendResultRows
    /// 靠它找“本组末尾”，本组此前无行时才补建分区头。行与头只在
    /// 这两处增删，锚点与栈内实际一致。
    var mineSectionHeader: UIView?

    // MARK: - 视图

    // 审计第 9 项：滚动取消走共享类（见 BearyNativeCommon.BearyCancellableScrollView）——
    // 从结果行按钮上起滑时滚动视图能抢到 pan，点按行为不变；搜索输入框不在本滚动区内。
    let scrollView = BearyCancellableScrollView()

    let contentStack = UIStackView()
    let columnWrap = UIView()

    // 页顶一行（2026-12-14 Li 定并一行）：共享顶栏 60 高，返回钮 44 在左、
    // 搜索框占满右侧，无标题（原标题与占位同文案重复）；顶栏固定在安全区顶，
    // 滚动内容从其下穿过，backdrop 补齐安全区段底色防内容露进状态栏区。
    var batchSelect: BearyBatchSelectController?
    lazy var topBar = BearyTopBar(onBack: { [weak self] in self?.backTapped() })
    let headerBackdropView = UIView()

    // 顶栏占位：顶栏本身是 view 级固定视图，流内留 60 高占位，版式不跳动。
    let boxPlaceholderView = UIView()

    // 框下预留行：网页 .srch-hint——恒高 24、12.5 灰、gap 6、左右 padding 4，

    // 搜索框：网页 .srch-box——高 50、边框 1.5 line、圆角 999（半高 25）、左右 16、gap 9。
    let searchBoxView = UIView()
    let searchIconView = UIImageView()
    let boxRingView = UIImageView()
    let searchField = UITextField()
    let clearButton = BearyHit44Button(type: .custom)

    // 结果区：换关键词时整体重建（行内高亮文案随 query 走，必须重建）；
    // 同关键词重渲按 key 复用行节点（见 syncResultRowsReuse），
    // 不再每次重渲都拆掉全部行重建；翻页改增量追加（见 appendResultRows）。
    let resultsStack = UIStackView()

    /// 首次搜索骨架行：showLoadingState 建 3 行放进 resultsStack；结果／空态／
    /// 失败态／离页收尾都经 clearResultRows 或 removeSearchSkeletonRows 摘掉，
    /// 不进 entryRowById 等结果表、不参与同关键词复用（syncResultRowsReuse
    /// 按 keep 集拆栈时一并摘除）。
    var searchSkeletonRows: [UIView] = []

    // 状态区：网页 .addr-state——容器 padding 28/20/20；圆 54、图标 25、标题 15、副文案 12。
    let stateWrap = UIView()
    let stateStack = UIStackView()
    /// 无结果空态上三分之一（Li 2026-12-21 定）：仅无结果态激活
    /// 视口高＋上三分之一中心约束，其余态（初始／加载）仍贴顶 28／底 20 原样。
    var stateStackTopConstraint: NSLayoutConstraint?
    var stateStackBottomConstraint: NSLayoutConstraint?
    var stateStackCenterYConstraint: NSLayoutConstraint?
    var stateWrapViewportHeightConstraint: NSLayoutConstraint?
    let stateCircle = UIView()
    let stateIconView = UIImageView()
    let stateRingView = UIImageView()
    let stateTitleLabel = UILabel()
    let stateSubLabel = UILabel()
    let retryButton = BearyButton.retryPage()
    /// 无结果空态（Li 2026-12-16 定版 v8）：72 浅暖圆底＋中心放大镜，
    /// 圆外铅笔/标签/日历三个灰淡小物件漂浮；文案与 CTA 不变。
    /// 其余三态（初始／加载／失败）不动，仍走 stateCircle。
    let stateEmptyIconWrap = UIView()
    let emptyIllustration = BearyEmptyIllustration()
    let stateEmptyCircleView = UIView()
    var stateEmptyDecorViews: [UIImageView] = []
    var stateEmptyDecorBaseTransforms: [CGAffineTransform] = []
    /// 同态不重播；真实 appearance 与容器切页都更新装饰生命周期。
    var stateEmptyDecorAnimating = false
    var stateEmptyDecorPageActive = false
    let emptyActionButton = BearyButton(style: .secondaryOutline(.regular))
    var emptyActionHandler: (() -> Void)?
    /// 8-6：搜索错误重试态改走统一 BearyStateView（标题“搜索失败”+ 副文案 +
    /// 紧凑描边重试钮，动作复用 retryTapped）；其余状态仍走 bespoke stateStack。
    /// errorStateView 放在 errorStateWrap 内（与 stateWrap 同槽位、互斥显隐）：
    /// wrap 作 contentStack 的 arranged subview，隐藏时栈自动塌掉，不用在
    /// stateWrap 内做约束组互换（隐藏视图 + 失活约束易留布局歧义）。
    let errorStateWrap = UIView()
    let errorStateView = BearyStateView()
    /// Q9 最近搜索容器：插在状态区与结果区之间，只在初始态有记录时显示。
    let recentWrap = UIView()
    let recentStack = UIStackView()

    // MARK: - 生命周期

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyColors.bg
        buildViews()
        buildConstraints()
        refreshSearchBookmarkMarkers(BearyBookmarkStore.currentProjection())
        bookmarkPresentationObservation = BearyBookmarkStore.Observation { [weak self] projection in
            self?.refreshSearchBookmarkMarkers(projection)
        }
        installBatchSelect()
        showInitialState()
        setupEdgeSwipeBack()
        // C-P1-6：冷启有快照先出上次结果（只读盘，不发网络）。
        loadLatestSearchSnapshot()
        // 开发者模式变化：强制空态 / 报错态 / 加载态（见 handleDevModeChanged）。
        NotificationCenter.default.addObserver(self, selector: #selector(handleDevModeChanged(_:)), name: .bearyDeveloperModeChanged, object: nil)
        // 审计：监听账号切换，切号时清空搜索结果与私密行（见 handleUserChanged）。
        NotificationCenter.default.addObserver(self, selector: #selector(handleUserChanged), name: .bearyUserDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleMinePrivacySourceChanged), name: .bearyPeoplePrivacySourcesDidChange, object: nil)
        // 扫荡组 A：键盘弹起时给滚动区补底部留白（见 keyboardWillShow /
        // keyboardWillChangeFrame；DM 聊天页同口径三通知全注册）。
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardWillShow(_:)), name: UIResponder.keyboardWillShowNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardWillChangeFrame(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardWillHide(_:)), name: UIResponder.keyboardWillHideNotification, object: nil)
        // 退后台停漂浮，进入 active 后才按实际页面可见性续播。
        NotificationCenter.default.addObserver(self, selector: #selector(handleEmptyDecorSuspended), name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleEmptyDecorForeground), name: UIApplication.didBecomeActiveNotification, object: nil)
        // 常驻动画门翻转（减动效／低电量）同样停／续空态漂浮（UI133 N14）。
        for name in BearyMotion.persistentAnimationGateNotifications {
            NotificationCenter.default.addObserver(self, selector: #selector(handleEmptyDecorForeground), name: name, object: nil)
        }
    }

    /// 扫荡组 A：键盘弹起时滚动区底部留白——此前本页从不监听键盘，
    /// scrollView 底部留白恒为 90，键盘（约 300 高）弹起后会盖住结果区
    /// 末尾几行：不先拖动收键盘就点不到它们。登录页已有同款键盘留白
    /// 处理，本页按同口径补齐（只动 bottom，top 仍由 applyHeaderTopInset 管）。
    var keyboardBottomInset: CGFloat = 0

    // MARK: - 详情返回锚点与定向同步（第三批第 7 项）

    /// 详情打开时容器问本页要的关键词：关闭时换过词就不恢复旧位置。
    var renderedQueryForReturn: String? { lastRenderedQuery }

    /// 乐观删除回滚位点（本批 ①）：remove 时记下的原位；失败时
    /// restoreDeletedEntry 按位插回（index 为 nil 表示当时不在该组）。
    struct SearchDeleteRemoval {
        let mineIndex: Int?
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateColumnLayout()
        // 8-11：状态圆圆角走高/2（54 圆 -> 27），不再只靠手写 27；
        // bounds 在首次布局后才定，故此处跟随布局刷新（只动 layer，不改约束）。
        if stateCircle.bounds.height > 0 {
            stateCircle.layer.cornerRadius = stateCircle.bounds.height / 2
        }
        // 旋转/列宽变化后刷新阴影 path（path 与 bounds 绑定，旧 path 会错位）。
        updateSearchBoxShadow()
    }

    // MARK: - 左边缘右滑返回

    /// 左边缘右滑返回（BearyEdgeDismiss 同口径）：搜索页是容器页、不是
    /// push/present 出来的，系统侧滑手势接不到这里，返回只靠左上角 "<" 钮。
    /// 本手势只补这一条路：从左边缘右滑 → 视图 1:1 跟手右移；滑过 35% 宽
    /// 或右滑速度 >800 → 松手完成返回（走 onBack 原路回首页）；没滑够 →
    /// 松手弹簧回位取消。键盘弹着时开拖即收键盘（键盘在独立窗口里不会跟
    /// 视图走，原生返回手势同款是键盘随页收起）；行点按是点按不是滑动，
    /// 与本手势不冲突；滚动区竖滑不受影响（边缘手势只认从左边缘起的手势）。
    var edgeSwipeActive = false
    var edgeSwipeGeneration = 0

    /// U4：仅首次出现聚焦输入框；从详情返回时不再重弹键盘。
    var searchFieldFocusedOnce = false

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        stateEmptyDecorPageActive = true
        // 首次聚焦改由容器进搜索页时 pageDidReturn 延后触发（见该处）：
        // 预热建页也会走 viewDidAppear，在此聚焦会抢键盘；
        // 且键盘升起与整页淡入同拍是打开卡的一环。
        // 审计 26-21：离页中断的那轮搜索返回后重发——框内有文本按当前文本重查，
        // 无文本退回初始态；非中断返回（看详情回来等）不重发。
        if !resumeInterruptedSearchIfNeeded() {
            resumeSearchPaginationIfNeeded()
        }
        // 内联 GIF：详情返回时按视口重开（盖住时已全部停播）。
        refreshVisibleEntryGIFs()
        // 无结果空态呼吸：离页已停，非中断返回不重发搜索、showState
        // 不会再调，空态还亮着就须在此重启；中断重查已切走空态时
        // wrap 已藏，不误启。已在跑时 start 幂等，不打回起点。
        if !stateEmptyIconWrap.isHidden {
            startEmptyDecorAnimation()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stateEmptyDecorPageActive = false
        retireMineCatchUpForLeave()
        if isMovingFromParent || isBeingDismissed { batchSelect?.deactivate() }
        // T3：详情全屏盖住本页时本回调触发，先记下阅读位置再收键盘。
        if showingResults {
            savedResultsOffsetY = scrollView.contentOffset.y
        }
        // 64 包反馈修：退出搜索页键盘跟随收走——模态/ push 离开走本回调时先收键盘，
        // 容器 isHidden 切页不触发本回调，另由 SceneDelegate.showPage 离搜索分支收键盘。
        view.endEditing(true)
        // 网页 closeSearch 口径：清防抖计时、序号 +1 使在途请求回包失效。
        searchDebouncer.cancel()
        searchSeq += 1
        // 索引侧旧轮一并作废，离页后不再占串行队列跑重活。
        cancelOwnedSearchIndexLease()
        // 翻页在途离页：复位加载态——旧回包凭序号丢弃；若不复位，回来后
        // 尾行转圈卡死、自动翻页再也触发不了；新搜索另有 resetSearchPagination 兜底。
        // 离页时在途翻页被取消：记一笔，回来时按原游标续跑（见 viewDidAppear）。
        searchPaginationIntent.leave()

        isLoadingMore = false
        updateSearchFooter()
        // 审计 26-21：停框内圈与状态区转圈（旧回包被序号守卫丢弃，不会收尾）。
        stopSearchSpinnersForLeave()
        // 内联 GIF：详情盖住本页时全部停播，回来由 viewDidAppear 重开。
        stopAllEntryGIFs()
        stopEmptyDecorAnimation()
    }

    deinit {
        searchDebouncer.cancel()
        NotificationCenter.default.removeObserver(self, name: .bearyPeoplePrivacySourcesDidChange, object: nil)
        NotificationCenter.default.removeObserver(self, name: UIResponder.keyboardWillShowNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: UIResponder.keyboardWillHideNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: UIApplication.didBecomeActiveNotification, object: nil)
        for name in BearyMotion.persistentAnimationGateNotifications {
            NotificationCenter.default.removeObserver(self, name: name, object: nil)
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateBorderColors()
    }

    /// G3-S4：结果区只留一条状态行——旧结果／本地／部分归档三条横幅合并，
    /// 只亮最重要一条，不再叠加把结果往下顶。优先级：旧结果（结果与当前词
    /// 不符，最误导）＞本地（只搜到本设备）＞部分归档（本地归档不全）。
    /// 插/摘/换文案时按横幅高度变化量同步修正滚动偏移，可见结果行停在
    /// 原屏幕位置（旧 B2 横幅同款口径，见 adjustContentOffsetForBannerHeightDelta）。
    /// 三处旧 update*/remove* 入口保留作转发，供既有调用点与注释引用。
    var resultStatusBanner: UIView?
    var partialArchiveNotice = false

    /// 审计 P2-20：最近一次成功渲染的原始结果（供同关键词重渲；重渲走
    /// 同 query 的 lastResultRowKeys，行入场不重播）。
    var lastRenderedData: SearchResult? {
        didSet { batchSelect?.scheduleSourceChange() }
    }
    var lastRenderedQuery: String?

    /// 第七轮 01＋02：搜索保位锚点——首个可见结果行的稳定 key
    /// （日记行 "entry:<id>"）＋其插入前的行顶。
    /// 恢复时按同一 key 找到新行顶，用“新顶 − 旧顶”的位移去修正当前
    /// 偏移，而不是把旧偏移原样写回去：恢复若晚于用户拖动发生，
    /// 当前偏移里已含手势位移，只补插入造成的位移，手势位移不被覆盖。
    /// 锚点行被删/被重建后按 key 查不到时不修正，不硬保。
    struct SearchResultAnchor {
        let key: String
        let oldTop: CGFloat
    }

    /// M11 入场口径：换关键词（新一批）→ 全部行错峰滑入；同关键词重渲
    /// （同一批仅内容变化）→ 仅新出现的行淡入，已有行不动。减动效直设终值。
    /// 第十一轮 05（短期）：分页追加传本批新行 key（newEntryIds），
    /// 同批只遍历新行、不再全量扫 rowEntryIds；未传时（renderResults）
    /// 走旧路全量查表，行为一字不动。lastResultRowKeys 在快路上增量并入新 key。
    var lastResultQuery: String?
    var lastResultRowKeys: Set<String> = []
}


extension BearySearchViewController {
    func installBatchSelect() {
        let controller = BearyBatchOperations.makeController(
            host: self, actions: BearyBatchOperations.standardActions(),
            allowsSelectAll: false,
            entries: { [weak self] in self?.lastRenderedData?.mine ?? [] },
            visibleRows: { [weak self] in
                guard let self = self else { return [] }
                return BearyBatchOperations.stackVisibleRows(
                    rowViews: self.entryRowById, hostView: self.view)
            },
            reload: { [weak self] in self?.runSearch(query: self?.lastQuery ?? "") })
        batchSelect = controller
        controller.installEntryGesture()
    }
}
