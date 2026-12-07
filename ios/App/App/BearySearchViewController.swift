import UIKit
import CoreText

// ===== beary 原生搜索页 =====
// 网页对照：~/workspace/teddy_site/beary.html 内 #searchPage（结构、文案、状态口径）
//   与 .srch-* CSS（尺寸见行内注释）；后端对照：~/workspace/teddy_beary/worker.js
//   GET /beary/api/search（见下方“接口对照”）。
// 容器契约：本页只负责搜索与渲染，不含顶栏/底栏分段器（容器 SceneDelegate 侧提供，
//   与其他内容页同口径）；点用户只回调 onOpenUser、点日记只回调 onOpenEntry，
//   点返回只回调 onBack，跳转与个人主页打开一律由容器接线，本页不 present、不 push、不碰导航。
// 页结构（网页 #searchPage 同口径）：页顶返回行（返回钮 + “搜索”标题，随内容滚出）
//   + 搜索框（sticky：滚出后贴在安全区顶 6px 处）+ 状态区 / 结果区。
//   （2026-10-29 第 21 项：框下“正在搜索…”行已删；搜索进行时只转框内圈，尾行仅用于失败重试。）
// 分区顺序（网页 renderSrchResults 同口径）：我的日记 → 公开日记 → 用户。
// 约束：颜色只用 BearyColors；图标只走 icon_* 资产 + BearyIconImages；
//   不新增 UIGlassEffect，不用 SF Symbol；部署目标 iOS 15.0、Swift 5.0——
//   只用闭包回调，不用 async/await，不用 if-let 简写；无 force unwrap；
//   不用裸 id 变量名（条目标识一律叫 entryId、用户标识一律叫 userId）。

// MARK: - 接口对照（已在 worker.js 核实，BearyAPI.search 已存在，本文件不改接口层）
//
//   GET /beary/api/search?q=
//   - 空 q：服务端直接返回 { users: [], entries: [] }（无 mine 键）。
//   - q 截断到 50 字再 LIKE 匹配（服务端 slice(0, 50)；客户端只 trim，不再截断）。
//   - users：LIMIT 8，按 display_name/handle 匹配；字段 id/display_name/handle/
//     avatar_url（/beary/api/users/:id/avatar?v=N，无头像为 null）/
//     cover_url（有封面才给，无封面为 null）——与现有 SearchUser 模型对齐。
//   - entries：LIMIT 20，仅已公开（publish_at <= now），按 created_at DESC；
 //     翻页（sweep32-2）：传 before（末条 created_at）+ before_id（末条 id），
//     与列表同口径 created_at DESC + id DESC；mine 同口径各 LIMIT 20，
//     users 按 id 升序只传 before_id（LIMIT 8）。三组共用同一套游标参，
//     故翻页按组各发一请求、只取本组结果合并（见 loadMore），不混用游标。
//     字段 id/content/images/created_at/author_id/author_name/author_avatar/
//     like_count；snippet（命中片段）服务端备 diff 待部署，现行接口不下发，
//     行内由 BearySearchSnippet 就地从全文算（见 makeEntryRow），下发后优先用
//     服务端字段；mine 同口径（公开组与“我的”组各 LIMIT 20）。
//   - mine：仅登录会话返回（未登录为 null），本人全部日记按正文匹配，LIMIT 20，
 //     翻页同 entries 口径（before + before_id）；
//     字段 id/content/images/created_at/publish_at/is_public；
//     本页只取其中未公开（is_public != true）进“我的日记”组
//     （三档 pill 见 makePrivatePill），
//     与网页 renderSrchResults 的 mine 过滤口径一致；未登录时服务端不给 mine，
//     私密分组自然不出现，不靠客户端登录态再拦一道。
//   - 免登录可搜公开内容：该接口本身不要求会话（无 session 时只缺 mine）。
//   - 回调线程：BearyAPI 回调不在主线程，碰 UI 前必须 DispatchQueue.main.async。

// 113：最近搜索标题行——只扩“清除”热区、不撑高行高：
// BearyHit44Button 的 point(inside:) 已扩到 44，但栈行本身的 hitTest 在点落到
// 行外（与下一行 8pt 间距内）时不会转发；本行重写 point(inside:)/hitTest，
// 把清除钮扩后矩形内的点也认作行内并转发给钮，视觉帧与行高一字不动。
// 行上方的扩出部分仍在父栈 hit 路径之外（容器边界所限），不虚报 44。
final class BearySearchRecentHeaderRow: UIStackView {
    weak var clearButton: UIButton?

    private func expandedClearRect() -> CGRect? {
        guard let button = clearButton else { return nil }
        let dx: CGFloat = button.bounds.width < 44 ? (44 - button.bounds.width) / 2 : 0
        let dy: CGFloat = button.bounds.height < 44 ? (44 - button.bounds.height) / 2 : 0
        return button.frame.insetBy(dx: -dx, dy: -dy)
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if super.point(inside: point, with: event) { return true }
        guard let rect = expandedClearRect() else { return false }
        return rect.contains(point)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if let button = clearButton, let rect = expandedClearRect(), rect.contains(point) {
            let local = convert(point, to: button)
            if button.point(inside: local, with: event) { return button }
        }
        return super.hitTest(point, with: event)
    }
}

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

    /// 点用户行：传出整条 SearchUser，容器负责打开该用户主页。
    /// 点日记行：传出整条 Entry，容器即时开页（缓存优先，不再只传 id）。
    init(onOpenUser: @escaping (SearchUser) -> Void, onOpenEntry: @escaping (Entry) -> Void) {
        self.onOpenUserHandler = onOpenUser
        self.onOpenEntryHandler = onOpenEntry
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - 状态

    private let onOpenUserHandler: (SearchUser) -> Void
    private let onOpenEntryHandler: (Entry) -> Void

    /// 搜索防抖走共用 BearyDebouncer（0.25s；与选人搜索同款计时 plumbing）。
    private let searchDebouncer = BearyDebouncer(interval: 0.25)
    private var navigationThrottle = TapThrottle()
    /// 顶栏透度批：容器最后一次发来的栏态（本页属性内边距不含安全区顶，见 applyHeaderTopInset）。
    private var headerTopInsetVisible = false
    private var searchFieldToBoxTrailing: NSLayoutConstraint?
    private var searchFieldToClearLeading: NSLayoutConstraint?
    private var boxTopConstraint: NSLayoutConstraint?
    // P2-1：600 列口径（与个人主页 isDesktopColumn 同口径：宽 ≥821 才锁 600，
    // 宽 ≤820 走满宽）——上限约束与满宽约束二选一，见 updateColumnLayout。
    private var contentStackWidthCap: NSLayoutConstraint?
    private var contentStackFullWidth: NSLayoutConstraint?
    private var searchBoxWidthCap: NSLayoutConstraint?
    private var searchBoxFullWidth: NSLayoutConstraint?
    private var searchSeq: Int = 0
    /// 审计 26-21：离页时若正处加载态／框忙态，记下被中断的那一轮，返回时由
    /// viewDidAppear 用框内文本重发一次查询；非加载态离页不记、不重发。
    private var searchInterruptedOnLeave = false
    /// S10：在途搜索请求（新搜索先取消上一路；searchSeq 保留作第二道防线）。
    private var currentSearchTask: URLSessionDataTask?
    private var lastQuery: String = ""
    private var showingResults: Bool = false
    /// C-P1-6：磁盘快照态——当前结果来自上次搜索的磁盘快照（非新鲜回包）
    /// 时置位，resultsStack 首位亮「上次数据·X 前」横幅；新一轮搜索开始
    /// 即清掉。飞行模式冷启进页靠它看到上次内容。
    private var showingSearchSnapshot = false
    private var searchSnapshotSavedAt: Date?
    private var snapshotStaleBanner: UIView?
    /// T3：切回结果页保留阅读位置——离页（切 tab／进详情）时记下的
    /// scrollView 纵向偏移；切回时 pageDidReturn 按它恢复（±1pt 内不动）。
    private var savedResultsOffsetY: CGFloat?
    private var searchBoxFocused: Bool = false
    // 88 包 M13：结果区底部常驻尾行（对齐时间线/个人主页尾行形态）。
    // 搜索页自动加载：尾行改复用共享 BearyLoadMoreFooterView（加载中三点、
    // 到底“没有更多了”、失败重试），手动“加载更多”钮已由滑到底自动
    // 预加载取代（见 scrollViewDidScroll）；重试走脚部 onRetry → retryTapped，
    // 翻页重试与整搜重试仍按 searchFooterRetryIsLoadMore 分流。
    private let searchFooterRow = UIView()
    private let searchLoadMoreFooterView = BearyLoadMoreFooterView()
    // sweep32-2 翻页状态：三组各有 hasMore 与游标（游标取服务端回包原始
    // 末条，不取客户端过滤后末条——过滤掉的拉黑/过期行仍占服务端页内位置，
    // 用过滤后末条当游标会把已回包的行重拉一遍，LIMIT 截断下还可能卡住进度）。
    private var isLoadingMore = false
    /// 翻页在途离页被取消：viewWillDisappear / pageDidLeave 取消在途翻页时记一笔，
    /// 回来（viewDidAppear）按原游标续跑同一页——游标未动、去重仍以
    /// 在屏 id 为基准，不会重行；新搜索/切号由 resetSearchPagination 清掉。
    private var loadMoreCancelledMidFlight = false
    private var loadMoreFailed = false
    /// 第 14 轮审计 6：按组保留翻页失败态——重试只补失败的组，不重发已成功组。
    private var loadMoreFailedPublic = false
    private var loadMoreFailedMine = false
    private var loadMoreFailedUsers = false
    /// 失败静默自动重试一次（2026-11-22 Li 定，盲盒 poolSilentRetried 同款）：
    /// 每批翻页首次失败先静默重拉同一页（只重发失败组，各按本组游标），
    /// 再失败才落失败态；每批各一次。复位见 loadMore 入口（正常批）与
    /// retryTapped（点按重试批）；静默重拉批本身不复位。
    private var loadMoreSilentRetried = false
    /// 尾行重试当前是翻页重试（true）还是整搜重试（false，见 showFailedStateKeepingResults）。
    private var searchFooterRetryIsLoadMore = false
    private var currentLoadMoreTasks: [URLSessionDataTask] = []
    private var searchHasMorePublic = false
    private var searchHasMoreMine = false
    private var searchHasMoreUsers = false
    private var searchPublicCursorBefore: Int?
    private var searchPublicCursorId: String?
    private var searchMineCursorBefore: Int?
    private var searchMineCursorId: String?
    private var searchUsersCursorId: Int?
    /// 离线搜索（第二批体验检查第 3 项）：本地 FTS 分页态——本轮已取到的
    /// 本地命中累计（searchLocalMineEntries，含翻页追加）、已消费条数
    /// （searchMineLocalOffset）与是否还有本地下一批
    /// （searchMineLocalHasMore）；searchMineLocalOnly 为真时当前“我的”组
    /// 只来自本设备（服务端还没到或已失败），横幅见 updateLocalOnlyBanner。
    /// ftsMineEntryIds 是本轮本地命中的 id 集：本地命中的本人日记（含已
    /// 公开篇）进“我的”组不走 isPublic 过滤，见 isMineSearchEntry。
    private var searchLocalMineEntries: [Entry] = []
    private var searchMineLocalOffset: Int = 0
    private var searchMineLocalHasMore: Bool = false
    private var searchMineLocalOnly: Bool = false
    private var searchServerPending: Bool = false
    private var ftsMineEntryIds: Set<String> = []
    /// Q9 最近搜索：只存本机 UserDefaults，不走服务端；最多 8 条，新在前、去重。
    /// 按账号分桶：登录时键为 bearyRecentSearches_<uid>；未登录（含游客模式）
    /// 一律走独立 guest 桶 bearyRecentSearches_guest，登录后不并入任何账号桶。
    /// sweep32-3：旧单键 bearyRecentSearches 是改动前游客的存放键，登录时
    /// 不再把它并入账号桶（旧迁移函数已删）；它只在游客态一次性并入 guest 桶。
    private let legacyRecentSearchesKey = "bearyRecentSearches"
    private let guestRecentSearchesKey = "bearyRecentSearches_guest"
    private var recentSearchesKey: String {
        if let uid = SessionManager.shared.currentUser?.id {
            return "bearyRecentSearches_\(uid)"
        }
        return guestRecentSearchesKey
    }

    /// 游客桶升级迁移（一次性、幂等，仅游客态）：旧单键仍有记录时，把旧记录
    /// 并入 guest 桶后（去重、上限 8 条），清旧键；旧记录不擅自删除——合并
    /// 后才清键，guest 桶已有记录时旧记录排在桶记录之后。登录态不调用，
    /// 游客记录永不进入账号桶。
    private func migrateLegacyToGuestBucketIfNeeded() {
        guard SessionManager.shared.currentUser?.id == nil else { return }
        let legacy = UserDefaults.standard.stringArray(forKey: legacyRecentSearchesKey) ?? []
        guard !legacy.isEmpty else { return }
        var merged = UserDefaults.standard.stringArray(forKey: guestRecentSearchesKey) ?? []
        for item in legacy where !merged.contains(item) {
            merged.append(item)
        }
        if merged.count > 8 {
            merged = Array(merged.prefix(8))
        }
        UserDefaults.standard.set(merged, forKey: guestRecentSearchesKey)
        UserDefaults.standard.removeObject(forKey: legacyRecentSearchesKey)
    }
    private var recentButtons: [UIButton] = []
    /// A9（第 22 轮）：最近搜索增量刷新用的复用登记——词条行按键复用，
    /// 标题行与展开钮各只建一次；清空时随行一并清掉。
    private var recentTermButtons: [String: UIButton] = [:]
    private var recentHeaderRow: UIView?
    /// 最近搜索展开/收起钮（复用，不随展开/收起重建）。
    private var recentExpandButton: UIButton?
    /// R13 (c)：最近搜索展开态，只影响展示，不改存储。
    private var isRecentSearchesExpanded = false

    private var userButtons: [UIButton] = []
    private var rowUsers: [SearchUser] = []
    /// 好友第一期（关注/回关模型）：搜索用户行紧凑版状态机（关注/已关注/
    /// 回关/互关）。状态按行实时调 state 接口取（不靠缓存）；状态未到时
    /// 行内钮画与按钮同宽同形的灰色圆角骨架块且不可点（r29-10，不再用可点
    /// 「关注」冒充未知态，不用转圈、不用「加载中」文字）；读失败画「重试」，
    /// 点按重拉。
    private var followStates: [String: BearyFollowState] = [:]
    /// r29-10：关注状态读失败的行（followStates 仍缺失）——按钮画「重试」，
    /// 点按重拉；重发/成功/清表后清除，不把失败画成确定态。键与 followStates
    /// 同口径（账号＋用户，见 followStateKey），切号后不串号。
    private var followStateFailedIds: Set<String> = []
    /// r29-10：骨架态定高约束（按钮无文案时按字号算高，下限 28；离开骨架态
    /// 即撤掉，行重建/清表时随表清空）。
    private var followButtonSkeletonHeightConstraints: [Int: NSLayoutConstraint] = [:]
    private var followStateLoadingIds: Set<String> = []
    /// 审计第 18 轮 ㉚：在途标记所属的搜索代次——回包只摘同代的标记，
    /// 旧回包不再摘新代的标记、不再多减新代的在途计数。
    private var followStateLoadingSeq: [String: Int] = [:]
    /// S5：关注状态请求排队——建行时不再立即请求；可见行（+下一屏）优先，
    /// 其余排队；同时在途上限 3。结果区失效时待办整批丢弃（见 clearResultRows）。
    private var followStatePendingIds: [Int] = []
    /// r11-11：滚动重排节流——上次重排关注请求队列时的 contentOffset.y；
    /// 滚动回调只在偏移移动超过一行后才重测重排，微小 contentOffset
    /// 变化不再重复 layoutIfNeeded＋全量量帧＋排序；滚动停稳时强制
    /// 重排一次，停稳态队列与改前一致。
    private var lastFollowReorderOffsetY: CGFloat?
    /// r11-11：滚动重排节流步长——用户行默认高 72pt（见 makeUserRow，
    /// 大字号下只会更高）；滚动不足一行时可见行集合至多差一行，
    /// 重排收益小于整批测量成本。
    private let followReorderMinScrollDelta: CGFloat = 72
    private var followStateInFlightCount = 0
    private let followStateMaxConcurrent = 3
    private var followButtonUserIds: [UIButton: Int] = [:]
    private var followButtonsByUserId: [Int: UIButton] = [:]
    // 按钮普查（#672 同款口径）：搜索关注钮乐观更新＋定宽＋代次防过期回包。
    private var followActionSeqByUserId: [Int: Int] = [:]
    private var confirmedFollowStates: [String: BearyFollowState] = [:]
    /// r25-6：关注态缓存键含当前账号 ID 与目标用户 ID——切号后旧账号的
    /// 迟到回包写不进新号缓存（切号清空已有，见 clearResultRows）。
    private func followStateKey(userId: Int) -> String {
        "\(SessionManager.shared.currentUser?.id ?? -1):\(userId)"
    }
    private var followButtonWidthConstraints: [Int: NSLayoutConstraint] = [:]
    private var followButtonMeasuredCategory: UIContentSizeCategory?
    private var entryButtons: [UIButton] = []
    private var rowEntryIds: [String] = []
    /// 5-20：行身份 -> 视图映射（同批动画按 key 查表，不按下标配对）。
    private var entryRowById: [String: UIButton] = [:]
    /// 搜索行内联 GIF 覆盖层登记（卡片同款，标题＋正文各一）：建行时登记，
    /// 行摘掉时剪掉（见 clearResultRows／pruneDetachedEntryGIFRows）；
    /// 可见性由 updateVisibleEntryGIFs 按滚动视口驱动（见该函数）。
    private var entryGIFRows: [BearySearchEntryGIFRow] = []
    /// 内联 GIF 滚动节流——上次重测可见行时的 contentOffset.y；滚动回调
    /// 只在偏移移动超过一行（followReorderMinScrollDelta）后才重测，
    /// 停稳时强制重测一次（见 scrollViewDidEndDragging／Decelerating）。
    private var lastGIFVisibleRefreshOffsetY: CGFloat?
    private var userRowByKey: [String: UIButton] = [:]
    /// 审计三轮 06：行内容签名（与 entryRowById / userRowByKey 同步维护，
    /// clearResultRows 时一并清空）——同关键词重渲复用旧行前先比对签名。
    private var entryRowContentSignatures: [String: String] = [:]
    private var userRowContentSignatures: [String: String] = [:]
    /// 用户行 key 口径与 animateResultRows 的 nextKeys 一致：id 优先，无 id 则 @handle，无两者则无 key。
    private func userKey(for user: SearchUser) -> String? {
        if let userId = user.id {
            return "user:\(userId)"
        } else if let handle = user.handle, !handle.isEmpty {
            return "user:@\(handle)"
        }
        return nil
    }
    /// 扫 bug 第 9 项：三组分区头（增量追加的落点锚点）。renderResults
    /// 全量建行时同步登记，clearResultRows 时同步清零；appendResultRows
    /// 靠它们找“本组末尾”（头之后、下个分区头之前），本组此前无行时
    /// 才补建分区头。行与头只在这两处增删，锚点与栈内实际一致。
    private var mineSectionHeader: UIView?
    private var publicSectionHeader: UIView?
    private var usersSectionHeader: UIView?

    // MARK: - 视图

    // 审计第 9 项：滚动取消走共享类（见 BearyNativeCommon.BearyCancellableScrollView）——
    // 从结果行按钮上起滑时滚动视图能抢到 pan，点按行为不变；搜索输入框不在本滚动区内。
    private let scrollView = BearyCancellableScrollView()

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

    /// 下拉刷新收尾时恢复的顶内边距：与 applyHeaderTopInset 同口径（60/0＋devBannerInset）。
    private var pullBaseTopInset: CGFloat {
        (headerTopInsetVisible ? 60 : 0) + BearyDeveloperMode.shared.devBannerInset
    }
    private let contentStack = UIStackView()
    private let columnWrap = UIView()

    // 页顶返回行：网页 .tl-backrow——返回钮 44 + gap 10 + “搜索”标题 16/700，
    // 上下 padding 0（行高仍 44，图标 24 居中，视觉不变；7-3 约束写法改 44×44）；
    // 返回钮用 beary-back 24 墨（icon_back 资产，网页
    // #srchBack .icon-btn 口径：.icon 24 + .icon-btn ink 色；.tl-acts 的
    // 17px 规则只管 .tl-acts 内按钮，不适用于搜索返回行）。
    private let backRowView = UIView()
    private let backButton = BearyHit44Button(type: .custom)
    private let backTitleLabel = UILabel()

    // 搜索框占位：框体本身是 view 级 sticky 视图，流内留 50 高占位，版式不跳动。
    private let boxPlaceholderView = UIView()

    // 框下预留行：网页 .srch-hint——恒高 24、12.5 灰、gap 6、左右 padding 4，

    // 搜索框：网页 .srch-box——高 50、边框 1.5 line、圆角 999（半高 25）、左右 16、gap 9。
    private let searchBoxView = UIView()
    private let searchIconView = UIImageView()
    private let boxRingView = UIImageView()
    private let searchField = UITextField()
    private let clearButton = BearyHit44Button(type: .custom)

    // 结果区：换关键词时整体重建（行内高亮文案随 query 走，必须重建）；
    // 同关键词重渲（拉黑/举报过滤）按 key 复用行节点（见 syncResultRowsReuse），
    // 不再每次重渲都拆掉全部行重建；翻页改增量追加（见 appendResultRows）。
    private let resultsStack = UIStackView()

    /// 首次搜索骨架行：showLoadingState 建 3 行放进 resultsStack；结果／空态／
    /// 失败态／离页收尾都经 clearResultRows 或 removeSearchSkeletonRows 摘掉，
    /// 不进 entryRowById 等结果表、不参与同关键词复用（syncResultRowsReuse
    /// 按 keep 集拆栈时一并摘除）。
    private var searchSkeletonRows: [UIView] = []

    // 状态区：网页 .addr-state——容器 padding 28/20/20；圆 54、图标 25、标题 15、副文案 12。
    private let stateWrap = UIView()
    private let stateStack = UIStackView()
    private let stateCircle = UIView()
    private let stateIconView = UIImageView()
    private let stateRingView = UIImageView()
    private let stateTitleLabel = UILabel()
    private let stateSubLabel = UILabel()
    private let retryButton = BearyButton.retryPage()
    /// 空态（审查 G16 同款统一）：无结果时不用 54 圆＋放大镜，改 44pt 裸熊脸
    /// icon_mood（墨色）＋「去写一篇」CTA；其余三态（初始／加载／失败）不动，
    /// 仍走 stateCircle。
    private let stateBearIconView = UIImageView()
    private let emptyActionButton = BearyButton(style: .secondaryOutline(.regular))
    private var emptyActionHandler: (() -> Void)?
    /// 8-6：搜索错误重试态改走统一 BearyStateView（标题“搜索失败”+ 副文案 +
    /// 紧凑描边重试钮，动作复用 retryTapped）；其余状态仍走 bespoke stateStack。
    /// errorStateView 放在 errorStateWrap 内（与 stateWrap 同槽位、互斥显隐）：
    /// wrap 作 contentStack 的 arranged subview，隐藏时栈自动塌掉，不用在
    /// stateWrap 内做约束组互换（隐藏视图 + 失活约束易留布局歧义）。
    private let errorStateWrap = UIView()
    private let errorStateView = BearyStateView()
    /// Q9 最近搜索容器：插在状态区与结果区之间，只在初始态有记录时显示。
    private let recentWrap = UIView()
    private let recentStack = UIStackView()

    // MARK: - 生命周期

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyColors.bg
        buildViews()
        buildConstraints()
        showInitialState()
        setupEdgeSwipeBack()
        // C-P1-6：冷启有快照先出上次结果（只读盘，不发网络）。
        loadLatestSearchSnapshot()
        // 审计 P2-20：搜索页监听拉黑/举报即时清行并清 quoteCache。
        NotificationCenter.default.addObserver(self, selector: #selector(handleBlockedUserNotification(_:)), name: .bearyDidBlockUser, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleBlockedUserNotification(_:)), name: .bearyDidReportUser, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleReportedEntryNotification(_:)), name: .bearyDidReportEntry, object: nil)
        // 好友第一期：别处回关/取关后，搜索行状态机同步重拉（不靠旧状态）。
        NotificationCenter.default.addObserver(self, selector: #selector(handleFollowChangedNotification(_:)), name: .bearyFriendsChanged, object: nil)
        // 开发者模式变化：强制空态 / 报错态 / 加载态（见 handleDevModeChanged）。
        NotificationCenter.default.addObserver(self, selector: #selector(handleDevModeChanged(_:)), name: .bearyDeveloperModeChanged, object: nil)
        // 审计：监听账号切换，切号时清空搜索结果、关注态与私密行（见 handleUserChanged）。
        NotificationCenter.default.addObserver(self, selector: #selector(handleUserChanged), name: .bearyUserDidChange, object: nil)
        // 扫荡组 A：键盘弹起时给滚动区补底部留白（见 keyboardWillShow /
        // keyboardWillChangeFrame；DM 聊天页同口径三通知全注册）。
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardWillShow(_:)), name: UIResponder.keyboardWillShowNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardWillChangeFrame(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardWillHide(_:)), name: UIResponder.keyboardWillHideNotification, object: nil)
    }

    /// 扫荡组 A：键盘弹起时滚动区底部留白——此前本页从不监听键盘，
    /// scrollView 底部留白恒为 90，键盘（约 300 高）弹起后会盖住结果区
    /// 末尾几行：不先拖动收键盘就点不到它们。登录页已有同款键盘留白
    /// 处理，本页按同口径补齐（只动 bottom，top 仍由 applyHeaderTopInset 管）。
    private var keyboardBottomInset: CGFloat = 0

    @objc private func keyboardWillShow(_ notification: Notification) {
        updateKeyboardBottomInset(from: notification)
    }

    @objc private func keyboardWillChangeFrame(_ notification: Notification) {
        // WillShow 只在键盘初次弹起发一次；切换输入法（候选栏高度变）、
        // iPad 浮动键盘拖动、键盘高度变化只走 WillChangeFrame。不补它，
        // 底部留白就停在旧高度，末行要么被新键盘盖住、要么浮动键盘移走
        // 后仍留一片空白。本方法与 WillShow 同口径逐次重算、不累加。
        updateKeyboardBottomInset(from: notification)
    }

    @objc private func keyboardWillHide(_ notification: Notification) {
        keyboardBottomInset = 0
        applyKeyboardBottomInset()
    }

    /// 键盘帧统一换算（WillShow / WillChangeFrame 共用）：
    /// 底栏占位与安全区由 chromeBottomInset 一次算清，键盘只补安全区之上的
    /// 遮挡部分（帧底边贴视图底边才计，浮动键盘不贴底计 0），安全区不重复计。
    private func updateKeyboardBottomInset(from notification: Notification) {
        guard let frameValue = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue else { return }
        // 聊天/登录同款：先转窗口坐标再算实际遮挡；贴底键盘按遮挡垫底，
        // 浮动键盘（底边未贴视图底边）不垫空白——搜索框在顶部本就不会被盖住。
        let frameInView = view.convert(frameValue.cgRectValue, from: nil)
        if frameInView.maxY >= view.bounds.height - 1 {
            keyboardBottomInset = max(0, view.bounds.height - frameInView.minY - view.safeAreaInsets.bottom)
        } else {
            keyboardBottomInset = 0
        }
        applyKeyboardBottomInset()
    }

    private func applyKeyboardBottomInset() {
        let chrome = BearyChrome.chromeBottomInset(includesFab: false, width: view.bounds.width, safeAreaBottom: view.safeAreaInsets.bottom)
        scrollView.contentInset.bottom = chrome + keyboardBottomInset
        scrollView.scrollIndicatorInsets.bottom = chrome + keyboardBottomInset
    }

    /// 审计 P2-20：拉黑作者——用户行与该作者全部日记行一并清掉，引用缓存同清。
    @objc private func handleBlockedUserNotification(_ note: Notification) {
        guard let userId = note.object as? Int else { return }
        removeBlockedUserFromResults(userId: userId)
    }

    /// 拉黑清行共用路径（广播与点按守卫同走）：从上次渲染数据中摘掉该用户与该作者全部日记行并重渲染。
    private func removeBlockedUserFromResults(userId: Int) {
        guard var data = lastRenderedData, let query = lastRenderedQuery, showingResults else { return }
        var removedIds: [String] = []
        for list in [data.entries, data.mine] {
            for e in list ?? [] where e.authorId == userId {
                if let id = e.id { removedIds.append(id) }
            }
        }
        data.users?.removeAll { $0.id == userId }
        data.entries?.removeAll { $0.authorId == userId }
        data.mine?.removeAll { $0.authorId == userId }
        lastRenderedData = data
        for id in removedIds { BearyDiaryCardCell.quoteCache.removeValue(forKey: id) }
        renderResults(data: data, query: query)
    }

    /// 审计 P2-20：举报日记——公开组与我的组里该篇一并清掉，引用缓存同清。
    @objc private func handleReportedEntryNotification(_ note: Notification) {
        guard let entryId = note.object as? String, !entryId.isEmpty, var data = lastRenderedData, let query = lastRenderedQuery, showingResults else { return }
        data.entries?.removeAll { $0.id == entryId }
        data.mine?.removeAll { $0.id == entryId }
        lastRenderedData = data
        BearyDiaryCardCell.quoteCache.removeValue(forKey: entryId)
        renderResults(data: data, query: query)
    }

    // MARK: - 详情返回锚点与定向同步（第三批第 7 项）

    /// 详情打开时容器问本页要的关键词：关闭时换过词就不恢复旧位置。
    var renderedQueryForReturn: String? { lastRenderedQuery }

    /// 详情打开时记下该篇行相对视口的位置（行顶相对可见区顶）；该篇
    /// 不在当前结果里时返回 nil（关闭时不恢复）。与广场/时间线同口径，
    /// 只是本页行是 UIStackView 里的按钮、不是 tableView 行。
    func detailReturnAnchor(for entryId: String) -> CGFloat? {
        guard showingResults, let row = entryRowById[entryId] else { return nil }
        scrollView.layoutIfNeeded()
        let frame = row.convert(row.bounds, to: scrollView)
        return frame.minY - scrollView.contentOffset.y
    }

    /// 详情关闭时把该篇行放回打开时的视口位置；关键词变了、该篇已不在
    /// 结果里、或已在原位（±1pt）时不动。
    func restoreDetailReturnAnchor(entryId: String, viewportOffset: CGFloat, query: String?) {
        guard let query = query, query == lastRenderedQuery, showingResults,
              let row = entryRowById[entryId] else { return }
        scrollView.layoutIfNeeded()
        let frame = row.convert(row.bounds, to: scrollView)
        BearyScrollAnchor.restoreDetailReturn(in: scrollView, rowTop: frame.minY, viewportOffset: viewportOffset)
    }

    /// 详情内编辑/可见性变化按 id 定向同步本页：模型原地改字段，
    /// 可见性翻转按新有效态换组（公开 ↔ 我的）；同关键词重渲走
    /// syncResultRowsReuse（未变行原地保留、不动滚动位置）；本篇
    /// 不在结果里时不动。
    func applyEditedEntry(_ entry: Entry) {
        guard let entryId = entry.id, showingResults,
              var data = lastRenderedData, let query = lastRenderedQuery else { return }
        var found = false
        if var entries = data.entries {
            for index in entries.indices where entries[index].id == entryId {
                patchSearchEntryFields(&entries[index], from: entry)
                found = true
            }
            data.entries = entries
        }
        if var mine = data.mine {
            for index in mine.indices where mine[index].id == entryId {
                patchSearchEntryFields(&mine[index], from: entry)
                found = true
            }
            data.mine = mine
        }
        guard found else { return }
        // 可见性翻转换组：只在两组里已有本篇时才动归属（不把没搜到的篇插进结果）。
        if let current = data.entries?.first(where: { $0.id == entryId })
            ?? data.mine?.first(where: { $0.id == entryId }) {
            let isMine = current.authorId != nil && current.authorId == SessionManager.shared.currentUser?.id
            let belongsPublic = current.isPublic == true
            let belongsMine = isMine && current.isPublic == false
            if belongsPublic {
                data.entries = insertSearchEntrySorted(current, into: data.entries ?? [])
            } else {
                data.entries?.removeAll { $0.id == entryId }
            }
            if belongsMine {
                data.mine = insertSearchEntrySorted(current, into: data.mine ?? [])
            } else {
                data.mine?.removeAll { $0.id == entryId }
            }
        }
        lastRenderedData = data
        renderResults(data: data, query: query)
    }

    /// 详情内点赞/收藏/回应变化：行上不显示这些数，只改模型（点行进
    /// 详情用的卡片数据即新值），不重渲、不重播入场。
    func applyInteraction(entryId: String, likeCount: Int?, likedByMe: Bool?, bookmarkedByMe: Bool?, emotes: [EmoteCount]?) {
        guard var data = lastRenderedData else { return }
        var updated = false
        func patch(_ target: inout Entry) {
            if let v = likeCount { target.likeCount = v }
            if let v = likedByMe { target.likedByMe = v }
            if let v = bookmarkedByMe { target.bookmarkedByMe = v }
            if let v = emotes { target.emotes = BearyEmoteOrder.merged(previous: target.emotes, server: v) }
            updated = true
        }
        if var entries = data.entries {
            for index in entries.indices where entries[index].id == entryId { patch(&entries[index]) }
            data.entries = entries
        }
        if var mine = data.mine {
            for index in mine.indices where mine[index].id == entryId { patch(&mine[index]) }
            data.mine = mine
        }
        guard updated else { return }
        lastRenderedData = data
    }

    /// 乐观删除回滚位点（本批 ①）：remove 时记下的原位；失败时
    /// restoreDeletedEntry 按位插回（index 为 nil 表示当时不在该组）。
    struct SearchDeleteRemoval {
        let entriesIndex: Int?
        let mineIndex: Int?
    }

    /// 详情内删帖：按 id 摘行（引用缓存同清），空了走无结果态。
    /// 乐观删除（本批 ①）：返回摘行前的原位供失败回滚；调用方忽略返回值时行为不变。
    @discardableResult
    func removeDeletedEntry(entryId: String) -> SearchDeleteRemoval {
        guard var data = lastRenderedData, let query = lastRenderedQuery, showingResults else { return SearchDeleteRemoval(entriesIndex: nil, mineIndex: nil) }
        let entriesIndex = data.entries?.firstIndex(where: { $0.id == entryId })
        let mineIndex = data.mine?.firstIndex(where: { $0.id == entryId })
        data.entries?.removeAll { $0.id == entryId }
        data.mine?.removeAll { $0.id == entryId }
        lastRenderedData = data
        BearyDiaryCardCell.quoteCache.removeValue(forKey: entryId)
        renderResults(data: data, query: query)
        return SearchDeleteRemoval(entriesIndex: entriesIndex, mineIndex: mineIndex)
    }

    /// 乐观删除失败回滚（本批 ①）：按原位插回两组（已在时不动，防重复恢复），
    /// 再重渲染；搜索已清掉时不再复活旧结果（与 remove 的守卫同口径）。
    func restoreDeletedEntry(_ entry: Entry, removal: SearchDeleteRemoval) {
        guard let entryId = entry.id else { return }
        guard var data = lastRenderedData, let query = lastRenderedQuery, showingResults else { return }
        if let idx = removal.entriesIndex,
           !(data.entries?.contains(where: { $0.id == entryId }) ?? false),
           var entries = data.entries {
            entries.insert(entry, at: min(idx, entries.count))
            data.entries = entries
        }
        if let idx = removal.mineIndex,
           !(data.mine?.contains(where: { $0.id == entryId }) ?? false),
           var mine = data.mine {
            mine.insert(entry, at: min(idx, mine.count))
            data.mine = mine
        }
        lastRenderedData = data
        renderResults(data: data, query: query)
    }

    /// 编辑回传字段（个人页 patched 同款：行上显示标题/正文/首图/
    /// 可见性 pill，缺一不可；editDeadline/isPublic 只在新值非空时覆盖）。
    private func patchSearchEntryFields(_ target: inout Entry, from updated: Entry) {
        target.title = updated.title
        target.content = updated.content
        target.images = updated.images
        target.weather = updated.weather
        target.locationName = updated.locationName
        target.locationDistrict = updated.locationDistrict
        target.locationLatitude = updated.locationLatitude
        target.locationLongitude = updated.locationLongitude
        target.quoteId = updated.quoteId
        target.quote = updated.quote
        if let v = updated.publishedAt { target.publishedAt = v }
        if let v = updated.editDeadline { target.editDeadline = v }
        if let v = updated.isPublic { target.isPublic = v }
        if let v = updated.visibility { target.visibility = v }
    }

    /// 按 createdAt 倒序插回一组（换组时用）；已在组里时不动。
    private func insertSearchEntrySorted(_ entry: Entry, into list: [Entry]) -> [Entry] {
        guard let entryId = entry.id, !list.contains(where: { $0.id == entryId }) else { return list }
        var result = list
        let created = entry.createdAt ?? 0
        let index = result.firstIndex(where: { ($0.createdAt ?? 0) < created }) ?? result.endIndex
        result.insert(entry, at: index)
        return result
    }

    /// 顶栏透度批（容器调用，见 SceneDelegate.applyHeaderTopInsets）：主滚动视图即 scrollView。
    /// 本页滚动框顶锚页安全区（容器页顶改 view.top 后，页安全区顶仍为容器安全区顶，框绝对位置不变），
    /// 故属性内边距只需 60/0：显示 60、收起 0，视觉顶距即安全区顶 + 60 / 安全区顶。
    /// 本页在容器里恒收起，显示值只经容器统一发一次；sticky 框逻辑（safeTop 与占位同移 S）不受影响。
    /// 本页无公开回顶方法、无 contentOffset 在顶判定（容器回顶走 BFS 的 -contentInset.top，收起态为 0）。
    func applyHeaderTopInset(visible: Bool) {
        headerTopInsetVisible = visible
        // 下拉刷新进行中不改顶内边距（刷新占 84，收尾时 endCustomPullRefresh 按记录值恢复）。
        guard !isCustomPullRefreshing else { return }
        let top: CGFloat = (visible ? 60 : 0) + BearyDeveloperMode.shared.devBannerInset
        if scrollView.contentInset.top != top {
            scrollView.contentInset.top = top
            scrollView.scrollIndicatorInsets.top = top
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateColumnLayout()
        updateStickyBoxPosition()
        if scrollView.bounds.width > 0 && pullView.frame.width != scrollView.bounds.width {
            pullView.frame.size.width = scrollView.bounds.width
        }
        // 8-11：状态圆圆角走高/2（54 圆 -> 27），不再只靠手写 27；
        // bounds 在首次布局后才定，故此处跟随布局刷新（只动 layer，不改约束）。
        if stateCircle.bounds.height > 0 {
            stateCircle.layer.cornerRadius = stateCircle.bounds.height / 2
        }
        // 旋转/列宽变化后刷新阴影 path（path 与 bounds 绑定，旧 path 会错位）。
        updateSearchBoxShadow()
    }

    /// P2-1：仅 iPad 且宽 ≥821 时内容列 600 / 搜索框 568 居中，其余内容列满宽 /
    /// 搜索框 = 屏宽 -32；与个人主页 isDesktopColumn（仅 iPad ≥821）同口径，不自创第三种。
    private func updateColumnLayout() {
        let desktop = BearyDesktop.isWide(view.bounds.width)
        contentStackWidthCap?.isActive = desktop
        contentStackFullWidth?.isActive = !desktop
        searchBoxWidthCap?.isActive = desktop
        searchBoxFullWidth?.isActive = !desktop
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === self.scrollView else { return }
        updateStickyBoxPosition()
        // S5：滚动露出新行时，屏外排队的关注状态按可见优先重排队头；
        // 无待办时不做帧量算。
        // r11-11：滚动重排节流——偏移不足一行不重测（可见行集合至多
        // 差一行，重排收益小于整批测量成本）；停稳时见下方两个回调
        // 强制重排，停稳态队列与改前一致。
        if !followStatePendingIds.isEmpty,
           shouldReorderFollowStatesForScroll(offsetY: scrollView.contentOffset.y) {
            requestFollowStatesForVisibleRows()
        }
        // 内联 GIF 可见性：滚动露出新行时开播、滚出时停播；偏移不足一行
        // 不重测（与关注态重排同口径 72pt）；停稳时见下方两个回调强制重测。
        if !entryGIFRows.isEmpty {
            let offsetY = scrollView.contentOffset.y
            if lastGIFVisibleRefreshOffsetY == nil || abs(offsetY - (lastGIFVisibleRefreshOffsetY ?? 0)) >= followReorderMinScrollDelta {
                lastGIFVisibleRefreshOffsetY = offsetY
                updateVisibleEntryGIFs()
            }
        }
        // 加载三件套·加载更多：滑到离底部一屏时预加载下一页（复用现有
        // loadMore，三组各按本组游标发请求；loading/失败/无更多时守卫拦住）。
        if showingResults, !isLoadingMore, !loadMoreFailed,
           searchHasMorePublic || searchHasMoreMine || searchHasMoreUsers || searchMineLocalHasMore {
            let y = scrollView.contentOffset.y
            let remaining = scrollView.contentSize.height - (y + scrollView.bounds.height - scrollView.adjustedContentInset.bottom)
            if remaining <= scrollView.bounds.height {
                loadMore()
            }
        }
        updateCustomPullIndicator()
    }

    /// r11-11：滚动重排节流判定——首次滚动（无上次记录）或偏移自上次
    /// 重排移动超过一行时重排；否则跳过本次测量。
    private func shouldReorderFollowStatesForScroll(offsetY: CGFloat) -> Bool {
        guard let last = lastFollowReorderOffsetY else { return true }
        return abs(offsetY - last) >= followReorderMinScrollDelta
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        // r11-11：拖动停稳（不再减速）时强制重排一次，停稳态队列与改前一致。
        if !decelerate, !followStatePendingIds.isEmpty {
            requestFollowStatesForVisibleRows()
        }
        // 内联 GIF：停稳时强制重测一次，停稳态可见行开播、离屏行停播。
        if !entryGIFRows.isEmpty {
            lastGIFVisibleRefreshOffsetY = scrollView.contentOffset.y
            updateVisibleEntryGIFs()
        }
        // 自定义下拉触发：手指原始行程满 140pt 松手才刷新。
        let panTranslation = scrollView.panGestureRecognizer.translation(in: scrollView).y
        let fingerRaw = max(0, panTranslation - (pullEngageTranslation ?? panTranslation))
        pullEngageTranslation = nil
        if fingerRaw >= 140 && !isCustomPullRefreshing && !lastQuery.isEmpty {
            // 自定义下拉触发（满 140pt 松手）给一次轻触觉；程序触发的刷新不走这里。
            BearyHaptics.press()
            beginCustomPullRefresh()
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        // r11-11：减速停稳时强制重排一次，停稳态队列与改前一致。
        if !followStatePendingIds.isEmpty {
            requestFollowStatesForVisibleRows()
        }
        // 内联 GIF：停稳时强制重测一次，停稳态可见行开播、离屏行停播。
        if !entryGIFRows.isEmpty {
            lastGIFVisibleRefreshOffsetY = scrollView.contentOffset.y
            updateVisibleEntryGIFs()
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
        // 初始态（最近搜索）是本地内容、无可刷新的服务端结果，不触发。
        if isCustomPullRefreshing || lastQuery.isEmpty {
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
        runSearch(query: lastQuery)
    }

    private func endCustomPullRefresh() {
        if !isCustomPullRefreshing || customPullEndInFlight {
            return
        }
        customPullEndInFlight = true
        // 收回动画全程仍持刷新旗：跟随侧不中途重写 pullView.frame。
        // 结束时只收指示器——若刷新在途用户已滑到深处（或仍按住拖动），
        // 不再把 contentOffset 拽回顶部，只复位内边距、藏指示头，留在原位置；
        // 仍停在下拉位的才按旧口径回到基线顶（指示区须收掉）。
        // 下拉位 = -84（见 beginCustomPullRefresh）；8pt 容差内算仍在下拉位。
        let baseTop = pullBaseTopInset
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
            self.scrollView.contentInset.top = baseTop
            self.scrollView.scrollIndicatorInsets.top = baseTop
            if stillAtPullPosition {
                self.scrollView.contentOffset = CGPoint(x: 0, y: -baseTop)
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

    /// sticky 框体吸顶（6-2）：顶约束固定 48（栈顶 4 + 返回行 44，见 1-4），
    /// 吸顶位移只走 transform，滚动回调不再改约束：占位在视野内时框体跟随占位，
    /// 占位滚出后框体贴安全区顶 6px（网页 top:6px）。占位高度 50 不变。
    /// 框体无 transform 时顶在安全区顶 +48 处，故 transform.y = 目标顶距 - 48：
    /// 占位可见时 >= 0（跟随占位），滚出后 -42（贴顶 6）。
    private func updateStickyBoxPosition() {
        let safeTop = view.safeAreaLayoutGuide.layoutFrame.minY
        let placeholderTop = boxPlaceholderView.convert(CGPoint.zero, to: view).y
        let target = max(6, placeholderTop - safeTop)
        searchBoxView.transform = CGAffineTransform(translationX: 0, y: target - 48)
    }

    @objc private func backTapped() {
        onBack?()
    }

    // MARK: - 左边缘右滑返回

    /// 左边缘右滑返回（BearyEdgeDismiss 同口径）：搜索页是容器页、不是
    /// push/present 出来的，系统侧滑手势接不到这里，返回只靠左上角 "<" 钮。
    /// 本手势只补这一条路：从左边缘右滑 → 视图 1:1 跟手右移；滑过 35% 宽
    /// 或右滑速度 >800 → 松手完成返回（走 onBack 原路回首页）；没滑够 →
    /// 松手弹簧回位取消。键盘弹着时开拖即收键盘（键盘在独立窗口里不会跟
    /// 视图走，原生返回手势同款是键盘随页收起）；行点按是点按不是滑动，
    /// 与本手势不冲突；滚动区竖滑不受影响（边缘手势只认从左边缘起的手势）。
    private var edgeSwipeActive = false

    private func setupEdgeSwipeBack() {
        let pan = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handleEdgeSwipeBack(_:)))
        pan.edges = .left
        view.addGestureRecognizer(pan)
    }

    @objc private func handleEdgeSwipeBack(_ pan: UIScreenEdgePanGestureRecognizer) {
        let width = view.bounds.width
        guard width > 0 else { return }
        switch pan.state {
        case .began:
            edgeSwipeActive = true
            // 开拖即收键盘：取消时不重弹（原生同款），点搜索框再弹。
            view.endEditing(true)
            onEdgeSwipeUnderlyingVisibility?(true)
        case .changed:
            guard edgeSwipeActive else { return }
            let tx = max(0, pan.translation(in: view).x)
            view.transform = CGAffineTransform(translationX: tx, y: 0)
        case .ended:
            guard edgeSwipeActive else { return }
            edgeSwipeActive = false
            let tx = max(0, pan.translation(in: view).x)
            let velocityX = pan.velocity(in: view).x
            if tx > width * 0.35 || velocityX > 800 {
                // 完成：先把视图滑出屏外（与容器 0.26s 交叉淡入同速），同步
                // 走 onBack 原路切首页；切页回调里视图会被隐藏，动画结束
                // 后把 transform 复位，下次进搜索页仍在原位。
                UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut], animations: {
                    self.view.transform = CGAffineTransform(translationX: width, y: 0)
                }) { _ in
                    self.view.transform = .identity
                }
                onBack?()
            } else {
                // 没滑够：弹簧回位取消，底层首页藏回。
                onEdgeSwipeUnderlyingVisibility?(false)
                UIView.animate(withDuration: BearyMotion.normal, delay: 0, usingSpringWithDamping: BearyMotion.springDamping, initialSpringVelocity: 0, options: [.allowUserInteraction], animations: {
                    self.view.transform = .identity
                })
            }
        case .cancelled, .failed:
            guard edgeSwipeActive else { return }
            edgeSwipeActive = false
            onEdgeSwipeUnderlyingVisibility?(false)
            UIView.animate(withDuration: BearyMotion.normal, delay: 0, usingSpringWithDamping: BearyMotion.springDamping, initialSpringVelocity: 0, options: [.allowUserInteraction], animations: {
                self.view.transform = .identity
            })
        default:
            break
        }
    }


    /// U4：仅首次出现聚焦输入框；从详情返回时不再重弹键盘。
    private var searchFieldFocusedOnce = false

    /// 审计 26-21：离页收尾——停框内圈与状态区转圈。旧回包凭 searchSeq 守卫丢弃，
    /// 永远走不到 setBoxBusy(false)，不收尾则转圈卡死；离页前正加载则记旗标，
    /// 返回时由 viewDidAppear 重发查询。骨架态离页同样记中断、摘骨架行：
    /// 回包已被序号守卫作废，不摘则骨架一直亮着、回来后也不重搜。
    private func stopSearchSpinnersForLeave() {
        searchInterruptedOnLeave = !boxRingView.isHidden || !stateRingView.isHidden || !searchSkeletonRows.isEmpty
        setBoxBusy(false)
        stateRingView.isHidden = true
        BearyIconMotion.stopSpin(on: stateRingView, key: "bearyStateSpin")
        removeSearchSkeletonRows()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // 网页 openSearch 会在 120ms 后聚焦输入框；原生页打开即聚焦，同口径。
        if !searchFieldFocusedOnce {
            searchFieldFocusedOnce = true
            searchField.becomeFirstResponder()
        }
        // 审计 26-21：离页中断的那轮搜索返回后重发——框内有文本按当前文本重查，
        // 无文本退回初始态；非中断返回（看详情回来等）不重发。
        if searchInterruptedOnLeave {
            searchInterruptedOnLeave = false
            let query = searchField.text ?? ""
            if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                showInitialState()
            } else {
                runSearch(query: query)
            }
        }
        // 详情往返：离页时取消的在途翻页回来续跑（同一游标、同一批），
        // 正翻到一半回来不再丢那一页；无取消在途时本旗为 false，不动。
        if loadMoreCancelledMidFlight {
            loadMoreCancelledMidFlight = false
            if showingResults {
                loadMore()
            }
        }
        // 内联 GIF：详情返回时按视口重开（盖住时已全部停播）。
        refreshVisibleEntryGIFs()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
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
        // 翻页在途离页：取消任务并复位加载态——旧回包凭序号丢弃、不调
        // finishOne，若不复位则 pending 永不到 0，回来后尾行转圈卡死、
        // 自动翻页再也触发不了；新搜索另有 resetSearchPagination 兜底。
        // 离页时在途翻页被取消：记一笔，回来时按原游标续跑（见 viewDidAppear）。
        loadMoreCancelledMidFlight = isLoadingMore
        for task in currentLoadMoreTasks { task.cancel() }
        currentLoadMoreTasks = []
        isLoadingMore = false
        updateSearchFooter()
        // 审计 26-21：停框内圈与状态区转圈（旧回包被序号守卫丢弃，不会收尾）。
        stopSearchSpinnersForLeave()
        // 内联 GIF：详情盖住本页时全部停播，回来由 viewDidAppear 重开。
        stopAllEntryGIFs()
    }

    /// 切页生命周期 7 号（最小化）：容器切页只改 isHidden，本回调不触发，
    /// 故容器 showPage 在离页时显式调本钩子，只覆盖序号失效（收键盘已有
    /// showPage 的 view.endEditing，不重复）。
    func pageDidLeave() {
        // T3：切 tab 离页时记下阅读位置（搜索词在 searchField 里、结果行
        // 在栈里原样保留，不重搜、不清词）；切回由 pageDidReturn 恢复。
        if showingResults {
            savedResultsOffsetY = scrollView.contentOffset.y
        }
        searchDebouncer.cancel()
        searchSeq += 1
        // 翻页在途离页：取消任务并复位加载态——旧回包凭序号丢弃、不调
        // finishOne，若不复位则 pending 永不到 0，回来后尾行转圈卡死、
        // 自动翻页再也触发不了；新搜索另有 resetSearchPagination 兜底。
        // 同 viewWillDisappear：记一笔，回来时按原游标续跑。
        loadMoreCancelledMidFlight = isLoadingMore
        for task in currentLoadMoreTasks { task.cancel() }
        currentLoadMoreTasks = []
        isLoadingMore = false
        updateSearchFooter()
        // 审计 26-21：停框内圈与状态区转圈（旧回包被序号守卫丢弃，不会收尾）。
        stopSearchSpinnersForLeave()
        // 内联 GIF：切 tab 离页时全部停播，回来由 pageDidReturn 按视口重开。
        stopAllEntryGIFs()
    }

    /// T3：切回结果页——搜索词（searchField.text）与结果行离页时原样保留，
    /// 这里只把离页时记下的阅读位置恢复回来：离页期间重渲／键盘收起导致
    /// 偏移漂移时才动，±1pt 内不动；无结果时不做任何事、不重搜。
    /// 容器 showPage 在切回搜索页时调（与个人页 pageDidReturn 同口径）。
    func pageDidReturn() {
        // 左滑返回收尾兜底：完成分支在切页后复位 transform；若快速反向切回
        // 时复位尚未跑到，进页即复位（此时淡入刚起、视图仍不可见，不闪）。
        if view.transform != .identity {
            view.transform = .identity
        }
        // 内联 GIF：回页时按视口重开（离页时已全部停播）。
        refreshVisibleEntryGIFs()
        // 切 tab 离页时正搜首轮：中断旗标由 stopSearchSpinnersForLeave 记下，
        // 切回时按 viewDidAppear 同口径重发（原先只 viewDidAppear 消费旗标，
        // 切 tab 回来不重搜、骨架摘掉后内容区空白）。
        if searchInterruptedOnLeave {
            searchInterruptedOnLeave = false
            let query = searchField.text ?? ""
            if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                showInitialState()
            } else {
                runSearch(query: query)
            }
            return
        }
        guard showingResults, let savedY = savedResultsOffsetY else { return }
        scrollView.layoutIfNeeded()
        let minY = -scrollView.contentInset.top
        let maxY = max(minY, scrollView.contentSize.height - scrollView.bounds.height + scrollView.contentInset.bottom)
        let targetY = min(max(savedY, minY), maxY)
        guard abs(targetY - scrollView.contentOffset.y) >= 1 else { return }
        scrollView.contentOffset = CGPoint(x: 0, y: targetY)
    }

    /// T3：详情关闭时把该篇放回打开时的视口位置；已在原位（±1pt）或
    /// 不在列表里时不动（与广场／时间线／个人页同口径）。
    func restoreDetailReturnAnchor(entryId: String, viewportOffset: CGFloat) {
        guard let row = entryRowById[entryId] else { return }
        scrollView.layoutIfNeeded()
        let rowTop = row.convert(CGPoint.zero, to: scrollView).y
        let targetY = rowTop - viewportOffset
        guard abs(targetY - scrollView.contentOffset.y) >= 1 else { return }
        let minY = -scrollView.contentInset.top
        let maxY = max(minY, scrollView.contentSize.height - scrollView.bounds.height + scrollView.contentInset.bottom)
        scrollView.contentOffset = CGPoint(x: 0, y: min(max(targetY, minY), maxY))
    }

    deinit {
        searchDebouncer.cancel()
        NotificationCenter.default.removeObserver(self, name: .bearyDidBlockUser, object: nil)
        NotificationCenter.default.removeObserver(self, name: .bearyDidReportUser, object: nil)
        NotificationCenter.default.removeObserver(self, name: .bearyDidReportEntry, object: nil)
        NotificationCenter.default.removeObserver(self, name: .bearyFriendsChanged, object: nil)
        NotificationCenter.default.removeObserver(self, name: UIResponder.keyboardWillShowNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: UIResponder.keyboardWillHideNotification, object: nil)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateBorderColors()
        // 按钮普查：字号档变了，搜索关注钮定宽按新字号重算（个人页同款）。
        if followButtonMeasuredCategory != traitCollection.preferredContentSizeCategory {
            for button in followButtonsByUserId.values {
                applyFollowButtonFixedWidth(button)
                // r29-10：骨架态高度随字号档重算，态变不跳高。
                if let userId = followButtonUserIds[button], followStates[followStateKey(userId: userId)] == nil, !followStateFailedIds.contains(followStateKey(userId: userId)) {
                    setFollowButtonSkeletonHeight(button, userId: userId, show: true)
                }
            }
        }
    }

    // MARK: - 搭建

    private func buildViews() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.keyboardDismissMode = .onDrag
        scrollView.delegate = self
        // 底留白 90：与 Feed/时间线/消息同口径，末行不再被底栏分段器盖住。
        scrollView.contentInset = UIEdgeInsets(top: 0, left: 0, bottom: BearyChrome.chromeBottomInset(includesFab: false, width: view.bounds.width, safeAreaBottom: view.safeAreaInsets.bottom), right: 0)
        scrollView.scrollIndicatorInsets = scrollView.contentInset
        // 116 后扫查：与广场/个人页同口径——关掉 delaysContentTouches，滚动容器里的点按立即响应，不等滚动判定。
        scrollView.delaysContentTouches = false
        view.addSubview(scrollView)
        scrollView.addSubview(pullView)

        columnWrap.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(columnWrap)

        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.axis = .vertical
        contentStack.spacing = 0
        // 列内边距 16 由 stack layoutMargins 承担（网页 #searchPage .pf-col padding 16
        // 同口径）：列本身不再收窄，见 buildConstraints。
        contentStack.isLayoutMarginsRelativeArrangement = true
        contentStack.layoutMargins = UIEdgeInsets(top: 0, left: BearySpace.lg, bottom: 0, right: BearySpace.lg)
        columnWrap.addSubview(contentStack)

        // 页顶返回行（流内，随内容滚出；框体 sticky 后它已滚出视野）。
        backRowView.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(backRowView)

        backButton.translatesAutoresizingMaskIntoConstraints = false
        backButton.setImage(BearyIconImages.image(named: "icon_back", pointSize: 24), for: .normal)
        backButton.tintColor = BearyColors.ink
        backButton.accessibilityLabel = "返回"
        backButton.addTarget(self, action: #selector(backTapped), for: .touchUpInside)
        backButton.bearyAddPressFeedback()
        backRowView.addSubview(backButton)

        backTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        backTitleLabel.font = BearyDynamicType.cappedFont(for: UIFont.boldSystemFont(ofSize: 16))
        backTitleLabel.adjustsFontForContentSizeCategory = true
        backTitleLabel.textColor = BearyColors.ink
        backTitleLabel.text = "搜索"
        backRowView.addSubview(backTitleLabel)

        // 搜索框占位（流内 50 高）。
        boxPlaceholderView.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(boxPlaceholderView)

        // 搜索框：view 级视图（sticky 用，见 updateStickyBoxPosition），
        // 后于 scrollView 加入视图层级，滚动内容从它下方滑过时被盖住。
        searchBoxView.translatesAutoresizingMaskIntoConstraints = false
        searchBoxView.backgroundColor = BearyColors.surface2
        searchBoxView.layer.borderWidth = 0
        searchBoxView.layer.cornerRadius = 25
        // 阴影须画出框外，masksToBounds 必须关；框内元素均有内边距，不会溢出圆角。
        searchBoxView.layer.masksToBounds = false
        view.addSubview(searchBoxView)

        searchIconView.translatesAutoresizingMaskIntoConstraints = false
        searchIconView.image = BearyIconImages.image(named: "icon_search", pointSize: 21)
        searchIconView.tintColor = BearyColors.gray
        searchIconView.contentMode = .scaleAspectFit
        searchBoxView.addSubview(searchIconView)

        boxRingView.translatesAutoresizingMaskIntoConstraints = false
        boxRingView.image = BearyIconImages.image(named: "icon_refresh", pointSize: 21)
        boxRingView.tintColor = BearyColors.gray
        boxRingView.contentMode = .scaleAspectFit
        boxRingView.isHidden = true
        searchBoxView.addSubview(boxRingView)

        // 搜索框口径走共享工厂 BearySearchField（capped 16、灰占位、return 键、delegate、敲键回调）。
        BearySearchField.configure(
            searchField,
            placeholder: NSLocalizedString("search.placeholder.diary_or_user", comment: ""),
            pointSize: 16,
            scaling: .capped,
            delegate: self,
            changeTarget: self,
            changeAction: #selector(searchFieldChanged)
        )
        searchBoxView.addSubview(searchField)

        clearButton.translatesAutoresizingMaskIntoConstraints = false
        // 112：帧本身扩到 44×44（见约束处），淡底圆不再由按钮底色画满帧，
        // 改内嵌 26×26 居中圆视图：视觉圆心/半径与原来完全一致，图标仍 13pt 居中。
        // 按钮底透明，BearyHit44Button 的 point(inside:) 扩区此时已是冗余兜底（帧已 44）。
        clearButton.backgroundColor = UIColor.clear
        let clearVisual = UIView()
        clearVisual.translatesAutoresizingMaskIntoConstraints = false
        clearVisual.backgroundColor = BearyColors.surface2
        clearVisual.layer.cornerRadius = 13
        clearVisual.clipsToBounds = true
        clearVisual.isUserInteractionEnabled = false
        clearButton.addSubview(clearVisual)
        NSLayoutConstraint.activate([
            clearVisual.centerXAnchor.constraint(equalTo: clearButton.centerXAnchor),
            clearVisual.centerYAnchor.constraint(equalTo: clearButton.centerYAnchor),
            clearVisual.widthAnchor.constraint(equalToConstant: 26),
            clearVisual.heightAnchor.constraint(equalToConstant: 26),
        ])
        clearButton.setImage(BearyIconImages.image(named: "icon_close", pointSize: 13), for: .normal)
        clearButton.tintColor = BearyColors.gray
        clearButton.isHidden = true
        clearButton.addTarget(self, action: #selector(clearTapped), for: .touchUpInside)
        clearButton.bearyAddPressFeedback()
        searchBoxView.addSubview(clearButton)

        // 状态区（初始/加载/无结果/失败四态共用一处容器，互斥显示）
        stateWrap.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(stateWrap)

        stateStack.translatesAutoresizingMaskIntoConstraints = false
        stateStack.axis = .vertical
        stateStack.alignment = .center
        stateStack.spacing = 0
        stateWrap.addSubview(stateStack)

        stateCircle.translatesAutoresizingMaskIntoConstraints = false
        // 空态圈视觉统一：与 BearyStateView 同款——浅灰底无描边墨图标
        //（黑白灰新标准，橙圈已删）。
        stateCircle.backgroundColor = BearyColors.surface2
        stateCircle.layer.borderWidth = 0
        // 8-11：初值 27 = 54/2（首次布局前 bounds 未定时的正确帧；布局后由
        // viewDidLayoutSubviews 按高/2 重算，见该处注释）。
        stateCircle.layer.cornerRadius = 27
        stateCircle.layer.masksToBounds = true
        stateStack.addArrangedSubview(stateCircle)

        stateIconView.translatesAutoresizingMaskIntoConstraints = false
        // 8-12 例外：状态圆内图标 25 不归 21 档——它是 54 圆的圆内比例，
        // 统一组件 BearyStateView 同款 54 圆亦用 25，故保留。
        stateIconView.image = BearyIconImages.image(named: "icon_search", pointSize: 25)
        stateIconView.tintColor = BearyColors.ink
        stateIconView.contentMode = .scaleAspectFit
        stateCircle.addSubview(stateIconView)

        stateRingView.translatesAutoresizingMaskIntoConstraints = false
        stateRingView.image = BearyIconImages.image(named: "icon_refresh", pointSize: 25)
        stateRingView.tintColor = BearyColors.gray
        stateRingView.contentMode = .scaleAspectFit
        stateRingView.isHidden = true
        stateCircle.addSubview(stateRingView)

        stateTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        stateTitleLabel.font = BearyDynamicType.scaledFont(for: UIFont.boldSystemFont(ofSize: 15))
        stateTitleLabel.adjustsFontForContentSizeCategory = true
        stateTitleLabel.textColor = BearyColors.ink
        stateTitleLabel.textAlignment = .center
        stateTitleLabel.numberOfLines = 0
        stateTitleLabel.lineBreakMode = .byCharWrapping
        stateBearIconView.translatesAutoresizingMaskIntoConstraints = false
        stateBearIconView.image = BearyIconImages.image(named: "icon_mood", pointSize: 44)
        stateBearIconView.tintColor = BearyColors.ink
        stateBearIconView.contentMode = .scaleAspectFit
        stateBearIconView.isHidden = true
        stateStack.addArrangedSubview(stateBearIconView)

        stateStack.addArrangedSubview(stateTitleLabel)

        stateSubLabel.translatesAutoresizingMaskIntoConstraints = false
        stateSubLabel.font = BearyDynamicType.captionFont()
        stateSubLabel.adjustsFontForContentSizeCategory = true
        stateSubLabel.textColor = BearyColors.gray
        stateSubLabel.textAlignment = .center
        stateSubLabel.numberOfLines = 0
        stateSubLabel.lineBreakMode = .byCharWrapping
        stateStack.addArrangedSubview(stateSubLabel)

        // 失败重试：重试两档·整页档（BearyButton.retryPage，紧凑描边 pill 36 高），
        // 左右内边距 20 保留原网页 .addr-retry 口径。
        retryButton.translatesAutoresizingMaskIntoConstraints = false
        retryButton.setTitle("重试", for: .normal)
        retryButton.contentEdgeInsets = UIEdgeInsets(top: 0, left: 20, bottom: 0, right: 20)
        retryButton.heightAnchor.constraint(greaterThanOrEqualToConstant: BearyButton.retryPageStyle.height).isActive = true
        retryButton.addTarget(self, action: #selector(retryTapped), for: .touchUpInside)
        retryButton.bearyAddPressFeedback()
        stateStack.addArrangedSubview(retryButton)

        // 空态 CTA：常规描边钮（BearyStateView 同款口径，左右内边距 20 由调用方下）。
        emptyActionButton.translatesAutoresizingMaskIntoConstraints = false
        emptyActionButton.contentEdgeInsets = UIEdgeInsets(top: 0, left: 20, bottom: 0, right: 20) // beary-lint: allow（BearyButton.retryPage 同款：左右内边距 20 由调用方下）
        emptyActionButton.heightAnchor.constraint(greaterThanOrEqualToConstant: BearyButton.retryPageStyle.height).isActive = true
        emptyActionButton.addTarget(self, action: #selector(emptyActionTapped), for: .touchUpInside)
        emptyActionButton.bearyAddPressFeedback()
        emptyActionButton.isHidden = true
        stateStack.addArrangedSubview(emptyActionButton)

        // 8-6：错误态 BearyStateView（wrap 与 stateWrap 同槽位、互斥显隐；
        // 内边距 28/20/20 与 bespoke stateStack 同口径，切换只在 showState /
        // showFailedState 做显隐，不在滚动回调里动约束）。
        errorStateWrap.translatesAutoresizingMaskIntoConstraints = false
        errorStateWrap.isHidden = true
        contentStack.addArrangedSubview(errorStateWrap)
        errorStateView.translatesAutoresizingMaskIntoConstraints = false
        errorStateView.configure(kind: .error, title: NSLocalizedString("search.failed_title", comment: ""), subtitle: nil, iconName: "icon_search", actionTitle: NSLocalizedString("common.retry", comment: ""), onAction: { [weak self] in self?.retryTapped() })
        errorStateWrap.addSubview(errorStateView)
        NSLayoutConstraint.activate([
            errorStateView.topAnchor.constraint(equalTo: errorStateWrap.topAnchor, constant: 28),
            errorStateView.leadingAnchor.constraint(equalTo: errorStateWrap.leadingAnchor, constant: 20),
            errorStateView.trailingAnchor.constraint(equalTo: errorStateWrap.trailingAnchor, constant: -20),
            errorStateView.bottomAnchor.constraint(equalTo: errorStateWrap.bottomAnchor, constant: -20),
        ])

        // Q9 最近搜索区：标题 + 本机记录行（行高 44、圆角 14 卡片口径）；
        // 内容由 renderRecentSearches 重建，初始态外一律隐藏（见 showState）。
        recentWrap.translatesAutoresizingMaskIntoConstraints = false
        recentWrap.isHidden = true
        contentStack.addArrangedSubview(recentWrap)
        recentStack.translatesAutoresizingMaskIntoConstraints = false
        recentStack.axis = .vertical
        recentStack.spacing = 8
        recentWrap.addSubview(recentStack)
        NSLayoutConstraint.activate([
            recentStack.topAnchor.constraint(equalTo: recentWrap.topAnchor),
            recentStack.bottomAnchor.constraint(equalTo: recentWrap.bottomAnchor),
            recentStack.leadingAnchor.constraint(equalTo: recentWrap.leadingAnchor),
            recentStack.trailingAnchor.constraint(equalTo: recentWrap.trailingAnchor),
        ])

        // 结果区
        resultsStack.translatesAutoresizingMaskIntoConstraints = false
        resultsStack.axis = .vertical
        resultsStack.spacing = 0
        contentStack.addArrangedSubview(resultsStack)

        // 88 包 M13：结果区尾行（共享脚部：加载中三点／到底／失败重试），
        // 平时隐藏；高度与 BearyLoadMoreFooterView.height 同口径。
        searchFooterRow.translatesAutoresizingMaskIntoConstraints = false
        searchFooterRow.isHidden = true
        contentStack.addArrangedSubview(searchFooterRow)
        // 尾行改复用共享脚部（BearyLoadMoreFooterView：加载中三点、到底
        // “没有更多了”、失败重试）；脚部重试走 retryTapped，翻页重试与
        // 整搜重试仍按 searchFooterRetryIsLoadMore 分流。
        searchLoadMoreFooterView.translatesAutoresizingMaskIntoConstraints = false
        searchLoadMoreFooterView.onRetry = { [weak self] in self?.retryTapped() }
        searchFooterRow.addSubview(searchLoadMoreFooterView)
        NSLayoutConstraint.activate([
            searchFooterRow.heightAnchor.constraint(equalToConstant: BearyLoadMoreFooterView.height),
            searchLoadMoreFooterView.topAnchor.constraint(equalTo: searchFooterRow.topAnchor),
            searchLoadMoreFooterView.leadingAnchor.constraint(equalTo: searchFooterRow.leadingAnchor),
            searchLoadMoreFooterView.trailingAnchor.constraint(equalTo: searchFooterRow.trailingAnchor),
            searchLoadMoreFooterView.bottomAnchor.constraint(equalTo: searchFooterRow.bottomAnchor),
        ])

        updateBorderColors()
    }

    private func buildConstraints() {
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            // 内容列（P2-1）：宽 ≥821 时 600 居中、宽 ≤820 时满宽（见 updateColumnLayout）；
            // 16 边距改由 contentStack layoutMargins 承担（窄屏仍是 16）。
            columnWrap.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            columnWrap.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            columnWrap.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            columnWrap.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            columnWrap.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),

            contentStack.topAnchor.constraint(equalTo: columnWrap.topAnchor, constant: 4),
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: columnWrap.leadingAnchor, constant: 0),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: columnWrap.trailingAnchor, constant: 0),
            contentStack.centerXAnchor.constraint(equalTo: columnWrap.centerXAnchor),
            contentStack.bottomAnchor.constraint(equalTo: columnWrap.bottomAnchor),

            // 页顶返回行：按钮 44 + gap 10 + 标题，上下 padding 0（行高仍 44，图标 24 居中，视觉不变）。
            backButton.leadingAnchor.constraint(equalTo: backRowView.leadingAnchor),
            backButton.topAnchor.constraint(equalTo: backRowView.topAnchor, constant: 0),
            backButton.bottomAnchor.constraint(equalTo: backRowView.bottomAnchor, constant: 0),
            backButton.widthAnchor.constraint(equalToConstant: 44),
            backButton.heightAnchor.constraint(equalToConstant: 44),
            backTitleLabel.leadingAnchor.constraint(equalTo: backButton.trailingAnchor, constant: 10),
            backTitleLabel.centerYAnchor.constraint(equalTo: backButton.centerYAnchor),
            backTitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: backRowView.trailingAnchor),

            boxPlaceholderView.heightAnchor.constraint(equalToConstant: 50),


            // sticky 框体：与列内容同宽（16 边距 + ≤568 居中），顶距固定 48、吸顶位移走 transform。
            searchBoxView.heightAnchor.constraint(equalToConstant: 50),
            searchBoxView.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 16),
            searchBoxView.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -16),
            searchBoxView.centerXAnchor.constraint(equalTo: view.centerXAnchor),

            searchIconView.leadingAnchor.constraint(equalTo: searchBoxView.leadingAnchor, constant: 16),
            searchIconView.centerYAnchor.constraint(equalTo: searchBoxView.centerYAnchor),
            searchIconView.widthAnchor.constraint(equalToConstant: 21),
            searchIconView.heightAnchor.constraint(equalToConstant: 21),

            boxRingView.leadingAnchor.constraint(equalTo: searchBoxView.leadingAnchor, constant: 16),
            boxRingView.centerYAnchor.constraint(equalTo: searchBoxView.centerYAnchor),
            boxRingView.widthAnchor.constraint(equalToConstant: 21),
            boxRingView.heightAnchor.constraint(equalToConstant: 21),

            searchField.leadingAnchor.constraint(equalTo: searchBoxView.leadingAnchor, constant: 44),
            searchField.topAnchor.constraint(equalTo: searchBoxView.topAnchor),
            searchField.bottomAnchor.constraint(equalTo: searchBoxView.bottomAnchor),

            // 112：清空钮热区帧本身 44×44。视觉圆心须与原来一致：
            // 原 trailing -12、宽 26，圆心在框右 -25；现 trailing -3、宽 44，
            // 圆心仍在 -25（-3-22），内嵌 26 圆与 13pt 图标均居中，视觉不动。
            clearButton.trailingAnchor.constraint(equalTo: searchBoxView.trailingAnchor, constant: -3),
            clearButton.centerYAnchor.constraint(equalTo: searchBoxView.centerYAnchor),
            clearButton.widthAnchor.constraint(equalToConstant: 44),
            clearButton.heightAnchor.constraint(equalToConstant: 44),

            stateStack.topAnchor.constraint(equalTo: stateWrap.topAnchor, constant: 28),
            stateStack.leadingAnchor.constraint(equalTo: stateWrap.leadingAnchor, constant: 20),
            stateStack.trailingAnchor.constraint(equalTo: stateWrap.trailingAnchor, constant: -20),
            stateStack.bottomAnchor.constraint(equalTo: stateWrap.bottomAnchor, constant: -20),

            stateCircle.widthAnchor.constraint(equalToConstant: 54),
            stateCircle.heightAnchor.constraint(equalToConstant: 54),

            stateBearIconView.widthAnchor.constraint(equalToConstant: 44),
            stateBearIconView.heightAnchor.constraint(equalToConstant: 44),

            stateIconView.centerXAnchor.constraint(equalTo: stateCircle.centerXAnchor),
            stateIconView.centerYAnchor.constraint(equalTo: stateCircle.centerYAnchor),
            stateIconView.widthAnchor.constraint(equalToConstant: 25),
            stateIconView.heightAnchor.constraint(equalToConstant: 25),

            stateRingView.centerXAnchor.constraint(equalTo: stateCircle.centerXAnchor),
            stateRingView.centerYAnchor.constraint(equalTo: stateCircle.centerYAnchor),
            stateRingView.widthAnchor.constraint(equalToConstant: 25),
            stateRingView.heightAnchor.constraint(equalToConstant: 25),
        ])
        // P2-1：列宽二选一约束（初始按桌面态建，viewDidLayoutSubviews 的
        // updateColumnLayout 按实际宽度纠正；窄屏满宽约束与上限约束永不同时激活）。
        contentStackWidthCap = contentStack.widthAnchor.constraint(lessThanOrEqualToConstant: 600)
        contentStackWidthCap?.isActive = true
        contentStackFullWidth = contentStack.widthAnchor.constraint(equalTo: columnWrap.widthAnchor)
        contentStackFullWidth?.isActive = false
        searchBoxWidthCap = searchBoxView.widthAnchor.constraint(lessThanOrEqualToConstant: 568)
        searchBoxWidthCap?.isActive = true
        searchBoxFullWidth = searchBoxView.widthAnchor.constraint(equalTo: view.widthAnchor, constant: -32)
        searchBoxFullWidth?.isActive = false
        // sticky 框体顶距固定 48（1-4：栈顶 4 + 返回行 44）；吸顶位移走 transform，约束此后不再改动。
        boxTopConstraint = searchBoxView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 48)
        boxTopConstraint?.isActive = true
        // 输入框右缘：清空钮显示时贴清空钮、无清空钮时贴框右 16（两条约束互斥切换）。
        searchFieldToBoxTrailing = searchField.trailingAnchor.constraint(equalTo: searchBoxView.trailingAnchor, constant: -16)
        // 112：输入框右缘到清空钮视觉圆左缘仍留 8pt。钮帧已扩到 44，
        // 视觉圆左缘 = 帧左缘 + 9（(44-26)/2），故此处常量由 -8 改为 +1；
        // 换算回框右：原 -38-8 = -46，现 -47+1 = -46，输入框宽度原样不变。
        searchFieldToClearLeading = searchField.trailingAnchor.constraint(equalTo: clearButton.leadingAnchor, constant: 1)
        searchFieldToBoxTrailing?.isActive = true
        searchFieldToClearLeading?.isActive = false
        // 标题与副文案间距：网页 .addr-state b margin-bottom 4；圆到底部文案间距 11。
        stateStack.setCustomSpacing(11, after: stateCircle)
        stateStack.setCustomSpacing(BearySpace.md, after: stateBearIconView)
        stateStack.setCustomSpacing(4, after: stateTitleLabel)
        stateStack.setCustomSpacing(10, after: stateSubLabel)
    }

    /// CGColor 不跟随深浅模式自动变：边框色一律这里集中刷新。
    /// 2026-11-07 微明度定版：搜索框聚焦不再画蓝边，改走聚焦阴影（见
    /// updateSearchBoxShadow）；搜索框边框恒为 0，此处不再给它赋边框色。
    private func updateBorderColors() {
        retryButton.layer.bearyDynamicBorderColor = BearyColors.line
        updateSearchBoxShadow()
    }

    /// 搜索框阴影（网页 .srch-box）：常态 hairline；聚焦时改走聚焦阴影
    /// （2026-11-07 微明度定版：不再画蓝边）；边框恒为 0；
    /// path 随 bounds 更新见 viewDidLayoutSubviews。
    private func updateSearchBoxShadow() {
        let bounds = searchBoxView.bounds
        guard bounds.width > 0 && bounds.height > 0 else { return }
        searchBoxView.layer.borderWidth = 0
        if searchBoxFocused {
            BearyShadow.applyFocused(to: searchBoxView.layer)
        } else {
            BearyShadow.applyHairline(to: searchBoxView.layer)
        }
        searchBoxView.layer.shadowPath = UIBezierPath(
            roundedRect: bounds,
            cornerRadius: 25
        ).cgPath
    }

    // MARK: - 输入与搜索

    /// 清空钮显隐与输入框右缘约束同步切换。
    private func updateClearButtonVisibility() {
        let showClear = !(searchField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        clearButton.isHidden = !showClear
        searchFieldToBoxTrailing?.isActive = !showClear
        searchFieldToClearLeading?.isActive = showClear
    }

    @objc private func searchFieldChanged() {
        updateClearButtonVisibility()
        searchDebouncer.cancel()
        // 敲键即失效旧请求：序号 +1 使在途搜索回包凭序号丢弃（防抖等待
        // 期内返回的旧词回包也一样，不写回列表、不写最近搜索），同时取消
        // 在途搜索任务；防抖只决定新请求何时发起，不再是旧请求失效的时机。
        searchSeq += 1
        currentSearchTask?.cancel()
        currentSearchTask = nil
        // 中文组词未提交时不发查询：markedTextRange 非空说明输入法正在
        // 组词，当前文本只是中间态；提交后 editingChanged 会再触发，届时
        // markedTextRange 已空、防抖计时重新开始，才真正发起搜索。
        if searchField.markedTextRange != nil { return }
        // 网页 input 监听口径：250ms 防抖后执行（计时走共用防抖器）。
        searchDebouncer.schedule { [weak self] in
            guard let self = self else { return }
            // 二次守卫：计时到期时若仍在组词，跳过本次、不发中间态查询；
            // 组词提交后的 editingChanged 会重新排期。
            if self.searchField.markedTextRange != nil { return }
            self.runSearch(query: self.searchField.text ?? "")
        }
    }

    @objc private func clearTapped() {
        searchField.text = ""
        updateClearButtonVisibility()
        searchDebouncer.cancel()
        runSearch(query: "")
        searchField.becomeFirstResponder()
    }

    @objc private func retryTapped() {
        // sweep32-2：尾行翻页失败的重试只重跑翻页（loadMore 再试），不重跑整搜；
        // 其余失败态仍按网页口径立即重跑上一次关键词，不走防抖。
        if loadMoreFailed && searchFooterRetryIsLoadMore {
            loadMoreSilentRetried = false
            loadMore(retryFailedOnly: true)
            return
        }
        runSearch(query: lastQuery)
    }

    /// 确定性失败不静默重试（2026-11-22 Li 定）：离线（.network 底 URLError
    /// .notConnectedToInternet）重拉也必败，不耗一次静默重试；取消已在各路
    /// 失败分支排除在 anyFailed 之外，不会走到这里。其余失败（超时／连接
    /// 丢失／5xx／解码等）视为可重试——静默重拉一次或有回。
    private func isDeterministicLoadMoreError(_ error: APIError) -> Bool {
        if case .network(let underlying) = error,
           let urlError = underlying as? URLError,
           urlError.code == .notConnectedToInternet {
            return true
        }
        return false
    }

    /// sweep32-2 搜索翻页：滑到底自动拉下一批（见 scrollViewDidScroll），
    /// 脚部只亮状态，不再有手动“加载更多”钮。
    /// 为何按组各发一请求：服务端三组共用同一套 before/before_id 参，
    /// 一组游标套到另一组会重复或漏项（公开组与“我的”组各按 created_at
    /// DESC + id DESC、用户组按 id 升序，游标语义本就不同）。故有下一批
    /// 的组各发一路带本组游标的请求，每路只取本组结果合并，余组丢弃；
    /// 各路并行、全部回包后统一重渲一次（同关键词同批口径，只淡入新行）。
    /// 游标与 hasMore 在每路回包后按该路原始末条刷新（不满页即取尽）；
    /// 某路失败时已成功路的结果照常合并，尾行亮翻页重试（只重跑翻页）；
    /// .cancelled（新搜索已取消本批翻页）不计失败、不亮尾行。
    /// 新搜索会使 searchSeq 变化，旧翻页回包凭序号丢弃，不碰 UI。
    /// 第 14 轮审计 5：结算只由完成回调做——request 在开发者模拟断网/500
    /// 时同步调失败回调并返回 nil，nil 任务分支再扣一次 pending 会把同一路
    /// 结算两次；完成回调必调一次（含模拟模式），故不另扣。
    /// 第 14 轮审计 6：retryFailedOnly 时只发失败组，已成功组等下次正常翻页。
    private func loadMore(retryFailedOnly: Bool = false) {
        guard showingResults, !isLoadingMore else { return }
        guard let query = lastRenderedQuery, !query.isEmpty else { return }
        guard var merged = lastRenderedData else { return }
        guard searchHasMorePublic || searchHasMoreMine || searchHasMoreUsers || searchMineLocalHasMore else { return }
        // 重试只补失败组：无失败组时直接返回，不亮加载态。
        guard !retryFailedOnly || loadMoreFailedPublic || loadMoreFailedMine || loadMoreFailedUsers else { return }
        isLoadingMore = true
        loadMoreFailed = false
        searchFooterRetryIsLoadMore = false
        // 正常翻页重算各组失败态；重试不清除——选组要靠它。
        if !retryFailedOnly {
            loadMoreFailedPublic = false
            loadMoreFailedMine = false
            loadMoreFailedUsers = false
            // 静默重试标记同批复位（每批各一次）；静默重拉批走
            // retryFailedOnly，不进这里——复位会让重拉批又得一次静默
            // 重试、无限续拉。点按重试批的复位在 retryTapped。
            loadMoreSilentRetried = false
        }
        updateSearchFooter()
        let seq = searchSeq
        var pending = 0
        var anyFailed = false
        /// 本批有可重试的失败（超时／5xx 等）：离线等确定性失败只记
        /// anyFailed、不记这里，整批不触发静默重试。
        var anyRetryableFailed = false
        var mergedChanged = false
        // 本批各组新行（原始未过滤；过滤口径统一由 appendResultRows
        // 按 renderResults 逐字执行，避免两处过滤口径漂移）。
        var freshMineEntries: [Entry] = []
        var freshLocalMineEntries: [Entry] = []
        var freshPublicEntries: [Entry] = []
        var freshUsersList: [SearchUser] = []
        // 本批翻页内的去重基准：已在屏上的 id（公开/我的按日记 id、用户按 id）。
        // 公开组与“我的”组去重集合分开：两组并行回包、谁先到谁先占 id 时，
        // 共用集合会把自己公开篇从公开组里挤掉（“我的”组先占 id，公开组跳过，
        // 而渲染时“我的”组又只留私密篇，两边都不渲染）；分开后公开篇仍由公开组出。
        var seenPublicEntryIds = Set<String>(rowEntryIds)
        var seenMineEntryIds = Set<String>(rowEntryIds)
        var seenUserIds = Set<Int>()
        for user in rowUsers {
            if let userId = user.id {
                seenUserIds.insert(userId)
            }
        }
        let finishOne = { [weak self] in
            guard let self = self else { return }
            pending -= 1
            if pending > 0 { return }
            self.currentLoadMoreTasks = []
            if mergedChanged {
                // 扫 bug 第 9 项：翻页不再全量重渲（renderResults 开头
                // clearResultRows 会拆掉全部行重建，页越多每翻越重）；
                // 改增量追加本批新行（游标/hasMore/去重口径不动，见
                // appendResultRows）；末尾 updateSearchFooter 按新 hasMore
                // 决定尾行（取尽则亮“没有更多了”、失败则亮翻页重试）。
                self.appendResultRows(data: merged, mine: freshMineEntries + freshLocalMineEntries, publicEntries: freshPublicEntries, users: freshUsersList, query: query)
            }
            // 失败静默自动重试一次（2026-11-22 Li 定，盲盒 poolSilentRetried 同款）：
            // 每批首次失败先静默重拉同一页（只重发失败组，各按本组游标，游标未动），
            // 脚部保持加载态；再失败才落失败态，点按重试仍保留。取消不计失败、
            // 离线等确定性失败（anyRetryableFailed 为假）不触发。
            if anyFailed, anyRetryableFailed, !self.loadMoreSilentRetried {
                self.loadMoreSilentRetried = true
                self.isLoadingMore = false
                self.loadMore(retryFailedOnly: true)
                return
            }
            self.isLoadingMore = false
            self.loadMoreFailed = anyFailed
            self.searchFooterRetryIsLoadMore = anyFailed
            self.updateSearchFooter()
        }
        // 公开组下一批：before + before_id（created_at DESC + id DESC）。
        // 第 14 轮审计 6：重试只发失败组。
        if searchHasMorePublic, let before = searchPublicCursorBefore, let beforeId = searchPublicCursorId, !retryFailedOnly || loadMoreFailedPublic {
            pending += 1
            let task = BearyAPI.shared.search(q: query, before: before, beforeId: beforeId) { [weak self] result in
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    if seq != self.searchSeq { return }
                    switch result {
                    case .success(let data):
                        self.loadMoreFailedPublic = false
                        if let entries = data.entries {
                            self.searchHasMorePublic = BearyPagination.hasMoreByPage(count: entries.count, pageSize: 20)
                            if let last = entries.last, let created = last.createdAt, let entryId = last.id {
                                self.searchPublicCursorBefore = created
                                self.searchPublicCursorId = entryId
                            } else {
                                self.searchHasMorePublic = false
                            }
                            var fresh: [Entry] = []
                            for entry in entries {
                                if let entryId = entry.id, !seenPublicEntryIds.contains(entryId) {
                                    seenPublicEntryIds.insert(entryId)
                                    fresh.append(entry)
                                }
                            }
                            freshPublicEntries = fresh
                            if !fresh.isEmpty {
                                mergedChanged = true
                                if merged.entries == nil {
                                    merged.entries = fresh
                                } else {
                                    merged.entries?.append(contentsOf: fresh)
                                }
                            }
                        } else {
                            self.searchHasMorePublic = false
                        }
                    case .failure(let error):
                        if case .cancelled = error {
                            // 新搜索已取消：序号守卫在上，走到这里只剩本批内取消，
                            // 不计失败，尾行不亮重试。
                        } else {
                            anyFailed = true
                            if !self.isDeterministicLoadMoreError(error) {
                                anyRetryableFailed = true
                            }
                            self.loadMoreFailedPublic = true
                        }
                    }
                    finishOne()
                }
            }
            if let task = task {
                currentLoadMoreTasks.append(task)
            }
        }
        // “我的”组下一批：与公开组同口径游标，只取 mine。
        // 第 14 轮审计 6：重试只发失败组。
        if searchHasMoreMine, let before = searchMineCursorBefore, let beforeId = searchMineCursorId, !retryFailedOnly || loadMoreFailedMine {
            pending += 1
            let task = BearyAPI.shared.search(q: query, before: before, beforeId: beforeId) { [weak self] result in
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    if seq != self.searchSeq { return }
                    switch result {
                    case .success(let data):
                        self.loadMoreFailedMine = false
                        if let mine = data.mine {
                            self.searchHasMoreMine = BearyPagination.hasMoreByPage(count: mine.count, pageSize: 20)
                            if let last = mine.last, let created = last.createdAt, let entryId = last.id {
                                self.searchMineCursorBefore = created
                                self.searchMineCursorId = entryId
                            } else {
                                self.searchHasMoreMine = false
                            }
                            var fresh: [Entry] = []
                            for entry in mine {
                                if let entryId = entry.id, !seenMineEntryIds.contains(entryId) {
                                    seenMineEntryIds.insert(entryId)
                                    fresh.append(entry)
                                }
                            }
                            freshMineEntries = fresh
                            if !fresh.isEmpty {
                                mergedChanged = true
                                if merged.mine == nil {
                                    merged.mine = fresh
                                } else {
                                    merged.mine?.append(contentsOf: fresh)
                                }
                            }
                        } else {
                            self.searchHasMoreMine = false
                        }
                    case .failure(let error):
                        if case .cancelled = error {
                        } else {
                            anyFailed = true
                            if !self.isDeterministicLoadMoreError(error) {
                                anyRetryableFailed = true
                            }
                            self.loadMoreFailedMine = true
                        }
                    }
                    finishOne()
                }
            }
            if let task = task {
                currentLoadMoreTasks.append(task)
            }
        }
        // “我的”组本地续页：离线（或服务端“我的”组已取尽）时本地 FTS 仍有
        // 下一批就继续翻本地结果；后台算、回主线程合并（与 runSearch 的
        // FTS 腿同口径）。本地腿失败返回 []（与空结果同形）：不计失败，
        // 只按取尽处理；翻页重试（retryFailedOnly）不重发本地腿。
        if searchMineLocalHasMore, !retryFailedOnly {
            pending += 1
            let localOffset = searchMineLocalOffset
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let page = BearyMineSearchIndex.shared.searchMine(query: query, offset: localOffset).entries
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    if seq != self.searchSeq { return }
                    self.searchMineLocalHasMore = BearyPagination.hasMoreByPage(count: page.count, pageSize: 20)
                    self.searchMineLocalOffset += page.count
                    // 搜索去重（issue 7）：累计集只追加新 id——原样 append 会把
                    // 翻页重叠／页内重复的 id 攒进 searchLocalMineEntries，
                    // 下次本地兜底渲染（不走 mergedMine）即成重复行。
                    // ftsMineEntryIds 即累计集的 id 集，页内重复也一并挡掉。
                    var freshLocalIds = self.ftsMineEntryIds
                    let newLocalEntries = page.filter { entry in
                        guard let id = entry.id else { return true }
                        guard !freshLocalIds.contains(id) else { return false }
                        freshLocalIds.insert(id)
                        return true
                    }
                    self.searchLocalMineEntries.append(contentsOf: newLocalEntries)
                    var fresh: [Entry] = []
                    for entry in page {
                        guard let entryId = entry.id else { continue }
                        self.ftsMineEntryIds.insert(entryId)
                        if !seenMineEntryIds.contains(entryId) {
                            seenMineEntryIds.insert(entryId)
                            fresh.append(entry)
                        }
                    }
                    freshLocalMineEntries = fresh
                    if !fresh.isEmpty {
                        mergedChanged = true
                        if merged.mine == nil {
                            merged.mine = fresh
                        } else {
                            merged.mine?.append(contentsOf: fresh)
                        }
                    }
                    finishOne()
                }
            }
        }
        // 用户组下一批：只传 before_id（id 升序、id > before_id），不传 before。
        // 第 14 轮审计 6：重试只发失败组。
        if searchHasMoreUsers, let userCursor = searchUsersCursorId, !retryFailedOnly || loadMoreFailedUsers {
            pending += 1
            let task = BearyAPI.shared.search(q: query, before: nil, beforeId: "\(userCursor)") { [weak self] result in
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    if seq != self.searchSeq { return }
                    switch result {
                    case .success(let data):
                        self.loadMoreFailedUsers = false
                        if let users = data.users {
                            self.searchHasMoreUsers = users.count == 8
                            if let last = users.last, let userId = last.id {
                                self.searchUsersCursorId = userId
                            } else {
                                self.searchHasMoreUsers = false
                            }
                            var fresh: [SearchUser] = []
                            for user in users {
                                if let userId = user.id, !seenUserIds.contains(userId) {
                                    seenUserIds.insert(userId)
                                    fresh.append(user)
                                }
                            }
                            freshUsersList = fresh
                            if !fresh.isEmpty {
                                mergedChanged = true
                                if merged.users == nil {
                                    merged.users = fresh
                                } else {
                                    merged.users?.append(contentsOf: fresh)
                                }
                            }
                        } else {
                            self.searchHasMoreUsers = false
                        }
                    case .failure(let error):
                        if case .cancelled = error {
                        } else {
                            anyFailed = true
                            if !self.isDeterministicLoadMoreError(error) {
                                anyRetryableFailed = true
                            }
                            self.loadMoreFailedUsers = true
                        }
                    }
                    finishOne()
                }
            }
            if let task = task {
                currentLoadMoreTasks.append(task)
            }
        }
        // 游标缺失导致一路都没发出（防御）：直接复位尾行，不卡加载态。
        if pending == 0 {
            isLoadingMore = false
            updateSearchFooter()
        }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        searchDebouncer.cancel()
        // 键盘「搜索」提交的才是最终用词：记一次最近搜索。
        recordRecentSearch(textField.text ?? "")
        runSearch(query: textField.text ?? "")
        textField.resignFirstResponder()
        return true
    }

    func textFieldDidBeginEditing(_ textField: UITextField) {
        searchBoxFocused = true
        updateBorderColors()
    }

    func textFieldDidEndEditing(_ textField: UITextField) {
        searchBoxFocused = false
        updateBorderColors()
    }

    private func runSearch(query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        lastQuery = trimmed
        // 序号防旧请求：每次执行序号 +1，在途回包凭序号失效（与网页 srchSeq 同口径）。
        searchSeq += 1
        let seq = searchSeq
        // S10：先取消上一路在途请求，旧回包由序号守卫丢弃。
        currentSearchTask?.cancel()
        currentSearchTask = nil
        // sweep32-2：新一轮搜索作废上一批的翻页态与在途翻页请求。
        resetSearchPagination()
        if trimmed.isEmpty {
            setBoxBusy(false)
            showInitialState()
            return
        }
        // 网页口径：已有结果时保持结果区、框内圈转（2026-10-29 第 21 项：框下“正在搜索…”行已删，搜索进行时不再显示尾行）；
        // 无结果时结果区改加载态（含登录提示）。
        if showingResults {
            setBoxBusy(true)
            // 109：新一轮搜索开始即清失败尾行（setSearchFooter 注释口径：搜索进行时
            // 不显示尾行，只转框内圈）；失败回包仍可经 showFailedStateKeepingResults 再亮。
            // 旧回包另有 searchSeq 序号守卫，不会把旧失败亮回新一轮。
            setSearchFooter(failed: false)
        } else {
            showLoadingState()
        }
        // 第十二轮 02（搜索链路审计）：设备 FTS 与服务端搜索真正并行——
        // 两路同时出发，各自完成后在主线程按 searchSeq 合并、逐步更新结果。
        // 旧写法是服务端回包后才同步查本地索引：慢归档拖住公开组和用户组，
        // 断网时本地搜索直接跳过。FTS 失败／本地归档无标记或无可读日时返回空，
        // 服务端「我的」组原样兜底，不断档；部分归档（标记在且账号相符、但
        // 全量读盘失败）只搜可读日，断网只渲本地组时列表头亮「仅搜索已下载
        // 的部分日记」；公开组与用户组不碰，仍是服务端原样。
        // 下面两路只在主线程读写共享态（serverResult / searchLocalMineEntries /
        // 各 done 位），后台线程只做 FTS 计算、不碰共享态；旧轮回包凭 searchSeq 丢弃。
        var serverResult: Result<SearchResult, APIError>?
        // 本轮本地结果是否只来自部分归档（与 searchLocalMineEntries 同批由 FTS 腿带回，
        // 主线程读——后台腿写完才发主线程回包，无竞态）。
        var ftsPartialArchive = false
        var ftsDone = false
        var serverApplied = false
        // 两路任一到达即调：只能在主线程调用。
        let applySearchLegs: () -> Void = { [weak self] in
            guard let self = self else { return }
            if seq != self.searchSeq { return }
            guard let serverResult = serverResult else {
                // 本地先到：不等服务端，先渲本地「我的」组（含已公开篇，
                // 见 isMineSearchEntry）；公开组与用户组仍在路上，横幅写清
                // 当前只有本设备结果（见 updateLocalOnlyBanner）。
                // （审计 #20 的本地先到已合入 main，本支以持久态累计集
                // searchLocalMineEntries 承接，支持离线翻页追加。）
                if !self.searchLocalMineEntries.isEmpty {
                    self.searchMineLocalOnly = true
                    self.searchHasMoreMine = self.searchMineLocalHasMore
                    let localOnly = SearchResult(users: nil, entries: nil, mine: self.searchLocalMineEntries)
                    self.renderResults(data: localOnly, query: trimmed)
                }
                return
            }
            // 服务端 leg 已到（成功或失败），公开/用户组不再是“加载中”。
            self.searchServerPending = false
            switch serverResult {
            case .success(var data):
                // 服务端回包在手，「我的」组合并后是完整口径（本地只是子集
                // 补充），不亮部分归档横幅（见 failure 分支的本地兜底）。
                self.partialArchiveNotice = false
                if !serverApplied {
                    serverApplied = true
                    // 最近搜索只在键盘提交或点开结果行时记（textFieldShouldReturn／
                    // entryRowTapped／userRowTapped），防抖搜索成功不再写历史。
                    // sweep32-2：先按服务端原始回包记当批翻页态（游标与 hasMore
                    // 只属于服务端页），再把 FTS 结果并进「我的」组；renderResults
                    // 末尾的 updateSearchFooter 才能据此亮起“加载更多”。
                    self.updateSearchPagination(from: data)
                }
                // 服务端到了：本地先到横幅摘掉；合并用本轮累计本地集（含已
                // 翻出的本地页），服务端重渲不丢离线翻页追加的行。
                self.searchMineLocalOnly = false
                data.mine = self.mergedMine(serverMine: data.mine, ftsMine: self.searchLocalMineEntries)
                // 搜索审计第 3 条：服务端先到且结果为空时，FTS 还在路上就先不渲
                // 空态（allowEmptyState: ftsDone）；FTS 晚到会再走一次本分支补渲。
                self.renderResults(data: data, query: trimmed, allowEmptyState: ftsDone)
                // C-P1-6：服务端成功回包的首屏落盘（只存首屏窗口，不存翻页；
                // 断网本地兜底不存，下次冷启可重算）。桶复用广场规则。
                BearySearchCache.save(bucket: BearyFeedCache.bucket(userId: SessionManager.shared.currentUser?.id ?? BearyFeedCache.lastKnownUserId()), query: trimmed, result: data)
                // FTS 晚到时再渲一次：同 query 走行复用路径，只补「我的」组行；
                // 两路都到齐才停框内圈。
                if ftsDone { self.setBoxBusy(false) }
            case .failure:
                guard ftsDone else {
                    // 服务端已失败、FTS 还在跑：等本地结果，暂不亮失败态。
                    return
                }
                self.setBoxBusy(false)
                if !self.searchLocalMineEntries.isEmpty {
                    // 断网兜底：只渲本地「我的」组（公开组与用户组不编造数据）；
                    // 断网兜底：只渲本地「我的」组（公开组与用户组不编造数据）；
                    // 本地归档是部分态时，列表头亮「仅搜索已下载的部分日记」
                    // （renderResults 末尾经 updatePartialArchiveBanner 亮起）；
                    // 尾行重试入口照旧亮起，提示服务端那半失败了。
                    // 本地仍有下一批时尾行亮“加载更多”走本地翻页（见 loadMore
                    // 本地腿）；本地取尽时才亮整搜重试。
                    self.partialArchiveNotice = ftsPartialArchive
                    self.searchMineLocalOnly = true
                    self.searchHasMoreMine = self.searchMineLocalHasMore
                    let localOnly = SearchResult(users: nil, entries: nil, mine: self.searchLocalMineEntries)
                    self.renderResults(data: localOnly, query: trimmed)
                    if self.searchMineLocalHasMore {
                        self.loadMoreFailed = false
                        self.searchFooterRetryIsLoadMore = false
                        self.updateSearchFooter()
                    } else {
                        self.setSearchFooter(failed: true)
                    }
                } else if self.showingResults {
                    // S7：已有旧结果时不进失败态（showState 会清结果区），
                    // 只在结果区行内补重试入口，旧结果行原样保留。
                    self.showFailedStateKeepingResults()
                } else {
                    self.showFailedState()
                }
            }
        }
        searchServerPending = true
        currentSearchTask = BearyAPI.shared.search(q: trimmed) { result in
            // BearyAPI 回调不在主线程，碰 UI 与共享态必须回主线程。
            DispatchQueue.main.async {
                serverResult = result
                applySearchLegs()
            }
        }
        // 本地 FTS 腿：与服务端请求同时出发，后台算、回主线程交结果。
        // searchMine 是同步调用、内部有自己的串行队列，须在后台队列调。
        DispatchQueue.global(qos: .userInitiated).async {
            let mineResult = BearyMineSearchIndex.shared.searchMine(query: trimmed)
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                // 旧轮 FTS 晚到：序号守卫丢弃，不碰本轮本地集。
                if seq != self.searchSeq { return }
                ftsDone = true
                // 首批记入本轮本地集：后续离线翻页继续追加；服务端晚到
                // 重渲时 mergedMine 用累计集，已翻出的本地页不丢。
                self.searchLocalMineEntries = mineResult.entries
                ftsPartialArchive = mineResult.partialArchive
                self.searchMineLocalOffset = mineResult.entries.count
                self.searchMineLocalHasMore = BearyPagination.hasMoreByPage(count: mineResult.entries.count, pageSize: 20)
                self.ftsMineEntryIds = Set(mineResult.entries.compactMap { $0.id })
                applySearchLegs()
            }
        }
    }

    /// 框内圈：加载时以转圈替换放大镜（网页 srchSetIconBusy 同款语义）。
    /// （2026-10-29 第 21 项：框下“正在搜索…”行已删，只留框内圈；
    /// sweep32-2：尾行另有“加载更多”与翻页失败重试态，见 updateSearchFooter。）
    private func setBoxBusy(_ busy: Bool) {
        searchIconView.isHidden = busy
        boxRingView.isHidden = !busy
        if busy {
            BearyIconMotion.startSpin(on: boxRingView, duration: BearyIconMotion.officialSpinDuration, key: "bearyBoxSpin")
        } else {
            BearyIconMotion.stopSpin(on: boxRingView, key: "bearyBoxSpin")
            // 搜索轮次结束（两路到齐才停，见 runSearch 的 applySearchLegs）：收下拉指示器。
            endCustomPullRefresh()
        }
    }

    // MARK: - 状态渲染（网页 srchStateHtml 四态口径）

    private func showState(title: String?, sub: String?, showRetry: Bool, loading: Bool, emptyActionTitle: String? = nil, onEmptyAction: (() -> Void)? = nil) {
        // 8-6：非错误态一律藏起错误 wrap（stack arranged subview，隐藏即塌掉）。
        errorStateWrap.isHidden = true
        errorStateWrap.alpha = 1
        let wasStateHidden = stateWrap.isHidden
        showingResults = false
        resultsStack.isHidden = true
        setSearchFooter(failed: false)
        // Q9：最近搜索只属于初始态，其他状态一律隐藏（初始态由 showInitialState 重亮）。
        recentWrap.isHidden = true
        clearResultRows()
        stateWrap.isHidden = false
        stateTitleLabel.text = title
        stateTitleLabel.isHidden = (title == nil)
        stateSubLabel.text = sub
        stateSubLabel.isHidden = (sub == nil)
        retryButton.isHidden = !showRetry
        stateIconView.isHidden = loading
        stateRingView.isHidden = !loading
        // 空态（审查 G16）：CTA 在时藏起 54 圆＋放大镜，改亮 44pt 裸熊脸＋CTA；
        // 其余态 CTA 恒藏、熊脸恒藏。
        let isNoneState = emptyActionTitle != nil
        stateCircle.isHidden = isNoneState
        stateBearIconView.isHidden = !isNoneState
        emptyActionButton.isHidden = !isNoneState
        if let emptyActionTitle = emptyActionTitle {
            emptyActionButton.setTitle(emptyActionTitle, for: .normal)
        }
        self.emptyActionHandler = onEmptyAction
        if loading {
            BearyIconMotion.startSpin(on: stateRingView, duration: BearyIconMotion.spinDuration, key: "bearyStateSpin")
        } else {
            BearyIconMotion.stopSpin(on: stateRingView, key: "bearyStateSpin")
        }
        // 新规矩 (b)：状态区首次出现淡入（同态内文案更换不重播；减动效直显）。
        if wasStateHidden && !UIAccessibility.isReduceMotionEnabled {
            stateWrap.alpha = 0
            UIView.animate(withDuration: BearyMotion.micro, animations: {
                self.stateWrap.alpha = 1
            })
        } else {
            stateWrap.alpha = 1
        }
    }

    @objc private func emptyActionTapped() {
        self.emptyActionHandler?()
    }

    private func showInitialState() {
        // 网页 init 态：放大镜圆 + 仅登录态一句“你的私密日记只有你自己能搜到”。
        let sub: String?
        if SessionManager.shared.isLoggedIn {
            sub = "你的私密日记只有你自己能搜到"
        } else {
            sub = nil
        }
        showState(title: nil, sub: sub, showRetry: false, loading: false)
        // Q9：初始态补最近搜索（无记录时整区隐藏）。
        renderRecentSearches()
        // 开发者模式强制态（仅内存）：初始态即按强制态渲染。
        if BearyDevPreviewState.forcedSearch != .none {
            applyDevForcedSearch()
        }
    }

    /// C-P1-6：冷启读盘——初始态下读最近一条搜索快照并渲染（框内预填
    /// 该词，不触发搜索；回车即按该词重搜）。只在 viewDidLoad / 切号后
    /// 调一次；切 tab 不重读（pageDidReturn 只保位）。回包守卫：flag
    /// 仍开、序号未变、框仍空、未在展示其他结果，否则丢弃。
    private func loadLatestSearchSnapshot() {
        guard BearySnapshotFlags.isDiskSnapshotEnabled else { return }
        guard (searchField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, showingResults == false else { return }
        let seq = searchSeq
        let bucket = BearyFeedCache.bucket(userId: SessionManager.shared.currentUser?.id ?? BearyFeedCache.lastKnownUserId())
        BearySearchCache.load(bucket: bucket) { [weak self] history in
            guard let strongSelf = self else { return }
            guard BearySnapshotFlags.isDiskSnapshotEnabled,
                  seq == strongSelf.searchSeq,
                  (strongSelf.searchField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  strongSelf.showingResults == false,
                  let snap = history.first, !snap.query.isEmpty else { return }
            strongSelf.searchField.text = snap.query
            strongSelf.updateClearButtonVisibility()
            // lastQuery 与快照词一致，stale 横幅（「下方是「q」的结果」）不误亮。
            strongSelf.lastQuery = snap.query
            strongSelf.showingSearchSnapshot = true
            strongSelf.searchSnapshotSavedAt = Date(timeIntervalSince1970: snap.savedAt)
            let data = SearchResult(users: snap.users, entries: snap.entries, mine: snap.mine)
            strongSelf.renderResults(data: data, query: snap.query)
            // 重放时拉黑/过期过滤可能滤空三组：renderResults 已走无结果态，
            // 快照标注随之失效，清掉标志（无结果态本身已是诚实显示）。
            if strongSelf.showingResults == false {
                strongSelf.showingSearchSnapshot = false
                strongSelf.searchSnapshotSavedAt = nil
            }
        }
    }

    /// C-P1-6：快照标注横幅——当前结果来自磁盘快照时在 resultsStack 首位
    /// 亮「上次数据·X 前」（13pt 灰字，同本地横幅样式）；新搜索 / 切号 /
    /// 清结果时摘掉。renderResults 与 showFailedStateKeepingResults 末尾
    /// 随三横幅一并刷新。
    private func updateSnapshotStaleBanner() {
        guard showingResults, showingSearchSnapshot,
              let savedAt = searchSnapshotSavedAt else {
            removeSnapshotStaleBanner()
            return
        }
        let ms = Int(savedAt.timeIntervalSince1970 * 1000)
        guard let relative = BearyVisibilityText.publishedRelativeString(publishedAtMs: ms) else {
            removeSnapshotStaleBanner()
            return
        }
        let format = NSLocalizedString("snapshot.stale_data", comment: "")
        let text = String(format: format, relative)
        if let banner = snapshotStaleBanner, banner.superview == resultsStack,
           let label = banner.subviews.first as? UILabel {
            label.text = text
            return
        }
        removeSnapshotStaleBanner()
        let wrap = UIView()
        wrap.translatesAutoresizingMaskIntoConstraints = false
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = BearyDynamicType.secondaryFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.gray
        label.numberOfLines = 0
        label.text = text
        wrap.addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: wrap.topAnchor, constant: 12),
            label.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -6),
            label.bottomAnchor.constraint(equalTo: wrap.bottomAnchor, constant: -4),
        ])
        snapshotStaleBanner = wrap
        resultsStack.insertArrangedSubview(wrap, at: 0)
    }

    private func removeSnapshotStaleBanner() {
        guard let banner = snapshotStaleBanner else { return }
        snapshotStaleBanner = nil
        resultsStack.removeArrangedSubview(banner)
        banner.removeFromSuperview()
    }

    /// 开发者模式变化：强制态切换直接置态渲染；清除后回初始态。
    @objc private func handleDevModeChanged(_ note: Notification) {
        let kind = (note.userInfo?["kind"] as? String) ?? ""
        guard kind == "forcedSearch" || kind == "account" else { return }
        if kind == "account" {
            // 关注态速切：用缓存数据重渲染搜索行关注钮（只改显示，见 applyFollowButtonState）。
            if let data = lastRenderedData, let query = lastRenderedQuery {
                renderResults(data: data, query: query)
            }
            return
        }
        applyDevForcedSearch()
    }

    /// 开发者模式搜索强制态（仅内存）：error / empty / loading 直接渲染，不发请求。
    private func applyDevForcedSearch() {
        switch BearyDevPreviewState.forcedSearch {
        case .none:
            showInitialState()
        case .error:
            showFailedState()
        case .empty:
            showState(title: NSLocalizedString("search.empty.no_results.title", comment: ""), sub: NSLocalizedString("search.empty.no_results.subtitle", comment: ""), showRetry: false, loading: false, emptyActionTitle: NSLocalizedString("search.empty.action", comment: ""), onEmptyAction: { [weak self] in self?.onCompose?() })
        case .loading:
            showLoadingState()
        }
    }

    /// Q9 最近搜索：读本机记录，重建标题 + 行；点行直接搜（不走服务端）。
    private func loadRecentSearches() -> [String] {
        migrateLegacyToGuestBucketIfNeeded()
        return UserDefaults.standard.stringArray(forKey: recentSearchesKey) ?? []
    }

    private func recordRecentSearch(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return }
        var list = loadRecentSearches().filter { $0 != trimmed }
        list.insert(trimmed, at: 0)
        if list.count > 8 {
            list = Array(list.prefix(8))
        }
        UserDefaults.standard.set(list, forKey: recentSearchesKey)
    }

    /// A9（第 22 轮）：最近搜索改增量刷新——已显示行复用原视图，不重建、
    /// 不重播；只建新露出的行（新行走回收站同款错峰滑入），只删不再显示
    /// 的行；整块淡入只在整区由隐藏变可见时播一次，展开／收起不再闪现。
    private func renderRecentSearches() {
        let terms = loadRecentSearches()
        if terms.isEmpty {
            for view in recentStack.arrangedSubviews {
                recentStack.removeArrangedSubview(view)
                view.removeFromSuperview()
            }
            recentButtons = []
            recentTermButtons = [:]
            recentHeaderRow = nil
            recentExpandButton = nil
            recentWrap.isHidden = true
            recentWrap.alpha = 1
            return
        }
        let wasHidden = recentWrap.isHidden
        let staggerEnabled = UIAccessibility.isReduceMotionEnabled == false
        // 标题行只建一次，复用（清除钮目标与热区随行保留）。
        if recentHeaderRow == nil {
            recentHeaderRow = makeRecentHeaderRow()
        }
        if let headerRow = recentHeaderRow,
           recentStack.arrangedSubviews.contains(where: { $0 === headerRow }) == false {
            recentStack.insertArrangedSubview(headerRow, at: 0)
        }
        // R13 (c)：默认只展最近 3 条，展开后看全部；上限 8 条不变，每条仍 44pt。
        let visibleTerms = isRecentSearchesExpanded ? terms : Array(terms.prefix(3))
        // 不再显示的词条行摘掉（收起时多出的 3 条、被新搜索顶掉的旧条）。
        for (term, button) in recentTermButtons where visibleTerms.contains(term) == false {
            recentStack.removeArrangedSubview(button)
            button.removeFromSuperview()
            recentTermButtons[term] = nil
        }
        // 按新顺序落位：已显示行只移位不重建；新露出的行新建并错峰滑入。
        var staggerIndex = 0
        for (index, term) in visibleTerms.enumerated() {
            if let existing = recentTermButtons[term] {
                if let current = recentStack.arrangedSubviews.firstIndex(where: { $0 === existing }),
                   current != index + 1 {
                    recentStack.removeArrangedSubview(existing)
                    recentStack.insertArrangedSubview(existing, at: index + 1)
                }
                continue
            }
            let button = makeRecentTermButton(term: term)
            recentTermButtons[term] = button
            recentStack.insertArrangedSubview(button, at: index + 1)
            // 首次出现（整区刚由隐藏变可见）时整块淡入已覆盖新行，此处直设终值，
            // 不叠加错峰；展开时整区已在屏上，新行才错峰滑入。
            if staggerEnabled && wasHidden == false {
                let delay = min(Double(staggerIndex) * 0.03, 0.24)
                button.alpha = 0
                button.transform = CGAffineTransform(translationX: 0, y: 6)
                UIView.animate(withDuration: BearyMotion.normal, delay: delay, options: .curveEaseOut, animations: {
                    button.alpha = 1
                    button.transform = .identity
                }, completion: nil)
            }
            staggerIndex += 1
        }
        recentButtons = visibleTerms.compactMap({ recentTermButtons[$0] })
        // R13 (c)：超过 3 条时加展开/收起钮（与词条同款 44pt 行），点按只改展示。
        if terms.count > 3 {
            if recentExpandButton == nil {
                recentExpandButton = makeRecentExpandButton()
            }
            if let expandButton = recentExpandButton {
                expandButton.setTitle(isRecentSearchesExpanded ? "收起最近搜索" : "展开最近搜索", for: .normal)
                expandButton.accessibilityLabel = isRecentSearchesExpanded ? "收起最近搜索" : "展开最近搜索"
                if recentStack.arrangedSubviews.contains(where: { $0 === expandButton }) == false {
                    recentStack.addArrangedSubview(expandButton)
                }
            }
        } else if let expandButton = recentExpandButton,
                  recentStack.arrangedSubviews.contains(where: { $0 === expandButton }) {
            recentStack.removeArrangedSubview(expandButton)
            expandButton.removeFromSuperview()
            recentExpandButton = nil
        }
        recentWrap.isHidden = false
        // 整块淡入只在整区由隐藏变可见时播一次；已在屏上时不动 alpha，
        // 已显示行不闪现。
        if wasHidden {
            if staggerEnabled {
                recentWrap.alpha = 0
                UIView.animate(withDuration: BearyMotion.micro, animations: {
                    self.recentWrap.alpha = 1
                })
            } else {
                recentWrap.alpha = 1
            }
        } else {
            recentWrap.alpha = 1
        }
    }

    private func makeRecentHeaderRow() -> UIView {
        let titleLabel = UILabel()
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.text = "最近搜索"
        titleLabel.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 13, weight: .semibold))
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.gray
        // A7：一键清除入口（标题行右侧弱化文字钮；只清当前桶记录（登录为账号桶、游客为 guest 桶），
        // 记录机制与 8 条上限不动；清除后同步重建本区，无记录时整区隐藏）。
        // 113：钮改 BearyHit44Button（视觉帧不动，热区扩到 44）+ 标题行用
        // BearySearchRecentHeaderRow 转发扩后热区，行高不撑高。
        let clearButton = BearyHit44Button(type: .system)
        clearButton.translatesAutoresizingMaskIntoConstraints = false
        clearButton.setTitle("清除", for: .normal)
        clearButton.titleLabel?.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 13))
        clearButton.titleLabel?.adjustsFontForContentSizeCategory = true
        clearButton.setTitleColor(BearyColors.gray, for: .normal)
        clearButton.contentEdgeInsets = UIEdgeInsets(top: 6, left: 8, bottom: 6, right: 8)
        clearButton.addTarget(self, action: #selector(clearRecentSearchesTapped), for: .touchUpInside)
        clearButton.bearyAddPressFeedback()
        clearButton.accessibilityLabel = "清除最近搜索"
        let headerSpacer = UIView()
        headerSpacer.translatesAutoresizingMaskIntoConstraints = false
        headerSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let headerRow = BearySearchRecentHeaderRow(arrangedSubviews: [titleLabel, headerSpacer, clearButton])
        headerRow.clearButton = clearButton
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        headerRow.axis = .horizontal
        headerRow.alignment = .center
        return headerRow
    }

    /// 最近搜索词条行（与展开/收起钮同款 44pt 行）。
    private func makeRecentTermButton(term: String) -> UIButton {
        let button = UIButton(type: .custom)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.setTitle(term, for: .normal)
        button.setTitleColor(BearyColors.ink, for: .normal)
        button.titleLabel?.font = BearyDynamicType.cappedFont(for: UIFont.systemFont(ofSize: 15))
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.backgroundColor = BearyColors.surface2
        button.layer.cornerRadius = BearyCorners.single
        button.layer.masksToBounds = true
        button.contentHorizontalAlignment = .left
        button.contentEdgeInsets = UIEdgeInsets(top: 0, left: BearySpacing.wideHorizontalInset, bottom: 0, right: BearySpacing.wideHorizontalInset)
        button.heightAnchor.constraint(equalToConstant: 44).isActive = true
        button.accessibilityLabel = "搜索" + term
        button.addTarget(self, action: #selector(recentSearchTapped(_:)), for: .touchUpInside)
        button.bearyAddPressFeedback()
        return button
    }

    /// 最近搜索展开/收起钮（与词条同款 44pt 行）。
    private func makeRecentExpandButton() -> UIButton {
        let expandButton = UIButton(type: .custom)
        expandButton.translatesAutoresizingMaskIntoConstraints = false
        expandButton.setTitle(isRecentSearchesExpanded ? "收起最近搜索" : "展开最近搜索", for: .normal)
        expandButton.setTitleColor(BearyColors.ink, for: .normal)
        expandButton.titleLabel?.font = BearyDynamicType.cappedFont(for: UIFont.systemFont(ofSize: 15))
        expandButton.titleLabel?.adjustsFontForContentSizeCategory = true
        expandButton.backgroundColor = BearyColors.surface2
        expandButton.layer.cornerRadius = BearyCorners.single
        expandButton.layer.masksToBounds = true
        expandButton.contentHorizontalAlignment = .left
        expandButton.contentEdgeInsets = UIEdgeInsets(top: 0, left: BearySpacing.wideHorizontalInset, bottom: 0, right: BearySpacing.wideHorizontalInset)
        expandButton.heightAnchor.constraint(equalToConstant: 44).isActive = true
        expandButton.accessibilityLabel = isRecentSearchesExpanded ? "收起最近搜索" : "展开最近搜索"
        expandButton.addTarget(self, action: #selector(toggleRecentSearchesExpanded), for: .touchUpInside)
        expandButton.bearyAddPressFeedback()
        return expandButton
    }

    /// R13 (c)：展开/收起最近搜索，只改展示，不改存储；复用已有行，只增删变化的词条，高度变化一次协调布局。
    @objc private func toggleRecentSearchesExpanded() {
        isRecentSearchesExpanded.toggle()
        updateRecentSearchesExpanded()
    }

    /// 展开/收起只动变化的词条行，不重建整区、不重播整区淡入。
    private func updateRecentSearchesExpanded() {
        let terms = loadRecentSearches()
        // 行未建好、词条不足、整区隐藏或行数对不上时，回落到全量重建。
        let expectedCurrentCount = isRecentSearchesExpanded ? 3 : terms.count
        guard terms.count > 3,
              !recentWrap.isHidden,
              let expandButton = recentExpandButton,
              let expandIndex = recentStack.arrangedSubviews.firstIndex(of: expandButton),
              recentButtons.count == expectedCurrentCount else {
            renderRecentSearches()
            return
        }
        let applyChange = {
            if self.isRecentSearchesExpanded {
                // 只补展开后新增的词条，依次插在展开/收起钮之前，顺序不变。
                var insertIndex = expandIndex
                for term in terms.dropFirst(3) {
                    let button = self.makeRecentTermButton(term: term)
                    self.recentStack.insertArrangedSubview(button, at: insertIndex)
                    insertIndex += 1
                    self.recentButtons.append(button)
                }
            } else {
                // 只摘展开后多出的词条，保留前 3 条与标题行。
                for button in self.recentButtons.dropFirst(3) {
                    self.recentStack.removeArrangedSubview(button)
                    button.removeFromSuperview()
                }
                self.recentButtons = Array(self.recentButtons.prefix(3))
            }
            expandButton.setTitle(self.isRecentSearchesExpanded ? "收起最近搜索" : "展开最近搜索", for: .normal)
            expandButton.accessibilityLabel = self.isRecentSearchesExpanded ? "收起最近搜索" : "展开最近搜索"
        }
        if UIAccessibility.isReduceMotionEnabled {
            applyChange()
            view.layoutIfNeeded()
        } else {
            applyChange()
            UIView.animate(withDuration: BearyMotion.normal, animations: {
                self.view.layoutIfNeeded()
            })
        }
    }

    @objc private func recentSearchTapped(_ sender: UIButton) {
        guard let term = sender.title(for: .normal), !term.isEmpty else { return }
        searchField.text = term
        updateClearButtonVisibility()
        searchDebouncer.cancel()
        runSearch(query: term)
    }

    /// A7：一键清除最近搜索（当前桶：登录为账号桶、游客为 guest 桶），随后同步重建本区。
    @objc private func clearRecentSearchesTapped() {
        UserDefaults.standard.removeObject(forKey: recentSearchesKey)
        isRecentSearchesExpanded = false
        renderRecentSearches()
    }

    private func showLoadingState() {
        // 首次搜索改结果行骨架：状态区圆内转圈＋副文案撤掉，3 行骨架进结果区
        // （与日记行同几何：meta 条＋标题条＋正文条＋44 缩略图块，扫光同款
        // BearySkeletonShimmerView）；翻页仍走尾行、失败仍走失败态，不动。
        // 登录态那句副文案只属于初始态，骨架行无文字、不冒充内容。
        errorStateWrap.isHidden = true
        errorStateWrap.alpha = 1
        showingResults = false
        stateWrap.isHidden = true
        stateRingView.isHidden = true
        BearyIconMotion.stopSpin(on: stateRingView, key: "bearyStateSpin")
        setSearchFooter(failed: false)
        recentWrap.isHidden = true
        clearResultRows()
        resultsStack.isHidden = false
        searchSkeletonRows = (0..<3).map { makeSearchSkeletonRow(index: $0) }
        for row in searchSkeletonRows {
            resultsStack.addArrangedSubview(row)
        }
    }

    /// 搜索结果行骨架：与 makeEntryRow 同几何——meta 行（日期条＋pill 条）、
    /// 标题条、正文两条＋右侧 44×44 缩略图块；行内边距 14/16/14、底部分隔线。
    /// 三行按 index 错开条宽与有无缩略图，不与真实行高差太多。
    private func makeSearchSkeletonRow(index: Int) -> UIView {
        let row = UIView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.backgroundColor = BearyColors.bg
        // 骨架行不进读屏：无文字内容，VoiceOver 直接跳过（DM 行骨架同款）。
        row.isAccessibilityElement = false
        row.accessibilityElementsHidden = true

        let metaBar = BearySkeletonShimmerView.bar(width: 72, height: 12)
        let pillBar = BearySkeletonShimmerView.bar(width: 44, height: 18)
        // bar() 不设 translatesAutoresizingMaskIntoConstraints（DM 骨架同款，
        // 调用方逐个设），这里五个条都要设，否则锚点与 autoresizing 约束打架。
        metaBar.translatesAutoresizingMaskIntoConstraints = false
        pillBar.translatesAutoresizingMaskIntoConstraints = false
        // meta 行用普通容器（不用横向栈）：两条都是定宽，栈的 fill 会同时钉
        // 首尾、与定宽约束打架。
        let metaRow = UIView()
        metaRow.translatesAutoresizingMaskIntoConstraints = false
        metaRow.addSubview(metaBar)
        metaRow.addSubview(pillBar)

        let titleBar = BearySkeletonShimmerView.bar(height: 16)
        let bodyBar1 = BearySkeletonShimmerView.bar(height: 12)
        let bodyBar2 = BearySkeletonShimmerView.bar(height: 12)
        titleBar.translatesAutoresizingMaskIntoConstraints = false
        bodyBar1.translatesAutoresizingMaskIntoConstraints = false
        bodyBar2.translatesAutoresizingMaskIntoConstraints = false
        // 正文列用普通容器（不用 UIStackView）：条 2 要按条 1 宽度取比例，
        // 放进纵向栈会与栈的 fill 宽度约束打架。
        let bodyColumn = UIView()
        bodyColumn.translatesAutoresizingMaskIntoConstraints = false
        bodyColumn.addSubview(bodyBar1)
        bodyColumn.addSubview(bodyBar2)

        let bodyRow = UIStackView(arrangedSubviews: [bodyColumn])
        bodyRow.translatesAutoresizingMaskIntoConstraints = false
        bodyRow.axis = .horizontal
        bodyRow.spacing = 10 // beary-lint: allow
        bodyRow.alignment = .top

        var shimmerBlocks: [UIView] = [metaBar, pillBar, titleBar, bodyBar1, bodyBar2]
        // 第 0、2 行带缩略图块（真实行有图才拼图，三行里两行有图、错开即可）。
        var thumbBlock: UIView?
        if index != 1 {
            let thumb = UIView()
            thumb.backgroundColor = BearySkeletonShimmerView.baseColor()
            thumb.layer.cornerRadius = BearyCorners.single
            thumb.translatesAutoresizingMaskIntoConstraints = false
            bodyRow.addArrangedSubview(thumb)
            thumbBlock = thumb
            shimmerBlocks.append(thumb)
        }

        let separator = UIView()
        separator.translatesAutoresizingMaskIntoConstraints = false
        separator.backgroundColor = BearyColors.line

        let shimmerView = BearySkeletonShimmerView(blocks: shimmerBlocks)
        shimmerView.translatesAutoresizingMaskIntoConstraints = false

        row.addSubview(metaRow)
        row.addSubview(titleBar)
        row.addSubview(bodyRow)
        row.addSubview(separator)
        row.addSubview(shimmerView)
        // 三行错开条宽：标题 100%／75%／85%，正文第二条 55%／70%／45%。
        let titleWidthFactor: CGFloat = index == 1 ? 0.75 : (index == 2 ? 0.85 : 1.0)
        let body2WidthFactor: CGFloat = index == 1 ? 0.7 : (index == 2 ? 0.45 : 0.55)
        var constraints: [NSLayoutConstraint] = [
            metaRow.topAnchor.constraint(equalTo: row.topAnchor, constant: 14),
            metaRow.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 16),
            metaRow.heightAnchor.constraint(equalToConstant: 18),
            metaBar.centerYAnchor.constraint(equalTo: metaRow.centerYAnchor),
            metaBar.leadingAnchor.constraint(equalTo: metaRow.leadingAnchor),
            pillBar.topAnchor.constraint(equalTo: metaRow.topAnchor),
            pillBar.leadingAnchor.constraint(equalTo: metaBar.trailingAnchor, constant: 7),
            pillBar.trailingAnchor.constraint(equalTo: metaRow.trailingAnchor),
            titleBar.topAnchor.constraint(equalTo: metaRow.bottomAnchor, constant: 12),
            titleBar.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 16),
            bodyRow.topAnchor.constraint(equalTo: titleBar.bottomAnchor, constant: 6),
            bodyRow.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 16),
            bodyRow.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -16),
            bodyRow.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -14),
            bodyBar1.topAnchor.constraint(equalTo: bodyColumn.topAnchor),
            bodyBar1.leadingAnchor.constraint(equalTo: bodyColumn.leadingAnchor),
            bodyBar1.trailingAnchor.constraint(equalTo: bodyColumn.trailingAnchor),
            bodyBar2.topAnchor.constraint(equalTo: bodyBar1.bottomAnchor, constant: 6),
            bodyBar2.leadingAnchor.constraint(equalTo: bodyColumn.leadingAnchor),
            bodyBar2.widthAnchor.constraint(equalTo: bodyBar1.widthAnchor, multiplier: body2WidthFactor),
            bodyBar2.bottomAnchor.constraint(equalTo: bodyColumn.bottomAnchor),
            separator.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: row.bottomAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1),
            shimmerView.topAnchor.constraint(equalTo: row.topAnchor),
            shimmerView.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            shimmerView.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            shimmerView.bottomAnchor.constraint(equalTo: row.bottomAnchor),
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ]
        if titleWidthFactor < 1.0 {
            constraints.append(titleBar.widthAnchor.constraint(equalTo: row.widthAnchor, multiplier: titleWidthFactor, constant: -32))
        } else {
            constraints.append(titleBar.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -16))
        }
        if let thumb = thumbBlock {
            constraints.append(thumb.widthAnchor.constraint(equalToConstant: 44))
            constraints.append(thumb.heightAnchor.constraint(equalToConstant: 44))
        }
        NSLayoutConstraint.activate(constraints)
        return row
    }

    /// 只摘骨架行（离页收尾用；结果行不动）。
    private func removeSearchSkeletonRows() {
        for row in searchSkeletonRows {
            resultsStack.removeArrangedSubview(row)
            row.removeFromSuperview()
        }
        searchSkeletonRows = []
    }

    private func showFailedState() {
        // 8-6：无旧结果的失败态改走统一 BearyStateView（文案与重试动作不变，
        // 仍是标题“搜索失败”+ 副文案“检查网络后重试”+ 重试钮走 retryTapped）；
        // 有旧结果的失败仍走结果区尾行重试（showFailedStateKeepingResults），不动。
        let wasErrorHidden = errorStateWrap.isHidden
        showingResults = false
        resultsStack.isHidden = true
        setSearchFooter(failed: false)
        recentWrap.isHidden = true
        clearResultRows()
        stateWrap.isHidden = true
        errorStateWrap.isHidden = false
        // 新规矩 (b) 同口径：错误态首次出现淡入（同态内不重播；减动效直显）。
        if wasErrorHidden && !UIAccessibility.isReduceMotionEnabled {
            errorStateWrap.alpha = 0
            UIView.animate(withDuration: BearyMotion.micro, animations: {
                self.errorStateWrap.alpha = 1
            })
        } else {
            errorStateWrap.alpha = 1
        }
    }

    /// S7：有旧结果时的失败处理——不调 showState（它会清结果区），
    /// 旧结果行原样保留，失败重试改走结果区尾行。
    /// 样式与动作复用失败态 retryButton（工厂紧凑描边 pill：标题“重试”/
    /// 36 高/圆角 18/14 semibold/surface1 底/1 line 边框，点按走同一 retryTapped 立即重跑
    /// lastQuery，不走防抖。成功/清状态时尾行隐藏。
    /// B2：旧结果属于上一词时，列表头亮横幅写清出处（见 updateStaleResultsBanner），
    /// 不让上一词的结果被误读成当前词的结果。
    private func showFailedStateKeepingResults() {
        showingResults = true
        stateWrap.isHidden = true
        // 8-6 不变量：错误 wrap 只在 showFailedState 可见，其余路径一律藏起。
        errorStateWrap.isHidden = true
        // 结果出现时最近搜索区隐藏（只属于初始态）。
        recentWrap.isHidden = true
        resultsStack.isHidden = false
        // 88 包 M13：失败重试改走结果区尾行（原行内重试行已并入尾行）。
        setSearchFooter(failed: true)
        updateStaleResultsBanner()
        updatePartialArchiveBanner()
        updateLocalOnlyBanner()
        updateSnapshotStaleBanner()
    }

    /// G3-S4：结果区只留一条状态行——旧结果／本地／部分归档三条横幅合并，
    /// 只亮最重要一条，不再叠加把结果往下顶。优先级：旧结果（结果与当前词
    /// 不符，最误导）＞本地（只搜到本设备）＞部分归档（本地归档不全）。
    /// 插/摘/换文案时按横幅高度变化量同步修正滚动偏移，可见结果行停在
    /// 原屏幕位置（旧 B2 横幅同款口径，见 adjustContentOffsetForBannerHeightDelta）。
    /// 三处旧 update*/remove* 入口保留作转发，供既有调用点与注释引用。
    private var resultStatusBanner: UIView?
    private var partialArchiveNotice = false

    /// 当前应亮的一条状态文案；无则 nil（横幅摘掉）。
    private func resultStatusText() -> String? {
        guard showingResults else { return nil }
        // 旧结果：换词搜索失败、旧结果仍在屏时，列表头写清旧结果所属的词。
        if let rendered = lastRenderedQuery, !rendered.isEmpty, rendered != lastQuery {
            return String(format: NSLocalizedString("search.stale_results_format", comment: ""), rendered)
        }
        // 本地：当前结果只来自本设备 FTS；服务端仍在路上时追加“加载中”。
        if searchMineLocalOnly {
            return searchServerPending
                ? NSLocalizedString("search.local_only_loading", comment: "")
                : NSLocalizedString("search.local_only", comment: "")
        }
        // 部分归档：断网兜底只渲本地「我的」组、且本地归档只是部分可读时。
        if partialArchiveNotice {
            return NSLocalizedString("search.partial_archive", comment: "")
        }
        return nil
    }

    private func updateResultStatusBanner() {
        guard let text = resultStatusText() else {
            removeResultStatusBanner(preserveAnchor: !resultsStack.isHidden)
            return
        }
        if let banner = resultStatusBanner, banner.superview == resultsStack,
           let label = banner.subviews.first as? UILabel {
            // 同横幅只换文案：高度可能随词长/字号变化，按差量补偏移。
            let oldHeight = banner.frame.height
            label.text = text
            view.layoutIfNeeded()
            adjustContentOffsetForBannerHeightDelta(banner.frame.height - oldHeight)
            return
        }
        let oldHeight = resultStatusBanner?.frame.height ?? 0
        removeResultStatusBanner()
        let wrap = UIView()
        wrap.translatesAutoresizingMaskIntoConstraints = false
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 13))
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.gray
        label.numberOfLines = 0
        label.text = text
        wrap.addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: wrap.topAnchor, constant: 12),
            label.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 16),
            label.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -16),
            label.bottomAnchor.constraint(equalTo: wrap.bottomAnchor, constant: -4),
        ])
        resultStatusBanner = wrap
        resultsStack.insertArrangedSubview(wrap, at: 0)
        // 横幅插在栈首位会把其下所有结果行整体顶下去：按新旧横幅高度差
        // 同步修正偏移，让当前可见结果行停在原屏幕位置。
        view.layoutIfNeeded()
        adjustContentOffsetForBannerHeightDelta(wrap.frame.height - oldHeight)
    }

    private func removeResultStatusBanner(preserveAnchor: Bool = false) {
        guard let banner = resultStatusBanner else { return }
        let height = banner.frame.height
        resultStatusBanner = nil
        resultsStack.removeArrangedSubview(banner)
        banner.removeFromSuperview()
        guard preserveAnchor else { return }
        view.layoutIfNeeded()
        adjustContentOffsetForBannerHeightDelta(-height)
    }

    /// 横幅高度变化量反向修正滚动偏移：插条/换文案变高时多滚差量，
    /// 摘条时少滚差量，可见结果行屏幕位置不变。偏移钳制在合法范围，
    /// 内容短到滚不动时无法全额补偿（原地顶移不可避免）。
    /// 调用方须先 layoutIfNeeded 再量高度、再算 contentSize 上限。
    private func adjustContentOffsetForBannerHeightDelta(_ delta: CGFloat) {
        guard delta != 0 else { return }
        let minY = -scrollView.contentInset.top
        let maxY = max(minY, scrollView.contentSize.height - scrollView.bounds.height + scrollView.contentInset.bottom)
        scrollView.contentOffset.y = min(max(scrollView.contentOffset.y + delta, minY), maxY)
    }

    /// 旧入口转发：三条横幅已合并为一条状态行，调用点只刷新共享横幅。
    private func updateStaleResultsBanner() { updateResultStatusBanner() }
    private func removeStaleResultsBanner(preserveAnchor: Bool = false) { removeResultStatusBanner(preserveAnchor: preserveAnchor) }
    private func updateLocalOnlyBanner() { updateResultStatusBanner() }
    private func removeLocalOnlyBanner() { removeResultStatusBanner() }
    private func updatePartialArchiveBanner() { updateResultStatusBanner() }
    private func removePartialArchiveBanner() { removeResultStatusBanner() }


    /// 尾行四态（共享 BearyLoadMoreFooterView，与广场/时间线同形态；
    /// 搜索进行时不显示尾行，只转框内圈）：未出结果时隐藏；出结果后：
    /// 翻页进行中 → 三点；翻页失败 → “加载失败，重试”（走 loadMore 再试）；
    /// 整搜失败保结果 → “加载失败，重试”（走整搜重跑，见
    /// searchFooterRetryIsLoadMore）；还有下一批 → 隐藏（滑到底自动拉）；
    /// 三组都取尽 → “没有更多了”。
    private func updateSearchFooter() {
        // 脚部只属于搜索翻页：加载中三点、到底“没有更多了”、失败重试；
        // 手动“加载更多”按钮已由滑到底自动预加载取代（见 scrollViewDidScroll）。
        // 有更多未在加载时脚部隐藏（自动加载在滑到底时触发，见下预取）。
        let hasMore = searchHasMorePublic || searchHasMoreMine || searchHasMoreUsers || searchMineLocalHasMore
        let footerState: BearyLoadMoreFooterView.State = {
            guard showingResults else { return .hidden }
            if isLoadingMore { return .loading }
            if loadMoreFailed { return .failed }
            if !hasMore { return .end }
            return .hidden
        }()
        searchLoadMoreFooterView.setState(footerState)
        searchFooterRow.isHidden = footerState == .hidden
        // 内容不满一屏时滑不到底：渲染完即预取下一页，免得有更多却拉不动；
        // loadMore 自带 isLoadingMore/hasMore 守卫，不会重入。
        if footerState == .hidden, hasMore, !isLoadingMore, !loadMoreFailed, showingResults,
           scrollView.contentSize.height <= scrollView.bounds.height {
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.view.window != nil, self.showingResults,
                      !self.isLoadingMore, !self.loadMoreFailed else { return }
                self.loadMore()
            }
        }
    }

    /// 旧调用点兼容：failed 只改整搜失败尾行（重试走整搜重跑），不碰翻页态；
    /// 翻页态一律由 updateSearchFooter 按 isLoadingMore/loadMoreFailed/hasMore 算。
    private func setSearchFooter(failed: Bool) {
        if failed {
            loadMoreFailed = true
            searchFooterRetryIsLoadMore = false
        } else if !searchFooterRetryIsLoadMore {
            loadMoreFailed = false
        }
        updateSearchFooter()
    }

    /// 新一轮搜索 / 清空时复位翻页态（游标与 hasMore 只属于当批关键词）。
    private func resetSearchPagination() {
        for task in currentLoadMoreTasks {
            task.cancel()
        }
        currentLoadMoreTasks = []
        isLoadingMore = false
        loadMoreCancelledMidFlight = false
        loadMoreFailed = false
        loadMoreFailedPublic = false
        loadMoreFailedMine = false
        loadMoreFailedUsers = false
        searchFooterRetryIsLoadMore = false
        searchHasMorePublic = false
        searchHasMoreMine = false
        searchHasMoreUsers = false
        searchPublicCursorBefore = nil
        searchPublicCursorId = nil
        searchMineCursorBefore = nil
        searchMineCursorId = nil
        searchUsersCursorId = nil
        searchLocalMineEntries = []
        searchMineLocalOffset = 0
        searchMineLocalHasMore = false
        searchMineLocalOnly = false
        searchServerPending = false
        ftsMineEntryIds = []
        removeLocalOnlyBanner()
        // C-P1-6：新一轮搜索 / 切号先清快照态（快照标注随之摘掉）。
        showingSearchSnapshot = false
        searchSnapshotSavedAt = nil
        removeSnapshotStaleBanner()
    }

    /// 从服务端回包原始数组更新三组 hasMore 与游标（LIMIT：日记组 20、用户组 8；
    /// 满页即可能还有下一批，不满页即取尽）。游标取原始末条（见属性注释）。
    private func updateSearchPagination(from data: SearchResult) {
        if let entries = data.entries {
            searchHasMorePublic = BearyPagination.hasMoreByPage(count: entries.count, pageSize: 20)
            if let last = entries.last, let created = last.createdAt, let entryId = last.id {
                searchPublicCursorBefore = created
                searchPublicCursorId = entryId
            } else {
                searchHasMorePublic = false
            }
        } else {
            searchHasMorePublic = false
        }
        if let mine = data.mine {
            searchHasMoreMine = BearyPagination.hasMoreByPage(count: mine.count, pageSize: 20)
            if let last = mine.last, let created = last.createdAt, let entryId = last.id {
                searchMineCursorBefore = created
                searchMineCursorId = entryId
            } else {
                searchHasMoreMine = false
            }
        } else {
            searchHasMoreMine = false
        }
        if let users = data.users {
            searchHasMoreUsers = users.count == 8
            if let last = users.last, let userId = last.id {
                searchUsersCursorId = userId
            } else {
                searchHasMoreUsers = false
            }
        } else {
            searchHasMoreUsers = false
        }
    }

    private func showNoneState(query: String) {
        // 网页 none 态：标题“没有找到「q」”+ 副文案“换个词试试”。
        // 审查 G16：搜索空态同款统一（熊脸＋标题＋「去写一篇」CTA，走 onCompose 开编辑器）。
        showState(title: String(format: NSLocalizedString("search.empty.no_results_query.title", comment: ""), query), sub: NSLocalizedString("search.empty.no_results.subtitle", comment: ""), showRetry: false, loading: false, emptyActionTitle: NSLocalizedString("search.empty.action", comment: ""), onEmptyAction: { [weak self] in self?.onCompose?() })
    }

    // MARK: - 结果渲染

    private func clearResultRows() {
        for view in resultsStack.arrangedSubviews {
            resultsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        // 首次搜索骨架行随结果区一并摘掉（视图已在上循环里移除，这里只清表）。
        searchSkeletonRows = []
        // G3-S4：三条横幅已合并为一条状态行，随结果区一并摘掉（视图已在上循环里移除）。
        resultStatusBanner = nil
        mineSectionHeader = nil
        publicSectionHeader = nil
        usersSectionHeader = nil
        userButtons = []
        rowUsers = []
        followButtonUserIds = [:]
        followButtonsByUserId = [:]
        followStates = [:]
        followStateFailedIds = []
        followButtonSkeletonHeightConstraints = [:]
        followStateLoadingIds = []
        followStateLoadingSeq = [:]
        // S5：结果区失效时取消待办——排队的关注状态请求整批丢弃；
        // 在途请求无取消句柄，回包由 searchSeq/账号代次守卫丢弃。
        followStatePendingIds = []
        // r11-11：行集已失效，上次重排偏移一并作废，下次滚动重排不限流。
        lastFollowReorderOffsetY = nil
        followActionSeqByUserId = [:]
        confirmedFollowStates = [:]
        followButtonWidthConstraints = [:]
        entryButtons = []
        rowEntryIds = []
        entryRowById = [:]
        userRowByKey = [:]
        // 内联 GIF：结果区失效时覆盖层整批清掉（停播、摘图层），登记清空。
        for holder in entryGIFRows {
            holder.body.clear()
            holder.title.clear()
        }
        entryGIFRows = []
        lastGIFVisibleRefreshOffsetY = nil
        // 审计三轮 06：内容签名与行映射同步清空。
        entryRowContentSignatures = [:]
        userRowContentSignatures = [:]
        // 88 包 M13：尾行不属于结果区；成功重渲末尾尾行由 updateSearchFooter 按翻页态重算。
        setSearchFooter(failed: false)
    }

    /// “我的”组收录口径（离线搜索第 3 项）：私密／仅好友照旧；
    /// 本地 FTS 命中的本人日记（含已公开篇）同样收——离线搜自己已公开的
    /// 日记不能被 isPublic 过滤挡掉。本地来源按 entry id 认
    /// （ftsMineEntryIds，见 runSearch）；服务端 mine 里的已公开篇仍不进
    /// 本组（公开组出，不重复）；已过期篇两组皆不进。
    private func isMineSearchEntry(_ entry: Entry) -> Bool {
        if let entryId = entry.id, ftsMineEntryIds.contains(entryId) { return true }
        return entry.isPublic == false
    }

    /// 第十二轮 02：设备 FTS 与服务端「我的」组按 entry id 去重合并。
    /// 服务端仍回「我的」组（上线顺序：App FTS 先行、服务端改动随后），两边
    /// 同一篇只留一行；按服务端序（created_at DESC, id DESC）重排。不截断——
    /// 正常态 FTS 结果是服务端全集的子集、并集首批仍是服务端页宽；两边万一
    /// 有不重合的篇，并集全显、余下仍由翻页按服务端游标续取，不丢篇。
    /// 无 id 的行渲染时本就建不出行（makeEntryRow 返回 nil），这里一并跳过。
    /// 搜索审计第 4 条：同 id 两边版本不同时按 updatedAt 取新版——另一台设备
    /// 改过标题后服务端版 updatedAt 更新，取服务端版；行签名含标题与正文，
    /// 同关键词重渲时签名一变即重建该行、锚点保位（见 renderResults）。
    /// 本机版 updatedAt 更新（或相等、或两边都无）时保留本机版。
    /// 本机未同步编辑没有可查标记：本地归档只存服务端回显（upsertEntry 只
    /// 在同步拉取里调），编辑器 checkpoint 是 composer 私有的、搜索侧按
    /// id 查不到；故以 updatedAt 为准——两边都是服务端写的时间戳（本机编
    /// 辑成功后本地副本记的也是同一时刻），无时钟偏差问题。未编辑过的篇
    /// 两边 updatedAt 均为 nil，按相等处理、留本机版。
    private func mergedMine(serverMine: [Entry]?, ftsMine: [Entry]) -> [Entry]? {
        if ftsMine.isEmpty { return serverMine }
        var seen = Set<String>()
        var merged: [Entry] = []
        for entry in ftsMine {
            guard let id = entry.id, !seen.contains(id) else { continue }
            seen.insert(id)
            merged.append(entry)
        }
        for entry in serverMine ?? [] {
            guard let id = entry.id else { continue }
            if let index = merged.firstIndex(where: { $0.id == id }) {
                // 同 id：服务端版更新才替换本机版（updatedAt 是毫秒时间戳，
                // nil 按 0 算——未编辑过的篇两边都无，相等留本机版）。
                if (entry.updatedAt ?? 0) > (merged[index].updatedAt ?? 0) {
                    merged[index] = entry
                }
            } else {
                merged.append(entry)
            }
        }
        merged.sort { (a, b) in
            if a.createdAt != b.createdAt { return (a.createdAt ?? 0) > (b.createdAt ?? 0) }
            return (a.id ?? "") > (b.id ?? "")
        }
        return merged
    }

    /// 审计 P2-20：最近一次成功渲染的原始结果（供拉黑/举报广播过滤后重渲；重渲走
    /// 同 query 的 lastResultRowKeys，行入场不重播）。
    private var lastRenderedData: SearchResult?
    private var lastRenderedQuery: String?

    private func renderResults(data: SearchResult, query: String, allowEmptyState: Bool = true) {
        // 开发者模式强制态：在途搜索回包不接受，按强制态渲染。
        if BearyDevPreviewState.forcedSearch != .none {
            applyDevForcedSearch()
            return
        }
        lastRenderedData = data
        lastRenderedQuery = query
        // 补缺 P3-40：我的组只取确认为私密篇（is_public == false）；缺失字段（nil）不进私密组
        //（服务端对 mine 下发 is_public，未下发时不按私密误标；原 != true 把缺失也划进私密组）。
        var mineEntries: [Entry] = []
        // 搜索去重（issue 7）：本地先到／断网兜底那路把 searchLocalMineEntries
        // 原样送来，不走 mergedMine；FTS 首批含重复 id 时全量重建会给同一篇
        // 建多行（截图同篇连出 8 行）。此处按 id 去重（首个为准），
        // 与 mergedMine／syncResultRowsReuse／appendResultRows 同口径。
        var seenMineIds = Set<String>()
        if let mine = data.mine {
            for entry in mine {
                // 我的组按三档收——私密与仅好友照旧。
                // 离线搜索第 3 项：本地 FTS 命中的本人日记（含已公开篇）同样
                // 收，见 isMineSearchEntry。
                if isMineSearchEntry(entry) {
                    if let id = entry.id, seenMineIds.contains(id) { continue }
                    if let id = entry.id { seenMineIds.insert(id) }
                    mineEntries.append(entry)
                }
            }
        }
        // 审计 #19：公开组不再以 isPublic == true 为必要条件——服务端 SQL 已按
        // published=1 过滤并写死 is_public: true、visibility: "public"；任一公开
        // 信号即可，缺 is_public 不再丢行。
        // 我的组保留 is_public 过滤（服务端对 mine 下发 is_public）。
        // 已在“我的”组出的篇不重复进公开组（本地公开篇进我的组后同此；
        // 与 appendResultRows 的 rowEntryIds 去重同口径）。
        let mineEntryIds = Set(mineEntries.compactMap { $0.id })
        let publicEntries = (data.entries ?? []).filter { ($0.isPublic == true || BearyVisibility.isPublicValue($0.visibility)) }.filter { !BearyBlockedStore.isBlockedAuthor(userId: $0.authorId) }.filter { $0.id.map { !mineEntryIds.contains($0) } ?? true }
        let users = (data.users ?? []).filter { !BearyBlockedStore.isBlockedAuthor(userId: $0.id) }
        if mineEntries.isEmpty && publicEntries.isEmpty && users.isEmpty {
            // 搜索审计第 3 条：空态只在两路都回完且三组都空时才亮；任一路还在
            // 路上时保持加载态（框内圈继续转），不先亮「没有找到」。
            guard allowEmptyState else { return }
            showNoneState(query: query)
            return
        }
        showingResults = true
        stateWrap.isHidden = true
        // 8-6 不变量：成功渲染时错误 wrap 必藏（它与 stateWrap 分属两个 arranged subview）。
        errorStateWrap.isHidden = true
        // 结果出现时最近搜索区隐藏（只属于初始态）。
        recentWrap.isHidden = true
        // 64 包回归修：成功路径必须把 resultsStack 改回可见——showState（加载/失败/
        // 无结果/初始）把它藏起后，旧代码只藏 stateWrap、从不恢复 resultsStack，
        // 结果行加进隐藏的栈，全程不可见。
        resultsStack.isHidden = false
        stateRingView.isHidden = true
        BearyIconMotion.stopSpin(on: stateRingView, key: "bearyStateSpin")
        // 同关键词重渲（拉黑／举报过滤后重渲）按 key 复用行节点，不整体重建；
        // 换关键词时行内高亮文案随 query 走，必须重建（见 syncResultRowsReuse）。
        // 第七轮 02：同关键词重渲才保位——FTS 晚到会把「我的」组行插到
        // 当前视口上方；换关键词是全新一批，不保旧锚点。
        var reuseAnchor: SearchResultAnchor? = nil
        if lastResultQuery == query {
            reuseAnchor = captureFirstVisibleResultAnchor()
            syncResultRowsReuse(mineEntries: mineEntries, publicEntries: publicEntries, users: users, query: query)
        } else {
            clearResultRows()
            // G13：先建行、行数 >0 时再加分区头，避免全部行被跳过时空挂分区头。
            // 分区顺序与标题按网页 renderSrchResults：我的日记 → 公开日记 → 用户。
            var mineRows: [UIView] = []
            for entry in mineEntries {
                if let row = makeEntryRow(entry: entry, query: query, isMineGroup: true) {
                    mineRows.append(row)
                } else {
                    // 5-20 nil 同步：makeEntryRow 在 id 缺失时返回 nil，且返回前未向
                    // entryButtons / rowEntryIds / entryRowById 追加任何表项（追加只在
                    // 成功末尾原子进行），故三表同步、无需插视觉占位行（插占位行会
                    // 破坏 G13“全部行被跳过时不挂空分区头”）；animateResultRows 按 key
                    // 查表，nil 行天然不在动画表中，不会错位到旧行。
                }
            }
            var publicRows: [UIView] = []
            for entry in publicEntries {
                if let row = makeEntryRow(entry: entry, query: query, isMineGroup: false) {
                    publicRows.append(row)
                } else {
                    // 5-20 nil 同步：同上，公开组 nil 行亦不进任何表、不插视觉占位行。
                }
            }
            var userRows: [UIView] = []
            for user in users {
                userRows.append(makeUserRow(user: user, query: query))
            }
            if !mineRows.isEmpty {
                let header = makeSectionHeader(title: "我的日记")
                mineSectionHeader = header
                resultsStack.addArrangedSubview(header)
                for row in mineRows {
                    resultsStack.addArrangedSubview(row)
                }
            }
            if !publicRows.isEmpty {
                let header = makeSectionHeader(title: "公开日记")
                publicSectionHeader = header
                resultsStack.addArrangedSubview(header)
                for row in publicRows {
                    resultsStack.addArrangedSubview(row)
                }
            }
            if !userRows.isEmpty {
                let header = makeSectionHeader(title: "用户")
                usersSectionHeader = header
                resultsStack.addArrangedSubview(header)
                for row in userRows {
                    resultsStack.addArrangedSubview(row)
                }
            }
        }
        // B2：拉黑/举报过滤后按旧词重渲时，旧结果提示横幅须重新亮起
        // （clearResultRows / syncResultRowsReuse 已摘旧横幅；新词成功渲染时
        // 本调用自行摘横幅）。放行入场动画之前，横幅先占位、行在其下入场。
        // 部分归档横幅同此刷新（只在断网本地兜底渲染时 partialArchiveNotice 为真）。
        updateStaleResultsBanner()
        updatePartialArchiveBanner()
        updateLocalOnlyBanner()
        updateSnapshotStaleBanner()
        // 第七轮 02：横幅也可能插在结果上方，恢复放在横幅落位之后、
        // 入场动画之前，一次把锚点行顶回原视口位置。
        restoreResultAnchor(reuseAnchor)
        // M11：结果区首次出现/换批时行错峰滑入；同一批仅内容变化的行淡入。
        animateResultRows(query: query)
        // S5：渲染完成、行帧已定，可见行（+下一屏）的关注状态优先请求。
        requestFollowStatesForVisibleRows()
        // 内联 GIF：布局落位后按视口贴图＋开播（行宽此时已定）。
        refreshVisibleEntryGIFs()
        // sweep32-2：尾行由 updateSearchFooter 按翻页态算（有下一批即亮“加载更多”）。
        updateSearchFooter()
    }

    /// 审计三轮 06：行内容签名——同关键词重渲复用旧行前先比对签名，内容
    /// 未变才原地保留（图片加载态与入场态不丢）；签名变了说明行上可见
    /// 内容变了，重建该行。签名覆盖行上全部可见字段（正文、日期、首图、
    /// 作者/·我的、可见性 pill、已举报态、所属分组）；query 不变故高亮
    /// 不在签名内（换关键词走全量重建）。行内子视图是建行时局部变量、
    /// 无现成句柄可原地改字段，故内容变了走重建——重建只发生在内容真
    /// 变的行上，未变行仍原地保留、不重播入场。
    private func entryRowContentSignature(entry: Entry, isMineGroup: Bool) -> String {
        let content = collapsedWhitespace(entry.content ?? "")
        let firstImage = entry.images?.first ?? ""
        let reported = entry.id.map { BearyReportedStore.isReported(entryId: $0) } ?? false
        let isSelf = entry.authorId != nil && entry.authorId == SessionManager.shared.currentUser?.id
        return [
            isMineGroup ? "mine" : "public",
            content,
            entry.title ?? "",
            entry.createdAt.map(String.init) ?? "",
            firstImage,
            entry.authorName ?? "",
            isSelf ? "self" : "",
            entry.isFriendsOnly ? "friends" : "",
            entry.isPublic == true ? "public" : "",
            reported ? "reported" : "",
            // 标签行：标签变化即判为变化，否则同内容签名的行复用会保留旧标签。
            (entry.tags ?? []).joined(separator: ","),
        ].joined(separator: "\u{1F}")
    }

    /// 审计三轮 06：用户行内容签名（名字、handle、头像）；关注态由
    /// 关注状态机另行维护，不在签名内——重建行时按现行 followStates 重画。
    private func userRowContentSignature(user: SearchUser) -> String {
        [
            userDisplayName(user: user),
            user.handle ?? "",
            user.avatarUrl ?? "",
            // G3-S1：Plus 态进签名——服务端补发字段后旧行不复用错态。
            user.plus.map { $0 ? "1" : "0" } ?? "",
        ].joined(separator: "\u{1F}")
    }

    /// 同关键词重渲（拉黑／举报过滤后重渲）：按 key 复用已有行节点，不整体重建——
    /// 仍在的行原地不动（图片加载态与入场态不丢），消失的行摘除，新增的行新建；
    /// 顺序变化时先摘后按新顺序重挂（视图对象不变）。换关键词不走这里
    /// （行内高亮文案随 query 走，必须重建），见 renderResults 分支。
    /// 注意：follow 相关映射表（followButtonsByUserId 等）不在此重建——
    /// 复用行的按钮本身即最新乐观态，在途跟随动作的完成回调仍按旧表找钮；
    /// 摘除行的残留表项随下次换关键词全量重建清掉。首图重试态（目标图／URL）
    /// 存在重试钮自身上，随行摘除而丢弃，无另建的 holder 表。
    private func syncResultRowsReuse(mineEntries: [Entry], publicEntries: [Entry], users: [SearchUser], query: String) {
        let oldEntryRows = entryRowById
        let oldUserRows = userRowByKey
        var reusedEntryIds = Set<String>()
        var mineRows: [UIButton] = []
        var mineRowIds: [String] = []
        for entry in mineEntries {
            if let entryId = entry.id, reusedEntryIds.contains(entryId) == false, let row = oldEntryRows[entryId],
               entryRowContentSignatures[entryId] == entryRowContentSignature(entry: entry, isMineGroup: true) {
                // 审计三轮 06：内容未变才复用旧行；签名变了（正文/首图/状态变了）
                // 走下面的 makeEntryRow 重建该行，旧行随 keep 集摘除。
                reusedEntryIds.insert(entryId)
                mineRows.append(row)
                mineRowIds.append(entryId)
            } else if let entryId = entry.id, reusedEntryIds.contains(entryId) == false, let row = makeEntryRow(entry: entry, query: query, isMineGroup: true) {
                reusedEntryIds.insert(entryId)
                mineRows.append(row)
                mineRowIds.append(entryId)
            }
        }
        var publicRows: [UIButton] = []
        var publicRowIds: [String] = []
        for entry in publicEntries {
            if let entryId = entry.id, reusedEntryIds.contains(entryId) == false, let row = oldEntryRows[entryId],
               entryRowContentSignatures[entryId] == entryRowContentSignature(entry: entry, isMineGroup: false) {
                // 审计三轮 06：内容未变才复用旧行；签名变了重建该行（同我的组）。
                reusedEntryIds.insert(entryId)
                publicRows.append(row)
                publicRowIds.append(entryId)
            } else if let entryId = entry.id, reusedEntryIds.contains(entryId) == false, let row = makeEntryRow(entry: entry, query: query, isMineGroup: false) {
                reusedEntryIds.insert(entryId)
                publicRows.append(row)
                publicRowIds.append(entryId)
            }
        }
        var reusedUserKeys = Set<String>()
        var userRows: [UIButton] = []
        var rowUsersNew: [SearchUser] = []
        for user in users {
            if let key = userKey(for: user), reusedUserKeys.contains(key) == false, let row = oldUserRows[key],
               userRowContentSignatures[key] == userRowContentSignature(user: user) {
                reusedUserKeys.insert(key)
                userRows.append(row)
                rowUsersNew.append(user)
            } else {
                let row = makeUserRow(user: user, query: query)
                if let key = userKey(for: user) {
                    reusedUserKeys.insert(key)
                }
                userRows.append(row)
                rowUsersNew.append(user)
            }
        }
        // 拆栈不拆节点：先把旧 arranged 身份全部拿掉（视图本身留着），
        // 再按新顺序重挂；不在新顺序里的旧视图（含空分区的旧头）彻底摘除。
        var keep = Set<ObjectIdentifier>()
        for row in mineRows + publicRows + userRows {
            keep.insert(ObjectIdentifier(row))
        }
        if !mineRows.isEmpty, let header = mineSectionHeader {
            keep.insert(ObjectIdentifier(header))
        }
        if !publicRows.isEmpty, let header = publicSectionHeader {
            keep.insert(ObjectIdentifier(header))
        }
        if !userRows.isEmpty, let header = usersSectionHeader {
            keep.insert(ObjectIdentifier(header))
        }
        for view in resultsStack.arrangedSubviews {
            resultsStack.removeArrangedSubview(view)
            if keep.contains(ObjectIdentifier(view)) == false {
                view.removeFromSuperview()
            }
        }
        if !mineRows.isEmpty {
            if mineSectionHeader == nil {
                mineSectionHeader = makeSectionHeader(title: "我的日记")
            }
            if let header = mineSectionHeader {
                resultsStack.addArrangedSubview(header)
            }
            for row in mineRows {
                resultsStack.addArrangedSubview(row)
            }
        } else {
            mineSectionHeader = nil
        }
        if !publicRows.isEmpty {
            if publicSectionHeader == nil {
                publicSectionHeader = makeSectionHeader(title: "公开日记")
            }
            if let header = publicSectionHeader {
                resultsStack.addArrangedSubview(header)
            }
            for row in publicRows {
                resultsStack.addArrangedSubview(row)
            }
        } else {
            publicSectionHeader = nil
        }
        if !userRows.isEmpty {
            if usersSectionHeader == nil {
                usersSectionHeader = makeSectionHeader(title: "用户")
            }
            if let header = usersSectionHeader {
                resultsStack.addArrangedSubview(header)
            }
            for row in userRows {
                resultsStack.addArrangedSubview(row)
            }
        } else {
            usersSectionHeader = nil
        }
        // 并行表按最终顺序重建（行点按按下标配对 id，必须与展示顺序一致；
        // 同 id 跨组重复时后者覆盖 entryRowById，与现行建行顺序一致）。
        entryButtons = mineRows + publicRows
        rowEntryIds = mineRowIds + publicRowIds
        entryRowById = [:]
        for (entryId, row) in zip(rowEntryIds, entryButtons) {
            entryRowById[entryId] = row
        }
        userButtons = userRows
        rowUsers = rowUsersNew
        userRowByKey = [:]
        for (user, row) in zip(rowUsersNew, userRows) {
            if let key = userKey(for: user) {
                userRowByKey[key] = row
            }
        }
        // 内联 GIF：复用重渲后剪掉已离栈的行（覆盖层清掉、登记摘掉）。
        pruneDetachedEntryGIFRows()
    }

    /// 第七轮 01＋02：搜索保位锚点——首个可见结果行的稳定 key
    /// （日记行 "entry:<id>"、用户行 userKey 口径）＋其插入前的行顶。
    /// 恢复时按同一 key 找到新行顶，用“新顶 − 旧顶”的位移去修正当前
    /// 偏移，而不是把旧偏移原样写回去：恢复若晚于用户拖动发生，
    /// 当前偏移里已含手势位移，只补插入造成的位移，手势位移不被覆盖。
    /// 锚点行被删/被重建后按 key 查不到时不修正，不硬保。
    private struct SearchResultAnchor {
        let key: String
        let oldTop: CGFloat
    }

    private func captureFirstVisibleResultAnchor() -> SearchResultAnchor? {
        guard showingResults, resultsStack.isHidden == false else { return nil }
        scrollView.layoutIfNeeded()
        // 行视图按 entryRowById / userRowByKey 反查，分区头与旧结果
        // 横幅不在两表里，天然排除。
        var keyByView: [ObjectIdentifier: String] = [:]
        keyByView.reserveCapacity(entryRowById.count + userRowByKey.count)
        for (entryId, row) in entryRowById { keyByView[ObjectIdentifier(row)] = "entry:" + entryId }
        for (key, row) in userRowByKey { keyByView[ObjectIdentifier(row)] = key }
        let offsetY = scrollView.contentOffset.y
        let viewportBottom = offsetY + scrollView.bounds.height
        for view in resultsStack.arrangedSubviews {
            guard let key = keyByView[ObjectIdentifier(view)] else { continue }
            let frame = view.convert(view.bounds, to: scrollView)
            guard frame.maxY > offsetY, frame.minY < viewportBottom else { continue }
            return SearchResultAnchor(key: key, oldTop: frame.minY)
        }
        return nil
    }

    private func restoreResultAnchor(_ anchor: SearchResultAnchor?) {
        guard let anchor = anchor else { return }
        scrollView.layoutIfNeeded()
        // 锚点行可能被重建（签名变了）：按 key 查现行映射表，不按旧视图。
        let rowView: UIView?
        if anchor.key.hasPrefix("entry:") {
            rowView = entryRowById[String(anchor.key.dropFirst("entry:".count))]
        } else {
            rowView = userRowByKey[anchor.key]
        }
        guard let rowView = rowView, rowView.superview != nil else { return }
        let shift = rowView.convert(rowView.bounds, to: scrollView).minY - anchor.oldTop
        guard shift != 0 else { return }
        let minY = -scrollView.adjustedContentInset.top
        let maxY = max(minY, scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.bottom)
        scrollView.contentOffset.y = min(max(scrollView.contentOffset.y + shift, minY), maxY)
    }

    /// 扫 bug 第 9 项：翻页增量追加（仅 loadMore 调用）。
    /// 现行 loadMore 完成时调 renderResults，而 renderResults 开头
    /// clearResultRows() 会拆掉全部结果行再按合并后全量重建——页数越多
    /// 每翻一页重建的行越多，已有行的入场态与图片加载态全丢。
    /// 本函数只追加本批新行：已有行原地不动、不重建、不重播入场；
    /// 新行按现行分区顺序落到本组末尾，本组此前无行时才补建分区头。
    /// 不动口径：游标/hasMore/去重仍在 loadMore 数据层（本函数再按
    /// 行 id/key 挡一道重复行）；过滤口径与 renderResults 逐字一致
    /// （私密组只取 is_public == false；公开组公开信号（visibility/is_public 任一）
    /// + 未过期 + 未拉黑；用户组未拉黑），避免追加行与全量渲染口径不一致。
    /// 行数减少的场景（拉黑/举报过滤、新搜索）不走这里，仍走
    /// renderResults（同关键词时按 key 复用已有行、只增删变化的行；
    /// 换关键词时全量重建）——增量追加无法表达“删行”。
    private func appendResultRows(data: SearchResult, mine: [Entry], publicEntries: [Entry], users freshUsers: [SearchUser], query: String) {
        // 第十一轮 05（短期）：分页追加耗时测量起点——建行＋插栈同步耗时与到
        // 下一轮 runloop（布局完成）总耗时，随行数与常驻内存打日志；100/300/500
        // 条下的耗时与内存对比见 PR 描述（Instruments），迁移 UITableView 前的基线。
        let appendStart = Date()
        lastRenderedData = data
        lastRenderedQuery = query
        // 锚点丢失的防御：栈里有行却三个分区头全无（理论上只可能
        // 是旧路径残留），退回全量重建，不在无头栈上硬插。
        if resultsStack.arrangedSubviews.isEmpty == false
            && mineSectionHeader == nil && publicSectionHeader == nil && usersSectionHeader == nil {
            renderResults(data: data, query: query)
            return
        }
        showingResults = true
        stateWrap.isHidden = true
        // 8-6 不变量：成功渲染时错误 wrap 必藏（与 renderResults 同口径）。
        errorStateWrap.isHidden = true
        recentWrap.isHidden = true
        resultsStack.isHidden = false
        stateRingView.isHidden = true
        BearyIconMotion.stopSpin(on: stateRingView, key: "bearyStateSpin")
        // 第七轮 01：三组插行前先记首个可见结果锚点（本组新行可能落
        // 在当前视口上方）；插完按锚点修正偏移，正在看的内容不动。
        let pageAnchor = captureFirstVisibleResultAnchor()
        var mineRows: [UIView] = []
        var newEntryIds: [String] = []
        for entry in mine {
            // 与 renderResults 同口径（见 isMineSearchEntry）：私密篇与存活
            // 本地 FTS 命中的本人日记（含已公开篇）同样收；
            // 缺失字段（nil）不进私密组；已过期篇两组皆不进。
            guard isMineSearchEntry(entry) else { continue }
            guard let entryId = entry.id, rowEntryIds.contains(entryId) == false else { continue }
            if let row = makeEntryRow(entry: entry, query: query, isMineGroup: true) {
                mineRows.append(row)
                newEntryIds.append(entryId)
            }
        }
        var publicRows: [UIView] = []
        for entry in publicEntries {
            // 审计 #19：与 renderResults 逐字一致——公开信号（visibility/is_public 任一）
            // 即可，不拉黑；缺 is_public 不丢行。
            if (entry.isPublic == true || BearyVisibility.isPublicValue(entry.visibility)) == false { continue }
            if BearyBlockedStore.isBlockedAuthor(userId: entry.authorId) { continue }
            guard let entryId = entry.id, rowEntryIds.contains(entryId) == false else { continue }
            if let row = makeEntryRow(entry: entry, query: query, isMineGroup: false) {
                publicRows.append(row)
                newEntryIds.append(entryId)
            }
        }
        var userRows: [UIView] = []
        var newUserKeys: [String] = []
        for user in freshUsers {
            if BearyBlockedStore.isBlockedAuthor(userId: user.id) { continue }
            if let key = userKey(for: user), userRowByKey[key] != nil { continue }
            if let key = userKey(for: user) { newUserKeys.append(key) }
            userRows.append(makeUserRow(user: user, query: query))
        }
        insertSectionRows(mineRows, section: 0, title: "我的日记")
        insertSectionRows(publicRows, section: 1, title: "公开日记")
        insertSectionRows(userRows, section: 2, title: "用户")
        // 第七轮 01：先按锚点修正偏移，再给新行动画——动画只动
        // alpha/位移 transform，不改布局帧，恢复不被动画带偏。
        restoreResultAnchor(pageAnchor)
        // 同关键词追加：animateResultRows 只遍历本批新行 key 错峰滑入，
        // 已有行不动（与 renderResults 末尾同一入口；旧路全量查表见该函数）。
        animateResultRows(query: query, newEntryIds: newEntryIds, newUserKeys: newUserKeys)
        // 耗时日志：build 为建行＋插栈同步主线程耗时；async 块在下一轮
        // runloop 执行、布局已完成，total 即 build＋整栈布局耗时。
        let newRowCount = mineRows.count + publicRows.count + userRows.count
        let buildMs = Date().timeIntervalSince(appendStart) * 1000
        let totalRows = rowEntryIds.count + rowUsers.count
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let totalMs = Date().timeIntervalSince(appendStart) * 1000
            BearyLog.debug(tag: "BearySearch", message: "append page: +\(newRowCount) rows, total \(totalRows), build \(String(format: "%.1f", buildMs)) ms, build+layout \(String(format: "%.1f", totalMs)) ms, mem \(String(format: "%.1f", self.searchResidentMemoryMB())) MB")
        }
        // S5：新行帧已定，可见行（+下一屏）的关注状态优先请求。
        requestFollowStatesForVisibleRows()
        // 内联 GIF：新行布局落位后按视口贴图＋开播。
        refreshVisibleEntryGIFs()
    }

    /// 把一组新行插到指定分区的末尾（分区头之后、下个分区头之前）；
    /// 本组此前无行时，在正确分区位置补建分区头（我的 < 公开 < 用户）。
    /// 每次落点都现算 firstIndex，不缓存下标，前面分区插行移位不影响。
    private func insertSectionRows(_ rows: [UIView], section: Int, title: String) {
        guard rows.isEmpty == false else { return }
        let headers: [UIView?] = [mineSectionHeader, publicSectionHeader, usersSectionHeader]
        if headers[section] == nil {
            var insertAt = resultsStack.arrangedSubviews.count
            for later in (section + 1)..<headers.count {
                if let laterHeader = headers[later],
                   let index = resultsStack.arrangedSubviews.firstIndex(where: { $0 === laterHeader }) {
                    insertAt = index
                    break
                }
            }
            let newHeader = makeSectionHeader(title: title)
            resultsStack.insertArrangedSubview(newHeader, at: insertAt)
            switch section {
            case 0: mineSectionHeader = newHeader
            case 1: publicSectionHeader = newHeader
            default: usersSectionHeader = newHeader
            }
        }
        let currentHeaders: [UIView?] = [mineSectionHeader, publicSectionHeader, usersSectionHeader]
        guard let sectionHeader = currentHeaders[section],
              resultsStack.arrangedSubviews.contains(where: { $0 === sectionHeader }) else { return }
        var insertAt = resultsStack.arrangedSubviews.count
        for later in (section + 1)..<currentHeaders.count {
            if let laterHeader = currentHeaders[later],
               let index = resultsStack.arrangedSubviews.firstIndex(where: { $0 === laterHeader }) {
                insertAt = index
                break
            }
        }
        for row in rows {
            resultsStack.insertArrangedSubview(row, at: insertAt)
            insertAt += 1
        }
    }

    /// M11 入场口径：换关键词（新一批）→ 全部行错峰滑入；同关键词重渲
    /// （同一批仅内容变化）→ 仅新出现的行淡入，已有行不动。减动效直设终值。
    /// 第十一轮 05（短期）：分页追加传本批新行 key（newEntryIds/newUserKeys），
    /// 同批只遍历新行、不再全量扫 rowEntryIds/rowUsers；未传时（renderResults）
    /// 走旧路全量查表，行为一字不动。lastResultRowKeys 在快路上增量并入新 key。
    private var lastResultQuery: String?
    private var lastResultRowKeys: Set<String> = []

    /// 审计三轮 09：入场终值按业务状态恢复——已举报行终值 0.6（置灰数值不动），
    /// 其余行终值 1；否则新批入场动画会把置灰抹掉。
    private func entranceTargetAlpha(forEntryId entryId: String?) -> CGFloat {
        guard let entryId = entryId, BearyReportedStore.isReported(entryId: entryId) else { return 1 }
        return 0.6
    }

    private func animateResultRows(query: String, newEntryIds: [String]? = nil, newUserKeys: [String]? = nil) {
        let isNewBatch = lastResultQuery != query
        // 快路只在同批且调用方给了本批新行 key 时走；新批一律全量。
        var fastEntryIds: [String]? = nil
        var fastUserKeys: [String]? = nil
        var nextKeys: Set<String> = []
        if isNewBatch == false, let entryIds = newEntryIds, let userKeys = newUserKeys {
            fastEntryIds = entryIds
            fastUserKeys = userKeys
        } else {
            for entryId in rowEntryIds {
                nextKeys.insert("entry:" + entryId)
            }
            for user in rowUsers {
                if let key = userKey(for: user) {
                    nextKeys.insert(key)
                }
            }
        }
        if UIAccessibility.isReduceMotionEnabled {
            lastResultQuery = query
            if let fastEntryIds = fastEntryIds, let fastUserKeys = fastUserKeys {
                lastResultRowKeys.formUnion(fastEntryIds.map { "entry:" + $0 })
                lastResultRowKeys.formUnion(fastUserKeys)
            } else {
                lastResultRowKeys = nextKeys
            }
            return
        }
        if isNewBatch {
            // 审计：新批错峰延迟封顶 0.24s（此前 48 行末行约 1.41s＋0.26s，与同批分支同口径）。
            let rowViews: [UIView] = entryButtons + userButtons
            for (index, rowView) in rowViews.enumerated() {
                // 审计三轮 09：终值按业务状态恢复，已举报行 0.6、其余行 1。
                let targetAlpha: CGFloat = index < entryButtons.count && index < rowEntryIds.count
                    ? entranceTargetAlpha(forEntryId: rowEntryIds[index]) : 1
                rowView.alpha = 0
                rowView.transform = CGAffineTransform(translationX: 0, y: 8)
                let delay = min(Double(index) * 0.03, 0.24)
                UIView.animate(withDuration: BearyMotion.normal, delay: delay, options: .curveEaseOut, animations: {
                    rowView.alpha = targetAlpha
                    rowView.transform = .identity
                })
            }
        } else {
            // 同批（5-20 / 6-6 / 6-9）：按行身份 key 查视图，不按下标配对；
            // 仅新行错峰滑入（alpha + y+8、0.26s、0.03 步进封顶 0.24s，与新批同口径），
            // 已有行不动；查表不到（nil 跳过行）即跳过，不会把动画落到旧行。
            // 新旧区分走 lastResultRowKeys（Profile animatedRowIds 同款集合口径），
            // 故 6-9 不需“无法区分则不加”的兜底：区分在静态上已证实。
            var order = 0
            let staggerIn: (UIView, CGFloat) -> Void = { rowView, targetAlpha in
                rowView.alpha = 0
                rowView.transform = CGAffineTransform(translationX: 0, y: 8)
                let delay = min(Double(order) * 0.03, 0.24)
                order += 1
                UIView.animate(withDuration: BearyMotion.normal, delay: delay, options: .curveEaseOut, animations: {
                    rowView.alpha = targetAlpha
                    rowView.transform = .identity
                })
            }
            if let fastEntryIds = fastEntryIds, let fastUserKeys = fastUserKeys {
                for entryId in fastEntryIds {
                    let key = "entry:" + entryId
                    if lastResultRowKeys.contains(key) == false, let rowView = entryRowById[entryId] {
                        staggerIn(rowView, self.entranceTargetAlpha(forEntryId: entryId))
                    }
                }
                for key in fastUserKeys {
                    if lastResultRowKeys.contains(key) == false, let rowView = userRowByKey[key] {
                        staggerIn(rowView, 1)
                    }
                }
            } else {
                for entryId in rowEntryIds {
                    let key = "entry:" + entryId
                    if !lastResultRowKeys.contains(key), let rowView = entryRowById[entryId] {
                        staggerIn(rowView, self.entranceTargetAlpha(forEntryId: entryId))
                    }
                }
                for user in rowUsers {
                    guard let key = userKey(for: user), !lastResultRowKeys.contains(key), let rowView = userRowByKey[key] else { continue }
                    staggerIn(rowView, 1)
                }
            }
        }
        lastResultQuery = query
        if let fastEntryIds = fastEntryIds, let fastUserKeys = fastUserKeys {
            lastResultRowKeys.formUnion(fastEntryIds.map { "entry:" + $0 })
            lastResultRowKeys.formUnion(fastUserKeys)
        } else {
            lastResultRowKeys = nextKeys
        }
    }

    /// 第十一轮 05（短期）：进程常驻内存 MB（task_info），供分页追加的耗时日志
    /// 对照行数看内存增长趋势；精确值以 Instruments Allocations 为准。
    private func searchResidentMemoryMB() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return -1 }
        return Double(info.resident_size) / 1024 / 1024
    }

    /// 分区头：网页 .srch-sec——13 bold gray、padding 12/6/4。
    private func makeSectionHeader(title: String) -> UIView {
        let wrap = UIView()
        wrap.translatesAutoresizingMaskIntoConstraints = false
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = BearyDynamicType.scaledFont(for: UIFont.boldSystemFont(ofSize: 13))
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.gray
        label.text = title
        wrap.addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: wrap.topAnchor, constant: 12),
            label.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 16),
            label.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -16),
            label.bottomAnchor.constraint(equalTo: wrap.bottomAnchor, constant: -4),
        ])
        return wrap
    }

    /// 用户行：网页 .srch-user——padding 9/8、gap 11、头像 44 圆、名字 16.5 bold、
    /// handle 13 gray、右 chevron 16 gray；无图回退首字母大写、橙 14% 底橙字 17 bold。
    /// C3：头像三件套改走统一 BearyAvatarView（规格与上句一致；失败态由旧“只亮
    /// 重试钮”改为与好友/会话一致的“首字母占位＋重试钮”，见 BearyAvatarView 注释）。
    private func makeUserRow(user: SearchUser, query: String) -> UIButton {
        let row = UIButton(type: .custom)
        row.translatesAutoresizingMaskIntoConstraints = false
        row.layer.cornerRadius = BearyCorners.single
        row.layer.masksToBounds = true

        // 用户行走共享 BearyUserRowView（头像 44＋名字＋handle 竖栈＋尾部
        // chevron 槽位；label 类仍用本页的 BearyRoundedMarkLabel，作参数传入）。
        let nameLabel = BearyRoundedMarkLabel()
        nameLabel.clipsToBounds = true
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        // G3-S1：名字旁 Plus 皇冠（仅服务端下发 plus=true 时亮；卡片作者行
        // 同款 BearyCrownView 19pt，容器与名字等高、皇冠在容器内居中；
        // 服务端未下发字段时不亮——防御写法，见 SearchUser.plus 注释）。
        let crownView = BearyCrownView()
        crownView.translatesAutoresizingMaskIntoConstraints = false
        crownView.isHidden = BearyPlusGate.hidePlusForLaunch || !(user.plus == true)
        let crownWrapView = UIView()
        crownWrapView.translatesAutoresizingMaskIntoConstraints = false
        crownWrapView.isHidden = crownView.isHidden
        crownWrapView.addSubview(crownView)
        let nameRowStack = UIStackView(arrangedSubviews: [nameLabel, crownWrapView])
        nameRowStack.translatesAutoresizingMaskIntoConstraints = false
        nameRowStack.axis = .horizontal
        nameRowStack.spacing = 6 // beary-lint: allow
        nameRowStack.alignment = .center

        let handleLabel = BearyRoundedMarkLabel()
        handleLabel.clipsToBounds = true

        let chevron = UIImageView(image: BearyIconImages.image(named: "icon_chevron_right", pointSize: 16))
        chevron.tintColor = BearyColors.gray
        chevron.contentMode = .scaleAspectFit

        // 名字槽位传 nameRowStack（名字＋Plus 皇冠横栈），皇冠隐藏时栈内自动塌为零宽，布局与 main 同款。
        let userRow = BearyUserRowView(nameLabel: nameLabel, handleLabel: handleLabel, nameView: nameRowStack, trailingView: chevron)

        let displayName = userDisplayName(user: user)
        nameLabel.attributedText = highlightedText(displayName, query: query, font: BearyDynamicType.cardTitleFont(), color: BearyColors.ink)
        if let handle = user.handle, !handle.isEmpty {
            let handleText = NSMutableAttributedString(string: "@")
            handleText.append(highlightedText(handle, query: query, font: BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 13)), color: BearyColors.gray))
            handleLabel.attributedText = handleText
            handleLabel.isHidden = false
        } else {
            handleLabel.isHidden = true
        }
        // C3：头像加载/占位/重试全走 BearyAvatarView（日记首图仍走
        // BearySearchImageRetry，不动；imageRetryHolders 只剩首图槽位）。
        userRow.avatarView.configure(displayName: displayName, avatarURL: user.avatarUrl.flatMap { BearyImageURLs.avatarURL($0) })

        userRow.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(userRow)
        // G3-S1 修红：withPriority 是 BearyOnboardingViewController.swift 里
        // private extension 的成员，跨文件不可见；改卡片作者行同款直接设 priority。
        let crownWidth = crownView.widthAnchor.constraint(equalToConstant: 19)
        crownWidth.priority = UILayoutPriority(999)
        let crownHeight = crownView.heightAnchor.constraint(equalToConstant: 19)
        crownHeight.priority = UILayoutPriority(999)
        let crownWrapWidth = crownWrapView.widthAnchor.constraint(equalToConstant: 19)
        crownWrapWidth.priority = UILayoutPriority(999)
        let crownWrapHeight = crownWrapView.heightAnchor.constraint(equalTo: nameLabel.heightAnchor)
        crownWrapHeight.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            userRow.topAnchor.constraint(equalTo: row.topAnchor),
            userRow.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            userRow.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            userRow.bottomAnchor.constraint(equalTo: row.bottomAnchor),
            chevron.widthAnchor.constraint(equalToConstant: 16),
            chevron.heightAnchor.constraint(equalToConstant: 16),
            // 8-15：用户行最小 44 高约束（现行行高 72，视觉不变，只保热区下限）。
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            // G3-S1：皇冠 19pt 固定尺寸用 999（行被栈复用、皇冠隐藏时
            // 不与栈的零尺寸约束冲突，卡片作者行同款口径）。
            crownWidth,
            crownHeight,
            crownWrapWidth,
            crownWrapHeight,
            crownView.centerXAnchor.constraint(equalTo: crownWrapView.centerXAnchor),
            crownView.centerYAnchor.constraint(equalTo: crownWrapView.centerYAnchor),
        ])
        row.addTarget(self, action: #selector(userRowTapped(_:)), for: .touchUpInside)
        row.bearyAddRowPressFeedback()
        // 审计：搜索行 VoiceOver 带“用户”上下文，不再只读名字。
        row.accessibilityLabel = "用户：" + displayName
        // 好友第一期：紧凑版状态机钮（仅登录、非本人、未拉黑时出现；游客/本人/
        // 拉黑无钮；按钮是行内独立 UIControl，点按不触发整行点按）。状态未到
        // 前画与按钮同宽同形的灰色圆角骨架块且不可点（r29-10），读失败画「重试」点按重拉。
        if let myId = SessionManager.shared.currentUser?.id, let userId = user.id, userId != myId, !BearyBlockedStore.isBlockedAuthor(userId: userId) {
            // 审计：关注钮视觉高约 28 不变，热区用 Hit44 扩到 44。
            let followButton = BearyHit44Button(type: .system)
            followButton.translatesAutoresizingMaskIntoConstraints = false
            followButton.titleLabel?.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 13, weight: .semibold))
            followButton.titleLabel?.adjustsFontForContentSizeCategory = true
            followButton.setTitleColor(BearyColors.ink, for: .normal)
            followButton.tintColor = BearyColors.ink
            followButton.layer.cornerRadius = BearyCorners.single
            followButton.layer.applyLineBorder()
            followButton.contentEdgeInsets = UIEdgeInsets(top: 5, left: 12, bottom: 5, right: 12)
            followButton.titleEdgeInsets = UIEdgeInsets(top: 0, left: 4, bottom: 0, right: 0)
            followButton.addTarget(self, action: #selector(followButtonTapped(_:)), for: .touchUpInside)
            followButton.bearyAddPressFeedback()
            row.addSubview(followButton)
            NSLayoutConstraint.activate([
                followButton.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                followButton.trailingAnchor.constraint(equalTo: chevron.leadingAnchor, constant: -8),
                followButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 28),
                nameRowStack.trailingAnchor.constraint(lessThanOrEqualTo: followButton.leadingAnchor, constant: -8),
                handleLabel.trailingAnchor.constraint(lessThanOrEqualTo: followButton.leadingAnchor, constant: -8),
            ])
            followButtonUserIds[followButton] = userId
            followButtonsByUserId[userId] = followButton
            applyFollowButtonState(followButton, userId: userId)
            applyFollowButtonFixedWidth(followButton)
            // S5：建行时不再立即请求关注状态——行帧尚未布局，是否可见未知；
            // 渲染末尾由 requestFollowStatesForVisibleRows 按可见行优先排队发出。
        }
        userButtons.append(row)
        rowUsers.append(user)
        if let key = userKey(for: user) {
            userRowByKey[key] = row
            // 审计三轮 06：记下本行内容签名，供同关键词重渲比对复用。
            userRowContentSignatures[key] = userRowContentSignature(user: user)
        }
        // G3-S1：Plus 皇冠只在亮时起播（未下发字段时不亮不播）。
        if user.plus == true {
            crownView.start()
        }
        return row
    }

    /// 日记行：网页 .srch-entry——padding 14/16（Q1 行内边距统一）、底边 1 line；meta 行 gap 7（作者 14 bold、
    /// 日期 13 gray）；正文 16、行高 1.6、最多 3 行；首图 44×44 圆角 12 居右。
    /// 私密组 meta 为“日期 + 私密 pill”（2-3：只留 pill，“· 未公开”文字已删）；
    /// 公开组 meta 为“作者 + 日期 + · 我的（本人时）”。
    private func makeEntryRow(entry: Entry, query: String, isMineGroup: Bool) -> UIButton? {
        guard let entryId = entry.id else { return nil }
        let row = UIButton(type: .custom)
        row.translatesAutoresizingMaskIntoConstraints = false

        let metaStack = UIStackView()
        metaStack.translatesAutoresizingMaskIntoConstraints = false
        metaStack.axis = .horizontal
        metaStack.spacing = 7
        metaStack.alignment = .center

        let dateLabel = UILabel()
        dateLabel.translatesAutoresizingMaskIntoConstraints = false
        dateLabel.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 13))
        dateLabel.adjustsFontForContentSizeCategory = true
        dateLabel.textColor = BearyColors.gray
        if let created = entry.createdAt {
            dateLabel.text = searchDateString(ms: created, timeZone: entry.diaryTimeZone)
        }

        let contentText = collapsedWhitespace(entry.content ?? "")
        // T3：摘要优先命中词附近的句子——服务端下发 snippet 时直接用，
        // 未下发（现行接口只给全文）时由 BearySearchSnippet 就地算；
        // 行仍只占 3 行，命中词高亮口径不变。
        let snippetText: String
        if let serverSnippet = entry.snippet, !serverSnippet.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            snippetText = collapsedWhitespace(serverSnippet)
        } else {
            snippetText = BearySearchSnippet.snippet(for: contentText, query: query)
        }
        let contentLabel = BearyRoundedMarkLabel()
        contentLabel.translatesAutoresizingMaskIntoConstraints = false
        contentLabel.adjustsFontForContentSizeCategory = true
        contentLabel.numberOfLines = 3
        contentLabel.lineBreakMode = .byCharWrapping
        contentLabel.clipsToBounds = true
        // 横向栈内正文先让位：固定 44 宽缩略图不被挤，正文换行承接剩余宽度。
        contentLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // 正文仅表情放大（2026-11-18 Li 定）：摘要为 1–3 个纯表情时字号 ×2，与卡片/详情同口径。
        contentLabel.attributedText = highlightedMoodText(snippetText, query: query, font: BearyText.effectiveBodyFont(BearyDynamicType.diaryBodyFont(), for: snippetText), color: BearyColors.ink, lineHeightMultiple: 1.6, lineBreakMode: .byCharWrapping, gifImageKeys: entry.images)

        // 第十三轮第 2 项：搜索结果行加标题（作者·日期 → 标题 → 正文 → 图片）。
        // 标题用卡片同款 16.5 粗体（cardTitleFont）、最多两行截尾；命中词走
        // highlightedText，与正文同款高亮；无标题时隐藏，stack 不留空行。
        let trimmedTitle = entry.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let titleLabel = BearyRoundedMarkLabel()
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = BearyDynamicType.cardTitleFont()
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.ink
        titleLabel.numberOfLines = 2
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.clipsToBounds = true
        if trimmedTitle.isEmpty {
            titleLabel.isHidden = true
        } else {
            titleLabel.attributedText = highlightedMoodText(trimmedTitle, query: query, font: BearyDynamicType.cardTitleFont(), color: BearyColors.ink, lineBreakMode: .byTruncatingTail, gifImageKeys: entry.images)
        }

        let bodyRow = UIStackView()
        bodyRow.translatesAutoresizingMaskIntoConstraints = false
        bodyRow.axis = .horizontal
        bodyRow.spacing = 10
        bodyRow.alignment = .top
        bodyRow.addArrangedSubview(contentLabel)

        var thumbWrapView: UIView?
        // sweep32-6：私密组行也拼首图，与公开组同口径（44×44 圆角 12 居右、
        // 图失败重试图标同款）；无图时仍不拼图，行版式不变。
        // 首图包进 44×44 容器：图铺满容器，重试图标（与头像同款纯图标）
        // 44×44 居中压在图上；UIStackView 只排容器，图标不参与横排、不挤正文。
        // 行高随之调整：bodyRow 高度取正文与 44 缩略图之大（原私密行只有正文高）。
        if let images = entry.images, let firstKey = images.first, let url = BearyImageURLs.imageURL(key: firstKey, thumb: true) {
            let thumb = UIImageView()
            thumb.translatesAutoresizingMaskIntoConstraints = false
            thumb.contentMode = .scaleAspectFill
            thumb.clipsToBounds = true
            thumb.layer.cornerRadius = BearyCorners.single
            thumb.layer.masksToBounds = true
            // 搜索首图重试走共享 bearyFeedLoadImage（BearyFeedRetryButton 型）：
            // 视觉一字不动——仍是 24pt icon_refresh、ink 色、无底色、无圆角、
            // 44×44 居中压图；不用共享 bearyFeedRetryButton() 工厂（它带 bg 底色
            // 与 gray 色，44 框下会盖住缩略图）。
            let thumbRetryButton = BearyFeedRetryButton(type: .custom)
            thumbRetryButton.translatesAutoresizingMaskIntoConstraints = false
            thumbRetryButton.setImage(BearyIconImages.image(named: "icon_refresh", pointSize: 24), for: .normal)
            thumbRetryButton.tintColor = BearyColors.ink
            thumbRetryButton.isHidden = true
            thumbRetryButton.accessibilityLabel = "重试"
            thumbRetryButton.accessibilityHint = "重新加载图片"
            thumbRetryButton.addTarget(self, action: #selector(thumbRetryTapped(_:)), for: .touchUpInside)
            thumbRetryButton.bearyAddPressFeedback()
            let thumbWrap = UIView()
            thumbWrap.translatesAutoresizingMaskIntoConstraints = false
            thumbWrap.addSubview(thumb)
            thumbWrap.addSubview(thumbRetryButton)
            NSLayoutConstraint.activate([
                thumb.topAnchor.constraint(equalTo: thumbWrap.topAnchor),
                thumb.leadingAnchor.constraint(equalTo: thumbWrap.leadingAnchor),
                thumb.trailingAnchor.constraint(equalTo: thumbWrap.trailingAnchor),
                thumb.bottomAnchor.constraint(equalTo: thumbWrap.bottomAnchor),
                thumbRetryButton.centerXAnchor.constraint(equalTo: thumbWrap.centerXAnchor),
                thumbRetryButton.centerYAnchor.constraint(equalTo: thumbWrap.centerYAnchor),
                thumbRetryButton.widthAnchor.constraint(equalToConstant: 44),
                thumbRetryButton.heightAnchor.constraint(equalToConstant: 44),
            ])
            // blurUp: true 与 #2183 改走 BlurUp 后的 load() 同口径；重试由
            // bearyFeedPerformRetry（forceRetry）接管，代次守卫不再需要
            // （见文件末尾注释）。
            bearyFeedLoadImage(into: thumb, url: url, retryButton: thumbRetryButton, blurUp: true)
            thumbWrapView = thumbWrap
            bodyRow.addArrangedSubview(thumbWrap)
        }

        // 标签行（卡片同款：chip 高 28、圆角 14、gray 字色、无底、13pt 字）：
        // 有标签时拼在正文行之后（与卡片同序）；无标签时整行不拼、不占位。
        // 行是每次重建的，不走复用复位。
        let tags = entry.tags?.filter { !$0.isEmpty } ?? []
        var tagsScrollView: UIScrollView?
        if !tags.isEmpty {
            let tagsStack = UIStackView()
            tagsStack.translatesAutoresizingMaskIntoConstraints = false
            tagsStack.axis = .horizontal
            tagsStack.spacing = BearySpace.sm
            tagsStack.alignment = .center
            let chipHeight: CGFloat = 28
            for tag in tags {
                let chip = BearyTagChip.make(
                    tag: tag,
                    cornerRadius: 14, // beary-lint: allow
                    contentInsets: UIEdgeInsets(top: 0, left: 10, bottom: 0, right: 10), // beary-lint: allow
                    target: self,
                    action: #selector(searchTagChipTapped(_:))
                )
                chip.heightAnchor.constraint(equalToConstant: chipHeight).isActive = true
                chip.accessibilityLabel = String(format: NSLocalizedString("tag.chip.accessibility_label", comment: ""), tag)
                tagsStack.addArrangedSubview(chip)
            }
            let scrollView = UIScrollView()
            scrollView.translatesAutoresizingMaskIntoConstraints = false
            scrollView.showsHorizontalScrollIndicator = false
            scrollView.addSubview(tagsStack)
            NSLayoutConstraint.activate([
                tagsStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
                tagsStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
                tagsStack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
                tagsStack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
                tagsStack.heightAnchor.constraint(equalToConstant: chipHeight),
            ])
            tagsScrollView = scrollView
        }

        let separator = UIView()
        separator.translatesAutoresizingMaskIntoConstraints = false
        separator.backgroundColor = BearyColors.line

        if isMineGroup {
            // 2-3：私密行只留 pill，不再拼“· 未公开”文字（双重状态文案已删）。
            // 好友第一期：仅好友篇在我的组里同样只留 pill，文案“仅好友”、蓝档不变。
            // 我的组按三档标 pill——仅好友标“仅好友”，其余标“私密”。
            metaStack.addArrangedSubview(dateLabel)
            // pill 不直接进栈：plain UIView 无内在尺寸，栈按贴紧度分宽——贴紧
            // 已是 required，加载态（键盘弹着＋本地先到横幅还在）仍有拉满实证，
            // 触发条件静态未定位（工厂、优先级、内容宽、同 builder 均已核对无异常，
            // 详见 PR 正文）；改由容器承接栈宽，pill 只钉容器左沿、宽由自身内部
            // 约束（图标＋文字）定，栈再怎么分宽也拉不到它。定版态 pill 本就贴合
            // 文字，外观不变；容器吸掉剩余宽度，日期 label 不再承接。
            let pillWrap = UIView()
            pillWrap.translatesAutoresizingMaskIntoConstraints = false
            let pill = makePrivatePill(friendsOnly: entry.isFriendsOnly, isPublic: entry.isPublic == true)
            pillWrap.addSubview(pill)
            NSLayoutConstraint.activate([
                pill.leadingAnchor.constraint(equalTo: pillWrap.leadingAnchor),
                pill.topAnchor.constraint(equalTo: pillWrap.topAnchor),
                pill.bottomAnchor.constraint(equalTo: pillWrap.bottomAnchor),
            ])
            metaStack.addArrangedSubview(pillWrap)
        } else {
            let authorLabel = BearyRoundedMarkLabel()
            authorLabel.translatesAutoresizingMaskIntoConstraints = false
            authorLabel.adjustsFontForContentSizeCategory = true
            authorLabel.font = BearyDynamicType.scaledFont(for: UIFont.boldSystemFont(ofSize: 14))
            authorLabel.textColor = BearyColors.ink
            authorLabel.numberOfLines = 1
            authorLabel.clipsToBounds = true
            authorLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            authorLabel.attributedText = highlightedText(entry.authorName ?? "", query: query, font: BearyDynamicType.scaledFont(for: UIFont.boldSystemFont(ofSize: 14)), color: BearyColors.ink)
            metaStack.addArrangedSubview(authorLabel)
            metaStack.addArrangedSubview(dateLabel)
            if let authorId = entry.authorId, let myUserId = SessionManager.shared.currentUser?.id, authorId == myUserId {
                let mineLabel = UILabel()
                mineLabel.translatesAutoresizingMaskIntoConstraints = false
                mineLabel.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 13))
                mineLabel.adjustsFontForContentSizeCategory = true
                mineLabel.textColor = BearyColors.gray
                mineLabel.text = "· 我的"
                metaStack.addArrangedSubview(mineLabel)
            }
        }

        // iCity 已举报态：搜索是刻意搜索例外，行保留（不删除），标“· 已举报”；
        // 行仍可点进详情重新查看，不置灰（R13 (a) 定版）。
        if BearyReportedStore.isReported(entryId: entryId) {
            let reportedLabel = UILabel()
            reportedLabel.translatesAutoresizingMaskIntoConstraints = false
            reportedLabel.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 13))
            reportedLabel.adjustsFontForContentSizeCategory = true
            reportedLabel.textColor = BearyColors.gray
            reportedLabel.text = NSLocalizedString("search.reported", comment: "")
            metaStack.addArrangedSubview(reportedLabel)
        }

        var columnViews: [UIView] = [metaStack, titleLabel, bodyRow]
        if let tagsScrollView = tagsScrollView {
            columnViews.append(tagsScrollView)
        }
        let column = UIStackView(arrangedSubviews: columnViews)
        column.translatesAutoresizingMaskIntoConstraints = false
        column.axis = .vertical
        column.spacing = 5
        if !titleLabel.isHidden {
            // meta→标题 12（时间线行同款）、标题→正文 6（卡片／时间线同款）；
            // 无标题时不设，沿用栈间距 5（meta→正文不变）。
            column.setCustomSpacing(12, after: metaStack)
            column.setCustomSpacing(6, after: titleLabel)
        }
        if tagsScrollView != nil {
            // 正文→标签 12（卡片位置行→标签行同款）。
            column.setCustomSpacing(12, after: bodyRow)
        }
        row.addSubview(column)
        row.addSubview(separator)
        var constraints: [NSLayoutConstraint] = [
            column.topAnchor.constraint(equalTo: row.topAnchor, constant: 14),
            column.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 16),
            column.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -16),
            column.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -14),
            separator.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: row.bottomAnchor),
            separator.heightAnchor.constraint(equalToConstant: 0.5),
        ]
        if let thumbWrap = thumbWrapView {
            constraints.append(thumbWrap.widthAnchor.constraint(equalToConstant: 44))
            constraints.append(thumbWrap.heightAnchor.constraint(equalToConstant: 44))
        }
        // 8-15：日记行最小 44 高约束（现行行高远超 44，视觉不变，只保热区下限）。
        constraints.append(row.heightAnchor.constraint(greaterThanOrEqualToConstant: 44))
        NSLayoutConstraint.activate(constraints)

        // 内联 GIF 覆盖层（卡片／详情／时间线同款）：[gif:] 动图只靠它逐帧
        // 换附件播，不接就只剩首帧静态图；标题＋正文各配一个。建行时只登记
        // （此时行宽为 0、内部 update 直接短路），布局落位后由
        // refreshVisibleEntryGIFs 按视口逐行贴图＋开关；长按与卡片同款，
        // 弹“添加表情”。行摘掉时随 entryGIFRows 剪掉（见 prune）。
        let gifHolder = BearySearchEntryGIFRow(row: row)
        entryGIFRows.append(gifHolder)
        gifHolder.body.attach(to: contentLabel, gifKeys: entry.images ?? [], onLongPressGIF: { [weak self] rand in
            guard let self = self,
                  let fullKey = BearyGIF.fullKey(for: rand, in: entry.images ?? []) else { return }
            BearyGIFAddPresenter.presentAddGIF(from: self.view, fullKey: fullKey)
        })
        gifHolder.title.attach(to: titleLabel, gifKeys: entry.images ?? [], onLongPressGIF: { [weak self] rand in
            guard let self = self,
                  let fullKey = BearyGIF.fullKey(for: rand, in: entry.images ?? []) else { return }
            BearyGIFAddPresenter.presentAddGIF(from: self.view, fullKey: fullKey)
        })

        entryRowById[entryId] = row
        // 审计三轮 06：记下本行内容签名，供同关键词重渲比对复用。
        entryRowContentSignatures[entryId] = entryRowContentSignature(entry: entry, isMineGroup: isMineGroup)
        row.addTarget(self, action: #selector(entryRowTapped(_:)), for: .touchUpInside)
        row.bearyAddRowPressFeedback()
        // r13-3：读屏串只拼实际存在的信息——日记，标题，作者，日期，可见范围，
        // 正文摘要，图片数量；正文截断为摘要，不把全文塞进 label。
        // 可见范围与行内 pill 同口径：仅好友／私密（我的组）／公开。
        var entryA11yParts: [String] = ["日记"]
        if let title = entry.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            entryA11yParts.append("标题：" + title)
        }
        if let author = entry.authorName, !author.isEmpty {
            entryA11yParts.append("作者：" + author)
        }
        if let created = entry.createdAt {
            entryA11yParts.append(searchDateString(ms: created, timeZone: entry.diaryTimeZone))
        }
        if entry.isFriendsOnly {
            entryA11yParts.append("仅好友")
        } else if entry.isPublic == true {
            entryA11yParts.append("公开")
        } else if isMineGroup {
            entryA11yParts.append("私密")
        } else {
            entryA11yParts.append("公开")
        }
        if !contentText.isEmpty {
            let summary = String(contentText.prefix(100))
            entryA11yParts.append("正文：" + summary + (contentText.count > 100 ? "…" : ""))
        }
        if let imageCount = entry.images?.count, imageCount > 0 {
            entryA11yParts.append("\(imageCount) 张图片")
        }
        if !tags.isEmpty {
            entryA11yParts.append(String(format: NSLocalizedString("tag.chip.accessibility_label", comment: ""), tags.joined(separator: "、")))
        }
        row.accessibilityLabel = entryA11yParts.joined(separator: "，")
        entryButtons.append(row)
        rowEntryIds.append(entryId)
        return row
    }

    /// 首图重试（卡片 cell feedRetryTapped 同款）：共享入口接管重载与显隐。
    @objc private func thumbRetryTapped(_ sender: BearyFeedRetryButton) {
        bearyFeedPerformRetry(sender)
    }

    /// 私密 pill：网页 .tl-pill.priv——12 semibold 蓝字、蓝 13% 底、圆角 11、
    /// padding 2.5/9、锁图标 12、gap 4。圆角注（2-3 注释与代码对齐）：
    /// 实测高约 19（默认字号下），圆角 11 已超半高 9.5，视觉近似 pill，
    /// 故代码保持 11、只改注释，不写 999。字号注：旧注释称 11.5pt 有误，代码实为 12pt
    /// （11.5＋2.5×2＝16.5 与实测约 19 也不符）；先前固定 12pt 是有意的偏离，规范并无
    /// 「8-3 豁免」背书（规范全文查无此条），现改为跟随系统字号（scaled）。
    private func makePrivatePill(friendsOnly: Bool = false, isPublic: Bool = false) -> UIView {
        let pill = UIView()
        pill.translatesAutoresizingMaskIntoConstraints = false
        // 2026-11-18：metaStack 是 .fill 分布，pill 只设抗压、不设贴紧时，
        // 默认贴紧度 250 低于日期 label（251），剩余宽度全灌进 pill、蓝底
        // 拉满整行（搜索页实证）。贴紧＋抗压均提到 required 后 pill 只取
        // 内容宽，剩余宽度由日期 label 吸掉（左对齐文字，视觉不变）。
        // 同款口径见 BlindBox pillLabel（2026-11-04）、Composer statusPill。
        pill.setContentHuggingPriority(.required, for: .horizontal)
        pill.setContentCompressionResistancePriority(.required, for: .horizontal)
        // G6 对比度修复（2026-11-21）：私密 pill 文字按规范值取色——
        // 私密深蓝字（浅 #0066CC／深 #0A84FF）＋蓝 13% 底；锁图标跟文字同色。
        // 仅好友墨字灰底不动；公开沿用蓝档（规范无搜索公开 pill 定义，不动）。
        let pillColors: (text: UIColor, bg: UIColor, icon: UIColor)
        if friendsOnly {
            pillColors = (BearyColors.ink, BearyColors.surface2, BearyColors.ink)
        } else if isPublic {
            pillColors = (BearyColors.blue, BearyColors.alpha(BearyColors.blue, 0.13), BearyColors.blue)
        } else {
            pillColors = (BearyColors.deepBlueText, BearyColors.alpha(BearyColors.blue, 0.13), BearyColors.deepBlueText)
        }
        pill.backgroundColor = pillColors.bg
        pill.layer.cornerRadius = 11
        pill.layer.masksToBounds = true
        // 黑白灰新标准：仅好友 pill 改墨字灰底（与编辑器 chip 同口径）。
        let lock = UIImageView(image: BearyIconImages.image(named: friendsOnly ? "icon_friends_lock" : (isPublic ? "icon_globe" : "icon_lock"), pointSize: 12))
        lock.translatesAutoresizingMaskIntoConstraints = false
        lock.tintColor = pillColors.icon
        lock.contentMode = .scaleAspectFit
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 12, weight: .semibold))
        label.adjustsFontForContentSizeCategory = true
        label.textColor = pillColors.text
        label.text = friendsOnly ? "仅好友" : (isPublic ? "公开" : "私密")
        pill.addSubview(lock)
        pill.addSubview(label)
        NSLayoutConstraint.activate([
            lock.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 9),
            lock.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
            lock.widthAnchor.constraint(equalToConstant: 12),
            lock.heightAnchor.constraint(equalToConstant: 12),
            label.leadingAnchor.constraint(equalTo: lock.trailingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -9),
            label.topAnchor.constraint(equalTo: pill.topAnchor, constant: 2.5),
            label.bottomAnchor.constraint(equalTo: pill.bottomAnchor, constant: -2.5),
        ])
        return pill
    }

    // MARK: - 行点按（只回调，容器接线）

    @objc private func userRowTapped(_ sender: UIButton) {
        for index in 0..<userButtons.count {
            if index < rowUsers.count && userButtons[index] == sender {
                // 补缺 P2-21：点按前比对拉黑表（渲染后新拉黑的竞态兜底）：命中则不行进主页，
                // 行即时摘掉并 toast，首渲染过滤与广播清行已覆盖常规路径。
                let user = rowUsers[index]
                if BearyBlockedStore.isBlockedAuthor(userId: user.id) {
                    if let userId = user.id { removeBlockedUserFromResults(userId: userId) }
                    BearyToast.show(in: view, message: "该用户已被拉黑")
                    return
                }
                // 导航节流 0.8s（与日记行共用导航时钟），防连点叠页。
                guard navigationThrottle.tryFire(interval: 0.8) else { return }
                // 点开结果行才记最终用词：本次搜索词即 lastQuery。
                recordRecentSearch(lastQuery)
                onOpenUserHandler(user)
                return
            }
        }
    }

    // MARK: - 好友第一期：搜索用户行紧凑版状态机（关注/回关模型）

    @objc private func handleFollowChangedNotification(_ note: Notification) {
        // 别处回关/取关后，当前结果行的状态缓存作废、按行重拉（不靠旧状态）。
        followStates = [:]
        followStateFailedIds = []
        refreshFollowButtons()
    }

    /// 审计：账号切换——清空搜索结果、关注态与私密行（mine 组随结果区同清），
    /// 不自动用旧关键词给新号重搜；在途搜索/翻页请求先取消、回包再凭 searchSeq
    /// 序号门控丢弃（切换期间在途请求不写回新号界面）。
    @objc private func handleUserChanged() {
        searchSeq += 1
        currentSearchTask?.cancel()
        currentSearchTask = nil
        resetSearchPagination()
        clearResultRows()
        lastRenderedData = nil
        lastRenderedQuery = nil
        lastResultQuery = nil
        lastResultRowKeys = []
        showingResults = false
        savedResultsOffsetY = nil
        showInitialState()
        // C-P1-6：切号后按新桶再读一次快照（框内有旧词时守卫会拦住，不错显）。
        loadLatestSearchSnapshot()
    }

    /// S5：关注状态只进排队，不立即发请求——可见行优先由
    /// requestFollowStatesForVisibleRows 排队头，空闲时按队头逐个发出；
    /// 已有状态 / 已在途 / 已排队的都不重复进队。
    /// r25-6：缓存键含当前账号 ID 与目标用户 ID——切号后旧账号的迟到回包
    /// 写不进新号缓存；在途请求拍账号＋鉴权代次，回包多门校验。
    private func loadFollowState(userId: Int) {
        let key = followStateKey(userId: userId)
        // 审计第 18 轮 ㉛：失败态不进队——失败只由明确重试清掉，
        // 排队/重排不再把失败行拉回骨架态。
        guard followStates[key] == nil,
              !followStateLoadingIds.contains(key),
              !followStateFailedIds.contains(key),
              !followStatePendingIds.contains(userId) else { return }
        followStatePendingIds.append(userId)
        pumpFollowStateQueue()
    }

    /// S5：按并发上限（3）从队头放行；行已被摘除（结果区失效）时不发请求，
    /// 直接跳过。代次校验在发出时捕获、回调里再验（见 fireFollowStateRequest）。
    private func pumpFollowStateQueue() {
        while followStateInFlightCount < followStateMaxConcurrent,
              let userId = followStatePendingIds.first {
            followStatePendingIds.removeFirst()
            guard followButtonsByUserId[userId] != nil else { continue }
            fireFollowStateRequest(userId: userId)
        }
    }

    private func fireFollowStateRequest(userId: Int) {
        guard let accountId = SessionManager.shared.currentUser?.id else { return }
        let key = "\(accountId):\(userId)"
        // 审计第 18 轮 ㉚：代次与标记同拍——回包按代次校验后再摘标记。
        let fireSeq = searchSeq
        followStateLoadingIds.insert(key)
        followStateLoadingSeq[key] = fireSeq
        followStateInFlightCount += 1
        // 审计第 18 轮 ㉛：发请求不再清失败标记——失败只由明确重试
        //（followButtonTapped 的「重试」）清掉，排队路径不再把失败行拉回骨架。
        if let button = followButtonsByUserId[userId] {
            applyFollowButtonState(button, userId: userId)
        }
        // 账号/搜索代次在发出时捕获：搜索已换批、已切号、行已摘除时，
        // 旧回包直接丢弃，不写 followStates、不碰按钮。
        // fetchFollowState 无取消句柄，在途请求只能靠这道守卫失效，
        // 待办则由 clearResultRows 直接清队（见该函数注释）。
        // r25-6：鉴权代次也拍一份——401 清态后旧回包同样丢弃；键含账号，
        // 旧账号回包的在途标记清掉也不影响新账号同用户的请求。
        let seq = fireSeq
        let epoch = BearyAPI.shared.authEpoch
        BearyAPI.shared.fetchFollowState(userId: userId) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                // 审计第 18 轮 ㉚：计数按请求恰好减一次；标记只摘同代的——
                // 旧回包到时若标记已属新代请求，只减本次计数的账，不动新标记。
                self.followStateInFlightCount = max(0, self.followStateInFlightCount - 1)
                if self.followStateLoadingSeq[key] == seq {
                    self.followStateLoadingIds.remove(key)
                    self.followStateLoadingSeq.removeValue(forKey: key)
                }
                guard seq == self.searchSeq,
                      accountId == SessionManager.shared.currentUser?.id,
                      epoch == BearyAPI.shared.authEpoch,
                      self.followButtonsByUserId[userId] != nil else {
                    self.pumpFollowStateQueue()
                    return
                }
                if case .success(let state) = result {
                    self.followStates[key] = BearyFollowState(response: state)
                    self.confirmedFollowStates[key] = BearyFollowState(response: state)
                    if let button = self.followButtonsByUserId[userId] {
                        self.applyFollowButtonState(button, userId: userId)
                    }
                } else {
                    // r29-10：读失败时状态保持缺失（不画成确定态），记失败，
                    // 按钮改画「重试」，点按重拉。
                    self.followStateFailedIds.insert(key)
                    if let button = self.followButtonsByUserId[userId] {
                        self.applyFollowButtonState(button, userId: userId)
                    }
                }
                self.pumpFollowStateQueue()
            }
        }
    }

    /// S5：可见行（+下一屏）的关注状态优先请求，其余排队等空闲。
    /// 渲染末尾与滚动中调用；布局未算时先 layoutIfNeeded 再量帧。
    /// 队头重排：可见+下一屏在前（按屏上从上到下），屏外在后；在途的不动。
    private func requestFollowStatesForVisibleRows() {
        guard !followButtonsByUserId.isEmpty else { return }
        scrollView.layoutIfNeeded()
        let visible = scrollView.bounds
        let ahead = visible.union(CGRect(x: visible.minX, y: visible.maxY, width: visible.width, height: visible.height))
        var ordered: [(frame: CGRect, id: Int)] = []
        for (userId, button) in followButtonsByUserId {
            guard followStates[followStateKey(userId: userId)] == nil,
                  !followStateLoadingIds.contains(followStateKey(userId: userId)),
                  !followStateFailedIds.contains(followStateKey(userId: userId)),
                  let row = button.superview else { continue }
            let frame = row.convert(row.bounds, to: scrollView)
            ordered.append((frame: frame, id: userId))
        }
        ordered.sort { a, b in
            let aAhead = ahead.intersects(a.frame)
            let bAhead = ahead.intersects(b.frame)
            if aAhead != bAhead { return aAhead }
            return a.frame.minY < b.frame.minY
        }
        followStatePendingIds = ordered.map { $0.id }
        // r11-11：记下本次重排时的偏移，供滚动节流判定用（渲染末尾
        // 的重排同样记，之后滚动不足一行不再重复测量）。
        lastFollowReorderOffsetY = scrollView.contentOffset.y
        pumpFollowStateQueue()
    }

    // MARK: - 搜索行内联 GIF（卡片同款）

    /// 内联 GIF 可见性全量刷新：布局落位后贴图＋按视口开关。渲染完成、
    /// 回页、详情返回时调（行宽此时已定，update 才能算出附件矩形）。
    private func refreshVisibleEntryGIFs() {
        guard !entryGIFRows.isEmpty else { return }
        scrollView.layoutIfNeeded()
        updateVisibleEntryGIFs()
    }

    /// 内联 GIF 可见性轻量刷新（滚动时调，不触发布局）：视口内的行
    /// update 贴图＋开播（update 按文本／宽度签名短路，未变不重算；
    /// 离屏行的 GIF 不加载、不解帧），滚出视口的行停在首帧。
    /// 只播可见行、离开即停，不让搜索长列表一直烧电。
    private func updateVisibleEntryGIFs() {
        guard !entryGIFRows.isEmpty else { return }
        let visible = scrollView.bounds
        for holder in entryGIFRows {
            guard let row = holder.row, row.superview != nil else { continue }
            let isVisible = visible.intersects(row.convert(row.bounds, to: scrollView))
            if isVisible {
                holder.body.update()
                holder.title.update()
                holder.body.setVisible(true)
                holder.title.setVisible(true)
            } else {
                holder.body.setVisible(false)
                holder.title.setVisible(false)
            }
        }
    }

    /// 全部停播（切 tab／详情盖住时调）：覆盖层切首帧，回来由
    /// refreshVisibleEntryGIFs 按视口重开。
    private func stopAllEntryGIFs() {
        for holder in entryGIFRows {
            holder.body.setVisible(false)
            holder.title.setVisible(false)
        }
    }

    /// 复用重渲后剪掉已离栈的行：覆盖层清掉（停播、摘图层），登记摘掉；
    /// 复用命中的行保留，覆盖层随行继续用。
    private func pruneDetachedEntryGIFRows() {
        entryGIFRows.removeAll { holder in
            guard let row = holder.row, row.superview != nil else {
                holder.body.clear()
                holder.title.clear()
                return true
            }
            return false
        }
    }

    private func refreshFollowButtons() {
        for (button, userId) in followButtonUserIds {
            applyFollowButtonState(button, userId: userId)
            if followStates[followStateKey(userId: userId)] == nil {
                loadFollowState(userId: userId)
            }
        }
    }

    /// r29-10：骨架态定高——按钮无文案时无内在高度，按当前字号行高＋上下
    /// 内边距算高，下限 28（与建行时的 height >= 28 同值），骨架与确认态
    /// 之间不跳高；字号档变了重算（见 traitCollectionDidChange）。
    private func setFollowButtonSkeletonHeight(_ button: UIButton, userId: Int, show: Bool) {
        guard show else {
            if let constraint = followButtonSkeletonHeightConstraints[userId] {
                constraint.isActive = false
                followButtonSkeletonHeightConstraints[userId] = nil
            }
            return
        }
        let font = button.titleLabel?.font ?? BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 13, weight: .semibold))
        let height = max(28, ceil(font.lineHeight) + button.contentEdgeInsets.top + button.contentEdgeInsets.bottom)
        if let constraint = followButtonSkeletonHeightConstraints[userId],
           constraint.firstItem as? UIButton == button {
            constraint.constant = height
        } else {
            // 旧约束属于已摘除的行（复用重渲丢行时不同步清表，见
            // syncResultRowsReuse；宽约束字典同款），丢弃旧约束、按新按钮重建。
            followButtonSkeletonHeightConstraints[userId]?.isActive = false
            let constraint = button.heightAnchor.constraint(equalToConstant: height)
            constraint.isActive = true
            followButtonSkeletonHeightConstraints[userId] = constraint
        }
    }

    private func applyFollowButtonState(_ button: UIButton, userId: Int) {
        // 开发者模式关注态速切（仅内存，只改渲染；点按已禁，见 followButtonTapped）。
        // 有覆盖时直接取覆盖态（恒已知，不走未知态骨架）；无覆盖时走主线 r29-10 逻辑。
        let stateKey = followStateKey(userId: userId)
        let resolvedState = BearyFollowButton.devOverrideState() ?? followStates[stateKey]
        guard let state = resolvedState else {
            // r29-10：未知态不再画成可点「关注」——读失败画「重试」（可点重拉），
            // 其余画与按钮同宽同形的灰色圆角骨架块（静态，无转圈、无文字），
            // 按钮 disabled，不弹 toast、不发关注请求。
            setFollowButtonSkeletonHeight(button, userId: userId, show: !followStateFailedIds.contains(stateKey))
            if followStateFailedIds.contains(stateKey) {
                button.backgroundColor = .clear
                button.setImage(nil, for: .normal)
                button.setTitle("重试", for: .normal)
                button.accessibilityLabel = "关注状态加载失败，点按重试"
                button.isEnabled = true
                button.isAccessibilityElement = true
                button.alpha = 1
            } else {
                button.backgroundColor = BearyColors.line
                button.setImage(nil, for: .normal)
                button.setTitle(nil, for: .normal)
                button.accessibilityLabel = nil
                button.isEnabled = false
                button.isAccessibilityElement = false
                button.alpha = 1
            }
            // r13-4：骨架态关注钮不可点，行上不同步关注操作；失败态同步“重试”。
            syncFollowAccessibilityAction(for: button, actionName: followStateFailedIds.contains(stateKey) ? "重试" : nil)
            return
        }
        setFollowButtonSkeletonHeight(button, userId: userId, show: false)
        button.backgroundColor = .clear
        button.isAccessibilityElement = true
        let config = BearyFollowButton.config(for: state, iconStyle: .search)
        button.setImage(config.imageName.flatMap { BearyIconImages.image(named: $0, pointSize: 13) }, for: .normal)
        button.setTitle(config.title, for: .normal)
        button.accessibilityLabel = config.accessibilityLabel
        button.isEnabled = true
        button.alpha = 1
        // r13-4：关注操作名与钮状态同口径同步（关注／取消关注／回关）。
        let followActionName: String
        switch state {
        case .none: followActionName = "关注"
        case .following, .mutual: followActionName = "取消关注"
        case .followedBy: followActionName = "回关"
        }
        syncFollowAccessibilityAction(for: button, actionName: followActionName)
    }

    /// r13-4：行上“关注”自定义无障碍操作。
    /// 父行是 UIButton、读屏时独占焦点，行内关注钮不可达；行保留“进入主页”
    /// 主操作（点按行），关注走自定义操作（VoiceOver 操作转子），与关注钮
    /// 状态同口径同步；只改无障碍结构，不改视觉与触摸。
    private func syncFollowAccessibilityAction(for button: UIButton, actionName: String?) {
        guard let row = button.superview as? UIButton else { return }
        guard let actionName = actionName else {
            row.accessibilityCustomActions = nil
            return
        }
        row.accessibilityCustomActions = [UIAccessibilityCustomAction(name: actionName) { [weak self, weak button] _ in
            guard let self = self, let button = button, button.isEnabled else { return false }
            self.followButtonTapped(button)
            return true
        }]
    }

    @objc private func followButtonTapped(_ sender: UIButton) {
        guard let userId = followButtonUserIds[sender] else { return }
        // 开发者模式预览态：只改显示，点按不发关注 / 取关请求。
        if BearyDevPreviewState.followStateOverride != nil {
            BearyToast.show(in: view, message: "预览态，关注操作已禁用")
            return
        }
        let stateKey = followStateKey(userId: userId)
        guard let state = followStates[stateKey] else {
            if followStateFailedIds.contains(stateKey) {
                // r29-10：失败态点「重试」直接重拉，不弹 toast；
                // 重拉即回到骨架态。
                followStateFailedIds.remove(stateKey)
                loadFollowState(userId: userId)
                applyFollowButtonState(sender, userId: userId)
            } else {
                // 骨架态按钮已 disabled，此处只作兜底：静默重拉，不弹 toast、
                // 不发关注请求。
                loadFollowState(userId: userId)
            }
            return
        }
        switch state {
        case .none, .followedBy:
            // 按钮普查（#672 同款口径）：点按瞬间即显最终态，服务端只确认；
            // 快连点按最后一次点按的态显示，过期在途回包直接丢弃。
            // r25-6：关注操作回包同样拍账号＋代次，切号后旧回包不写新号缓存。
            let wasFollowedBy = state == .followedBy
            let target: BearyFollowState = wasFollowedBy ? .mutual : .following
            let stateKey = followStateKey(userId: userId)
            let requestAccountId = SessionManager.shared.currentUser?.id
            let requestEpoch = BearyAPI.shared.authEpoch
            followActionSeqByUserId[userId, default: 0] += 1
            let requestSeq = followActionSeqByUserId[userId] ?? 0
            followStates[stateKey] = target
            if let button = followButtonsByUserId[userId] {
                applyFollowButtonState(button, userId: userId)
            }
            BearyAPI.shared.followFriend(userId: userId) { [weak self] result in
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    guard requestSeq == self.followActionSeqByUserId[userId],
                          requestAccountId == SessionManager.shared.currentUser?.id,
                          requestEpoch == BearyAPI.shared.authEpoch else { return }
                    switch result {
                    case .success:
                        self.confirmedFollowStates[stateKey] = target
                        if wasFollowedBy {
                            // B2：回关确认带上对方 id——通知页只更新此人卡片。
                            BearyFriends.clearDiaryCachesAndNotify(userId: userId)
                        }
                    case .failure:
                        // 失败回滚到最后确认态（不是点按前的中间态），再走拒绝动效。
                        self.followStates[stateKey] = self.confirmedFollowStates[stateKey] ?? state
                        if let button = self.followButtonsByUserId[userId] {
                            self.applyFollowButtonState(button, userId: userId)
                            self.playFollowDenyShake(on: button)
                        }
                        BearyToast.show(in: self.view, message: state == .followedBy ? "回关失败，请重试" : "关注失败，请重试")
                    }
                }
            }
        case .following, .mutual:
            // 行内取关走二次确认（与好友列表页 ⋯ 菜单取关同口径，静默解除）；
            // 确认取关的瞬间即显最终态，服务端只确认，失败回滚＋拒绝动效。
            BearyFriends.confirmUnfollowAlert(from: self, displayName: "", mutual: state == .mutual) { [weak self] in
                guard let self = self else { return }
                let target: BearyFollowState = state == .mutual ? .followedBy : .none
                // r25-6：取关操作回包同样拍账号＋代次，切号后旧回包不写新号缓存。
                let stateKey = self.followStateKey(userId: userId)
                let requestAccountId = SessionManager.shared.currentUser?.id
                let requestEpoch = BearyAPI.shared.authEpoch
                self.followActionSeqByUserId[userId, default: 0] += 1
                let requestSeq = self.followActionSeqByUserId[userId] ?? 0
                self.followStates[stateKey] = target
                if let button = self.followButtonsByUserId[userId] {
                    self.applyFollowButtonState(button, userId: userId)
                }
                BearyAPI.shared.unfollowFriend(userId: userId) { [weak self] result in
                    DispatchQueue.main.async {
                        guard let self = self else { return }
                        guard requestSeq == self.followActionSeqByUserId[userId],
                              requestAccountId == SessionManager.shared.currentUser?.id,
                              requestEpoch == BearyAPI.shared.authEpoch else { return }
                        switch result {
                        case .success:
                            self.confirmedFollowStates[stateKey] = target
                            // B2：取关确认带上对方 id——通知页只更新此人卡片。
                            BearyFriends.clearDiaryCachesAndNotify(userId: userId)
                        case .failure:
                            self.followStates[stateKey] = self.confirmedFollowStates[stateKey] ?? state
                            if let button = self.followButtonsByUserId[userId] {
                                self.applyFollowButtonState(button, userId: userId)
                                self.playFollowDenyShake(on: button)
                            }
                            BearyToast.show(in: self.view, message: "取消关注失败，请重试")
                        }
                    }
                }
            }
        }
    }

    /// 搜索关注钮定宽（#672 同款口径）：四态最宽钉宽度约束，态变不顶名字行；
    /// 字号档变了重算（与个人页 followButtonMeasuredCategory 同款）。
    private func applyFollowButtonFixedWidth(_ button: UIButton) {
        guard let userId = followButtonUserIds[button] else { return }
        let font = button.titleLabel?.font ?? BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 13, weight: .semibold))
        // r29-10：失败态「重试」同钉宽度，态变不顶名字行、不闪没；
        // 骨架态无文案，与按钮同宽（定宽约束不变）。
        let maxWidth = BearyFollowButton.fixedWidth(for: button, font: font, pointSize: 13, iconStyle: .search, extraTitles: [NSLocalizedString("common.retry", comment: "")])
        if let constraint = followButtonWidthConstraints[userId] {
            constraint.constant = maxWidth
        } else {
            let constraint = button.widthAnchor.constraint(equalToConstant: maxWidth)
            constraint.isActive = true
            followButtonWidthConstraints[userId] = constraint
        }
        followButtonMeasuredCategory = traitCollection.preferredContentSizeCategory
    }

    /// 搜索关注钮拒绝动效（个人页 playFollowDenyShake 同款：摇头＋warning 震动＋拒绝音效，toast 由调用方发；
    /// 减动效时只跳过视觉抖动，震动与音效照常给）。
    private func playFollowDenyShake(on button: UIButton) {
        BearyIconMotion.playDenyShake(on: button, key: "bearySearchFollowDenyShake")
    }

    /// 行点按取整条 Entry：公开组／我的组按 id 查（与 applyEditedEntry 同口径）；
    /// 行已不在结果里时返回 nil（调用方不跳页）。
    private func entryForRowId(_ entryId: String) -> Entry? {
        guard let data = lastRenderedData else { return nil }
        return data.entries?.first(where: { $0.id == entryId })
            ?? data.mine?.first(where: { $0.id == entryId })
    }

    @objc private func entryRowTapped(_ sender: UIButton) {
        for index in 0..<entryButtons.count {
            if index < rowEntryIds.count && entryButtons[index] == sender {
                // 导航节流 0.8s（广场同款），防连点叠页。
                guard navigationThrottle.tryFire(interval: 0.8) else { return }
                // iCity §12：搜索结果点按记 search_click（只记 id，不记查询词；失败静默）。
                let entryId = rowEntryIds[index]
                BearyAPI.shared.sendEvent(eventType: "search_click", targetId: entryId)
                // 点开结果行才记最终用词：本次搜索词即 lastQuery。
                recordRecentSearch(lastQuery)
                // 缓存优先：行里已有整条 Entry，直接传 Entry 即时开页，
                // 不再只传 id 走 fetch-first；行已不在结果里时不跳页。
                if let entry = entryForRowId(entryId) {
                    onOpenEntryHandler(entry)
                }
                return
            }
        }
    }

    @objc private func searchTagChipTapped(_ sender: UIButton) {
        guard let title = sender.title(for: .normal) else { return }
        let tag = title.hasPrefix("#") ? String(title.dropFirst()) : title
        onOpenTag?(tag)
    }

    // MARK: - 文本工具

    /// 网页 hlKw 同口径：大小写不敏感、不重叠匹配，命中段橙底 mark。
    /// 网页 mark 样式：橙 24% 底、圆角 3、左右 padding 1；NSAttributedString 的
    /// .backgroundColor 画不出圆角，故命中段改记自定义属性，由
    /// BearyRoundedMarkLabel 在 drawText 里按段画圆角 3 底（见文件末尾）。
    private func highlightedText(_ text: String, query: String, font: UIFont, color: UIColor, lineHeightMultiple: CGFloat = 0, lineBreakMode: NSLineBreakMode = .byWordWrapping) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = lineBreakMode
        if lineHeightMultiple > 0 {
            paragraph.lineHeightMultiple = lineHeightMultiple
        }
        let baseAttributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraph,
        ]
        let result = NSMutableAttributedString(string: text, attributes: baseAttributes)
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedQuery.isEmpty || text.isEmpty {
            return result
        }
        let markAttributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraph,
            BearyRoundedMarkLabel.markColorKey: BearyColors.orange.withAlphaComponent(0.24),
        ]
        var searchStart = text.startIndex
        while searchStart < text.endIndex {
            guard let range = text.range(of: trimmedQuery, options: [.caseInsensitive], range: searchStart..<text.endIndex) else {
                break
            }
            let nsRange = NSRange(range, in: text)
            result.setAttributes(markAttributes, range: nsRange)
            searchStart = range.upperBound
        }
        return result
    }

    /// 正文/标题：先走卡片同款 mood 渲染（[mood:]/[gif:] 记号转附件），
    /// 再叠加搜索词高亮。命中在渲染后的串上按字符找——附件在串里占 1 格
    /// U+FFFC，命中词不可能含它，命中区不会盖到附件上；两层不互相顶掉。
    private func highlightedMoodText(_ text: String, query: String, font: UIFont, color: UIColor, lineHeightMultiple: CGFloat = 0, lineBreakMode: NSLineBreakMode = .byWordWrapping, gifImageKeys: [String]? = nil) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = lineBreakMode
        if lineHeightMultiple > 0 {
            paragraph.lineHeightMultiple = lineHeightMultiple
        }
        let base = BearyText.inlineAttributedText(from: text, font: font, color: color, paragraphStyle: paragraph, dark: traitCollection.userInterfaceStyle == .dark, gifImageKeys: gifImageKeys)
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty, !text.isEmpty else { return base }
        let result = NSMutableAttributedString(attributedString: base)
        let markAttributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraph,
            BearyRoundedMarkLabel.markColorKey: BearyColors.orange.withAlphaComponent(0.24),
        ]
        let plain = result.string
        var searchStart = plain.startIndex
        while searchStart < plain.endIndex {
            guard let range = plain.range(of: trimmedQuery, options: [.caseInsensitive], range: searchStart..<plain.endIndex) else {
                break
            }
            result.setAttributes(markAttributes, range: NSRange(range, in: plain))
            searchStart = range.upperBound
        }
        return result
    }

    /// 网页正文展示口径：连续空白折成单个空格后再渲染。
    private func collapsedWhitespace(_ text: String) -> String {
        let parts = text.components(separatedBy: CharacterSet.whitespacesAndNewlines).filter({ !$0.isEmpty })
        return parts.joined(separator: " ")
    }

    /// 搜索结果日记行日期（2026-11-30 Li 定，广场外一律绝对）：一律“/”绝对日期（同年只写月日，
    /// 跨年带年；月日顺序跟地区走），不带时分。见 BearyVisibilityText.diaryAbsoluteTimeString。
    /// 日记时区（2026-11-21 v20 §二）：绝对日期按篇时区显示。
    private func searchDateString(ms: Int, timeZone: TimeZone) -> String {
        BearyVisibilityText.diaryAbsoluteTimeString(publishedAtMs: ms, timeZone: timeZone) ?? BearyDiaryCardCell.feedTimeString(ms: ms, timeZone: timeZone)
    }

    /// 网页用户行名字回退口径：display_name || ('@' + handle) || 'beary 用户'。
    private func userDisplayName(user: SearchUser) -> String {
        if let display = user.displayName, !display.isEmpty {
            return display
        }
        if let handle = user.handle, !handle.isEmpty {
            return "@" + handle
        }
        return NSLocalizedString("emote.posters.fallback_display_name", comment: "")
    }
}

// MARK: - 图片失败重试槽位（日记首图用；用户头像已改走 BearyAvatarView）
//
// 首图加载与重试已走共享 bearyFeedLoadImage／bearyFeedPerformRetry
// （BearyDiaryCardCell.swift 的 BearyFeedRetryButton），本页不再自带
// BearySearchImageRetry 小类与 imageRetryHolders 表；重试态（目标图／URL／
// BlurUp 标志）存在重试钮自身上，随行摘除而丢弃。形态（用户定）不变：
// 纯图标 icon_refresh 24pt，无背景无描边，ink 色，44×44 居中压图；
// 仅失败态亮重试图标，点它重新加载，成功后图标消失。
// 代次守卫不需要：load 只在建行与点重试时调，两次调用严格串行（重试钮只在
// 失败后才可见、在途时不可点）；bearySetImage／bearySetImageWithBlurUp 自身
// 已有同 URL 守卫（在途重配直接返回）、换图取消旧任务、取消回调不进 onFailure、
// 回包按当前 URL 比对丢弃——旧类的 generation 挡不住任何共享层已挡住的情况。
// blurUp: true 与 #2183（图片去转圈）改走 BlurUp 后的 load() 同口径。

/// 搜索行内联 GIF 覆盖层持有者（卡片同款，标题＋正文各一）：行弱引用，
/// 行离栈／释放后由 pruneDetachedEntryGIFRows 剪掉。
private final class BearySearchEntryGIFRow {

    weak var row: UIButton?
    let body = BearyInlineGIFOverlay()
    let title = BearyInlineGIFOverlay()

    init(row: UIButton) {
        self.row = row
    }
}

// MARK: - 圆角 mark label（网页 mark 圆角 3 的原生等价）
//
// NSAttributedString 的 .backgroundColor 是直角底，画不出圆角；本 label 在
// drawText 前用 CoreText 对 attributedText 做一次同字体/同段落样式的排版，
// 对带 markColorKey 属性的 run 逐段画圆角 3 填充（左右各扩 1px，
// 对应网页 mark padding 0 1px），再由 super 画文字。
// 约束与取舍：排版宽度取 drawText 的 rect，与 UILabel 自身布局同宽；
// 只画落入 rect 前 numberOfLines 行内的片段（截断行外的命中不画，
// 与 UILabel 截断后不可见一致）；单行截断尾部的省略号区若恰有命中，
// 底色可能盖到省略号上——属极少数长文本尾部命中，接受该偏差。

private final class BearyRoundedMarkLabel: UILabel {

    static let markColorKey = NSAttributedString.Key("BearyRoundedMarkColor")

    override func drawText(in rect: CGRect) {
        guard let attributed = attributedText else {
            super.drawText(in: rect)
            return
        }
        var hasMark = false
        attributed.enumerateAttribute(Self.markColorKey, in: NSRange(location: 0, length: attributed.length), options: []) { value, _, stop in
            if value != nil {
                hasMark = true
                stop.pointee = true
            }
        }
        if !hasMark {
            super.drawText(in: rect)
            return
        }
        let framesetter = CTFramesetterCreateWithAttributedString(attributed)
        let path = CGPath(rect: rect, transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRangeMake(0, 0), path, nil)
        guard let lines = CTFrameGetLines(frame) as? [CTLine] else {
            super.drawText(in: rect)
            return
        }
        let maxLines = numberOfLines == 0 ? lines.count : min(numberOfLines, lines.count)
        var origins = [CGPoint](repeating: CGPoint.zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRangeMake(0, 0), &origins)
        for lineIndex in 0..<maxLines {
            let line = lines[lineIndex]
            let origin = origins[lineIndex]
            guard let runs = CTLineGetGlyphRuns(line) as? [CTRun] else {
                continue
            }
            for run in runs {
                let rawAttributes = CTRunGetAttributes(run) as NSDictionary
                guard let markColor = rawAttributes[Self.markColorKey.rawValue] as? UIColor else {
                    continue
                }
                let runRange = CTRunGetStringRange(run)
                let offset = CTLineGetOffsetForStringIndex(line, runRange.location, nil)
                var ascent: CGFloat = 0
                var descent: CGFloat = 0
                let runWidth = CTRunGetTypographicBounds(run, CFRangeMake(0, 0), &ascent, &descent, nil)
                if runWidth <= 0 {
                    continue
                }
                // CoreText 坐标 y 向上、原点在 path 底部；UIKit 坐标 y 向下。
                let runTop = origin.y + ascent
                var runRect = CGRect(
                    x: rect.minX + origin.x + offset,
                    y: rect.minY + rect.height - runTop,
                    width: runWidth,
                    height: ascent + descent
                )
                if runRect.maxY < rect.minY || runRect.minY > rect.maxY {
                    continue
                }
                runRect = runRect.insetBy(dx: -1, dy: 0)
                markColor.setFill()
                UIBezierPath(roundedRect: runRect, cornerRadius: 3).fill()
            }
        }
        super.drawText(in: rect)
    }
}

// MARK: - C-P1-6：搜索首屏磁盘快照（套 BearyFeedCache 模式）

/// C-P1-6 单旗灰度：UserDefaults 缺省 true；关掉即搜索不读不写快照、
/// 回收站不亮离线标注。无远控通道，先以本地开关占位。
enum BearySnapshotFlags {
    static var isDiskSnapshotEnabled: Bool {
        if let value = UserDefaults.standard.object(forKey: "beary.v2.c-p1-6.enabled") as? Bool {
            return value
        }
        return true
    }
}

/// 搜索首屏磁盘快照：只存最近 historyLimit 条查询的首屏结果（新在前、
/// 同词去重），每条 query + users≤8 + entries≤20 + mine≤20 + savedAt。
/// 桶按账号隔离（复用 BearyFeedCache.bucket 规则：userId / "guest"）；
/// 退出时由 SessionManager.purgeLocalSnapshots 同清。
/// 只存服务端成功回包的首屏（断网本地 FTS 结果不存，下次冷启可重算）。
enum BearySearchCache {
    static let historyLimit = 3
    static let usersLimit = 8
    static let entriesLimit = 20
    static let mineLimit = 20

    private static let filePrefix = "beary_search_cache_"
    private static let ioQueue = DispatchQueue(label: "beary.searchCache.io", qos: .utility)

    struct Snapshot: Codable {
        var query: String
        var savedAt: TimeInterval
        var users: [SearchUser]
        var entries: [Entry]
        var mine: [Entry]
    }

    private static func fileURL(bucket: String) -> URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        return base.appendingPathComponent("\(filePrefix)\(bucket).json")
    }

    /// 代次屏障（同 BearyFeedCache 审计 22 项口径）：purge 同步推进代次、
    /// 删除进 ioQueue；purge 前排队的写在执行时因代次已变被弃写，不再
    /// 重新创建刚删除的旧账号缓存。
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

    private static func readHistory(bucket: String) -> [Snapshot] {
        guard let url = fileURL(bucket: bucket), let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return (try? decoder.decode([Snapshot].self, from: data)) ?? []
    }

    private static func writeHistory(bucket: String, history: [Snapshot]) {
        guard let url = fileURL(bucket: bucket) else { return }
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        guard let data = try? encoder.encode(history) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    /// 读最近历史（新在前）；无文件/损坏返回 []。读盘 + 解码在缓存 IO
    /// 队列，回包到主线程；桶已换时旧回包由调用方 searchSeq 守卫丢弃。
    static func load(bucket: String, completion: @escaping ([Snapshot]) -> Void) {
        let capturedGeneration = generation(for: bucket)
        ioQueue.async {
            let history = readHistory(bucket: bucket)
            let result = capturedGeneration == generation(for: bucket) ? history : []
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// 存一条查询的首屏结果：同词去重、新在前、截断到 historyLimit 条。
    /// 各组截到首屏页宽（用户组 8、日记组 20，与 updateSearchPagination
    /// 的页宽一致）；写盘异步进行，调用方先应用界面、不等写盘。
    static func save(bucket: String?, query: String, result: SearchResult) {
        guard let bucket = bucket, !bucket.isEmpty, !query.isEmpty else { return }
        let snap = Snapshot(
            query: query,
            savedAt: Date().timeIntervalSince1970,
            users: Array((result.users ?? []).prefix(usersLimit)),
            entries: Array((result.entries ?? []).prefix(entriesLimit)),
            mine: Array((result.mine ?? []).prefix(mineLimit))
        )
        let capturedGeneration = generation(for: bucket)
        ioQueue.async {
            guard capturedGeneration == generation(for: bucket) else { return }
            var history = readHistory(bucket: bucket).filter { $0.query != query }
            history.insert(snap, at: 0)
            writeHistory(bucket: bucket, history: Array(history.prefix(historyLimit)))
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
