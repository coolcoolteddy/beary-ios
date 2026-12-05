import UIKit

// ===== beary 原生列表页（广场）=====
// 一张 UITableView：单 section 广场流（iCity：最近公开模块已删，主列表按 published_at 排序）。
// 约束：部署目标 iOS 15.0、Swift 5.0——只用闭包回调，不用 async/await，
// 不用 if-let 简写；UIKit 纯代码布局；Entry 字段全部 optional，取值一律 ?? 兜底。
// 对齐口径（对照 ~/workspace/teddy_site/beary.html 的 renderPublic）：
// 卡片左列头像 40 + 右列内容，padding 22/20/14、底线 2px 全宽；
// 名 16.5 粗体、时间 14 灰、正文 15 行高 1.6；时间一律 M月d日 H:mm（小时不补零）；
// 图片条 216 高按宽高比定宽、圆角 12、间距 8、横向滚动；正文超 300 字且实测超 6 行才折叠在 6 行处。
// 颜色只用 BearyColors；不新增玻璃效果；不碰草稿逻辑与通知角标数据。

/// 110 扫查：首页表专用滚动视图。首页表 delaysContentTouches=false
/// （按钮按下立即响应）时，从卡片点赞/收藏等小按钮上起滑同样滑不动——
/// 系统默认 touchesShouldCancel 对 UIControl 返回 false（个人页照片墙
/// 同款，见 BearyProfileTableView；首页旧注释“canCancel 可取消按钮跟踪”
/// 只对非 UIControl 成立，对按钮不成立）。本子类一律返回 true：拖动
/// 即取消按钮跟踪并滚动，点按不动仍正常触发；cell 本身不是 UIControl，
/// 卡片点按/行选中不受影响。只改本页表。
final class BearyFeedTableView: UITableView {
    override func touchesShouldCancel(in view: UIView) -> Bool {
        return true
    }
}

class BearyFeedViewController: UIViewController {

    /// 点卡片或点图片条都走它，传整条 Entry。
    var onEntrySelected: ((Entry) -> Void)?

    /// 点头像或作者名：打开作者主页（传作者 id）。
    var onOpenUser: ((Int) -> Void)?

    /// 卡片标签点按：打开标签聚合页（容器接线，见 SceneDelegate.presentTagPage）。
    /// 本页是根容器直属子页、无 UINavigationController，旧 openTagPage 的
    /// navigationController?.push 是静默空操作、广场点标签根本打不开。
    var onOpenTag: ((String) -> Void)?

    /// 未登录点赞/收藏时转发（详情页同款接线：SceneDelegate 可接登录占位）。
    var onRequireLogin: (() -> Void)?
    /// 盲盒流程页的 EdgeDismiss 强持有（transitioningDelegate 弱引用）。
    private var blindBoxEdgeDismiss: BearyEdgeDismissController?

    /// 引用卡点按：走 gotoEntry 等价（容器接线：按 id 进详情/作者主页定位，先校验再放行）。
    /// gone/locked 卡不触发；私密卡经容器显占位。
    var onQuoteEntrySelected: ((String) -> Void)?

    /// 赞过/收藏页签取消时摘卡：容器接线（总协调收尾），本文件只通知。
    /// 参数：条目 id、是否取消了点赞、是否取消了收藏。
    var onInteractionRemoved: ((String, Bool, Bool) -> Void)?

    /// C6 卡片上下文菜单编辑/删除：容器接线到编辑器与删除确认流程
    /// （与时间线 onEditEntry/onDeleteEntry 同口径，本文件只通知）。
    var onEditEntry: ((Entry) -> Void)?
    var onDeleteEntry: ((Entry) -> Void)?

    private let pageLimit = 20

    /// 秒加载（feedfast）：首屏量收小到 12（原 20）。分页量不变（下一页仍 20，
    /// 游标式 before/before_id 与量无关）；首屏 12 行 + 距末 3 行预取，
    /// 首屏 cell 构建与服务端返回量同步缩小。末页判定同步改按首屏量
    /// （首拉回包 <12 即立标），与旧“<20 立标”同口径。
    private let firstPageLimit = 12

    /// 上次首拉窗口的 id 序列（仅首屏窗口，不含分页续拉的尾部）。
    /// diff 时只有这个窗口里消失的 id 才判删——尾部行不在本次回包里，
    /// 不能凭“不在 fresh 里”就删，否则分页已加载的尾部会被误杀。
    private var firstPageIds: [String] = []

    /// 当前内存列表所属的缓存桶（用户 id 或 "guest"）；切账号/游客切换时
    /// 换桶，旧桶内容绝不渲染给新身份（见 handleFeedUserChanged）。
    private var feedCacheOwnerKey: String?

    /// 账号隔离：冷启动首帧因身份未确认跳过加载的标记（见 loadCachedFeedOrRefresh）；
    /// 任何一次真实加载（本函数放行、refreshAllInternal）即清掉；容器凭它在
    /// /me 回包后补调首帧。须为 internal（SceneDelegate 读它）。
    var identityPendingFirstLoad = false

    // MARK: - 广场流状态

    /// 原始拉取结果；展示时再按最近公开模块去重。
    private var plazaRaw: [Entry] = []
    private var plazaHasMore = true
    /// G22：服务端广场接口无 hasMore/total 字段，末页 <20 即立标，不再空发一页；
    /// 首拉/重拉时复位。表尾不再出文字行（网页 moreBtnHtml 无更多时返回空串）。
    private var plazaReachedEnd = false
    private var plazaLoading = false
    /// 112 分段去重：首拉在途标记（与 plazaLoading 区分——分页下一页也置
    /// plazaLoading，刷新节流只认首拉在途）。首拉在途时 refreshAllInternal
    /// 直接跳过（不 bump 代际、不动模型），在途回包自会经 maybeEndRefreshing
    /// 结束下拉头并更新模型；代际丢弃分支不动标记（新请求完成时清）。
    private var plazaFirstPageInFlight = false
    /// 审计 14-1：分页游标取服务端原始页末条——满页全被客户端过滤时游标
    /// 仍推进，不再取过滤后列表末条（否则同一页反复请求）。与段槽同行，
    /// 绝不跨段复用；列表清空／首拉 diff 换头窗时清掉，回落可见末条推导。
    private var plazaNextPageBefore: Int?
    private var plazaNextPageBeforeId: String?
    /// 112：登录翻转刷新的一次性绕过去重——旧身份在途首拉绝不能吞掉
    /// 新身份的刷新（否则切号后会停留在旧身份数据上，直到下次重拉）。
    /// 由 handlePageEnter 登录翻转分支置位，refreshAllInternal 消费一次。
    private var refreshAllBypassInFlight = false
    /// 自定义下拉刷新（消息页同款，统一手感批）：指示与触发见 updateCustomPullIndicator / beginCustomPullRefresh。
    private var isCustomPullRefreshing: Bool { pullRefreshController.isRefreshing }
    /// 自定义下拉刷新接线共享件：四页 begin／endCustomPullRefresh 的同形骨架（见 CustomPullRefreshController）。
    private lazy var pullRefreshController = CustomPullRefreshController(endBehavior: .holdThroughRetract)
    private var pullEngageTranslation: CGFloat?
    private var plazaError = false
    /// 快照展示态：当前列表来自磁盘快照、尚未经网络首拉/增量成功确认。
    /// 冷启动先显快照、静默刷新失败时凭此亮失败条（否则用户看不出内容是旧的）；
    /// 网络首拉/增量成功、切段后清掉。
    private var plazaShowingSnapshot = false
    /// since 补拉缺口态：hasGap 回包后置位，游标钉在缺口前的旧表头
    /// （plazaGapCursor），重试/再刷新仍从它起拉、不越过缺口；无缺口
    /// 成功或全量首拉后清掉。随切段槽走，不跨段复用。
    private var plazaHasGap = false
    private var plazaGapCursor: (key: Int, id: String)?
    /// F2：限时到期 live 复核——广场/关注列表的 1 秒 tick（时间线 sweep
    /// 同款）；进页起表、离页停表，到期即摘行。
    private var limitedExpiryTimer: Timer?
    /// 首页定时刷新（2026-12-04 Li 定）：前台每 60 秒 since 拉一次新日记；
    /// 进页起表、离页／切后台停表，回来重开即拉一次；不做常驻后台任务。
    private var homePollTimer: Timer?
    /// 定时刷新间隔：60 秒，与私信 60 秒轮询同频。
    private let homePollInterval: TimeInterval = 60
    /// “在顶部”判定：相对位移 ≤600pt 即顶部，与后台 revalidate 的深处口径同值。
    private let homeDeepScrollThreshold: CGFloat = 600
    /// 新内容 pill 顶部约束：跟失败条同口径，顶栏显隐时在 applyHeaderTopInset 里重算。
    private var newContentPillTopConstraint: NSLayoutConstraint?
    /// 切段缓存（Li 2026-11-02 定：切段直接显缓存，不重拉；刷新走下拉）：
    /// 每段各存一份内存列表与分页态；plazaRaw 与分页变量恒为“当前段”的
    /// live 镜像，切段时先把 live 写回出段槽、再把入段槽读回 live。
    /// #626 的混段顾虑由槽位隔离解决：firstPageIds／末条游标／hasMore／
    /// error 都随槽走，绝不跨段复用。磁盘快照每段各走各的桶（广场桶与
    /// "-following" 桶，首拉写盘守卫与 persistFeedHead 按段分桶）。
    private struct FeedSegmentCache {
        var entries: [Entry] = []
        var firstPageIds: [String] = []
        var hasMore = true
        var reachedEnd = false
        var error = false
        var lastLoadAt: Date? = nil
        /// 审计 14-1：原始页末条游标随槽走（满页全被过滤时仍推进）。
        var nextPageBefore: Int? = nil
        var nextPageBeforeId: String? = nil
        /// since 补拉缺口态随槽走：缺口游标锚在缺口前的旧表头，只在本段内复用。
        var hasGap = false
        var gapCursorKey: Int? = nil
        var gapCursorId: String? = nil
    }
    private var plazaSegmentCache = FeedSegmentCache()
    private var followingSegmentCache = FeedSegmentCache()
    /// 该段是否拉过首屏（空结果也算拉过——空段切来切去同样不重拉，
    /// 失败重试走失败行点按，不靠切段重拉）。
    private var plazaSegmentLoaded = false
    private var followingSegmentLoaded = false

    /// 切段前把 live 镜像写回出段槽（调用点须在翻转 feedFollowingSegment
    /// 之前，此时 live 即当前段）。
    private func stashLiveFeedState() {
        let slot = FeedSegmentCache(
            entries: plazaRaw,
            firstPageIds: firstPageIds,
            hasMore: plazaHasMore,
            reachedEnd: plazaReachedEnd,
            error: plazaError,
            lastLoadAt: lastFeedLoadAt,
            nextPageBefore: plazaNextPageBefore,
            nextPageBeforeId: plazaNextPageBeforeId,
            hasGap: plazaHasGap,
            gapCursorKey: plazaGapCursor?.key,
            gapCursorId: plazaGapCursor?.id
        )
        if feedFollowingSegment {
            followingSegmentCache = slot
        } else {
            plazaSegmentCache = slot
        }
    }

    /// 切段后把入段槽读回 live 镜像（调用点须在翻转之后）。
    private func restoreLiveFeedState() {
        let slot = feedFollowingSegment ? followingSegmentCache : plazaSegmentCache
        plazaRaw = slot.entries
        firstPageIds = slot.firstPageIds
        plazaHasMore = slot.hasMore
        plazaReachedEnd = slot.reachedEnd
        plazaError = slot.error
        lastFeedLoadAt = slot.lastLoadAt
        plazaNextPageBefore = slot.nextPageBefore
        plazaNextPageBeforeId = slot.nextPageBeforeId
        plazaHasGap = slot.hasGap
        if let gapKey = slot.gapCursorKey, let gapId = slot.gapCursorId {
            plazaGapCursor = (key: gapKey, id: gapId)
        } else {
            plazaGapCursor = nil
        }
        rebuildCarouselItems()
    }

    private var currentSegmentLoaded: Bool {
        feedFollowingSegment ? followingSegmentLoaded : plazaSegmentLoaded
    }
    private var plazaFirstDone = false
    /// 秒开-启动瘦身：首屏完成信号只发一次（本 VC 生命周期内；后来的下拉/重拍不再发，
    /// 容器侧 startupMeFired 同样守门）。缓存渲染不发，等静默刷新首拉终结再发。
    private var feedFirstScreenNotified = false
    private func notifyFirstScreenDoneOnce() {
        guard !feedFirstScreenNotified else { return }
        feedFirstScreenNotified = true
        NotificationCenter.default.post(name: .bearyFeedFirstScreenDone, object: nil)
    }

    /// iCity：最近公开模块已删（主列表改 published_at 排序后模块与主列表头部重合），
    /// 服务端 recent_published 字段不再消费。

    /// D2：公开/取消在途去重（网页 pubBusy 同口径：同一篇一次只发一请求）。
    private var pubBusyIds: Set<String> = []

    private var isFirstLoad = true
    /// 加载三件套·骨架屏：只覆盖无缓存首屏加载（isFirstLoad 且首拉未回包、
    /// 且表里尚无内容）；有缓存/后台重拉/下拉刷新/分页一律不走这里。
    /// 骨架只盖内容列表区，页面框架（顶栏/tab/分区）仍框架先行先出。
    /// 接线走共用 BearySkeletonState（BearyLoadingUX.swift）：触发谓词
    /// 留在本页，行数／出屏旗／回包交叉溶解由模板统一管。
    private lazy var skeletonState = BearySkeletonState(shouldShow: { [weak self] in
        guard let self else { return false }
        return self.isFirstLoad && !self.plazaFirstDone && self.plazaEntries().isEmpty && !self.plazaError
    })
    /// 骨架是否在屏（模板谓词的薄别名；出屏旗见 skeletonState.didShow）。
    private var showingSkeleton: Bool { skeletonState.isShowing }
    /// 加载三件套·底部脚部：游客 logo 与加载更多脚部共用一个 tableFooterView。
    private let loadMoreFooterView = BearyLoadMoreFooterView()
    private var lastFeedFooterSignature = ""
    /// 80 包 B2：viewDidLoad 首拉已发起的标记（引导预加载步骤据此去重，不复发第二拉）。
    var initialLoadStarted = false
    /// 80 包 A11：空态退出淡出代际，退出中重入空态即作废旧退出动画。
    private var emptyExitToken = 0

    // MARK: - 列表缓存与后台 revalidate（F10）

    /// G11：上次见到的登录用户 id；viewWillAppear 时与当前比对，翻转即绕开 60 秒门控整刷。
    private var lastFeedLoginUserId: Int?
    /// 最近一次首拉成功的时间；切 tab 回首页时超 60 秒才后台重拉
    ///（modal dismiss 返回不走这条，见 handlePageEnter）。
    private var lastFeedLoadAt: Date?
    private var isRevalidating = false
    /// revalidate 代际：下拉刷新时 +1，在途重拉回来发现代际已变则丢弃，不覆盖新数据。
    private var revalidateGeneration = 0
    /// iCity：公开倒计时 60 秒定时器已删（切换钮文案不随时间变，无需定时重算）。
    /// 后台重拉发现新头条、且用户已读到深处时暂存，等点 pill 才换上（不打断阅读）。
    private var pendingPlaza: [Entry]?
    /// 点“有新内容”前记下的阅读位置：首个可见篇 id＋视口相对偏移（复用
    /// 详情返回的 detailReturnAnchor 口径）＋旧行号＋点按前相邻两篇 id。
    /// 点按后顶部出“回到刚才的位置”入口，恢复时先按 id＋偏移定位，锚点篇
    /// 不在新列表里时取相邻篇，再没有才按旧行号钳制到最近行。只存内存，
    /// 不上云、不进切段缓存（切段／换号即丢，与新内容 pill 同口径）。
    private struct PillReturnAnchor {
        let entryId: String
        let viewportOffset: CGFloat
        let row: Int
        let previousId: String?
        let nextId: String?
    }
    private var pillReturnAnchor: PillReturnAnchor?
    /// 行/图点按防连点：各自独立时间戳，0.8 秒内同一动作重复点按直接丢弃。
    /// 看图与进详情分开节流：点图进灯箱后关闭、立即点行进详情，不再被看图的时钟丢弃；
    /// 同一动作连续快点仍各自防叠页。
    private var entryNavigationThrottle = TapThrottle()
    /// 滚动藏栏（清单第 2 项首页部分）：上次处理的滚动偏移（2pt 死区内不更新，
    /// 慢速滚动的位移可累积到位再判定方向）；feedChromeHidden 是本页已下发的栏态，
    /// 态不变时不重复调容器，避免滚动事件刷屏。
    private var lastFeedScrollOffsetY: CGFloat = 0
    private var feedChromeHidden = false
    /// 冷启动落点：首个真实布局后一次性置顶的标记（见 viewDidLayoutSubviews）。
    private var coldStartTopPinned = false
    /// 用户已开始拖动列表（scrollViewWillBeginDragging 置位）：冷启动置顶只在用户动手前做。
    private var feedUserHasScrolled = false

    /// 有新内容 pill（展示审计 G1-17：轻量形态——surface2 灰底、墨字，
    /// 无阴影；原网页 #newPill 口径 ink 底、bg 字＋阴影，出现时是全页最重的元素之一）。
    /// 底部 92 + 安全区上方，点按应用待定内容并回顶。
    private lazy var newContentPill: UIButton = {
        // 按钮普查：悬浮 pill 视觉高约 34（13pt 字＋上下 9 内边距），热区用 Hit44 扩到 44；
        // 居中悬浮、无相邻按钮，视觉不动。
        let btn = BearyHit44Button(type: .system)
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.setTitle("有新内容", for: .normal)
        btn.titleLabel?.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 13, weight: .semibold))
        btn.titleLabel?.adjustsFontForContentSizeCategory = true
        btn.setTitleColor(BearyColors.ink, for: .normal)
        // 网页 #newPill 口径：左侧 15pt 上箭头（beary-arrow-up 官方路径渲染），与标题 gap 6。
        btn.setImage(BearyIconImages.image(named: "icon_arrow_up", pointSize: 15), for: .normal)
        btn.tintColor = BearyColors.ink
        btn.titleEdgeInsets.left = 6
        btn.backgroundColor = BearyColors.surface2
        // 8-11：圆角取半高，见 viewDidLayoutSubviews（跟 bounds 走，不手写 17；
        // Dynamic Type 变高后仍为 pill 形）。
        btn.clipsToBounds = true
        btn.contentEdgeInsets = UIEdgeInsets(top: 9, left: 16, bottom: 9, right: 16)
        btn.isHidden = true
        btn.addTarget(self, action: #selector(newContentPillTapped), for: .touchUpInside)
        btn.bearyAddPressFeedback()
        return btn
    }()

    /// “回到刚才的位置”pill：点“有新内容”回顶后才出现，与新内容 pill
    /// 同视觉（ink 底、bg 字、13 semibold、999 圆角、padding 9/16、
    /// 底部 92 + 安全区上方），点按回到点 pill 前的阅读位置（一次有效）。
    private lazy var previousPositionPill: UIButton = {
        makeFeedPill(title: NSLocalizedString("feed.pill.back_to_position", comment: ""), imageName: "icon_arrow_down", action: #selector(previousPositionPillTapped))
    }()

    /// 悬浮 pill 小工厂（“回到刚才的位置”pill 用：ink 底、bg 字、13 semibold、999 圆角、padding 9/16、
    /// 阴影走 BearyShadow.applyRaised、按压反馈；圆角取半高见 viewDidLayoutSubviews，
    /// 跟 bounds 走，不手写 17；Dynamic Type 变高后仍为 pill 形）。
    /// 按钮普查：悬浮 pill 视觉高约 34（13pt 字＋上下 9 内边距），热区用 Hit44 扩到 44；
    /// 居中悬浮、无相邻按钮，视觉不动。左右箭头均为 15pt 官方路径渲染，与标题 gap 6。
    private func makeFeedPill(title: String, imageName: String, action: Selector) -> UIButton {
        let btn = BearyHit44Button(type: .system)
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.setTitle(title, for: .normal)
        btn.titleLabel?.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 13, weight: .semibold))
        btn.titleLabel?.adjustsFontForContentSizeCategory = true
        btn.setTitleColor(BearyColors.bg, for: .normal)
        btn.setImage(BearyIconImages.image(named: imageName, pointSize: 15), for: .normal)
        btn.tintColor = BearyColors.bg
        btn.titleEdgeInsets.left = 6
        btn.backgroundColor = BearyColors.ink
        btn.clipsToBounds = false
        BearyShadow.applyRaised(to: btn.layer)
        btn.contentEdgeInsets = UIEdgeInsets(top: 9, left: 16, bottom: 9, right: 16)
        btn.isHidden = true
        btn.addTarget(self, action: action, for: .touchUpInside)
        btn.bearyAddPressFeedback()
        return btn
    }

    // MARK: - 视图

    private lazy var tableView: UITableView = {
        let tv = BearyFeedTableView(frame: .zero, style: .plain)
        tv.translatesAutoresizingMaskIntoConstraints = false
        tv.backgroundColor = BearyColors.bg
        tv.separatorStyle = .none
        tv.separatorColor = BearyColors.line
        tv.rowHeight = UITableView.automaticDimension
        tv.estimatedRowHeight = 220
        tv.contentInset = UIEdgeInsets(top: 8, left: 0, bottom: BearyChrome.chromeBottomInset(includesFab: true, width: view.bounds.width, safeAreaBottom: view.safeAreaInsets.bottom), right: 0)
        tv.scrollIndicatorInsets = tv.contentInset
        // 顶栏透度批：表框贴页顶（view.top），系统自动安全区叠加会使 S+60 再叠加一次 S，
        // 故关掉自动调整——此后 contentInset.top 即视觉顶距（见 applyHeaderTopInset）。
        tv.contentInsetAdjustmentBehavior = .never
        // 跟手批：按钮在滚动视图里默认 delaysContentTouches=true 时，
        // 按下要等滚动判定才送达按钮，.84 按压慢半拍；关掉后触摸立即送达，
        // 滚动仍可经 canCancelContentTouches（默认 true）取消按钮跟踪（touchCancel 已接回弹）。
        tv.delaysContentTouches = false
        // 2026-11-14 Li 定：减速不设 .fast，与我的页一致走默认 .normal，
        // 一甩滑得远、手感统一（原跟手批 .fast 让首页一甩就停）。
        tv.delegate = self
        tv.dataSource = self
        tv.addSubview(pullView)
        return tv
    }()

    /// 下拉刷新指示：官方刷新图标（消息页同款自定义下拉头，统一手感批）。
    private let refreshIconView = BearyRefreshIconView()

    /// 自定义下拉指示器（消息页同款）：固定高 116、藏在表内容上方
    /// （content y=-116..0），指示高按手指行程 ×0.48 阻尼（上限 116），
    /// 不拦截触摸；刷新中改固定 84 高。
    private lazy var pullView: UIView = {
        let pull = UIView()
        pull.backgroundColor = BearyColors.bg
        pull.isUserInteractionEnabled = false
        pull.frame = CGRect(x: 0, y: -116, width: 0, height: 116)
        pull.addSubview(refreshIconView)
        NSLayoutConstraint.activate([
            refreshIconView.centerXAnchor.constraint(equalTo: pull.centerXAnchor),
            refreshIconView.bottomAnchor.constraint(equalTo: pull.bottomAnchor, constant: -14),
            refreshIconView.widthAnchor.constraint(equalToConstant: 32),
            refreshIconView.heightAnchor.constraint(equalToConstant: 32),
        ])
        return pull
    }()

    /// 自定义下拉基线：即 applyHeaderTopInset 算出的属性顶距（安全区顶 + 108/0 + 8），
    /// 刷新中内边距 = 基线 +84、图标中心 = 基线 +54（消息页同款相对口径）。
    private func feedPullBaselineTop() -> CGFloat {
        view.safeAreaInsets.top + (headerTopInsetVisible ? 108 : 0) + 8
    }

    /// 首拉加载：网页 #feed .loading 口径——32pt 官方刷新图标 + 视觉顶边 40。
    /// （2026-10-30 全 App 统一 icon_refresh：32pt 真尺寸，不再用 medium 圈 ×1.6 放大。）
    private let centralSpinner = BearyRefreshIconView()

    /// 已有内容刷新失败条（私信会话列表同款）：已有内容时刷新失败不 toast、
    /// 不清列表，内容顶下方出“未能刷新 · 重试”常驻条；成功或下次刷新时收起。
    /// 显隐只切换表顶约束，不动 contentOffset、不清列表。
    private let refreshFailedBanner = UIView()
    private let refreshFailedLabel = UILabel()
    private let refreshFailedRetryButton = UIButton(type: .system)
    private var refreshFailedBannerTopConstraint: NSLayoutConstraint?
    private var tableViewTopToViewTopConstraint: NSLayoutConstraint?
    private var tableViewTopToBannerConstraint: NSLayoutConstraint?

    /// 空态（网页 .empty 口径）：图标 40×40 灰（NB.pencil 一次性描画）、标题 15 ink（图标→标题间距 8）、
    /// 副文案 13 灰、容器 padding 26/20/8。广场空态用 pencil（网页 beary.html:2187 的 nb-once 口径）。
    private weak var feedEmptyPencilView: BearyPencilView?
    /// 好友第一期：空态文案随段切换（广场/好友各一套，不共用广场文案撒谎）。
    private weak var feedEmptyTitleLabel: UILabel?
    private weak var feedEmptySubtitleLabel: UILabel?

    /// 首页顶栏切换钉顶栏（Li 2026-11-01 定）：切换控件归容器顶栏玻璃所有
    /// （SceneDelegate.homeSegmentControl，logo 行下方 8pt、高 32），随顶栏显隐
    /// 走、不随列表滚动；本页只保留段状态与切换逻辑。正在关注走 scope=following：
    /// 作者是你关注的人（单向 + 互关都算），互关作者的公开未过期 + 仅好友篇都出，
    /// 单向作者只出公开未过期篇，不关注/拉黑的一篇不出；排序 created_at
    /// DESC（后端口径已改，游标 before/since 同走 created_at，不再按
    /// published_at 传游标——见 feedSortKey）。不走广场磁盘快照（快照只含
    /// 公开，写了会把关注流数据混进广场桶）。切换状态不持久化：每次切 tab
    /// 回首页默认广场（见 handlePageEnter 的重置分支）。
    private var feedFollowingSegment = false

    /// 段重置时同步顶栏切换控件的选中态（控件归容器所有，本页不持有）。
    private func syncHomeSegmentControl() {
        SceneDelegate.chrome?.homeSegmentControl?.selectedSegmentIndex = feedFollowingSegment ? 1 : 0
    }

    /// 登录后切回“正在关注”意图（pendingComposerAfterLogin 同款模式）：
    /// 未登录时点“正在关注”段触发登录门之前置真；登录成功、用户仍在首页时
    /// 由容器（presentLogin 的 onLoggedIn）在 refreshMe 确认已登录后消费一次、
    /// 切入关注流。取消登录／进游客态／登录成功时已不在首页，均直接丢弃，
    /// 不留到下一次登录时误切（见 resumeFollowingAfterLogin／clearFollowingLoginIntent）。
    private var pendingFollowingAfterLogin = false

    /// 登录后恢复“正在关注”：消费一次意图，等价于用户登录后又点了一次
    /// “正在关注”段（走同一 feedSegmentChanged 路径，含快照／首拉与空态；
    /// 新账号无关注时落在关注流自己的空态“还没有关注的日记”上，不因空弹回广场）。
    /// 条件不满足（未登录／已在关注段／视图未加载）直接丢弃意图，不自动重试。
    func resumeFollowingAfterLogin() {
        let shouldSwitch = pendingFollowingAfterLogin
        pendingFollowingAfterLogin = false
        guard shouldSwitch, SessionManager.shared.currentUser?.id != nil, !feedFollowingSegment,
              isViewLoaded, let control = SceneDelegate.chrome?.homeSegmentControl else { return }
        control.selectedSegmentIndex = 1
        feedSegmentChanged(control)
    }

    /// 丢弃待切关注流意图（取消登录／进游客态／登录成功时已不在首页时由容器调用）。
    func clearFollowingLoginIntent() {
        pendingFollowingAfterLogin = false
    }

    /// 当前段的数据口径：广场 = published_at DESC；正在关注 = created_at DESC
    ///（互关仅好友篇没有 published_at，复用广场游标会错页）。
    private var feedScope: BearyAPI.Scope {
        feedFollowingSegment ? .following : .plaza
    }

    private func feedSortKey(_ entry: Entry) -> Int? {
        feedFollowingSegment ? entry.createdAt : (entry.publishedAt ?? entry.createdAt)
    }

    @objc func feedSegmentChanged(_ sender: UISegmentedControl) {
        let wantFollowing = sender.selectedSegmentIndex == 1
        guard wantFollowing != feedFollowingSegment else { return }
        // 游客/未登录：不调接口，走与“我的”同口径的登录门，段强制回广场。
        // 游客即弹游客提示 Sheet；非游客未登录先 toast、1.2s 后弹登录页
        //（与 showTabLoginGate 同口径，toast 先可见；回包前已登录则不再弹）。
        // U21 同口径：延迟回调里校验仍停留在触发页（首页）且前面无其他弹窗，
        // 否则取消本次自动弹登录——1.2s 内切去搜索，就让他搜索。
        guard SessionManager.shared.currentUser?.id != nil else {
            feedFollowingSegment = false
            sender.selectedSegmentIndex = 0
            // 登录后切回“正在关注”意图：记下本次目标，登录成功且仍在首页时
            // 由 presentLogin 的 onLoggedIn 消费、切入关注流；取消／进游客态
            // ／登录成功时已不在首页均清除，不留到下次登录。
            pendingFollowingAfterLogin = true
            if SessionManager.shared.isGuestMode {
                onRequireLogin?()
            } else {
                BearyToast.show(in: view, message: BearyRepeatedCopy.loginRequired)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                    guard let self = self else { return }
                    // 仍在触发页：容器切页只改 isHidden（不离窗），切走后 view 即隐藏。
                    guard SessionManager.shared.currentUser?.id == nil,
                          let window = self.view.window,
                          !self.view.isHidden,
                          self.presentedViewController == nil else { return }
                    // 前面没有其他弹窗：沿 window 根视图控制器查最上层，已有 modal 在前则不弹。
                    var topVC = window.rootViewController
                    while let presented = topVC?.presentedViewController { topVC = presented }
                    guard topVC === window.rootViewController else { return }
                    self.onRequireLogin?()
                }
            }
            return
        }
        // 切段缓存（Li 2026-11-02 定：切段直接显缓存，不重拉；刷新走下拉）：
        // 先把 live 写回出段槽，再翻转段。代际 +1 让出段在途回包（首拉／
        // since／分页）一律被守卫丢弃，不覆盖入段画面；pill 是出段的
        // 临时通知，切段即丢。入段拉过（哪怕空结果）只换槽落表，不发
        // 网络；没拉过才走旧的全量首拉。反方向（广场→正在关注）同一
        // 处无条件重拉，同修。
        stashLiveFeedState()
        revalidateGeneration += 1
        // 出段在途首拉已作废（代际守卫会丢弃其回包），loading 标记同步
        // 清掉，不让旧请求的菊花／节流残留到入段画面上。
        plazaLoading = false
        plazaFirstPageInFlight = false
        // 切段即换段：出段的刷新失败条不带到入段，入段的拉取结果自会再定。
        setRefreshFailedBannerVisible(false)
        plazaShowingSnapshot = false
        hideNewContentPill()
        pendingPlaza = nil
        clearPillReturnAnchor()
        feedFollowingSegment = wantFollowing
        updateEmptyCopyForSegment()
        tableView.setContentOffset(CGPoint(x: 0, y: -tableView.contentInset.top), animated: false)
        if currentSegmentLoaded {
            restoreLiveFeedState()
            tableView.reloadData()
            updateOverlayState()
        } else if wantFollowing {
            // B1：正在关注段首次进段先读本段磁盘快照（只含有效公开篇），
            // 有内容即先显再静默刷新；无快照回包时才清表进加载态，
            // 等网络结果再判断空态（见 loadFollowingSnapshotOrRefresh）。
            loadFollowingSnapshotOrRefresh()
        } else {
            plazaRaw = []
            plazaNextPageBefore = nil
            plazaNextPageBeforeId = nil
            firstPageIds = []
            plazaHasMore = true
            plazaReachedEnd = false
            plazaError = false
            tableView.reloadData()
            refreshAllBypassInFlight = true
            refreshAll()
        }
    }

    /// 当前账号的正在关注快照桶（feedCacheOwnerKey 为广场桶；为 nil 时无快照可读写）。
    private var followingCacheBucket: String? {
        feedCacheOwnerKey.map { $0 + "-following" }
    }

    /// 段守卫写盘：当前段的 live 列表写回本段桶，绝不跨段混桶。
    /// 调用方须传完整内存列表（首拉传首屏、since/分页传 plazaRaw、
    /// diff 传合并后 newList），只传首屏时扩容存不满；save 内部按段过滤：
    /// 广场段只存有效公开篇，正在关注段另存仅好友篇（只进 "-following" 桶）。
    private func saveCurrentFeedHead(entries: [Entry], hasMore: Bool) {
        if feedFollowingSegment {
            BearyFeedCache.save(bucket: followingCacheBucket, entries: entries, hasMore: hasMore, includeFriendsOnly: true)
        } else {
            BearyFeedCache.save(bucket: feedCacheOwnerKey, entries: entries, hasMore: hasMore)
        }
    }

    /// 正在关注段首次进段：先读本段磁盘快照（有效公开篇 + 仅好友篇），有内容即
    /// 先显再静默刷新（取关后失资格的旧行由刷新复核清掉、viewer 字段随之纠正）；
    /// 快照为空/无快照时才清表进加载态（转圈、不判空态），等网络结果
    /// 再判断空态。读盘回包前不清表、不转圈（同广场首屏
    /// loadCachedFeedOrRefresh 口径）：出段旧行先留着当占位，快照
    /// 回包即画上，不闪空表转圈。调用点须在段翻转之后。
    private func loadFollowingSnapshotOrRefresh() {
        guard let bucket = followingCacheBucket else {
            refreshAllBypassInFlight = true
            refreshAll()
            return
        }
        let generation = revalidateGeneration
        let ownerKey = feedCacheOwnerKey
        // 缓存优先：读盘回包前不清表、不转圈，出段旧行先留着当占位；
        // 无快照回包时才在下面清表进加载态，不闪空态文案。
        BearyFeedCache.load(bucket: bucket) { [weak self] snap in
            guard let strongSelf = self,
                  generation == strongSelf.revalidateGeneration,
                  strongSelf.feedFollowingSegment,
                  strongSelf.feedCacheOwnerKey == ownerKey else { return }
            if let snap = snap {
                let head = BearyFeedCache.isSnapshotExpansionEnabled ? BearyFeedCache.followingHead(snap.entries) : BearyFeedCache.visibleHead(snap.entries)
                if !head.isEmpty {
                    strongSelf.plazaRaw = head
                    // 审计 14-1：快照只有可见篇、无原始游标，旧游标（另一段）作废。
                    strongSelf.plazaNextPageBefore = nil
                    strongSelf.plazaNextPageBeforeId = nil
                    strongSelf.firstPageIds = head.compactMap { $0.id }
                    strongSelf.plazaHasMore = snap.hasMore
                    strongSelf.plazaReachedEnd = !snap.hasMore
                    strongSelf.plazaError = false
                    strongSelf.plazaFirstDone = true
                    strongSelf.isFirstLoad = false
                    strongSelf.lastFeedLoadAt = Date(timeIntervalSince1970: snap.savedAt)
                    strongSelf.plazaShowingSnapshot = true
                    // 快照落盘即算本段拉过：写回内存槽，切段回来直接显，不重读盘。
                    strongSelf.followingSegmentLoaded = true
                    strongSelf.followingSegmentCache = FeedSegmentCache(
                        entries: head,
                        firstPageIds: strongSelf.firstPageIds,
                        hasMore: snap.hasMore,
                        reachedEnd: !snap.hasMore,
                        error: false,
                        lastLoadAt: strongSelf.lastFeedLoadAt
                    )
                    strongSelf.plazaLoading = false
                    strongSelf.tableView.reloadData()
                    strongSelf.updateOverlayState()
                    strongSelf.rebuildCarouselItems()
                    // 快照未覆盖整页（hasMore）时仍须等网络结果再判空态：
                    // 静默刷新在途即置 plazaLoading，空态由回包后的
                    // updateOverlayState 决定；整页已覆盖时同样静默刷新
                    // （纠正 viewer 字段、补仅好友篇），但不转圈。
                    strongSelf.silentRefreshFirstPage()
                    return
                }
            }
            // 快照为空/无快照：此时才清表进加载态走网络首拉，结果到后才判空态。
            strongSelf.plazaRaw = []
            strongSelf.plazaNextPageBefore = nil
            strongSelf.plazaNextPageBeforeId = nil
            strongSelf.firstPageIds = []
            strongSelf.plazaHasMore = true
            strongSelf.plazaReachedEnd = false
            strongSelf.plazaError = false
            strongSelf.plazaLoading = true
            strongSelf.tableView.reloadData()
            strongSelf.centralSpinner.startSpinning()
            strongSelf.updateOverlayState()
            strongSelf.refreshAllBypassInFlight = true
            strongSelf.refreshAll()
        }
    }

    private func updateEmptyCopyForSegment() {
        if feedFollowingSegment {
            feedEmptyTitleLabel?.text = "还没有关注的日记"
            // 展示审计 G1-15：删副标题，标题已自解释（底子只定标题）。
            feedEmptySubtitleLabel?.text = nil
            feedEmptySubtitleLabel?.isHidden = true
        } else {
            feedEmptyTitleLabel?.text = BearyRepeatedCopy.emptyNoPublicEntries
            feedEmptySubtitleLabel?.text = "写一篇并公开试试"
            feedEmptySubtitleLabel?.isHidden = false
        }
    }

    @objc private func handleFriendsChangedNotification(_ note: Notification) {
        // 回关/取关后正在关注段立即重拉（取关后旧行不得残留）。
        // 审计第 7 项残留：旧路只调 refreshAll，非空表常规刷新走
        // loadPlazaSince——since 只前插新篇、旧行不复核，取关后失资格的
        // 仅好友旧行残留；since 回落首拉失败时又保留旧模型，弱网下残留
        // 更久。广播不带作者 id，无法只摘某作者的行，故受影响范围 =
        // 整个正在关注段：先清段模型并落表（取关行立刻消失，不等网络；
        // 引用随行同清，引用缓存已由 clearDiaryCachesAndNotify 在广播前
        // 清掉），再用已有的 bypass 口径强制首拉（在途旧首拉被代际丢弃，
        // 不复活旧行；首拉失败时空表走错误行，不保留已清掉的旧行）。
        // 广场段只含公开篇，不受影响，不清不动；触发条件（仅正在关注段）
        // 与广播本身不动；普通刷新（非本路）仍走 since，不改。
        if feedFollowingSegment {
            plazaRaw = []
            plazaNextPageBefore = nil
            plazaNextPageBeforeId = nil
            firstPageIds = []
            plazaHasMore = true
            plazaReachedEnd = false
            plazaError = false
            if isViewLoaded {
                tableView.reloadData()
            }
            refreshAllBypassInFlight = true
            refreshAll()
        }
    }
    private lazy var emptyView: UIView = {
        let container = UIView()
        container.backgroundColor = BearyColors.bg
        let pencilView = BearyPencilView()
        pencilView.translatesAutoresizingMaskIntoConstraints = false
        pencilView.strokeColor = BearyColors.gray
        feedEmptyPencilView = pencilView
        let titleLabel = UILabel()
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.text = BearyRepeatedCopy.emptyNoPublicEntries
        feedEmptyTitleLabel = titleLabel
        titleLabel.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 15))
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.ink
        titleLabel.textAlignment = .center
        let subtitleLabel = UILabel()
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        subtitleLabel.text = "写一篇并公开试试"
        feedEmptySubtitleLabel = subtitleLabel
        subtitleLabel.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 13))
        subtitleLabel.adjustsFontForContentSizeCategory = true
        subtitleLabel.textColor = BearyColors.gray
        subtitleLabel.textAlignment = .center
        subtitleLabel.numberOfLines = 0
        let stack = UIStackView(arrangedSubviews: [pencilView, titleLabel, subtitleLabel])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 8
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            pencilView.widthAnchor.constraint(equalToConstant: 40),
            pencilView.heightAnchor.constraint(equalToConstant: 40),
            stack.topAnchor.constraint(equalTo: container.topAnchor, constant: 24),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -8),
        ])
        return container
    }()

    /// 广场表头容器：轮播在上、空态在下；盲盒交换是轮播第一页（见 rebuildCarouselItems），
    /// 不再另占一行小卡。
    private let blindBoxHeaderWrap = UIView()
    private var feedBlindBoxHeaderHeight: CGFloat = 0
    private var feedBlindBoxHeaderWidth: CGFloat = 0

    /// 广场顶部轮播（第一页是盲盒交换，其余页为精选与历史上的今天）。
    private let plazaCarouselView = BearyPlazaCarouselView()
    /// 历史页的 EdgeDismiss 强持有（transitioningDelegate 弱引用）。
    private var plazaHistoryEdgeDismiss: BearyEdgeDismissController?
    private var feedEmptyVisible = false

    /// P2-1：600 列上限约束（宽 ≥821 才激活，开关在 viewDidLayoutSubviews）。
    private var feedColCapConstraint: NSLayoutConstraint?
    /// 顶栏透度批：容器最后一次发来的栏态（viewDidLayoutSubviews 安全区变化时按此重算内边距与转圈顶距）。
    private var headerTopInsetVisible = true
    private var centralSpinnerTopConstraint: NSLayoutConstraint?

    /// 加载三件套·骨架屏：只覆盖无缓存首屏加载（isFirstLoad 且首拉未回包、
    /// 且表里尚无内容）。已有内容/后台重拉/下拉刷新/分页一律不走这里；显隐
    /// 只由 updateOverlayState 根据 plazaFirstDone 决定，与数据到达回调严格
    /// 对应；骨架与真实卡片不叠加（隐藏时先 reloadData 落真实行，再交叉溶解）。
    // MARK: - 生命周期

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyColors.bg
        view.addSubview(tableView)
        // 加载三件套·离屏 300px 预加载（见 tableView(_:prefetchRowsAt:)）。
        tableView.prefetchDataSource = self
        view.addSubview(centralSpinner)
        view.addSubview(newContentPill)
        // 已有内容刷新失败条（私信会话列表同款）：常驻于内容顶下方、列表上方
        //（非弹框、非 toast，失败不消失直至下次成功）；点“重试”走下拉同入口，
        // 只重拉，不改列表与滚动位置。
        refreshFailedBanner.translatesAutoresizingMaskIntoConstraints = false
        refreshFailedBanner.backgroundColor = BearyColors.alpha(BearyColors.red, 0.12)
        refreshFailedBanner.isHidden = true
        view.addSubview(refreshFailedBanner)
        refreshFailedLabel.translatesAutoresizingMaskIntoConstraints = false
        refreshFailedLabel.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 14))
        refreshFailedLabel.adjustsFontForContentSizeCategory = true
        refreshFailedLabel.textColor = BearyColors.ink
        refreshFailedLabel.text = NSLocalizedString("common.refresh_failed", comment: "")
        refreshFailedBanner.addSubview(refreshFailedLabel)
        refreshFailedRetryButton.translatesAutoresizingMaskIntoConstraints = false
        refreshFailedRetryButton.setTitle("重试", for: .normal)
        refreshFailedRetryButton.titleLabel?.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 14, weight: .semibold))
        refreshFailedRetryButton.titleLabel?.adjustsFontForContentSizeCategory = true
        refreshFailedRetryButton.setTitleColor(BearyColors.ink, for: .normal)
        refreshFailedRetryButton.accessibilityLabel = "重试"
        refreshFailedRetryButton.accessibilityHint = "重新拉取广场列表，不改变当前列表位置"
        refreshFailedRetryButton.addTarget(self, action: #selector(refreshFailedRetryTapped), for: .touchUpInside)
        refreshFailedRetryButton.bearyAddPressFeedback()
        refreshFailedBanner.addSubview(refreshFailedRetryButton)
        refreshFailedBannerTopConstraint = refreshFailedBanner.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: (headerTopInsetVisible ? 108 : 0) + 8 + BearyDeveloperMode.shared.devBannerInset)
        refreshFailedBannerTopConstraint?.isActive = true
        // 新内容 pill 改挂顶部（2026-12-04 Li 定：小提示在顶部）：跟失败条同口径，
        // 顶栏显隐／失败条显隐时在 applyHeaderTopInset／setRefreshFailedBannerVisible 里重算。
        newContentPillTopConstraint = newContentPill.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: (headerTopInsetVisible ? 108 : 0) + 8 + BearyDeveloperMode.shared.devBannerInset)
        newContentPillTopConstraint?.isActive = true
        tableViewTopToViewTopConstraint = tableView.topAnchor.constraint(equalTo: view.topAnchor)
        tableViewTopToBannerConstraint = tableView.topAnchor.constraint(equalTo: refreshFailedBanner.bottomAnchor)
        tableViewTopToViewTopConstraint?.isActive = true
        view.addSubview(previousPositionPill)
        // P2-1：内容列走网页 821 断点——宽 ≥821 时 600 居中，宽 ≤820 时 iPhone 式全宽
        //（600 上限只在 ≥821 激活，开关在 viewDidLayoutSubviews；容器层 SceneDelegate 同断点开关，
        // 本文件不再常驻 600 上限，避免 633–820 档被双重收窄）。
        let feedColWidth = tableView.widthAnchor.constraint(equalTo: view.widthAnchor)
        feedColWidth.priority = .defaultHigh
        let feedColCap = tableView.widthAnchor.constraint(lessThanOrEqualToConstant: 600)
        feedColCapConstraint = feedColCap
        let spinnerTop = centralSpinner.topAnchor.constraint(equalTo: view.topAnchor, constant: 40)
        self.centralSpinnerTopConstraint = spinnerTop
        NSLayoutConstraint.activate([
            refreshFailedBanner.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            refreshFailedBanner.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            refreshFailedBanner.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            refreshFailedLabel.leadingAnchor.constraint(equalTo: refreshFailedBanner.leadingAnchor, constant: 16),
            refreshFailedLabel.centerYAnchor.constraint(equalTo: refreshFailedBanner.centerYAnchor),
            refreshFailedRetryButton.trailingAnchor.constraint(equalTo: refreshFailedBanner.trailingAnchor, constant: -16),
            refreshFailedRetryButton.centerYAnchor.constraint(equalTo: refreshFailedBanner.centerYAnchor),
            refreshFailedRetryButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            refreshFailedRetryButton.leadingAnchor.constraint(greaterThanOrEqualTo: refreshFailedLabel.trailingAnchor, constant: 8),
            tableView.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor),
            tableView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            feedColCap,
            feedColWidth,
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            centralSpinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            centralSpinner.widthAnchor.constraint(equalToConstant: 32),
            centralSpinner.heightAnchor.constraint(equalToConstant: 32),
            spinnerTop,
            newContentPill.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            previousPositionPill.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            previousPositionPill.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -92),
        ])
        initialLoadStarted = true
        NotificationCenter.default.addObserver(self, selector: #selector(handleReportedEntryNotification(_:)), name: .bearyDidReportEntry, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleBlockedUserNotification(_:)), name: .bearyDidBlockUser, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleBlockedUserNotification(_:)), name: .bearyDidReportUser, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleBlindBoxStateChanged), name: .bearyBlindBoxDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleAnnouncementListChanged), name: .bearyAnnouncementListDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleFeedUserChanged), name: .bearyUserDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleFriendsChangedNotification(_:)), name: .bearyFriendsChanged, object: nil)
        // 开发者模式变化：假日记 / 字号（见 handleDevModeChanged）。
        NotificationCenter.default.addObserver(self, selector: #selector(handleDevModeChanged(_:)), name: .bearyDeveloperModeChanged, object: nil)
        // 首页定时刷新：切后台停表，回来重开即拉一次（见 handleAppWillEnterForeground）。
        NotificationCenter.default.addObserver(self, selector: #selector(handleAppDidEnterBackground), name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleAppWillEnterForeground), name: UIApplication.willEnterForegroundNotification, object: nil)
        plazaCarouselView.onSelectFeatured = { [weak self] entry in
            self?.tryNavigateEntry(entry)
        }
        plazaCarouselView.onSelectHistory = { [weak self] in
            self?.presentHistoryToday()
        }
        plazaCarouselView.onSelectBlindBox = { [weak self] in
            guard let self = self else { return }
            // 远程开关（2026-11-19）：blindbox 关掉时入口仍可见，点按只 toast、不跳转；
            // 该入口是盲盒唯一点按链（含已换态下的撤回入口），关掉会一并挡住撤回。
            if BearyForceUpdateCenter.shared.isFeatureDisabled(.blindbox) {
                BearyToast.show(in: self.view, message: NSLocalizedString("common.feature_maintenance", comment: ""))
                return
            }
            self.presentBlindBoxFlow()
        }
        plazaCarouselView.onSelectAnnouncement = { [weak self] ann in
            self?.presentAnnouncement(ann)
        }
        plazaCarouselView.onSelectWishWall = { [weak self] in
            guard let self = self else { return }
            // 远程开关（2026-11-19）：wishwall 关掉时点按只 toast、不跳转；
            // 与设置页 openWishWallPage 同口径（入口隐藏见 rebuildCarouselItems）。
            if BearyForceUpdateCenter.shared.isFeatureDisabled(.wishwall) {
                BearyToast.show(in: self.view, message: NSLocalizedString("common.feature_maintenance", comment: ""))
                return
            }
            self.presentWishWall()
        }
        // 首帧先出盲盒页与历史卡；精选卡等广场首屏数据到了再补（见 rebuildCarouselItems）。
        // 远程开关：blindbox 关掉时首帧也不建盲盒页（入口隐藏）。
        plazaCarouselView.setItems(blindBoxFirstItems())
        // 历史上的今天：首帧即发起拉取（有缓存直接回包、无缓存发一次请求），
        // 到了重建轮播；在途去重见 BearyHistoryTodayLoader。
        BearyHistoryTodayLoader.load { [weak self] _ in
            self?.rebuildCarouselItems()
        }
        blindBoxHeaderWrap.addSubview(plazaCarouselView)
        layoutFeedBlindBoxHeader()
        loadCachedFeedOrRefresh()
    }

    deinit {
        limitedExpiryTimer?.invalidate()
        homePollTimer?.invalidate()
        NotificationCenter.default.removeObserver(self)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 112 返回未改不刷新：全屏 modal（编辑器/详情/个人页/设置页等）dismiss
        // 时会触发这里——它只是“回来了”，不是“改过了”，故不走 60 秒后台重拉，
        // 只回显缓存、不动滚动位；切 tab 回首页走 pageDidEnter（唯一入口），
        // 仍保留 60 秒门控（见 handlePageEnter）。
        handlePageEnter(allowBackgroundRevalidate: false)
    }

    /// P1-5：进页逻辑（原 viewWillAppear 体抽出，供 viewWillAppear 与 pageDidEnter 共用）。
    /// allowBackgroundRevalidate=false（modal 返回）：只做本地态复位（盲盒镜像/
    /// 表头高度/藏栏/游客 logo）与登录翻转判定，不发 60 秒后台重拉——没改过就
    /// 不刷新；真正改过的内容改动当时已由容器回调定向同步（发布 refreshAll、
    /// 编辑保存 applyEditedEntry、可见性翻转 applyEditedEntry、删除/恢复 refreshAll、
    /// 拉黑/举报广播清行），不需要返回时再整拉一遍。
    /// allowBackgroundRevalidate=true（切 tab 回首页）：保留原 60 秒门控重拉。
    private func handlePageEnter(allowBackgroundRevalidate: Bool) {
        // 盲盒计数：进页即按本地镜像刷新（跨日重置 + 流程页回来的已换态），服务端刷新由流程页做；
        // 盲盒页在轮播里，重建轮播即刷新计数。
        BlindBoxState.shared.resetIfNewDay()
        rebuildCarouselItems()
        layoutFeedBlindBoxHeader()
        // 回到本页即恢复轮播自动换页（modal 盖住 / 切走时已停表）。
        plazaCarouselView.setPageVisible(true)
        // 滚动藏栏复位：回到本页时栏恢复可见（animated: false）；FAB 同隐同现由容器 helper 负责。
        // 注意：容器 lane 在 SceneDelegate.swift 里提供 setChromeHidden，未落地前本文件单独编译不过（见交回 CI 风险）。
        feedChromeHidden = false
        lastFeedScrollOffsetY = tableView.contentOffset.y
        SceneDelegate.chrome?.setChromeHidden(false, animated: false)
        updateFooterView()
        // G11：登录态翻转（登录/退出）时不走 60 秒门控，直接 refreshAll 重拉鉴权敏感的
        // 广场；容器 lane 在翻转时也会调 refreshFeed()，此处是兜底。
        let currentLoginUserId = SessionManager.shared.currentUser?.id
        let loginFlipped = currentLoginUserId != lastFeedLoginUserId
        lastFeedLoginUserId = currentLoginUserId
        // 正在关注不持久化：切 tab 回首页默认广场（实现侧取数，待 Li 过目）。
        // 仅 tab 进页（allowBackgroundRevalidate=true，即 pageDidEnter）时重置；
        // modal dismiss 返回（false）不重置、不丢用户正在看的段。
        // 槽位模型：段回广场后把广场槽读回 live，关注流的行即被替换，
        // 不靠重拉清（切段缓存同口径）。
        var didResetSegment = false
        if feedFollowingSegment, allowBackgroundRevalidate {
            // 先把关注段 live 写回槽，再回广场段。
            stashLiveFeedState()
            feedFollowingSegment = false
            syncHomeSegmentControl()
            updateEmptyCopyForSegment()
            didResetSegment = true
        }
        // 游客无正在关注段——退出/切游客时若停在关注段，先回广场段，
        // 不把关注段数据留给游客视角（切号时 handleFeedUserChanged 已先重置）。
        if currentLoginUserId == nil, feedFollowingSegment {
            stashLiveFeedState()
            feedFollowingSegment = false
            syncHomeSegmentControl()
            updateEmptyCopyForSegment()
            didResetSegment = true
        }
        if didResetSegment {
            // 切段缓存同口径：广场拉过即换槽显缓存，不重拉；没拉过才清表首拉。
            // 代际 +1 丢弃出段在途回包，pill 是出段临时通知、切段即丢。
            // 登录翻转时不换槽显旧身份缓存（下面登录分支会清表重拉）。
            revalidateGeneration += 1
            hideNewContentPill()
            pendingPlaza = nil
            clearPillReturnAnchor()
            // 出段在途首拉已作废（代际守卫会丢弃其回包），loading 标记同步
            // 清掉，不让旧请求的菊花／节流残留到入段画面上。
            plazaLoading = false
            plazaFirstPageInFlight = false
            if plazaSegmentLoaded && loginFlipped == false {
                restoreLiveFeedState()
                tableView.reloadData()
                updateOverlayState()
            } else {
                if loginFlipped {
                    // 身份已变：上面刚写回的关注段槽属于旧身份，直接丢弃，
                    // 不让它经切段恢复到新身份眼前（换桶时 handleFeedUserChanged
                    // 也会再清一次，两处互为兜底）。
                    followingSegmentCache = FeedSegmentCache()
                    followingSegmentLoaded = false
                }
                plazaRaw = []
                plazaNextPageBefore = nil
                plazaNextPageBeforeId = nil
                firstPageIds = []
                plazaHasMore = true
                plazaReachedEnd = false
                plazaError = false
                tableView.reloadData()
            }
        }
        if loginFlipped && isFirstLoad == false {
            // 登录翻转仍强制全量重拉（鉴权敏感字段必须按新身份来），
            // 不受上面缓存恢复影响。
            refreshAllBypassInFlight = true
            refreshAll()
        } else if didResetSegment {
            if plazaSegmentLoaded == false || loginFlipped {
                refreshAllBypassInFlight = true
                refreshAll()
            }
            // 拉过且身份未变：上面已换槽显缓存，不发网络；刷新走下拉。
        } else if allowBackgroundRevalidate {
            revalidateIfNeeded()
        }
        // else：modal 返回且登录态未变——直接回显缓存，不重拉、不重置滚动位。
        startLimitedExpiryTimer()
        startHomePollTimer()
    }

    /// P1-5：与时间线 pageDidEnter 同款钩子——容器切页只改 isHidden、不触发
    /// viewWillAppear，故切 tab 回首页走这里（allowBackgroundRevalidate=true，
    /// 保留 60 秒门控重拉）；modal dismiss 返回走 viewWillAppear
    ///（allowBackgroundRevalidate=false，不重拉）。本方法是切 tab 回首页的
    /// 唯一进页入口（含可见行表情恢复）；容器勿再另调 resumeVisibleEmotes，
    /// 那是本方法的兼容别名，同调即双跑。
    func pageDidEnter() {
        handlePageEnter(allowBackgroundRevalidate: true)
        resumeVisibleEmotesCore()
        // 秒开批·图片预热：进页预热点跟随主线唯一入口 pageDidEnter（#450 原挂在
        // resumeVisibleEmotes，主线重构后该方法只是调 pageDidEnter 的兼容别名，
        // 原挂点不再被容器调用，挂别名即丢行为；触发语义与原支一致）。
        prefetchNextScreen()
    }

    /// 容器切 tab 离页钩子（与消息页 pageDidLeave 同口径）：停轮播自动换页。
    func pageDidLeave() {
        plazaCarouselView.setPageVisible(false)
        stopLimitedExpiryTimer()
        stopHomePollTimer()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // P2-1：600 上限只在 iPad 且宽 ≥821 时激活，iPhone 横屏仍走 == 屏宽的 iPhone 式全宽；
        // 状态不变不开关，避免布局循环。
        let wantColCap = BearyDesktop.isWide(view.bounds.width)
        if feedColCapConstraint?.isActive != wantColCap {
            feedColCapConstraint?.isActive = wantColCap
        }
        // 广场表头：宽变化时重算轮播 + 空态高度（函数内以高度变化守卫赋值，不致布局循环）。
        layoutFeedBlindBoxHeader()
        updateFooterView()
        // 顶栏透度批：安全区变化时按已存栏态重算（容器 viewDidLayoutSubviews 也会重发，双重 no-op）。
        applyHeaderTopInset(visible: headerTopInsetVisible)
        // 冷启动落点：顶距分两段长出来——建页时窗口未入窗、安全区顶为 0，
        // applyHeaderTopInset 只算出 116；入窗后安全区顶 59、顶距变 175。
        // 而 offset 在冷启动全程从未被显式置顶（置顶只在回顶／切段／pill
        // 三处，均不走冷启动），终态会差一个安全区顶、盲盒卡被切掉半截、
        // 首篇日记顶上来。首个真实安全区布局到后一次性置顶（此时首帧未出，
        // 用户尚未可滚动）；只做一次，用户已拖动过则不再动，不干扰后续
        // 滚动／旋转／回顶。表头高度本身不参与：表头顶沿即内容 0 点，只有
        // offset 能切掉它，高度变化只推行。
        if !coldStartTopPinned && !feedUserHasScrolled
            && view.safeAreaInsets.top > 0 && tableView.bounds.width > 0 {
            coldStartTopPinned = true
            tableView.setContentOffset(CGPoint(x: 0, y: -tableView.contentInset.top), animated: false)
        }
        if pullView.frame.width != tableView.bounds.width {
            pullView.frame.size.width = tableView.bounds.width
        }
        // 8-11：新内容 pill 圆角取半高（只写 layer 值，不改约束，不触发布局循环）。
        if newContentPill.bounds.height > 0 {
            newContentPill.layer.cornerRadius = newContentPill.bounds.height / 2
        }
        if previousPositionPill.bounds.height > 0 {
            previousPositionPill.layer.cornerRadius = previousPositionPill.bounds.height / 2
        }
    }

    /// 顶栏透度批（容器调用，见 SceneDelegate.applyHeaderTopInsets）：主滚动视图即 tableView，
    /// 表框贴页顶 + .never，故属性内边距即视觉顶距。显示 = 安全区顶 + 108 + 原 8 间隙
    /// （108 = logo 行 60 + 切换行 32 + 间隙 8 + 底边距 8，切换钉顶栏后顶栏总高），
    /// 收起 = 安全区顶 + 原 8 间隙（与旧收起时内容起于安全区顶 + 8 一致）。底内边距同步补
    /// 安全区底（.never 后系统不再自动叠加，旧视觉底 = 90 + 安全区底，须显式补回）。
    /// scrollToTop 已用 -contentInset.top，.never 下即顶部，无需改；藏栏阈值见
    /// scrollViewDidScroll，已改为相对位移（y + contentInset.top > 120），不再随
    /// 内边距增大而漂移（P2 首页纯逻辑项）。
    func applyHeaderTopInset(visible: Bool) {
        headerTopInsetVisible = visible
        // 自定义下拉刷新进行中不改写（刷新中内边距 = 基线 +84，改写会打断指示器）。
        guard !isCustomPullRefreshing else { return }
        let safeTop = view.safeAreaInsets.top
        let top = safeTop + (visible ? 108 : 0) + 8 + BearyDeveloperMode.shared.devBannerInset
        refreshFailedBannerTopConstraint?.constant = (visible ? 108 : 0) + 8 + BearyDeveloperMode.shared.devBannerInset
        updateNewContentPillTop()
        let bottom = BearyChrome.chromeBottomInset(includesFab: true, width: view.bounds.width, safeAreaBottom: view.safeAreaInsets.bottom)
        if tableView.contentInset.top != top || tableView.contentInset.bottom != bottom {
            tableView.contentInset.top = top
            tableView.contentInset.bottom = bottom
            tableView.scrollIndicatorInsets.top = top
            tableView.scrollIndicatorInsets.bottom = bottom
        }
        // 旧口径（顶栏 +40）已废：该位置在表头加高后落在轮播卡上，改走表头底 +16。
        updateCentralSpinnerTop()
    }

    /// 自定义下拉指示器跟随（消息页同款）：手指行程 ×0.48 阻尼、上限 116；
    /// 指示高 ≥67.2 时转满一圈（= 触发行程 140pt × 0.48，满格点即触发点；
    /// BearyRefreshIconView.setPullProgress 口径）。
    private func updateCustomPullIndicator() {
        if isCustomPullRefreshing {
            return
        }
        if !tableView.isDragging {
            pullEngageTranslation = nil
            pullView.frame = CGRect(x: 0, y: -116, width: tableView.bounds.width, height: 116)
            refreshIconView.setPullProgress(0)
            return
        }
        let contentRaw = max(0, -(tableView.contentOffset.y + tableView.contentInset.top))
        let panTranslation = tableView.panGestureRecognizer.translation(in: tableView).y
        // 锚点一次拖动只锁一次：中途不再凭 offset/inset 阈值清掉——
        // 顶栏显隐改 contentInset.top（Feed 108pt）或重载顶 offset，
        // 都会把阈值顶到手指下面，旧口径一清锚点 fingerRaw 即归零、
        // 指示高塌掉，图标还没触发就缩回去。锚点只在拖动结束清
        // （scrollViewDidEndDragging 与上方 !isDragging 分支）。
        if tableView.contentOffset.y <= -tableView.contentInset.top && pullEngageTranslation == nil {
            pullEngageTranslation = panTranslation
        }
        let fingerRaw = max(0, panTranslation - (pullEngageTranslation ?? panTranslation))
        let indicatorHeight = min(fingerRaw * 0.48, 116)
        pullView.frame = CGRect(x: 0, y: indicatorHeight - 116 - contentRaw, width: tableView.bounds.width, height: 116)
        if indicatorHeight <= 0 {
            refreshIconView.setPullProgress(0)
        } else {
            refreshIconView.setPullProgress(min(1, indicatorHeight / 67.2))
        }
    }

    /// 自定义下拉刷新进入（消息页同款）：指示固定 84 高 + 转圈，
    /// 回包到即收回（扫 bug 定版第 2 项，已无 0.5 秒最低展示）；完成由 maybeEndRefreshing 收回（见 endCustomPullRefresh）。
    private func beginCustomPullRefresh() {
        if isCustomPullRefreshing {
            return
        }
        pullRefreshController.begin(
            scrollView: tableView,
            pullView: pullView,
            icon: refreshIconView,
            baseline: .init(top: feedPullBaselineTop()),
            killInertia: true,
            animation: .screen
        ) {
            // 112 刷新节流（仅手势下拉）：上次首拉成功 5 秒内且已有内容时，
            // 不再发网络请求，指示头随收回动画收回（第 2 项后不再等 500ms）；程序侧刷新
            //（重拍 tab/登录翻转/外部调用）不受此限，照常走 refreshAll。
            if TapThrottle.isThrottled(since: lastFeedLoadAt, interval: 5), !plazaRaw.isEmpty {
                endCustomPullRefresh()
                return
            }
            refreshAllInternal(showCentralSpinner: false)
        }
    }

    /// 自定义下拉刷新结束：回包到即复位到基线内边距（第 2 项后无最低展示）；旧回包守卫
    /// 丢弃时仍走 maybeEndRefreshing 到这里，不让刷新头永不结束。
    /// 32 清单第 23 项：结束时只收指示器——若刷新在途用户已滑到深处（或仍按住拖动），
    /// 不再把 contentOffset 拽回 -baseline 顶部，只复位内边距、藏指示头，留在原位置；
    /// 仍停在下拉位的才按旧口径回到 -baseline（指示区须收掉）。
    private func endCustomPullRefresh() {
        pullRefreshController.end(
            scrollView: tableView,
            pullView: pullView,
            icon: refreshIconView,
            baseline: .init(top: feedPullBaselineTop()),
            animation: .screen
        )
    }

    // MARK: - 公开接口：下拉刷新与外部调用都走它，重拉广场

    /// F6：刷新不塌回——旧模型/去重集合都保留，
    /// 新数据回来才替换；首拉失败也保留旧数据（失败路径见首拉函数）。
    /// 非手势刷新（首拉/tab 重拍/登录翻转）走这里，中央菊花启动；手势下拉
    /// 刷新走 refreshAllInternal(showCentralSpinner: false)，菊花不抢自定义下拉头的戏。
    func refreshAll() {
        refreshAllInternal(showCentralSpinner: true)
    }

    private func refreshAllInternal(showCentralSpinner: Bool) {
        // 账号隔离：任何一次真实加载即结束首帧身份待确认态（见 identityPendingFirstLoad）。
        identityPendingFirstLoad = false
        // 112 分段去重：首拉已在途时直接跳过——不 bump 代际（否则在途回包
        // 会被代际守卫丢弃、等于白白重拉一次），不重置 hasMore/模型；
        // 在途回包完成时经 maybeEndRefreshing 结束下拉头并更新模型。
        // 分页下一页在途（plazaLoading 真、首拉标记假）不受影响，照常刷新。
        // 登录翻转置位的 bypass 消费一次后照常强制重拉（旧在途回包随后
        // 被代际守卫丢弃，不覆盖新身份数据）。
        if plazaFirstPageInFlight && refreshAllBypassInFlight == false {
            return
        }
        // 用户主动刷新真正启动：旧失败条收起，本次结果自会再定（静默刷新不走这里，
        // 不碰旧条，失败条只在下次成功时收）。
        setRefreshFailedBannerVisible(false)
        // 113：先捕获登录翻转 bypass 再清——清后分支读到的恒为 false，
        // 翻转时就走成了 since，鉴权敏感字段会被旧身份数据污染。
        let loginFlippedBypass = refreshAllBypassInFlight
        refreshAllBypassInFlight = false
        BearyDiaryCardCell.resetQuoteFetchState()
        revalidateGeneration += 1
        isRevalidating = false
        hideNewContentPill()
        pendingPlaza = nil
        plazaReachedEnd = false
        plazaHasMore = true
        plazaError = false
        // feedfast：刷新不再同步重建可见行（旧代码这里 reloadData 把可见行
        // 全部重建一遍——图片重取、表情播放器重启——再叠加中央菊花）。
        // 新数据回来前旧行原样展示，回包后走 diff 定向更新；只有确实无内容
        // 可 show 时才转菊花。骨架屏期间不转中央菊花（骨架行即加载态）。
        if showCentralSpinner && plazaRaw.isEmpty && !showingSkeleton {
            centralSpinner.startSpinning()
        }
        if loginFlippedBypass {
            loadPlazaFirstPage(diffMode: !plazaRaw.isEmpty)
        } else if plazaRaw.isEmpty {
            loadPlazaFirstPage(diffMode: false)
        } else {
            // 113：常规刷新走 since 增量（新篇前插、旧篇不动、不跳顶）；
            // 登录翻转已在上支全量，空表走首拉。
            loadPlazaSince()
        }
    }

    /// F16：重拍 tab 接线的一半——作用等同下拉刷新（广场从网络重拉）。
    /// SceneDelegate 侧的重拍接线（先回顶再调它）由另一位代理做，本文件不碰 SceneDelegate。
    func refreshFeed() {
        refreshAll()
    }

    /// 重拍首页 tab 时先回顶（与网页 topThen 同口径；接线层在已显示时调它）。
    /// reduced-motion 下直达顶部，不播滚动动画。
    func scrollToTop() {
        tableView.setContentOffset(CGPoint(x: 0, y: -tableView.contentInset.top), animated: !UIAccessibility.isReduceMotionEnabled)
    }

    /// 再点当前 tab 口径：offset 是否已在顶部容差（1pt）内；在顶部才刷新，否则只回顶。
    var isAtTop: Bool {
        tableView.contentOffset.y <= -tableView.contentInset.top + 1
    }

    /// 同 tab 连点刷新在途锁：首拉在途或自定义下拉头在途时，重拍刷新一律不重复触发
    /// （refreshAllInternal 自身的 plazaFirstPageInFlight 守卫是第二道）。
    var isRefreshingForRetap: Bool {
        plazaFirstPageInFlight || isCustomPullRefreshing
    }

    // MARK: - 列表底部脚部

    /// 展示审计 G1-21：游客底部 logo 已去掉（原 F19：游客态列表底部常驻品牌 logo 脚标，
    /// 与加载脚部叠放、占流末一席）。脚部只剩加载更多脚部（加载中三点／末页“没有更多了”／失败重试）；
    /// 首屏骨架期间不挂脚部；签名不变不重建。
    private func updateFooterView() {
        let footerState: BearyLoadMoreFooterView.State = {
            if isFirstLoad || plazaEntries().isEmpty { return .hidden }
            if plazaLoading && plazaHasMore { return .loading }
            if plazaReachedEnd { return .end }
            return .hidden
        }()
        loadMoreFooterView.setState(footerState)
        let width = tableView.bounds.width > 0 ? tableView.bounds.width : view.bounds.width
        let signature = "\(footerState)-\(Int(width))"
        if signature == lastFeedFooterSignature, tableView.tableFooterView != nil { return }
        lastFeedFooterSignature = signature
        if footerState == .hidden {
            tableView.tableFooterView = nil
            return
        }
        let container = UIView(frame: CGRect(x: 0, y: 0, width: width, height: BearyLoadMoreFooterView.height))
        container.backgroundColor = BearyColors.bg
        loadMoreFooterView.frame = CGRect(x: 0, y: 0, width: width, height: BearyLoadMoreFooterView.height)
        container.addSubview(loadMoreFooterView)
        tableView.tableFooterView = container
    }

    // MARK: - 分享与失败提示

    /// F9：分享 payload 统一为标题 + 正文前 60 字 + 日记深链 d/<id>（与详情 shareTapped
    /// 同口径：首页卡片分享的是日记本身，不是作者主页）。
    /// 回退（原生能力映射）：① 系统分享 sheet；② 已有 presented 时复制到剪贴板 + toast；
    /// ③ sheet 回调带错时同样复制 + toast。
    private func presentShareSheet(for entry: Entry) {
        // 门控／拼链／组 items／兜底全在共享入口 BearyDiaryShare 里一次写好；
        // 此处只定锚点（所在行，无行时表中心）与占用态 toast 文案。
        // B3：私密直接 return，不进分享 sheet、不交出正文前 60 字、不走剪贴板回退——
        // 门控在共享入口内（有效态 isEffectivelyPublic，限时已到期按私密算）。
        var anchorRect = CGRect(x: tableView.bounds.midX, y: tableView.bounds.midY, width: 0, height: 0)
        if let entryId = entry.id, let path = indexPath(for: entryId) {
            anchorRect = tableView.rectForRow(at: path)
        }
        BearyDiaryShare.present(entry: entry, from: self, anchor: BearyDiaryShare.Anchor(sourceView: tableView, sourceRect: anchorRect), occupiedMessage: NSLocalizedString("share.link_copied_occupied", comment: ""))
    }


    /// E4：行点按导航节流——0.8 秒内重复点按直接丢弃，防详情叠页。
    /// 独立时钟，不与看图共用：关灯箱后立即点行不再被看图的节流丢弃。
    private func tryNavigateEntry(_ entry: Entry) {
        // 进详情即盖住本页：停轮播自动换页（回来时 viewWillAppear/handlePageEnter 恢复）；
        // 与 presentBlindBoxFlow / presentHistoryToday 的停表同口径。
        plazaCarouselView.setPageVisible(false)
        guard entryNavigationThrottle.tryFire(interval: 0.8) else { return }
        onEntrySelected?(entry)
    }

    /// 点赞／收藏失败的通用提示：只发 toast（文案原样），不弹确认。
    /// 按钮摇头已在卡片侧先做（失败按钮上 playDenyShake），这里不再重复。
    private func showActionFailedToast() {
        BearyToast.show(in: view, message: BearyRepeatedCopy.operationFailedRetry)
    }

    // MARK: - 广场流

    /// 开发者模式变化：假日记改动走首屏重拉（成功分支注入假模型）；字号只重载表。
    @objc private func handleDevModeChanged(_ note: Notification) {
        let kind = (note.userInfo?["kind"] as? String) ?? ""
        switch kind {
        case "fakeEntries":
            loadPlazaFirstPage()
        case "font":
            tableView.reloadData()
        default:
            break
        }
    }

    /// 清单第 7 项首页部分记为 deferred（不在此硬发明筛选）：网页端广场本无筛选入口，
    /// 服务端广场给 published_at DESC 顺序（fetchEntries 仅 scope/limit/before/before_id/author_id，
    /// 无 sort/filter 参数）；客户端自排会打断 before 分页游标、且与网页口径脱节。
    /// 首拉。diffMode：已有内容时回包走 diff 定向更新（下拉刷新/重拍/
    /// 登录翻转都走这里，不再整表替换）；无内容时走旧替换路径。
    /// silent：后台静默刷新用，失败不提示、不进错误行（旧内容继续展示，
    /// 下次进页/下拉再试；原位失败条只留给用户主动触发的刷新）。
    private func loadPlazaFirstPage(diffMode: Bool = false, silent: Bool = false) {
        // 80 包 B4：首拉带代际（revalidate 同口径），旧首拉回包直接丢弃。
        let firstPageGeneration = revalidateGeneration
        plazaLoading = true
        plazaFirstPageInFlight = true
        plazaError = false
        BearyAPI.shared.fetchEntries(scope: feedScope, limit: firstPageLimit) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                // 80 包 B4：代际不符时直接丢弃，不动模型与表；plazaLoading 不复位
                //（已归新请求所有，见审计 14-2；plazaFirstPageInFlight 同款口径）。
                guard firstPageGeneration == strongSelf.revalidateGeneration else {
                    strongSelf.maybeEndRefreshing()
                    return
                }
                // 切段缓存：代际守卫通过即算该段拉过（成功／失败都算；
                // 失败重试走失败行点按，不靠切段重拉）。
                if strongSelf.feedFollowingSegment {
                    strongSelf.followingSegmentLoaded = true
                } else {
                    strongSelf.plazaSegmentLoaded = true
                }
                switch result {
                case .success(let list):
                    // 开发者模式 1000 篇假日记（仅内存）：写内存模型、停分页；
                    // 磁盘快照不写（本分支直接 return，不走下方的 BearyFeedCache.save）。
                    if BearyDevPreviewState.fakeEntriesEnabled {
                        let fakes = BearyDeveloperMode.shared.makeFakeEntries(count: 1000)
                        strongSelf.plazaLoading = false
                        strongSelf.plazaFirstPageInFlight = false
                        strongSelf.plazaFirstDone = true
                        strongSelf.plazaRaw = fakes
                        strongSelf.firstPageIds = fakes.compactMap { $0.id }
                        strongSelf.plazaHasMore = false
                        strongSelf.plazaNextPageBefore = nil
                        strongSelf.plazaNextPageBeforeId = nil
                        strongSelf.plazaReachedEnd = true
                        strongSelf.plazaError = false
                        strongSelf.plazaShowingSnapshot = false
                        strongSelf.lastFeedLoadAt = Date()
                        if !strongSelf.skeletonState.didShow {
                            strongSelf.tableView.reloadData()
                        }
                        strongSelf.finishFirstLoadIfNeeded()
                        strongSelf.updateOverlayState()
                        strongSelf.rebuildCarouselItems()
                        strongSelf.maybeEndRefreshing()
                        strongSelf.notifyFirstScreenDoneOnce()
                        return
                    }
                    let rawEntries = list.entries ?? []
                    // 审计-广场（首拉过滤，已证实）：非 diff 首拉原先直接 plazaRaw = entries，
                    // 与缓存读写（visibleHead 过滤）口径分裂。广场段首拉先按有效公开
                    // 过滤，与缓存口径统一；正在关注段不滤——互关作者的仅好友篇
                    // 合法出关注流，滤掉即错杀（服务端 scope=following 已按关注关系过滤）。
                    // hasMore 仍按服务端回包量算（过滤是兜底，满页被滤掉 1 篇不应误判末页）。
                    let entries = strongSelf.feedFollowingSegment ? rawEntries : rawEntries.filter { BearyEphemeral.isEffectivelyPublic($0) }
                    strongSelf.plazaLoading = false
                    strongSelf.plazaFirstPageInFlight = false
                    strongSelf.plazaFirstDone = true
                    // 110：首页首屏成功即预取时间线首屏（缓存命中走静默
                    // 刷新时同样到此；BearyTimelinePrefetch 一次/启动、
                    // 仅写缓存、不碰时间线 VC 状态）。
                    BearyTimelinePrefetch.maybePrefetch()
                    if diffMode && !strongSelf.plazaRaw.isEmpty {
                        // 审计 14-1：diff 只换头窗，旧尾部游标不再与新列表对应，
                        // 清掉后回落可见末条推导；下次分页回包再存原始游标。
                        // 体验检查第 2 项：被挤出窗口的旧行已保留为尾部头，可见
                        // 末条仍在它之后，回落推导不再跳过它。
                        strongSelf.plazaNextPageBefore = nil
                        strongSelf.plazaNextPageBeforeId = nil
                        strongSelf.applyFirstPageDiff(entries, hasMoreOverride: rawEntries.count >= strongSelf.firstPageLimit)
                        strongSelf.plazaShowingSnapshot = false
                        strongSelf.setRefreshFailedBannerVisible(false)
                        strongSelf.rebuildCarouselItems()
                        // 秒开-启动瘦身：首屏回包已终结，通知容器再发启动期 /me。
                        strongSelf.notifyFirstScreenDoneOnce()
                        return
                    }
                    // 关注流二次过滤（仅 following 段；广场段口径归广场组）。
                    let pageEntries = strongSelf.feedFollowingSegment ? strongSelf.filteredFollowingEntries(entries) : entries
                    strongSelf.plazaRaw = pageEntries
                    strongSelf.firstPageIds = pageEntries.compactMap { $0.id }
                    strongSelf.plazaHasMore = rawEntries.count >= strongSelf.firstPageLimit
                    // 审计 14-1：分页游标存服务端原始页末条（满页全被过滤时下次仍推进）。
                    if let rawLast = rawEntries.last, let rawLastId = rawLast.id, let rawLastKey = strongSelf.feedSortKey(rawLast) {
                        strongSelf.plazaNextPageBefore = rawLastKey
                        strongSelf.plazaNextPageBeforeId = rawLastId
                    } else {
                        strongSelf.plazaNextPageBefore = nil
                        strongSelf.plazaNextPageBeforeId = nil
                    }
                    strongSelf.plazaReachedEnd = rawEntries.count < strongSelf.firstPageLimit
                    strongSelf.plazaError = false
                    strongSelf.plazaShowingSnapshot = false
                    strongSelf.setRefreshFailedBannerVisible(false)
                    strongSelf.clearPlazaGapState()
                    strongSelf.lastFeedLoadAt = Date()
                    // 审计 13：界面先应用（落表 + 状态），写盘异步在后、不卡首帧。
                    // 加载三件套·骨架淡出：骨架出过屏时不直接 reloadData，
                    // 由 finishFirstLoadIfNeeded 经 0.26s 交叉溶解换上真实行。
                    if !strongSelf.skeletonState.didShow {
                        strongSelf.tableView.reloadData()
                    }
                    // C-P0-7：段守卫写盘——当前段首屏写回本段桶；save 内部按段
                    // 过滤，正在关注段的仅好友篇也落盘（只进 "-following" 桶）。
                    strongSelf.saveCurrentFeedHead(entries: entries, hasMore: strongSelf.plazaHasMore)
                    strongSelf.rebuildCarouselItems()
                    // 80 包 A2-2：先落表再结束首屏标记。
                    strongSelf.finishFirstLoadIfNeeded()
                    strongSelf.updateOverlayState()
                    strongSelf.maybeEndRefreshing()
                    // 秒开-启动瘦身：首屏回包已终结，通知容器再发启动期 /me。
                    strongSelf.notifyFirstScreenDoneOnce()
                case .failure:
                    // F6 同口径：广场首拉失败也保留旧模型，空时才进错误行。
                    // 已有内容时失败不 toast、不清列表，改由列表顶的原位失败条提示
                    //（私信会话列表同款）；静默刷新失败不打扰阅读、不出条。
                    strongSelf.plazaLoading = false
                    strongSelf.plazaFirstPageInFlight = false
                    if strongSelf.plazaRaw.isEmpty {
                        strongSelf.plazaHasMore = false
                        strongSelf.plazaError = true
                        strongSelf.plazaFirstDone = true
                        // 加载三件套·骨架淡出：骨架出过屏时不直接 reloadData，
                        // 由 finishFirstLoadIfNeeded 经 0.26s 交叉溶解换上失败行。
                        if !strongSelf.skeletonState.didShow {
                            strongSelf.tableView.reloadData()
                        }
                        strongSelf.finishFirstLoadIfNeeded()
                        strongSelf.updateOverlayState()
                    } else if !silent || strongSelf.plazaShowingSnapshot {
                        // 快照态静默刷新失败：当前行是磁盘旧数据，亮已有失败条
                        //（“未能刷新 · 重试”，重试走非静默刷新），不静默。
                        strongSelf.setRefreshFailedBannerVisible(true)
                    }
                    strongSelf.maybeEndRefreshing()
                    // 秒开-启动瘦身：首屏回包已终结（失败也算终结，/me 不被弱网首拉拖死；
                    // 容器侧另有 3 秒兜底，见 SceneDelegate scheduleDeferredStartupMe）。
                    strongSelf.notifyFirstScreenDoneOnce()
                }
            }
        }
    }

    /// 113 since 增量刷新：只拉比首条（最新）新的广场条目，前插合并进
    /// plazaRaw，不动 hasMore/已触底态、不重置滚动位置（插行顶部的
    /// contentOffset 不变，旧行只是被新行下推）。无新条目或失败时回落
    /// 全量 loadPlazaFirstPage(diffMode: true)（其失败口径保留旧模型）。
    /// 登录翻转（refreshAllBypassInFlight）不走本路——身份已变，点赞态
    /// 等鉴权敏感字段必须全量重拉。
    private func loadPlazaSince() {
        let generation = revalidateGeneration
        // 审计-广场：since 游标与段绑定——切段时 refreshAllInternal 已 bump 代际，
        // 这里再 captured 段，段变了的在途 since 回包同样丢弃，绝不跨段复用游标。
        // Scope 带关联值且未声明 Equatable，故按 rawValue 比对（广场/关注段
        // rawValue 本就不同，Feed 的 feedScope 只取这两档，够用）。
        let sinceScopeRaw = feedScope.rawValue
        guard let head = plazaRaw.first else {
            loadPlazaFirstPage(diffMode: true)
            return
        }
        // 缺口游标优先：带缺口的上次刷新已把游标钉在缺口前的旧表头，
        // 重试/再刷新仍从它起拉，不越过缺口；锚定条目已不在表里
        // （切段/快照恢复等整表替换后）时游标作废、回落当前表头。
        let gapCursor: (key: Int, id: String)? = {
            guard let gap = plazaGapCursor,
                  plazaRaw.contains(where: { $0.id == gap.id }) else { return nil }
            return gap
        }()
        if gapCursor == nil, plazaHasGap || plazaGapCursor != nil {
            plazaHasGap = false
            plazaGapCursor = nil
        }
        let cursor = gapCursor?.key ?? feedSortKey(head)
        let headId = gapCursor?.id ?? head.id
        guard let cursor, let headId, !headId.isEmpty else {
            loadPlazaFirstPage(diffMode: true)
            return
        }
        let knownIds = Set(plazaRaw.compactMap { $0.id })
        plazaLoading = true
        plazaFirstPageInFlight = true
        plazaError = false
        BearyAPI.shared.fetchEntriesSince(
            scope: feedScope, since: cursor, sinceId: headId,
            sortKey: { [weak self] entry in
                guard let self = self else { return nil }
                return self.feedSortKey(entry)
            }, knownIds: knownIds
        ) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                // 审计 14-2：代际不符时直接丢弃，plazaLoading 不复位（已归新请求所有）。
                guard generation == strongSelf.revalidateGeneration, sinceScopeRaw == strongSelf.feedScope.rawValue else {
                    strongSelf.maybeEndRefreshing()
                    return
                }
                switch result {
                case .failure:
                    strongSelf.plazaLoading = false
                    strongSelf.plazaFirstPageInFlight = false
                    strongSelf.loadPlazaFirstPage(diffMode: true)
                case .success(let result):
                    let fresh = result.entries
                    // 审计-广场：since 前插同首拉口径，广场段滤掉非有效公开篇；
                    // 关注段不滤（仅好友篇合法，见 loadPlazaFirstPage 注释）。
                    let scopeFiltered = strongSelf.feedFollowingSegment ? fresh : fresh.filter { BearyEphemeral.isEffectivelyPublic($0) }
                    let baseNewItems = scopeFiltered.filter { entry in
                        guard let entryId = entry.id else { return false }
                        return !knownIds.contains(entryId)
                    }
                    // 关注流二次过滤（仅 following 段）。
                    let newItems = strongSelf.feedFollowingSegment ? strongSelf.filteredFollowingEntries(baseNewItems) : baseNewItems
                    if result.hasGap {
                        // 补拉未接上旧表头：新篇仍前插展示，但游标钉在本次
                        // 请求用的旧表头、不越过缺口；置失败态、给缺口提示，
                        // 失败行点按重试重拉 since（再失败回落全量）。
                        strongSelf.handlePlazaSinceGap(newItems: newItems, requestCursor: cursor, requestCursorId: headId)
                        return
                    }
                    if newItems.isEmpty {
                        strongSelf.plazaLoading = false
                        strongSelf.plazaFirstPageInFlight = false
                        // 无新条目：仍走全量 diff 口径对齐一次点赞态等字段，
                        // 但模型与表结构不变（applyFirstPageDiff 无变化即不动表），
                        // 故不闪、不丢；失败时同样保留旧模型。
                        strongSelf.loadPlazaFirstPage(diffMode: true)
                        return
                    }
                    // 前插走共用 helper（定时轮询／pill 点按同款；下拉 since 沿旧口径不补错峰）。
                    strongSelf.prependNewEntries(newItems, staggerNewRows: false)
                }
            }
        }
    }

    /// since 补拉带缺口：已收集的新篇仍前插展示，但游标钉在本次请求用的
    /// 旧表头（requestCursor），不越过缺口；不写盘新表头——磁盘快照仍以
    /// 旧表头为准，冷启后仍从缺口前起拉。置失败态、给缺口提示，失败行
    /// 点按重试重拉 since；since 再失败走原有口径回落全量首拉。
    private func handlePlazaSinceGap(newItems: [Entry], requestCursor: Int, requestCursorId: String) {
        plazaGapCursor = (key: requestCursor, id: requestCursorId)
        plazaHasGap = true
        plazaError = true
        if !newItems.isEmpty {
            plazaRaw = newItems + plazaRaw
            firstPageIds = plazaRaw.prefix(firstPageLimit).compactMap { $0.id }
        }
        plazaLoading = false
        plazaFirstPageInFlight = false
        plazaFirstDone = true
        lastFeedLoadAt = Date()
        BearyTimelinePrefetch.maybePrefetch()
        // 行数变了（新行＋失败行）：不走插行批更新，直接整表重刷，防行数对不上。
        tableView.reloadData()
        finishFirstLoadIfNeeded()
        updateOverlayState()
        maybeEndRefreshing()
        BearyToast.show(in: view, message: NSLocalizedString("feed.gap_message", comment: ""))
    }

    /// 全量首拉成功即清缺口态：模型已整表换新，缺口不再是 since 缺口，
    /// 未加载的深度走正常分页。
    private func clearPlazaGapState() {
        plazaHasGap = false
        plazaGapCursor = nil
    }

    /// 审计 P2-13：失败行重试不再无条件重拉首页——已有页时按末条游标续拉
    /// 下一页（保住已加载的页与滚动位置），首拉失败（空列表）时才重拉首页。
    private func retryPlazaAfterError() {
        guard !plazaLoading else { return }
        if plazaHasGap {
            // 缺口重试：从缺口前的旧表头游标重拉 since，不越过缺口；
            // 再失败走 since 失败口径回落全量，无缺口成功后清缺口态。
            loadPlazaSince()
            tableView.reloadData()
            return
        }
        if plazaRaw.isEmpty {
            // 109：空表重试与首屏同口径启动中央转圈（refreshAllInternal 的
            // showCentralSpinner && plazaRaw.isEmpty 分支同款调用）；此前该路径
            // 从不启动转圈，而 loadPlazaFirstPage 同步置 plazaError=false 后
            // 下一行 reloadData 立即清掉失败行，回包前为空白期。回包后由
            // updateOverlayState 在 plazaLoading 落袋时停圈，失败行或内容接替。
            // 非空表分页重试分支不动（plazaError 保持 true、失败行留守）。
            // 骨架屏期间不转中央菊花（骨架行即加载态）。
            if !showingSkeleton { centralSpinner.startSpinning() }
            loadPlazaFirstPage()
        } else {
            loadPlazaNextPage()
        }
        tableView.reloadData()
    }

    private func loadPlazaNextPage() {
        if plazaLoading { return }
        let entries = plazaEntries()
        // 审计 14-1：游标优先取服务端原始页末条（满页全被过滤时仍推进）；
        // 无存储游标时（如磁盘快照恢复）回落可见列表末条。
        let cursorBefore: Int?
        let cursorBeforeId: String?
        if let storedBefore = plazaNextPageBefore, let storedBeforeId = plazaNextPageBeforeId {
            cursorBefore = storedBefore
            cursorBeforeId = storedBeforeId
        } else if let last = entries.last, let lastId = last.id {
            cursorBefore = feedSortKey(last)
            cursorBeforeId = lastId
        } else {
            plazaHasMore = false
            return
        }
        let oldPlazaCount = entries.count
        let wasPlazaError = plazaError
        // P1-4：广场分页回包同样捕获 generation，照抄首拉的代际守卫写法——
        // 期间若有 refreshAll，旧分页回包直接丢弃，不覆盖新首拉的 hasMore，
        // 也不复位 plazaLoading（标记已归新请求所有，见审计 14-2）。
        let nextPageGeneration = revalidateGeneration
        plazaLoading = true
        // 加载三件套·底部脚部：分页一启动即亮 3 个跳动圆点（回包后由
        // updateOverlayState → updateFooterView 按 hasMore/末页刷新）。
        updateFooterView()
        // iCity：广场服务端按 published_at DESC 排序，分页游标同步用 publishedAt（缺失时回退 createdAt）。
        // 正在关注段按 created_at DESC，游标同步用 createdAt。
        BearyAPI.shared.fetchEntries(scope: feedScope, limit: pageLimit, before: cursorBefore, beforeId: cursorBeforeId) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                guard nextPageGeneration == strongSelf.revalidateGeneration else {
                    strongSelf.maybeEndRefreshing()
                    return
                }
                switch result {
                case .success(let list):
                    let rawFresh = list.entries ?? []
                    // 审计-广场：分页追加同首拉口径，广场段滤掉非有效公开篇；
                    // 关注段不滤。hasMore 仍按服务端回包量算，不因过滤误判末页。
                    // 关注流二次过滤（仅 following 段）。
                    let scopeFiltered = strongSelf.feedFollowingSegment ? rawFresh : rawFresh.filter { BearyEphemeral.isEffectivelyPublic($0) }
                    let fresh = strongSelf.feedFollowingSegment ? strongSelf.filteredFollowingEntries(scopeFiltered) : scopeFiltered
                    var known = Set(strongSelf.plazaRaw.compactMap { $0.id })
                    // 可复用资源第十八批第 7 项：分页去重追加走第十六批第 8 条的共享 helper；
                    // 游标推导、段过滤、代际守卫、缺口游标、脚部刷新各留自己的。
                    let deduped = BearyCursorPageLoad.fresh(fresh, id: { $0.id }, seen: &known)
                    strongSelf.plazaRaw.append(contentsOf: deduped)
                    // 审计 14-1：每页回包都存原始页末条作下次游标（哪怕整页被滤掉）。
                    if let rawLast = rawFresh.last, let rawLastId = rawLast.id, let rawLastKey = strongSelf.feedSortKey(rawLast) {
                        strongSelf.plazaNextPageBefore = rawLastKey
                        strongSelf.plazaNextPageBeforeId = rawLastId
                    } else {
                        strongSelf.plazaNextPageBefore = nil
                        strongSelf.plazaNextPageBeforeId = nil
                    }
                    strongSelf.plazaHasMore = rawFresh.count >= strongSelf.pageLimit
                    strongSelf.plazaReachedEnd = rawFresh.count < strongSelf.pageLimit
                    strongSelf.plazaError = false
                    // C-P0-7 分页落盘：续拉追加后把完整内存列表写回本段桶，
                    // 否则磁盘快照永远只有首屏 12 篇，断网滑不到第 13 篇。
                    // save 内部按上限截断（36）并按段过滤，仅好友篇只进
                    // "-following" 桶；失败不写盘，旧快照继续有效。
                    strongSelf.saveCurrentFeedHead(entries: strongSelf.plazaRaw, hasMore: strongSelf.plazaHasMore)
                case .failure:
                    strongSelf.plazaError = true
                }
                strongSelf.plazaLoading = false
                // M1：纯追加时只插新行 + 错峰淡入；末页立标或结构对不上时走整表兜底。
                if strongSelf.insertPlazaRows(oldCount: oldPlazaCount, wasError: wasPlazaError) == false {
                    strongSelf.tableView.reloadData()
                }
                strongSelf.updateOverlayState()
                strongSelf.maybeEndRefreshing()
            }
        }
    }

    /// iCity：最近公开模块已删，广场正流即 plazaRaw 本身（服务端 published_at DESC 顺序，
    /// 客户端不自排，否则打断 before 分页游标）。
    private func plazaEntries() -> [Entry] {
        return plazaRaw
    }

    private func startLimitedExpiryTimer() {
        guard limitedExpiryTimer == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            self?.sweepExpiredLimitedEntries()
        }
        RunLoop.main.add(timer, forMode: .common)
        limitedExpiryTimer = timer
    }

    private func stopLimitedExpiryTimer() {
        limitedExpiryTimer?.invalidate()
        limitedExpiryTimer = nil
    }

    /// F2：限时到期 live 复核（时间线 sweep 同款 1 秒 tick）——广场/关注
    /// 列表内限时篇到期即撤行：服务端列表查询已滤过期篇（读时判定），
    /// 此处守内存里先拉后过期的旧行；摘行口径与 removeDeletedEntry 同款
    /// （双段槽位同步清、引用缓存失效、行数对不上整表重载）。作者本人
    /// 的到期篇同样撤（广场是公开面，首拉过滤亦不分作者）。
    private func sweepExpiredLimitedEntries() {
        guard isViewLoaded else { return }
        let nowMs = Int(Date().timeIntervalSince1970 * 1000)
        let expiredIds = Set(plazaRaw.compactMap { entry -> String? in
            guard let id = entry.id, entry.isPublic == true, let until = entry.ephemeralUntil, until <= nowMs else { return nil }
            return id
        })
        guard !expiredIds.isEmpty else { return }
        // 先取行号再摘模型（与 applyEditedEntry 同款）；多 id 时行号重排，
        // 删行批更新要求同一 section 内升序。
        var paths: [IndexPath] = []
        for id in expiredIds { paths.append(contentsOf: indexPaths(for: id)) }
        paths.sort { $0.row < $1.row }
        let oldCount = plazaRaw.count
        for id in expiredIds {
            plazaSegmentCache.entries.removeAll { $0.id == id }
            plazaSegmentCache.firstPageIds.removeAll { $0 == id }
            followingSegmentCache.entries.removeAll { $0.id == id }
            followingSegmentCache.firstPageIds.removeAll { $0 == id }
            BearyDiaryCardCell.invalidateQuote(forQuoteId: id)
        }
        plazaRaw.removeAll { $0.id.map { expiredIds.contains($0) } ?? false }
        firstPageIds.removeAll { expiredIds.contains($0) }
        persistFeedHead()
        guard !paths.isEmpty else { return }
        if tableView.numberOfRows(inSection: 0) == oldCount {
            tableView.beginUpdates()
            tableView.deleteRows(at: paths, with: .fade)
            tableView.endUpdates()
        } else {
            tableView.reloadData()
        }
    }

    // MARK: - 互动/编辑定向刷新（不整表刷新）

    /// F8：详情/本页互动成功后回传——全副本同步：同一篇在广场与最近公开里的
    /// 全部模型都改（不再只改第一份），全部可见行都刷；取消点赞/收藏时经回调
    /// 通知容器（赞过/收藏页签摘卡，容器接线由总协调收尾）。
    /// 列表不可见或该条已不在列表时静默跳过，不报错。
    /// 删帖同步清模型：删帖成功后立即从广场模型摘掉本篇，不只依赖
    /// 随后重拉——重拉可能被在途守卫跳过，跳过即复活。行删除先校验表
    /// 已渲染行数与旧模型一致，对不上时整表重载（模型已正确），不
    /// 带病发 deleteRows（连续删帖闪退同款成因）。
    /// 乐观删除回滚位点（本批 ①）：remove 时记下的原位；失败时
    /// restoreDeletedEntry 按位插回（row／槽位 index 为 nil 表示当时不在该处）。
    /// firstPageIds 不记位点——恢复时按首屏前缀重建（与可见性翻转回滚同口径）。
    struct FeedDeleteRemoval {
        let row: Int?
        let plazaSlotIndex: Int?
        let followingSlotIndex: Int?
    }

    /// 乐观删除（本批 ①）：返回摘行前的原位供失败回滚；调用方忽略返回值时行为不变。
    @discardableResult
    func removeDeletedEntry(entryId: String) -> FeedDeleteRemoval {
        // 第 7 轮属实项 3：首页切段已删日记回显。删除只改当前段 live 列表
        // （plazaRaw／firstPageIds）时，另一段槽位仍留着已删篇：同一篇可
        // 同时出现在广场段与关注段（被关注作者的公开篇），切段时
        // restoreLiveFeedState() 会把另一段槽位读回 live，已删篇即复活。
        // 故按 id 同步清两个分段槽位与当前 live 列表；槽位是值类型 struct，
        // 直接改其 entries／firstPageIds 字段写回，不动 hasMore 等分页态
        //（与原 live 删除口径一致）。本篇不在当前 live 时只清槽位、不碰
        // 表——行号不存在，deleteRows 会闪退；在 live 时只删受影响的一行，
        // 行数对不上才整表重载（原防闪退兜底不动）。
        let row = plazaRaw.firstIndex(where: { $0.id == entryId })
        let plazaSlotIndex = plazaSegmentCache.entries.firstIndex(where: { $0.id == entryId })
        let followingSlotIndex = followingSegmentCache.entries.firstIndex(where: { $0.id == entryId })
        plazaSegmentCache.entries.removeAll { $0.id == entryId }
        plazaSegmentCache.firstPageIds.removeAll { $0 == entryId }
        followingSegmentCache.entries.removeAll { $0.id == entryId }
        followingSegmentCache.firstPageIds.removeAll { $0 == entryId }
        // 审计-广场（删除定向失效）：该篇作为被引源的缓存同步失效，
        // 别处引用它的卡下次重配时重新拉取、按已删除渲染占位。
        // 统一在此处调用一次：本篇不在当前 live 时同样要失效引用缓存，
        // 原先 early return 会跳过这一步。
        BearyDiaryCardCell.invalidateQuote(forQuoteId: entryId)
        guard let row = row else { return FeedDeleteRemoval(row: nil, plazaSlotIndex: plazaSlotIndex, followingSlotIndex: followingSlotIndex) }
        let oldCount = plazaRaw.count
        plazaRaw.removeAll { $0.id == entryId }
        firstPageIds.removeAll { $0 == entryId }
        guard isViewLoaded else { return FeedDeleteRemoval(row: row, plazaSlotIndex: plazaSlotIndex, followingSlotIndex: followingSlotIndex) }
        if tableView.numberOfRows(inSection: 0) == oldCount {
            tableView.deleteRows(at: [IndexPath(row: row, section: 0)], with: .fade)
        } else {
            tableView.reloadData()
        }
        return FeedDeleteRemoval(row: row, plazaSlotIndex: plazaSlotIndex, followingSlotIndex: followingSlotIndex)
    }

    /// 乐观删除失败回滚（本批 ①）：按原位插回 live 与两段槽位（已在时不动，
    /// 防重复恢复），首屏 id 按前缀重建、写盘头快照；失败路径走 reloadData，
    /// 正确性优先于删行动画（与可见性翻转回滚同口径）。
    func restoreDeletedEntry(_ entry: Entry, removal: FeedDeleteRemoval) {
        guard let entryId = entry.id else { return }
        var restoredLive = false
        if let row = removal.row, !plazaRaw.contains(where: { $0.id == entryId }) {
            plazaRaw.insert(entry, at: min(row, plazaRaw.count))
            firstPageIds = plazaRaw.prefix(firstPageLimit).compactMap { $0.id }
            persistFeedHead()
            restoredLive = true
        }
        if let idx = removal.plazaSlotIndex, !plazaSegmentCache.entries.contains(where: { $0.id == entryId }) {
            plazaSegmentCache.entries.insert(entry, at: min(idx, plazaSegmentCache.entries.count))
            plazaSegmentCache.firstPageIds = plazaSegmentCache.entries.prefix(firstPageLimit).compactMap { $0.id }
        }
        if let idx = removal.followingSlotIndex, !followingSegmentCache.entries.contains(where: { $0.id == entryId }) {
            followingSegmentCache.entries.insert(entry, at: min(idx, followingSegmentCache.entries.count))
            followingSegmentCache.firstPageIds = followingSegmentCache.entries.prefix(firstPageLimit).compactMap { $0.id }
        }
        guard restoredLive, isViewLoaded else { return }
        tableView.reloadData()
        updateOverlayState()
    }

    func applyInteraction(entryId: String, likeCount: Int?, likedByMe: Bool?, bookmarkedByMe: Bool?, emotes: [EmoteCount]?) {
        var updated = false
        var likeRemoved = false
        var bookmarkRemoved = false
        for index in plazaRaw.indices {
            if plazaRaw[index].id == entryId {
                if likedByMe == false, plazaRaw[index].likedByMe == true { likeRemoved = true }
                if bookmarkedByMe == false, plazaRaw[index].bookmarkedByMe == true { bookmarkRemoved = true }
                if let v = likeCount { plazaRaw[index].likeCount = v }
                if let v = likedByMe { plazaRaw[index].likedByMe = v }
                if let v = bookmarkedByMe { plazaRaw[index].bookmarkedByMe = v }
                if let v = emotes { plazaRaw[index].emotes = BearyEmoteOrder.merged(previous: plazaRaw[index].emotes, server: v) }
                updated = true
            }
        }
        if !updated { return }
        // 卡顿批：可见行只就地同步三处控件，不 reloadRows——reload 会重建
        // 图片栈/正文/引用并重启全部表情播放器，等于把刚播的爆点/chip-in
        // 连同整行一起闪掉；不可见行只改模型，滑回显示时 configure 取新值。
        for path in indexPaths(for: entryId) {
            guard let cell = tableView.cellForRow(at: path) as? BearyDiaryCardCell else { continue }
            cell.syncInteraction(entryId: entryId, likeCount: likeCount, likedByMe: likedByMe, bookmarkedByMe: bookmarkedByMe, emotes: emotes)
        }
        if likeRemoved || bookmarkRemoved {
            onInteractionRemoved?(entryId, likeRemoved, bookmarkRemoved)
        }
    }

    /// 编辑保存后回传：传更新后的完整 Entry（D2，容器接线）。正文/图片/心情/
    /// 天气/引用按编辑器终态原地替换（引用已清时 quoteId 与 quote 均为 nil，即清卡），
    /// 全部可见行都刷；editDeadline/isPublic 仅在新值非空时覆盖（编辑不改这些字段时沿用原值）。
    func applyEditedEntry(_ entry: Entry) {
        guard let entryId = entry.id else { return }
        var updated = false
        var becamePrivate = false
        for index in plazaRaw.indices where plazaRaw[index].id == entryId {
            applyEditedFields(to: &plazaRaw[index], from: entry)
            updated = true
            // 审计 P1-6：翻私密后不得残留广场——同步后按有效态判定去留。
            if !BearyEphemeral.isEffectivelyPublic(plazaRaw[index]) {
                becamePrivate = true
            }
        }
        if !updated { return }
        if becamePrivate {
            // 先取行号再摘模型（indexPaths 读 plazaRaw），删行动画只走 opacity（.fade）。
            let paths = indexPaths(for: entryId)
            plazaRaw.removeAll { $0.id == entryId }
            firstPageIds.removeAll { $0 == entryId }
            BearyDiaryCardCell.invalidateQuote(forQuoteId: entryId)
            persistFeedHead()
            if !paths.isEmpty {
                tableView.beginUpdates()
                tableView.deleteRows(at: paths, with: .fade)
                tableView.endUpdates()
            }
            updateOverlayState()
            return
        }
        for path in indexPaths(for: entryId) {
            reloadRowIfVisible(path)
        }
    }

    private func applyEditedFields(to target: inout Entry, from updated: Entry) {
        target.content = updated.content
        target.images = updated.images
        target.weather = updated.weather
        // 审计 7-5：标签全量拷贝（空数组 = 清掉标签，不是忽略；编辑器回传
        // updated.tags = selectedTags，清标签时即 []）。
        target.tags = updated.tags
        target.quoteId = updated.quoteId
        target.quote = updated.quote
        if let v = updated.publishedAt { target.publishedAt = v }
        if let v = updated.editDeadline { target.editDeadline = v }
        if let v = updated.isPublic { target.isPublic = v }
        // 审计 P1-6：ephemeralUntil 全量拷贝（nil 有意义——手动翻转清标记时传 nil；
        // 编辑回传自原 Entry 副本，标记原样保留，两路调用方均带真值）。
        target.ephemeralUntil = updated.ephemeralUntil
    }

    /// 按 id 取更新后的模型副本，供容器同步已打开的详情。
    private func entryModel(for entryId: String) -> Entry? {
        return plazaRaw.first(where: { $0.id == entryId })
    }

    /// 按 id 反查当前可见行；单 section，section 恒为 0。
    private func indexPath(for entryId: String) -> IndexPath? {
        return indexPaths(for: entryId).first
    }

    /// 详情打开时记下该篇相对视口的位置（行顶相对可见区顶）；不在列表里时返回 nil。
    func detailReturnAnchor(for entryId: String) -> CGFloat? {
        guard let path = indexPath(for: entryId) else { return nil }
        tableView.layoutIfNeeded()
        return tableView.rectForRow(at: path).origin.y - tableView.contentOffset.y
    }


    /// 详情关闭时把该篇放回打开时的视口位置；已在原位（±1pt）或不在列表里时不动。
    func restoreDetailReturnAnchor(entryId: String, viewportOffset: CGFloat) {
        guard let path = indexPath(for: entryId) else { return }
        scrollRowTop(toViewportOffset: viewportOffset, at: path)
    }

    /// 把指定行行顶放到给定的视口偏移处；已在原位（±1pt）时不动，
    /// 偏移钳制在可滚范围内（详情返回与 pill 返回位置共用）。
    private func scrollRowTop(toViewportOffset viewportOffset: CGFloat, at path: IndexPath) {
        tableView.layoutIfNeeded()
        BearyScrollAnchor.restoreDetailReturn(in: tableView, rowTop: tableView.rectForRow(at: path).origin.y, viewportOffset: viewportOffset)
    }

    /// F8：同一篇的全部可见行。
    private func indexPaths(for entryId: String) -> [IndexPath] {
        var paths: [IndexPath] = []
        let entries = plazaEntries()
        for row in entries.indices {
            if entries[row].id == entryId {
                paths.append(IndexPath(row: row, section: 0))
            }
        }
        return paths
    }

    // MARK: - feedfast：秒加载缓存 + 首屏 diff 定向更新

    /// 冷启动进页：有缓存先瞬间出缓存（不走网络、不转菊花），再后台静默
    /// 刷新；无缓存走旧全量路径（菊花 + 网络）。缓存是上次首屏窗口，
    /// 读取时再过一次有效公开过滤（限时过期/翻私密的旧篇不出缓存）。
    // 注意：本函数保持 internal（非 private）——SceneDelegate 冷启动首个 /me
    // 回包确认身份后直接调它补首帧（身份未确认时跳过的那一次）；时间线同款。
    func loadCachedFeedOrRefresh() {
        // 账号隔离：身份未确认时绝不渲染 lastKnownUserId 桶（冷启动登 demo 号
        // 却看到自己号数据的根因）；骨架加载态已由初始 isFirstLoad 撑起，
        // 等 /me 回包后容器重调本函数读本号桶。
        guard let bucket = BearyFeedCache.confirmedBucket() else {
            identityPendingFirstLoad = true
            tableView.reloadData()
            updateOverlayState()
            return
        }
        identityPendingFirstLoad = false
        feedCacheOwnerKey = bucket
        // 审计-广场：首桶即定引用缓存身份桶（同桶重调不清空，见 switchQuoteCacheOwner）。
        BearyDiaryCardCell.switchQuoteCacheOwner(to: bucket)
        // 审计 13：读盘 + 解码在缓存 IO 队列，界面先不阻塞；回包到主线程
        // 后再应用。桶已换（账号切换）时旧回包直接丢弃，不覆盖新桶内容。
        BearyFeedCache.load(bucket: bucket) { [weak self] snap in
            guard let strongSelf = self, strongSelf.feedCacheOwnerKey == bucket else { return }
            if let snap = snap {
                let head = BearyFeedCache.visibleHead(snap.entries)
                if !head.isEmpty {
                    strongSelf.plazaRaw = head
                    // 审计 14-1：快照只有可见篇、无原始游标，旧游标作废。
                    strongSelf.plazaNextPageBefore = nil
                    strongSelf.plazaNextPageBeforeId = nil
                    strongSelf.firstPageIds = head.compactMap { $0.id }
                    strongSelf.plazaHasMore = snap.hasMore
                    strongSelf.plazaReachedEnd = !snap.hasMore
                    strongSelf.plazaError = false
                    strongSelf.plazaFirstDone = true
                    strongSelf.isFirstLoad = false
                    strongSelf.lastFeedLoadAt = Date(timeIntervalSince1970: snap.savedAt)
                    strongSelf.plazaShowingSnapshot = true
                    // 切段缓存：快照落盘即算广场段拉过（随后静默刷新会再确认），
                    // 切去关注段再回来直接显快照行，不重拉。
                    strongSelf.plazaSegmentLoaded = true
                    strongSelf.tableView.reloadData()
                    strongSelf.updateOverlayState()
                    strongSelf.rebuildCarouselItems()
                    strongSelf.silentRefreshFirstPage()
                    return
                }
            }
            strongSelf.refreshAll()
        }
    }

    /// 账号/游客切换（SceneDelegate onUserChanged 在 id 真变时广播）：
    /// 桶一换，内存列表立即换桶——新身份有缓存即瞬间出缓存 + 静默刷新，
    /// 无缓存则旧行先留着当占位、后台全量 diff 对齐（广场只含有效公开篇，
    /// 游客行与新身份首屏是服务端同一批公开内容，仅 viewer 字段待刷新；
    /// 失败也保留旧行，不清空）。
    /// 冷启动 /me 回包前 currentUser 仍为 nil 时本函数不触发（id 未变），
    /// 首帧按 lastKnownUserId 桶渲染，/me 回包后这里换桶纠正 viewer 字段。
    @objc private func handleFeedUserChanged() {
        guard isViewLoaded else { return }
        // 好友第一期：切号时关注段数据属于旧身份，先回广场段再走换桶逻辑。
        if feedFollowingSegment {
            feedFollowingSegment = false
            syncHomeSegmentControl()
            updateEmptyCopyForSegment()
        }
        if let uid = SessionManager.shared.currentUser?.id {
            BearyFeedCache.rememberUserId(uid)
        } else {
            BearyFeedCache.forgetUserId()
        }
        let newBucket = BearyFeedCache.bucket(userId: SessionManager.shared.currentUser?.id)
        guard newBucket != feedCacheOwnerKey else { return }
        lastFeedLoginUserId = SessionManager.shared.currentUser?.id
        feedCacheOwnerKey = newBucket
        // 账号隔离：换桶即真实加载，首帧身份待确认态到此结束（容器补调凭此去重）。
        identityPendingFirstLoad = false
        // 切段缓存跟身份走：换桶即清两段槽与拉过标记，旧身份的行绝不
        // 经切段恢复到新身份眼前（本函数后面的快照／清表分支会重建广场段）。
        plazaSegmentCache = FeedSegmentCache()
        followingSegmentCache = FeedSegmentCache()
        plazaSegmentLoaded = false
        followingSegmentLoaded = false
        // 身份已换：旧身份的精选卡立即撤下（只留盲盒页与历史卡），新身份数据到了再重建；
        // 旧桶选中 id 绝不经换桶渲染（挑法缓存键本身也按身份分桶；历史卡是
        // 公开静态内容，不按身份分桶）。远程开关：blindbox 关掉时不留盲盒页。
        plazaCarouselView.setItems(blindBoxFirstItems())
        // 审计-广场（跨身份缓存残留，高）：换桶同步清空引用缓存——旧身份
        // 拉到的引用正文绝不留给新身份/游客渲染；读盘回包是新桶内容，
        // 其引用仍走 fetch 现拉，不依赖旧缓存。
        BearyDiaryCardCell.switchQuoteCacheOwner(to: newBucket)
        revalidateGeneration += 1
        isRevalidating = false
        hideNewContentPill()
        pendingPlaza = nil
        clearPillReturnAnchor()
        // 审计 13：同 loadCachedFeedOrRefresh，读盘异步；桶又换时旧回包丢弃。
        BearyFeedCache.load(bucket: newBucket) { [weak self] snap in
            guard let strongSelf = self, strongSelf.feedCacheOwnerKey == newBucket else { return }
            if let snap = snap {
            let head = BearyFeedCache.visibleHead(snap.entries)
            if !head.isEmpty {
                strongSelf.plazaRaw = head
                // 审计 14-1：快照只有可见篇、无原始游标，旧身份的旧游标作废。
                strongSelf.plazaNextPageBefore = nil
                strongSelf.plazaNextPageBeforeId = nil
                strongSelf.firstPageIds = head.compactMap { $0.id }
                strongSelf.plazaHasMore = snap.hasMore
                strongSelf.plazaReachedEnd = !snap.hasMore
                strongSelf.plazaError = false
                strongSelf.plazaFirstDone = true
                strongSelf.isFirstLoad = false
                strongSelf.lastFeedLoadAt = Date(timeIntervalSince1970: snap.savedAt)
                strongSelf.plazaShowingSnapshot = true
                // 切段缓存：快照落盘即算广场段拉过（随后静默刷新会再确认）。
                strongSelf.plazaSegmentLoaded = true
                strongSelf.tableView.reloadData()
                strongSelf.updateOverlayState()
                strongSelf.rebuildCarouselItems()
                strongSelf.silentRefreshFirstPage()
                return
            }
        }
        // 账号隔离：新桶无缓存时先清表再拉——旧身份的行（含旧身份的 viewer 态）
        // 绝不留给新身份当占位；失败时 refreshAll 自会定失败态，不恢复旧行。
        // bypass 强制走全量首拉而非 since 增量（since 只前插新篇、不刷新旧行 viewer 字段）。
        strongSelf.plazaRaw = []
        strongSelf.plazaNextPageBefore = nil
        strongSelf.plazaNextPageBeforeId = nil
        strongSelf.firstPageIds = []
        strongSelf.tableView.reloadData()
        strongSelf.plazaHasMore = true
        strongSelf.plazaReachedEnd = false
        strongSelf.plazaError = false
        strongSelf.refreshAllBypassInFlight = true
        strongSelf.refreshAll()
        // 首拉已同步置 plazaLoading：空态在此时必藏，不闪旧身份空态。
        strongSelf.updateOverlayState()
        }
    }

    /// 后台静默刷新：不转菊花、不清表、不 toast，失败静默保留旧内容。
    /// 在途已有首拉/revalidate 时不重复发（代际 + loading 双守卫）。
    private func silentRefreshFirstPage() {
        if plazaLoading || isRevalidating { return }
        revalidateGeneration += 1
        loadPlazaFirstPage(diffMode: true, silent: true)
    }

    /// 结构变化后把当前窗口写回缓存（删篇/举报/拉黑/翻私密）。
    /// 只存窗口内仍有效的篇（广场段有效公开、正在关注段另含仅好友）；
    /// 翻私密的篇会被过滤掉，下次冷启动绝不从缓存里把它露给他人视角。
    /// C-P0-7：写回上限改 snapshotEntryLimit（原首屏 12 会截掉已分页
    /// 加载的尾部）；段守卫写盘——当前段 live 写回本段桶，广场段口径不动。
    private func persistFeedHead() {
        guard let bucket = feedCacheOwnerKey else { return }
        let head = Array(plazaRaw.prefix(BearyFeedCache.snapshotEntryLimit))
        if feedFollowingSegment {
            BearyFeedCache.save(bucket: followingCacheBucket, entries: head, hasMore: plazaHasMore, includeFriendsOnly: true)
        } else {
            BearyFeedCache.save(bucket: bucket, entries: head, hasMore: plazaHasMore)
        }
    }

    /// 展示字段指纹（内容/图片/天气/气温/标题/引用/作者/公开态/限时）：
    /// 变了才 reloadRows；只变互动字段时走就地同步，不重建行。
    /// 审计 4：此前缺 temperatureC——只改气温时指纹不变，广场恒显旧气温。
    private func feedDisplayFingerprint(_ e: Entry) -> String {
        let images = (e.images ?? []).joined(separator: ",")
        let dims = (e.imgDims ?? [:]).map { "\($0.key):\($0.value.map(String.init).joined(separator: "x"))" }.sorted().joined(separator: ",")
        return [e.content ?? "", images, dims, e.weather ?? "", e.temperatureC.map(String.init) ?? "", e.title ?? "", e.quoteId ?? "", e.authorName ?? "", e.authorAvatar ?? "", "\(e.authorPlus ?? 0)", "\(e.publishedAt ?? 0)", "\(e.isPublic ?? false)", "\(e.ephemeralUntil ?? 0)", e.mentionedName ?? "", e.locationName ?? "", e.locationDistrict ?? ""].joined(separator: "|")
    }

    /// 互动字段指纹（赞数/已赞/已收藏/收藏数/回应）：只变这些时，
    /// 可见行就地 syncInteraction，不 reloadRows（不重建图片栈/正文/
    /// 引用，不重启表情播放器，不碰展开态）。
    private func feedInteractionFingerprint(_ e: Entry) -> String {
        let emotes = (e.emotes ?? []).map { "\($0.emote ?? ""):\($0.count ?? 0):\($0.mine ?? false)" }.joined(separator: ",")
        return ["\(e.likeCount ?? 0)", "\(e.likedByMe ?? false)", "\(e.bookmarkedByMe ?? false)", "\(e.bookmarkCount ?? 0)", emotes].joined(separator: "|")
    }

    /// 首屏 diff 定向更新（下拉刷新/静默刷新/revalidate/pill 共用）：
    /// 新列表 = fresh 头 + 旧尾部（分页已加载的尾部不在回包里，绝不能丢）；
    /// 窗口内被新篇挤出去的旧行（如旧 A12，新首屏 B、A1～A11 不含它）不是
    /// 消失了，只是滑出首屏窗口——保留为尾部头，接在 fresh 后面（见下
    /// 衔接校验）；窗口内真消失的行（比 fresh 末条新却不在回包里）才删；
    /// 增按新下标插；顺序变了逐行 move（move 保留 cell 实例，展开态不丢）；
    /// 内容变了只 reload 变了的可见行，仅互动变了就地同步。整表 reloadData
    /// 在此路径绝不出现，已展开内容永不折叠（展开态本就由 expandedEntryIds
    /// 持久化，move/insert/delete 均不重建已有 cell）。
    private func applyFirstPageDiff(_ fresh: [Entry], hasMoreOverride: Bool? = nil) {
        // 关注流二次过滤（仅 following 段；旧尾部已在各自入池时滤过）。
        let fresh = feedFollowingSegment ? filteredFollowingEntries(fresh) : fresh
        // 兜底：旧表里有无 id 行时下标模拟不再可靠（服务端正常数据恒有 id），
        // 此时退回整表替换保正确性，不走 diff（只影响脏数据场景）。
        if plazaRaw.contains(where: { $0.id == nil || $0.id!.isEmpty }) {
            plazaRaw = fresh
            firstPageIds = fresh.compactMap { $0.id }
            plazaHasMore = hasMoreOverride ?? (fresh.count >= firstPageLimit)
            plazaReachedEnd = !(hasMoreOverride ?? (fresh.count >= firstPageLimit))
            plazaError = false
            clearPlazaGapState()
            lastFeedLoadAt = Date()
            // C-P0-7：段守卫写盘——正在关注段公开篇不得混入广场桶；
            // 本分支整表替换，fresh 即完整列表，仅好友篇只进 "-following" 桶。
            saveCurrentFeedHead(entries: fresh, hasMore: plazaHasMore)
            plazaLoading = false
            tableView.reloadData()
            updateOverlayState()
            maybeEndRefreshing()
            return
        }
        // 去重（服务端不应下发重复 id；万一有取首次出现，防行数对不上）。
        var seenFresh = Set<String>()
        var deduped: [Entry] = []
        for e in fresh {
            guard let id = e.id, !id.isEmpty, !seenFresh.contains(id) else { continue }
            seenFresh.insert(id)
            deduped.append(e)
        }
        let freshIds = deduped.compactMap { $0.id }
        let freshSet = Set(freshIds)
        let oldEntries = plazaRaw
        var oldIndexById: [String: Int] = [:]
        for (i, e) in oldEntries.enumerated() {
            if let id = e.id, oldIndexById[id] == nil { oldIndexById[id] = i }
        }
        // 体验检查第 2 项·首屏衔接：窗口内消失的旧行不再一律删。旧首屏
        // A1～A12、新首屏 B、A1～A11 时，A12 只是被 B 挤出首屏窗口，不是
        // 消失了——旧写法把它删掉、又清掉分页游标，下一页从更旧的可见末条
        //（A13）推导 before，服务端只回比 A13 更旧的条目，A12 永远拉不
        // 回来。故窗口内消失的旧行以 fresh 末条游标校验衔接：排序键不新于
        // fresh 末条的，确实排在新窗口之后，保留为尾部头接在 fresh 后面；
        // 比 fresh 末条新的窗口内消失行才是真消失（删帖/撤回），仍删。
        // fresh 为空时无末条游标可校验，窗口行一律不保留（回落旧口径）。
        // 所有保留的旧行（窗口挤出 + 分页尾部）都按本段口径重过滤：广场段
        // isEffectivelyPublic，正在关注段 filteredFollowingEntries（仅好友
        // 篇合法，不能拿纯公开口径误杀）——此前分页尾部原样追加，过期/
        // 翻私密的旧行会借 diff 回到表上。被重过滤筛掉的旧行与删行同一批
        // 删，模型与批更新行数仍对得上（旧 [A,B]、新 [C,A] 时 B 仍删、A 留）。
        let oldFirstPageIdSet = Set(firstPageIds)
        let freshLastKey = deduped.last.flatMap { feedSortKey($0) }
        var newList: [Entry] = deduped
        for e in oldEntries {
            guard let id = e.id, !freshSet.contains(id) else { continue }
            let visible = feedFollowingSegment
                ? !filteredFollowingEntries([e]).isEmpty
                : BearyEphemeral.isEffectivelyPublic(e)
            guard visible else { continue }
            if oldFirstPageIdSet.contains(id) {
                guard let key = feedSortKey(e), let lastKey = freshLastKey, key <= lastKey else { continue }
            }
            newList.append(e)
        }
        let newIds = newList.compactMap { $0.id }
        // 行更新判定（按旧模型比对；模型随后整体换新）。
        struct FeedRowUpdate { let index: Int; let entry: Entry; let interactionOnly: Bool }
        var updates: [FeedRowUpdate] = []
        for (newIdx, e) in newList.enumerated() {
            guard let id = e.id, let oldIdx = oldIndexById[id] else { continue }
            let old = oldEntries[oldIdx]
            if feedDisplayFingerprint(old) != feedDisplayFingerprint(e) {
                updates.append(FeedRowUpdate(index: newIdx, entry: e, interactionOnly: false))
            } else if feedInteractionFingerprint(old) != feedInteractionFingerprint(e) {
                updates.append(FeedRowUpdate(index: newIdx, entry: e, interactionOnly: true))
            }
        }
        // 删：旧表里不在新列表里的行（窗口内真消失 + 重过滤筛掉的旧行，
        // 含分页尾部里过期/翻私密的）+ 之前挂着的失败行（成功即清失败态）。
        // 保留的旧行（窗口挤出尾部头 + 分页尾部）已在新列表里，不在此列，
        // 故模型与批更新行数对得上。
        var deletePaths: [IndexPath] = []
        var deleteOldIndices: [Int] = []
        var deletedIdxSeen = Set<Int>()
        let newIdSet = Set(newIds)
        for (idx, e) in oldEntries.enumerated() {
            guard let id = e.id, !newIdSet.contains(id), !deletedIdxSeen.contains(idx) else { continue }
            deletedIdxSeen.insert(idx)
            deletePaths.append(IndexPath(row: idx, section: 0))
            deleteOldIndices.append(idx)
        }
        if plazaError {
            deletePaths.append(IndexPath(row: oldEntries.count, section: 0))
        }
        // 增：fresh 里旧表没有的 id，按新表下标插。
        var insertPaths: [IndexPath] = []
        for (newIdx, e) in newList.enumerated() {
            guard let id = e.id, oldIndexById[id] == nil else { continue }
            insertPaths.append(IndexPath(row: newIdx, section: 0))
        }
        plazaRaw = newList
        firstPageIds = freshIds
        plazaHasMore = hasMoreOverride ?? (deduped.count >= firstPageLimit)
        plazaReachedEnd = !(hasMoreOverride ?? (deduped.count >= firstPageLimit))
        plazaError = false
        clearPlazaGapState()
        lastFeedLoadAt = Date()
        // C-P0-7：段守卫写盘——传合并后完整列表 newList（含分页尾部），
        // 只传首屏 deduped 会把已分页的尾部从磁盘快照里截掉；正在关注段
        // 公开篇不得混入广场桶，仅好友篇只进 "-following" 桶。
        saveCurrentFeedHead(entries: newList, hasMore: plazaHasMore)
        plazaLoading = false
        // 删+增一批做（删用旧下标、增用新下标）；随后按模拟出的视觉顺序
        // 逐行 move 到新顺序，最后只刷内容变了的可见行。
        let applyMovesAndUpdates = { [weak self] in
            guard let strongSelf = self else { return }
            // 模拟批后视觉顺序：旧 id 删掉被删行，再按新下标升序插新行
            // （升序插时每个新下标恰好等于当前应插位置，见批内注释推导）。
            var visual = oldEntries.compactMap { $0.id }
            for idx in deleteOldIndices.sorted(by: >) {
                if idx < visual.count { visual.remove(at: idx) }
            }
            let insertItems = insertPaths.compactMap { (path) -> (row: Int, id: String)? in
                guard let id = newList[path.row].id else { return nil }
                return (row: path.row, id: id)
            }.sorted { $0.row < $1.row }
            for item in insertItems {
                if item.row <= visual.count { visual.insert(item.id, at: item.row) }
            }
            var guardSteps = 0
            while visual != newIds && guardSteps < 100 {
                guardSteps += 1
                var mismatch = 0
                while mismatch < min(visual.count, newIds.count) && visual[mismatch] == newIds[mismatch] {
                    mismatch += 1
                }
                if mismatch >= newIds.count || mismatch >= visual.count { break }
                guard let from = visual[(mismatch + 1)...].firstIndex(of: newIds[mismatch]) else { break }
                strongSelf.tableView.beginUpdates()
                strongSelf.tableView.moveRow(at: IndexPath(row: from, section: 0), to: IndexPath(row: mismatch, section: 0))
                strongSelf.tableView.endUpdates()
                let movedId = visual.remove(at: from)
                visual.insert(movedId, at: mismatch)
            }
            let visible = strongSelf.tableView.indexPathsForVisibleRows ?? []
            for u in updates {
                let path = IndexPath(row: u.index, section: 0)
                guard visible.contains(path) else { continue }
                if u.interactionOnly {
                    if let cell = strongSelf.tableView.cellForRow(at: path) as? BearyDiaryCardCell {
                        cell.syncInteraction(entryId: u.entry.id ?? "", likeCount: u.entry.likeCount, likedByMe: u.entry.likedByMe, bookmarkedByMe: u.entry.bookmarkedByMe, emotes: u.entry.emotes)
                    }
                } else {
                    strongSelf.tableView.reloadRows(at: [path], with: .none)
                }
            }
            strongSelf.updateOverlayState()
            strongSelf.maybeEndRefreshing()
        }
        if deletePaths.isEmpty && insertPaths.isEmpty {
            applyMovesAndUpdates()
            return
        }
        tableView.performBatchUpdates({
            if !deletePaths.isEmpty { self.tableView.deleteRows(at: deletePaths, with: .none) }
            if !insertPaths.isEmpty { self.tableView.insertRows(at: insertPaths, with: .none) }
        }, completion: { [weak self] _ in
            guard let strongSelf = self else { return }
            applyMovesAndUpdates()
            // R7（审计五轮）：本批新行错峰淡入（kind .pagination；只播
            // 可见新行，已有行不重播）。首屏不走这里——首屏入场由
            // finishFirstLoadIfNeeded 另播（kind .firstLoad）；isFirstLoad
            // 守卫兜底，防首屏 diff 万一走到这里时重播两次。
            if !insertPaths.isEmpty && !strongSelf.isFirstLoad {
                strongSelf.staggerFadeCells(at: insertPaths, kind: .pagination)
            }
        })
    }

    // MARK: - F10 后台 revalidate 与新内容 pill

    /// 回到首页时：首拉已完成且缓存超 60 秒，才在后台重拉（不闪 spinner、不清模型）。
    private func revalidateIfNeeded() {
        // 正在关注段不走广场后台 revalidate（那路只拉 plaza、会把广场
        // 新篇 diff 进关注段；关注段重拉走切段/下拉/好友变化广播）。
        guard !feedFollowingSegment else { return }
        if isFirstLoad || isRevalidating || plazaLoading { return }
        if let last = lastFeedLoadAt, Date().timeIntervalSince(last) < 60 { return }
        isRevalidating = true
        let generation = revalidateGeneration
        var freshPlaza: [Entry]?
        var plazaDone = false
        let finish = { [weak self] in
            guard let strongSelf = self else { return }
            if plazaDone == false { return }
            strongSelf.isRevalidating = false
            if generation != strongSelf.revalidateGeneration { return }
            guard let newPlaza = freshPlaza else { return }
            strongSelf.lastFeedLoadAt = Date()
            let oldPlazaHead = strongSelf.plazaEntries().first?.id
            let headChanged = (newPlaza.first?.id != nil && newPlaza.first?.id != oldPlazaHead)
            // 读到深处（相对位移 >600，即 y + contentInset.top，与滚动藏栏同口径）且头条变了：只把真正的新篇挂 pill，点了才换上（网页 showNewPill 同口径）；
            // 否则静默 diff 换上（只动变了的行，不动滚动位）。
            if headChanged && !strongSelf.isNearFeedTop {
                let knownIds = Set(strongSelf.plazaEntries().compactMap { $0.id })
                let newItems = newPlaza.filter { entry in
                    guard let entryId = entry.id else { return false }
                    return !knownIds.contains(entryId)
                }
                if !newItems.isEmpty {
                    strongSelf.pendingPlaza = newItems
                    strongSelf.updateNewContentPillTitle()
                    strongSelf.showNewContentPill()
                    return
                }
            }
            strongSelf.applyFirstPageDiff(newPlaza)
        }
        BearyAPI.shared.fetchEntries(scope: .plaza, limit: firstPageLimit) { [weak self] result in
            DispatchQueue.main.async {
                if case .success(let list) = result {
                    // 审计-广场：后台 revalidate 只拉 plaza（上 guard 已拦关注段），
                    // 同首拉口径滤掉非有效公开篇，不让过期/翻私密篇经 diff 回到广场。
                    freshPlaza = (list.entries ?? []).filter { BearyEphemeral.isEffectivelyPublic($0) }
                }
                plazaDone = true
                finish()
            }
        }
    }

    /// 首页定时刷新起表（进页起表，见 handlePageEnter；已在跑不重复建）。
    private func startHomePollTimer() {
        guard homePollTimer == nil else { return }
        let timer = Timer(timeInterval: homePollInterval, repeats: true) { [weak self] _ in
            self?.pollHomeForNewEntries()
        }
        RunLoop.main.add(timer, forMode: .common)
        homePollTimer = timer
    }

    private func stopHomePollTimer() {
        homePollTimer?.invalidate()
        homePollTimer = nil
    }

    /// 切后台停表；回来只在本页可见时重开并立即拉一次（切走的页不拉）。
    @objc private func handleAppDidEnterBackground() {
        stopHomePollTimer()
    }

    @objc private func handleAppWillEnterForeground() {
        guard isViewLoaded, view.window != nil, !view.isHidden else { return }
        startHomePollTimer()
        pollHomeForNewEntries()
    }

    /// 是否在顶部：相对位移 ≤600pt，与后台 revalidate 的深处口径同值。
    private var isNearFeedTop: Bool {
        tableView.contentOffset.y + tableView.contentInset.top <= homeDeepScrollThreshold
    }

    /// 新内容 pill 顶距：跟失败条同口径（顶栏高 108 + 间隙 8）；失败条在显时
    /// pill 再下移一条横幅高（44 横幅高 + 8 间隙），避免两者重叠。
    private func updateNewContentPillTop() {
        let base = (headerTopInsetVisible ? 108 : 0) + 8 + BearyDeveloperMode.shared.devBannerInset
        let bannerOffset: CGFloat = refreshFailedBanner.isHidden ? 0 : 44 + 8
        newContentPillTopConstraint?.constant = base + bannerOffset
    }

    /// pill 文案写条数（“3 条新日记”）；无待定内容时不调。
    private func updateNewContentPillTitle() {
        let count = pendingPlaza?.count ?? 0
        guard count > 0 else { return }
        let format = NSLocalizedString("feed.pill.new_entries", comment: "")
        newContentPill.setTitle(String(format: format, count), for: .normal)
    }

    /// since 新篇前插（loadPlazaSince／定时轮询／pill 点按共用）：模型换头、
    /// 只插新行、旧行不动、不动滚动位；staggerNewRows 时新行错峰淡入
    ///（pill 点按与顶部直插走这路，下拉 since 沿旧口径不补错峰）。
    private func prependNewEntries(_ newItems: [Entry], staggerNewRows: Bool) {
        guard !newItems.isEmpty else { return }
        let oldCount = plazaRaw.count
        plazaRaw = newItems + plazaRaw
        firstPageIds = plazaRaw.prefix(firstPageLimit).compactMap { $0.id }
        plazaLoading = false
        plazaFirstPageInFlight = false
        plazaFirstDone = true
        plazaError = false
        plazaShowingSnapshot = false
        setRefreshFailedBannerVisible(false)
        plazaHasGap = false
        plazaGapCursor = nil
        lastFeedLoadAt = Date()
        BearyTimelinePrefetch.maybePrefetch()
        // C-P0-7：段守卫写盘（同首拉守卫），传完整 plazaRaw，
        // 正在关注段的仅好友篇也落盘（只进 "-following" 桶）。
        saveCurrentFeedHead(entries: plazaRaw, hasMore: plazaHasMore)
        rebuildCarouselItems()
        let indexPaths = (0..<newItems.count).map { IndexPath(row: $0, section: 0) }
        BearyLoadingUX.appendRowsIfConsistent(tableView: tableView, oldCount: oldCount, insert: {
            tableView.performBatchUpdates({
                tableView.insertRows(at: indexPaths, with: .none)
            }, completion: { [weak self] _ in
                guard let self else { return }
                if staggerNewRows, !self.isFirstLoad {
                    self.staggerFadeCells(at: indexPaths, kind: .pagination)
                }
            })
        }, fallback: {
            tableView.reloadData()
        })
        finishFirstLoadIfNeeded()
        updateOverlayState()
        maybeEndRefreshing()
    }

    /// 定时刷新一拍：只拉比当前顶部更新的日记（since 游标，广场／关注段同走
    /// feedScope）。静默失败（不亮失败条、不清旧列表，下一拍再试）；缺口
    /// 不处理（留给下拉／重拉的缺口重试）。在顶部直接前插，读到深处先挂
    /// pill、点了才换上。
    private func pollHomeForNewEntries() {
        guard isViewLoaded, view.window != nil, !view.isHidden,
              UIApplication.shared.applicationState == .active,
              !isFirstLoad, plazaFirstDone, !plazaLoading, !isRevalidating,
              !isCustomPullRefreshing, !plazaHasGap else { return }
        guard let head = plazaRaw.first else { return }
        guard let cursor = feedSortKey(head), let headId = head.id, !headId.isEmpty else { return }
        let generation = revalidateGeneration
        let scopeRaw = feedScope.rawValue
        let knownIds = Set(plazaRaw.compactMap { $0.id })
        let pendingIds = Set((pendingPlaza ?? []).compactMap { $0.id })
        plazaLoading = true
        plazaFirstPageInFlight = true
        BearyAPI.shared.fetchEntriesSince(
            scope: feedScope, since: cursor, sinceId: headId,
            sortKey: { [weak self] entry in
                guard let self = self else { return nil }
                return self.feedSortKey(entry)
            }, knownIds: knownIds
        ) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                // 代际／段变了的在途回包直接丢弃，plazaLoading 不复位（已归新请求所有）。
                guard generation == strongSelf.revalidateGeneration, scopeRaw == strongSelf.feedScope.rawValue else {
                    strongSelf.maybeEndRefreshing()
                    return
                }
                switch result {
                case .failure:
                    strongSelf.plazaLoading = false
                    strongSelf.plazaFirstPageInFlight = false
                    strongSelf.maybeEndRefreshing()
                case .success(let result):
                    strongSelf.plazaLoading = false
                    strongSelf.plazaFirstPageInFlight = false
                    // 缺口不处理：游标与缺口态留给下拉／重拉，静默等下一拍。
                    guard result.hasGap == false else {
                        strongSelf.maybeEndRefreshing()
                        return
                    }
                    let scopeFiltered = strongSelf.feedFollowingSegment ? result.entries : result.entries.filter { BearyEphemeral.isEffectivelyPublic($0) }
                    let newItems = (strongSelf.feedFollowingSegment ? strongSelf.filteredFollowingEntries(scopeFiltered) : scopeFiltered).filter { entry in
                        guard let entryId = entry.id else { return false }
                        return !knownIds.contains(entryId) && !pendingIds.contains(entryId)
                    }
                    guard !newItems.isEmpty else {
                        strongSelf.lastFeedLoadAt = Date()
                        strongSelf.maybeEndRefreshing()
                        return
                    }
                    strongSelf.lastFeedLoadAt = Date()
                    if strongSelf.isNearFeedTop {
                        strongSelf.prependNewEntries(newItems, staggerNewRows: true)
                        return
                    }
                    strongSelf.pendingPlaza = (strongSelf.pendingPlaza ?? []) + newItems
                    strongSelf.updateNewContentPillTitle()
                    strongSelf.showNewContentPill()
                    strongSelf.maybeEndRefreshing()
                }
            }
        }
    }

    /// M5：“有新内容”pill 出现/消失：0.26s 淡入 + 轻微上滑；减动效直设终值。
    private func showNewContentPill() {
        updateNewContentPillTitle()
        // 新的待定内容取代了旧的返回锚点：旧“回到刚才的位置”入口即丢，
        // 下次点 pill 时重新记当前位置。
        clearPillReturnAnchor()
        if newContentPill.isHidden == false {
            newContentPill.layer.removeAllAnimations()
            newContentPill.alpha = 1
            newContentPill.transform = .identity
            return
        }
        newContentPill.isHidden = false
        if UIAccessibility.isReduceMotionEnabled {
            newContentPill.alpha = 1
            newContentPill.transform = .identity
            return
        }
        newContentPill.alpha = 0
        newContentPill.transform = CGAffineTransform(translationX: 0, y: 8)
        UIView.animate(withDuration: BearyMotion.normal) {
            self.newContentPill.alpha = 1
            self.newContentPill.transform = .identity
        }
    }

    private func hideNewContentPill() {
        if newContentPill.isHidden { return }
        if UIAccessibility.isReduceMotionEnabled {
            newContentPill.isHidden = true
            newContentPill.alpha = 1
            newContentPill.transform = .identity
            return
        }
        UIView.animate(withDuration: BearyMotion.normal, animations: {
            self.newContentPill.alpha = 0
            self.newContentPill.transform = CGAffineTransform(translationX: 0, y: -8)
        }, completion: { [weak self] _ in
            self?.newContentPill.isHidden = true
            self?.newContentPill.alpha = 1
            self?.newContentPill.transform = .identity
        })
    }

    @objc private func newContentPillTapped() {
        guard let pending = pendingPlaza, !pending.isEmpty else {
            hideNewContentPill()
            return
        }
        // 点按前记下当前阅读位置（首个可见篇），点后顶部出“回到刚才的位置”。
        capturePillReturnAnchor()
        pendingPlaza = nil
        hideNewContentPill()
        // 待定内容只是新篇（非整页）：只插新行、已有行不重建、不重播动效，
        // 再回顶。新行错峰淡入（kind .pagination；2026-11-11 定版：
        // pill 点按也补错峰）。
        prependNewEntries(pending, staggerNewRows: true)
        tableView.setContentOffset(CGPoint(x: 0, y: -tableView.contentInset.top), animated: false)
        if pillReturnAnchor != nil {
            showPreviousPositionPill()
        }
    }

    /// 点 pill 前记下首个可见篇的阅读位置（复用详情返回的
    /// detailReturnAnchor 口径：行顶相对视口顶的偏移）；表空、无可见行
    /// 或取不到偏移时不记，点后不出返回入口。
    private func capturePillReturnAnchor() {
        guard let firstVisible = tableView.indexPathsForVisibleRows?.sorted().first else {
            pillReturnAnchor = nil
            return
        }
        let entries = plazaEntries()
        guard entries.indices.contains(firstVisible.row),
              let entryId = entries[firstVisible.row].id, !entryId.isEmpty,
              let offset = detailReturnAnchor(for: entryId) else {
            pillReturnAnchor = nil
            return
        }
        let previousId: String? = {
            guard firstVisible.row > 0, let id = entries[firstVisible.row - 1].id, !id.isEmpty else { return nil }
            return id
        }()
        let nextId: String? = {
            guard entries.indices.contains(firstVisible.row + 1), let id = entries[firstVisible.row + 1].id, !id.isEmpty else { return nil }
            return id
        }()
        pillReturnAnchor = PillReturnAnchor(
            entryId: entryId,
            viewportOffset: offset,
            row: firstVisible.row,
            previousId: previousId,
            nextId: nextId
        )
    }

    /// “回到刚才的位置”pill 出现/消失：与新内容 pill 同动效
    ///（0.26s 淡入 + 轻微上滑；减动效直设终值）。
    private func showPreviousPositionPill() {
        if previousPositionPill.isHidden == false {
            previousPositionPill.layer.removeAllAnimations()
            previousPositionPill.alpha = 1
            previousPositionPill.transform = .identity
            return
        }
        previousPositionPill.isHidden = false
        if UIAccessibility.isReduceMotionEnabled {
            previousPositionPill.alpha = 1
            previousPositionPill.transform = .identity
            return
        }
        previousPositionPill.alpha = 0
        previousPositionPill.transform = CGAffineTransform(translationX: 0, y: 8)
        UIView.animate(withDuration: BearyMotion.normal) {
            self.previousPositionPill.alpha = 1
            self.previousPositionPill.transform = .identity
        }
    }

    private func hidePreviousPositionPill() {
        if previousPositionPill.isHidden { return }
        if UIAccessibility.isReduceMotionEnabled {
            previousPositionPill.isHidden = true
            previousPositionPill.alpha = 1
            previousPositionPill.transform = .identity
            return
        }
        UIView.animate(withDuration: BearyMotion.normal, animations: {
            self.previousPositionPill.alpha = 0
            self.previousPositionPill.transform = CGAffineTransform(translationX: 0, y: -8)
        }, completion: { [weak self] _ in
            self?.previousPositionPill.isHidden = true
            self?.previousPositionPill.alpha = 1
            self?.previousPositionPill.transform = .identity
        })
    }

    /// 返回入口作废：锚点清掉、pill 藏起（切段／换号／新内容到达／手动下滚时调）。
    private func clearPillReturnAnchor() {
        pillReturnAnchor = nil
        hidePreviousPositionPill()
    }

    /// “回到刚才的位置”：先按锚点篇 id＋偏移定位；锚点篇不在新列表里时
    /// 取点按前相邻的上一篇／下一篇定位（上一篇优先）；相邻篇也不在时
    /// 按旧行号钳制到最近行定位；表空时停在顶部。定位后入口即消失（一次有效）。
    @objc private func previousPositionPillTapped() {
        hidePreviousPositionPill()
        guard let anchor = pillReturnAnchor else { return }
        pillReturnAnchor = nil
        if indexPath(for: anchor.entryId) != nil {
            restoreDetailReturnAnchor(entryId: anchor.entryId, viewportOffset: anchor.viewportOffset)
            return
        }
        for neighbourId in [anchor.previousId, anchor.nextId].compactMap({ $0 }) {
            if indexPath(for: neighbourId) != nil {
                restoreDetailReturnAnchor(entryId: neighbourId, viewportOffset: anchor.viewportOffset)
                return
            }
        }
        let entries = plazaEntries()
        guard !entries.isEmpty else { return }
        let row = min(max(anchor.row, 0), entries.count - 1)
        scrollRowTop(toViewportOffset: anchor.viewportOffset, at: IndexPath(row: row, section: 0))
    }

    /// M1：新行错峰淡入 + 轻微上滑（只针对本批新行，已有行不重播；减动效直设终值）。
    /// 调用方只传新行——分页走 insertPlazaRows 的 inserted（oldCount..<newCount）、
    /// 首屏重拉／后台重校验／pill 点按走 applyFirstPageDiff 内补位的 insertPaths
    ///（kind .pagination）、首屏走 isFirstLoad 一次性可见行；其余 reloadData
    /// 路径不调本函数。故无需 animatedRowIds 防重播集合，stagger 现状无问题。
    /// 注：此前注释所称重校验走“diff 出的 newPaths”已过期——全文件不存在
    /// newPaths 标识，applyFirstPageDiff 在 R7 之前从未调 staggerFadeCells。
    /// 审计 r16 第 10 项：步进／位移走 BearyEntranceConfig（首屏 60ms／8pt、
    /// 分页 30ms／8pt），与时间线共用一套配置。
    private func staggerFadeCells(at paths: [IndexPath], kind: BearyEntranceConfig.Kind) {
        if UIAccessibility.isReduceMotionEnabled { return }
        let visible = tableView.indexPathsForVisibleRows ?? []
        var order = 0
        for path in paths where visible.contains(path) {
            guard let cell = tableView.cellForRow(at: path) else { continue }
            cell.alpha = 0
            cell.transform = CGAffineTransform(translationX: 0, y: BearyEntranceConfig.yOffset(for: kind))
            let delay = BearyEntranceConfig.delay(for: kind, order: order)
            order += 1
            UIView.animate(withDuration: BearyEntranceConfig.duration, delay: delay, options: [.allowUserInteraction], animations: {
                cell.alpha = 1
                cell.transform = .identity
            }, completion: nil)
        }
    }

    /// M1：广场追加只插新行；末页或结构对不上时走整表兜底（无更多文字行已按网页口径去掉）。
    private func insertPlazaRows(oldCount: Int, wasError: Bool) -> Bool {
        guard wasError == false, plazaError == false, plazaReachedEnd == false else { return false }
        let section = 0
        guard section < tableView.numberOfSections else { return false }
        let newCount = plazaEntries().count
        guard newCount > oldCount else { return false }
        let inserted = (oldCount..<newCount).map { IndexPath(row: $0, section: section) }
        tableView.performBatchUpdates({
            self.tableView.insertRows(at: inserted, with: .none)
        }, completion: { [weak self] _ in self?.staggerFadeCells(at: inserted, kind: .pagination) })
        return true
    }

    /// 只刷新可见行：不可见时不调用 reloadRows（避免 UITableView 对屏外行做无用功与潜在警告）。
    private func reloadRowIfVisible(_ path: IndexPath) {
        if tableView.indexPathsForVisibleRows?.contains(path) == true {
            tableView.reloadRows(at: [path], with: .none)
        }
    }

    // MARK: - 覆盖层状态

    private func finishFirstLoadIfNeeded() {
        if plazaFirstDone && isFirstLoad {
            isFirstLoad = false
            // 加载三件套·骨架淡出：只做一次 0.26s 交叉溶解，真实行直接落
            // 最终位置，不再在淡变完成后又把刚淡出的行藏起来重播一次
            // （双重入场会闪一下；完成回调也不再补播，切页后无残留动画）。
            // 出过屏才走淡出，未出过屏走首屏错峰淡入（见下）。
            if skeletonState.finishIfShown(tableView: tableView) { return }
            // M1：首拉完成时可见行错峰淡入一次（后续重拉/后台换新不再重播）。
            staggerFadeCells(at: (tableView.indexPathsForVisibleRows ?? []).sorted(), kind: .firstLoad)
        }
    }

    /// 空态以 tableHeaderView 承载（网页空态在流顶、游客 logo 在其下方的叠放顺序；
    /// 覆盖层写法会把底部 logo 盖住，故不用覆盖层）。
    /// 盲盒批：表头改为容器（轮播常驻在上、空态文案在下），空态显隐只改容器内
    /// 空态行的挂载与否，不再把整个表头置 nil（轮播永不因空态消失）。
    private func setEmptyVisible(_ visible: Bool) {
        if visible == false {
            guard feedEmptyVisible else {
                layoutFeedBlindBoxHeader()
                return
            }
            // 80 包 A11：空态退出与进入淡入对称——0.26s 淡出后再摘空态行；
            // 减动效直接摘行；退出中重入空态时 token 作废旧动画（见进入分支）。
            feedEmptyVisible = false
            emptyExitToken += 1
            let token = emptyExitToken
            if UIAccessibility.isReduceMotionEnabled {
                layoutFeedBlindBoxHeader()
                emptyView.alpha = 1
            } else {
                UIView.animate(withDuration: BearyMotion.normal, animations: {
                    self.emptyView.alpha = 0
                }, completion: { [weak self] _ in
                    guard let strongSelf = self, token == strongSelf.emptyExitToken else { return }
                    strongSelf.layoutFeedBlindBoxHeader()
                    strongSelf.emptyView.alpha = 1
                })
            }
            return
        }
        let wasVisible = feedEmptyVisible
        feedEmptyVisible = true
        layoutFeedBlindBoxHeader()
        if wasVisible == false {
            // 只在首次成为 header 时播一次（viewDidLayoutSubviews 会反复调布局函数，
            // 在那里播会陷入布局循环式重播；刷新时先 false 再 true，仍会经此分支重播）。
            feedEmptyPencilView?.start()
            // 新规矩 (b)：空态首次出现淡入（已有空态不重播；减动效直显）。
            if !UIAccessibility.isReduceMotionEnabled {
                emptyView.alpha = 0
                UIView.animate(withDuration: BearyMotion.normal, animations: {
                    self.emptyView.alpha = 1
                })
            }
        } else if emptyView.alpha < 1 {
            // 80 包 A11：退出淡出进行中（model alpha 已置 0）又重入空态——作废旧退出动画、恢复不透明。
            // 进入淡入进行中 model alpha 已为 1，不会误触此分支。
            emptyExitToken += 1
            emptyView.alpha = 1
        }
    }

    /// 广场表头布局（手动帧 + 高宽守卫赋值）：表头自上而下是轮播（卡片）
    /// 与空态行；高或宽任一变化都重赋值表头——UITableView 不会因已赋值表头的
    /// frame 变化而自动跟宽，旧版只守高度时，首算的临时窄宽会一直沿用（“有时候框右侧被挤压”
    /// 的根因之一），宽变必须重赋值才跟上。
    private func layoutFeedBlindBoxHeader() {
        let width = tableView.bounds.width > 0 ? tableView.bounds.width : view.bounds.width
        guard width > 0 else { return }
        if plazaCarouselView.superview !== blindBoxHeaderWrap {
            blindBoxHeaderWrap.addSubview(plazaCarouselView)
        }
        // 表头自上而下：轮播（卡片）→ 空态。
        // 先把容器宽定到当前表宽，再算总高。
        blindBoxHeaderWrap.frame.size.width = width
        // 轮播满宽：卡片在 cell 里左右各留 16pt，静止时卡片距屏边 16pt、
        // 滑动时卡片从屏幕边缘进出（见 BearyPlazaCarouselCell.cardView）。
        plazaCarouselView.frame = CGRect(x: 0, y: 8, width: width, height: BearyPlazaCarouselView.preferredHeight)
        if feedEmptyVisible {
            if emptyView.superview !== blindBoxHeaderWrap {
                blindBoxHeaderWrap.addSubview(emptyView)
            }
        } else if emptyView.superview === blindBoxHeaderWrap {
            emptyView.removeFromSuperview()
        }
        // 首页切换已钉顶栏（容器顶栏玻璃内），不再进表头随流滚动；
        // 表头只剩轮播与空态。
        var headerBaseY = 8 + BearyPlazaCarouselView.preferredHeight + 8
        var totalHeight = headerBaseY
        if feedEmptyVisible {
            emptyView.frame = CGRect(x: 0, y: 0, width: width, height: 0)
            emptyView.setNeedsLayout()
            emptyView.layoutIfNeeded()
            let emptyHeight = emptyView.systemLayoutSizeFitting(
                CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
                withHorizontalFittingPriority: .required,
                verticalFittingPriority: .fittingSizeLevel
            ).height
            emptyView.frame = CGRect(x: 0, y: headerBaseY, width: width, height: emptyHeight)
            totalHeight += emptyHeight
        }
        blindBoxHeaderWrap.frame = CGRect(x: 0, y: 0, width: width, height: totalHeight)
        if tableView.tableHeaderView !== blindBoxHeaderWrap || abs(totalHeight - feedBlindBoxHeaderHeight) > 0.5 || abs(width - feedBlindBoxHeaderWidth) > 0.5 {
            feedBlindBoxHeaderHeight = totalHeight
            feedBlindBoxHeaderWidth = width
            tableView.tableHeaderView = blindBoxHeaderWrap
        }
        updateCentralSpinnerTop()
    }

    /// 中央转圈落点：不再固定在顶栏 +40（表头加高后该位置正落在轮播卡上，
    /// 非手势刷新时转圈会盖在卡上）。改为表头底 +16：回顶时框顶即基线
    /// （feedPullBaselineTop），故转圈顶 = 基线 + 表头高 + 16；空态时转圈已停，
    /// 表头含空态行时的落点不影响显示。只写约束常量，不触发布局循环。
    private func updateCentralSpinnerTop() {
        let top = feedPullBaselineTop() + feedBlindBoxHeaderHeight + 16
        if centralSpinnerTopConstraint?.constant != top {
            centralSpinnerTopConstraint?.constant = top
        }
    }

    /// 盲盒流程页（全屏 modal + EdgeDismiss，许愿墙同款；游客态由流程页内登录提示承接）。
    private func presentBlindBoxFlow() {
        plazaCarouselView.setPageVisible(false)
        let vc = BearyBlindBoxFlowViewController()
        vc.modalPresentationStyle = .fullScreen
        // 全站返回手势补齐：盲盒页此前只有 fadeRise、没有左边缘右滑；改走 EdgeDismiss。
        let blindBoxEdgeDismiss = BearyEdgeDismissController()
        blindBoxEdgeDismiss.attach(to: vc)
        vc.transitioningDelegate = blindBoxEdgeDismiss
        self.blindBoxEdgeDismiss = blindBoxEdgeDismiss
        present(vc, animated: BearyMotion.animated(true), completion: nil)
    }

    /// 历史上的今天页（全屏 modal + EdgeDismiss，盲盒流程页同款）。
    /// 当天 3 条＋小熊评论；只展示，不拉日记、不写入口。
    private func presentHistoryToday() {
        plazaCarouselView.setPageVisible(false)
        let vc = BearyHistoryTodayViewController()
        vc.modalPresentationStyle = .fullScreen
        let historyEdgeDismiss = BearyEdgeDismissController()
        historyEdgeDismiss.attach(to: vc)
        vc.transitioningDelegate = historyEdgeDismiss
        self.plazaHistoryEdgeDismiss = historyEdgeDismiss
        present(vc, animated: BearyMotion.animated(true), completion: nil)
    }

    /// 公告页（轮播公告卡点按）：打开公告底 sheet（与启动时公告弹窗同一入口）。
    private func presentAnnouncement(_ announcement: BearyAnnouncement) {
        plazaCarouselView.setPageVisible(false)
        BearyAnnouncementSheet.show(from: self, announcement: announcement)
    }

    /// 许愿墙页（轮播许愿墙卡点按）：打开方式复用设置页 openWishWallPage
    /// （全屏 modal + fadeRise）；停表口径与盲盒／历史同款。
    private func presentWishWall() {
        plazaCarouselView.setPageVisible(false)
        let vc = BearyWishWallViewController()
        vc.modalPresentationStyle = .fullScreen
        vc.transitioningDelegate = SceneDelegate.chrome?.fadeRiseTransitionDelegate
        present(vc, animated: BearyMotion.animated(true), completion: nil)
    }

    /// 轮播内容重建：广场段按服务端配置组装页面（盲盒 / 精选 / 历史上的今天 /
    /// 公告 / 许愿墙，顺序即配置顺序；服务端已按 enabled + 时间规则过滤）。
    /// 正在关注段不走配置，仍是盲盒页与历史卡（#2499 定版）。
    /// 配置拉不到时用缓存或内置默认（见 BearyCarouselConfigLoader），轮播不空白。
    /// 内容不变时不重置滚动位（见 BearyPlazaCarouselView.setItems）。
    /// 远程开关：blindbox 关掉时首帧/关注流不含盲盒页（入口隐藏）；点按拦截仍在 onSelectBlindBox 兜底。
    private func blindBoxFirstItems() -> [BearyPlazaCarouselItem] {
        var items: [BearyPlazaCarouselItem] = []
        if !BearyForceUpdateCenter.shared.isFeatureDisabled(.blindbox) {
            items.append(.blindBox)
        }
        items.append(.historyToday(BearyHistoryTodayLoader.cached()))
        return items
    }

    private func rebuildCarouselItems() {
        if feedFollowingSegment {
            let history = BearyHistoryTodayLoader.cached()
            plazaCarouselView.setItems(blindBoxFirstItems())
            if history == nil {
                BearyHistoryTodayLoader.load { [weak self] _ in
                    self?.rebuildCarouselItems()
                }
            }
            return
        }
        BearyCarouselConfigLoader.load { [weak self] config in
            guard let self = self else { return }
            var items: [BearyPlazaCarouselItem] = []
            for page in config.pages {
                switch page.type {
                case .featured:
                    let picks = BearyPlazaFeaturedPicker.pick(from: self.plazaRaw, count: page.count ?? BearyPlazaFeaturedPicker.pickCount)
                    items.append(contentsOf: picks.map { .featured($0) })
                case .history:
                    items.append(.historyToday(BearyHistoryTodayLoader.cached()))
                case .blindbox:
                    // 远程开关：关掉时不建盲盒页（入口隐藏）。
                    if !BearyForceUpdateCenter.shared.isFeatureDisabled(.blindbox) {
                        items.append(.blindBox)
                    }
                case .announcement:
                    if let ann = BearyAnnouncementCenter.shared.latestAnnouncement() {
                        items.append(.announcement(ann))
                    }
                case .wishwall:
                    // 远程开关：关掉时不建许愿墙页（入口隐藏）；点按拦截仍在 onSelectWishWall 兜底。
                    if !BearyForceUpdateCenter.shared.isFeatureDisabled(.wishwall) {
                        items.append(.wishWall)
                    }
                }
            }
            self.plazaCarouselView.setItems(items)
            if BearyHistoryTodayLoader.cached() == nil {
                BearyHistoryTodayLoader.load { [weak self] _ in
                    self?.rebuildCarouselItems()
                }
            }
            // 公告页在配置里、但公告列表还没拉到：补拉后重建。
            if config.pages.contains(where: { $0.type == .announcement }) && BearyAnnouncementCenter.shared.latestAnnouncement() == nil {
                BearyAnnouncementCenter.shared.fetchList { [weak self] _ in
                    self?.rebuildCarouselItems()
                }
            }
        }
    }

    @objc private func handleBlindBoxStateChanged() {
        // 计数变了：重建轮播刷新盲盒页（签名含登录态与当日计数，状态没变时不重载、
        // 不顶走正在看的页；状态变了会回第一页，正好是盲盒页）。
        rebuildCarouselItems()
        layoutFeedBlindBoxHeader()
    }

    /// 公告列表拉到：轮播里有公告页时重建（取最新一条有效公告）。
    @objc private func handleAnnouncementListChanged() {
        rebuildCarouselItems()
    }

    /// 审计-广场（引用缓存无上限）：内存警告即清空引用缓存（正文重拉即可恢复，
    /// 不丢用户数据）；失败/在途集合同清，下次 configure 按需重拉。
    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        BearyDiaryCardCell.resetQuoteFetchState()
    }

    /// 空态恢复网页口径：首拉完成、两流均无条目且均无失败时显示空态文案；
    /// 任一流失败时由失败行承担，不叠加空态；加载中不闪空态。
    private func updateOverlayState() {
        if isFirstLoad && !plazaFirstDone {
            // 加载三件套·骨架屏：首拉完成前骨架行占位，中央转圈不叠加；
            // 空态不闪（数据到了再定空态/内容/失败行）。
            if showingSkeleton { centralSpinner.stopSpinning() }
            setEmptyVisible(false)
            updateFooterView()
            return
        }
        // B 视觉文案：菊花只在首拉落袋后停；在途时不截停，否则非手势刷新
        // 一启动就被 refreshAll 末尾的本次调用同步停掉、永远转不起来。
        if plazaLoading == false {
            centralSpinner.stopSpinning()
        }
        if plazaLoading {
            setEmptyVisible(false)
        } else {
            let hasEntries = !plazaEntries().isEmpty
            setEmptyVisible(hasEntries == false && plazaError == false)
        }
        updateFooterView()
    }

    private func maybeEndRefreshing() {
        if plazaLoading { return }
        if isCustomPullRefreshing {
            endCustomPullRefresh()
            return
        }
        refreshIconView.stopSpinning()
    }

    /// 已有内容刷新失败条显隐（私信会话列表同款）：只换表顶约束，不碰
    /// contentOffset、不清列表，滚动位置不动。
    private func setRefreshFailedBannerVisible(_ visible: Bool) {
        refreshFailedBanner.isHidden = !visible
        tableViewTopToViewTopConstraint?.isActive = !visible
        tableViewTopToBannerConstraint?.isActive = visible
        updateNewContentPillTop()
    }

    @objc private func refreshFailedRetryTapped() {
        refreshAllInternal(showCentralSpinner: false)
    }

    // MARK: - 失败行 cell

    /// F18：失败态为空块形态（wifi.slash 图标 + “加载失败” + 描边重试钮），不再是行内橙字。
    /// message 为 nil 时用默认“加载失败，重试”；缺口态传缺口提示。
    private func errorCell(for tableView: UITableView, message: String? = nil, onRetry: @escaping () -> Void) -> UITableViewCell {
        if let cell = tableView.dequeueReusableCell(withIdentifier: "BearyFeedErrorCell") as? BearyFeedErrorCell {
            cell.configure(message: message)
            cell.onRetry = onRetry
            return cell
        }
        let made = BearyFeedErrorCell(style: .default, reuseIdentifier: "BearyFeedErrorCell")
        made.configure(message: message)
        made.onRetry = onRetry
        return made
    }

    /// 回应行 + 号走本文件内的底 sheet（详情页的面板为其文件私有，无法复用）；
    /// 选定后先收起面板，再由该行 cell 按条目 id 校验后走贴/摘/换逻辑。
    private func presentEmoteSheet(cell: BearyDiaryCardCell?, entryIdValue: String) {
        if entryIdValue.isEmpty { return }
        // 审计-广场（回应 Sheet 被占用静默，中）：被占用不再无声 return，
        // 给 toast 反馈（不排队：排队会让回应意图在未知弹窗关闭后才突然弹出）。
        if presentedViewController != nil {
            BearyToast.show(in: view, message: "请先关闭当前弹窗")
            return
        }
        let sheet = BearyEmotePickerSheetViewController()
        sheet.onPick = { [weak self, weak cell] pickedKey in
            let reduceMotion = UIAccessibility.isReduceMotionEnabled
            self?.dismiss(animated: reduceMotion == false) {
                cell?.handleEmoteSheetPick(entryIdValue: entryIdValue, key: pickedKey)
            }
        }
        BearySystemSheet.present(sheet, from: self)
    }

    private func wireCell(_ cell: BearyDiaryCardCell, entry: Entry) {
        // F1：点图进本文件内图片查看器（带起始下标），不再进详情。
        cell.onImageTapped = { [weak self] index, originFrame, thumbnail in
            let keys = entry.images ?? []
            self?.presentImageViewer(imageKeys: keys, liveVideos: entry.liveVideos, startIndex: index, thumbnail: thumbnail, originFrame: originFrame)
        }
        cell.onNineGridTapped = { [weak self] button in
            guard let strongSelf = self else { return }
            BearyNineGridPresenter.present(from: strongSelf, anchorView: button, imageKeys: entry.images ?? [], liveVideos: entry.liveVideos)
        }
        // F2：引用卡点按经容器走 gotoEntry 等价（容器先 fetchEntry 校验可见性再放行，私密显占位）。
        cell.onQuoteSelected = { [weak self] quoteId in
            self?.onQuoteEntrySelected?(quoteId)
        }
        cell.onTagTapped = { [weak self] tag in
            self?.openTagPage(tag)
        }
        cell.onInteractionChanged = { [weak self] changedEntryIdValue, likeCountValue, likedValue, bookmarkedValue in
            self?.applyInteraction(entryId: changedEntryIdValue, likeCount: likeCountValue, likedByMe: likedValue, bookmarkedByMe: bookmarkedValue, emotes: nil)
        }
        cell.onEmoteChanged = { [weak self] changedEntryIdValue, emotesValue in
            self?.applyInteraction(entryId: changedEntryIdValue, likeCount: nil, likedByMe: nil, bookmarkedByMe: nil, emotes: emotesValue)
        }
        cell.onEmoteAddRequested = { [weak self, weak cell] in
            self?.presentEmoteSheet(cell: cell, entryIdValue: entry.id ?? "")
        }
        cell.onRequireLogin = { [weak self] in
            // G26：cell 内 6 处未登录门控都汇到这里——登录态未知（网络失败）时不弹登录页，
            // 改即时 toast“网络不稳定，请稍后再试”；统一 toast 由容器 lane 接 onNetworkUnstable，
            // 此处是操作点的即时反馈，不与容器回调冲突（本文件不赋值 onNetworkUnstable）。
            if SessionManager.shared.authUnknown {
                if let strongSelf = self {
                    BearyToast.show(in: strongSelf.view, message: NSLocalizedString("common.network_unstable", comment: ""))
                }
                return
            }
            self?.onRequireLogin?()
        }
        cell.onActionFailed = { [weak self] in
            self?.showActionFailedToast()
        }
        cell.onEmoteFailed = { [weak self] in
            guard let strongSelf = self else { return }
            BearyToast.show(in: strongSelf.view, message: BearyRepeatedCopy.operationFailedRetry)
        }
        cell.onShareRequested = { [weak self] entryValue in
            self?.presentShareSheet(for: entryValue)
        }
        cell.onContextMenuEdit = { [weak self] in
            self?.onEditEntry?(entry)
        }
        cell.onContextMenuDelete = { [weak self] in
            self?.onDeleteEntry?(entry)
        }
        cell.onPublishTapped = { [weak self] in
            self?.handleVisibilityToggle(entryId: entry.id ?? "")
        }
        cell.onReportRequested = { [weak self] entryValue in
            guard let strongSelf = self, let entryId = entryValue.id else { return }
            BearyReportFlow.present(from: strongSelf, entryId: entryId, entryLabel: nil)
        }
        cell.onMoreRequested = { [weak self] entryValue, _ in
            self?.presentCardMoreMenu(entry: entryValue)
        }
        cell.onAuthorTapped = { [weak self] in
            if let authorId = entry.authorId {
                self?.onOpenUser?(authorId)
            }
        }
        cell.onNeedsRowReload = { [weak self, weak cell] in
            guard let strongSelf = self, let targetCell = cell else { return }
            guard let path = strongSelf.tableView.indexPath(for: targetCell) else { return }
            if strongSelf.tableView.indexPathsForVisibleRows?.contains(path) == true {
                // 引用异步落位 / 字号切换已在 cell 内就地改好内容，这里只重算行高：
                // begin/end 走 normal（0.26s）平滑伸缩（引用展开同款口径），
                // 不用 reloadRows(.none) 瞬间跳变；只刷可见行，离屏行下次布局
                // 自动取新高，行上内容不动、阅读位置不动。
                UIView.animate(withDuration: BearyMotion.normal) {
                    strongSelf.tableView.beginUpdates()
                    strongSelf.tableView.endUpdates()
                }
            }
        }
        // L21（91 包）：展开/收起专用——cell 内容已在 foldTapped 里就地改好，
        // 这里只重算行高并平滑伸缩，不 reload（reload 会丢掉正文淡入且闪一下）。
        // 收起走 performFoldHeightUpdate 锚定折叠钮（见 BearyNativeCommon），
        // 否则收起后日记会被顶到上面。
        cell.onNeedsFoldAnimation = { [weak self, weak cell] in
            guard let strongSelf = self, let targetCell = cell else { return }
            guard let path = strongSelf.tableView.indexPath(for: targetCell) else { return }
            guard strongSelf.tableView.indexPathsForVisibleRows?.contains(path) == true else { return }
            strongSelf.tableView.performFoldHeightUpdate(
                collapsing: !targetCell.isFoldExpanded,
                cell: targetCell,
                at: path,
                foldButtonContentY: targetCell.foldButtonCenterY(in: strongSelf.tableView)
            )
        }
        // fixall-cell 6-4 集成接线：回应行高变化走 batch（折叠同款口径），
        // cell 内不再播 flow 位移动画，防双动画叠加；未接线时 cell 保留 0.26s 兜底。
        cell.onNeedsEmoteRowAnimation = { [weak self, weak cell] in
            guard let strongSelf = self, let targetCell = cell else { return }
            guard let path = strongSelf.tableView.indexPath(for: targetCell) else { return }
            if strongSelf.tableView.indexPathsForVisibleRows?.contains(path) == true {
                strongSelf.tableView.performBatchUpdates(nil)
            } else {
                // 离屏行：回应行高已变，batch 不刷则表里缓存的旧行高过期，
                // 滑回时布局纠正行高、内容尺寸突变，页面异常下移。
                // 静默重载该行刷新缓存行高（.none、无动画；行在屏外不可见；
                // 回调不在 willDisplay/批更新内，不触 #2555 的 reloadRows 闪退）。
                strongSelf.tableView.reloadRows(at: [path], with: .none)
            }
        }
    }

    // MARK: - iCity 可见性切换（显式目标态，无确认框）

    /// 可见性同步：按响应目标态改模型（isPublic + publishedAt），可见行都刷；
    /// 翻私密时同步清掉该篇的引用缓存（否则旧引用卡仍按旧可见性渲染）。
    private func applyVisibilityState(entryId: String, isPublic: Bool, publishedAt: Int?, visibility: String? = nil, ephemeralUntil: Int? = nil) {
        // 审计-广场（翻私密滞留，中）：变私密时不再只改模型留行——广场只应含
        // 公开篇，须从 plazaRaw 删行并同步 persistFeedHead；行数校验一致才
        // deleteRows，否则 reloadData（removeDeletedEntry 同款防闪退口径）。
        // 注意：本函数被 performVisibilityToggle 的失败回滚复用——行已删时
        // 回滚分支自然 no-op，行恢复由 performVisibilityToggle 的快照负责。
        if isPublic == false {
            if plazaRaw.firstIndex(where: { $0.id == entryId }) == nil {
                // 行不在表里时仍清引用缓存（全桶）并同步快照——HEAD 私密块口径。
                BearyDiaryCardCell.invalidateQuote(id: entryId)
                persistFeedHead()
                return
            }
            guard let row = plazaRaw.firstIndex(where: { $0.id == entryId }) else { return }
            let oldCount = plazaRaw.count
            plazaRaw.removeAll { $0.id == entryId }
            firstPageIds.removeAll { $0 == entryId }
            BearyDiaryCardCell.invalidateQuote(forQuoteId: entryId)
            // feedfast：翻私密的篇同步出缓存（写入过滤会把它丢掉），
            // 下次冷启动不再从旧缓存里露给他人视角。
            persistFeedHead()
            guard isViewLoaded else { return }
            if tableView.numberOfRows(inSection: 0) == oldCount {
                tableView.deleteRows(at: [IndexPath(row: row, section: 0)], with: .fade)
            } else {
                tableView.reloadData()
            }
            updateOverlayState()
            return
        }
        for index in plazaRaw.indices where plazaRaw[index].id == entryId {
            plazaRaw[index].isPublic = isPublic
            // 审计 2026-11-02 第十节：成功回写 visibility 与 ephemeralUntil；
            // 手动翻转清限时标记（服务端同口径），否则本地仍画虚线边框——
            // 回包显式带回新的 ephemeralUntil 时以回包为准；回滚路径传回原值。
            plazaRaw[index].visibility = visibility ?? (isPublic ? "public" : "private")
            plazaRaw[index].ephemeralUntil = ephemeralUntil
            if let publishedAt = publishedAt { plazaRaw[index].publishedAt = publishedAt }
        }

        for path in indexPaths(for: entryId) {
            reloadRowIfVisible(path)
        }
    }

    /// 审计 2026-11-02 第十节：关注流 App 侧二次过滤（广场首拉过滤归广场组，
    /// 本函数只服务 following 段）：过期/私密漏网篇直接排除；仅好友篇由服务端
    /// scope 先行按 viewer 过滤、详情门再以 state 复核互关，此处不凭本地关系
    /// 误杀（本地无可信互关缓存），只收紧、不放宽。
    private func filteredFollowingEntries(_ entries: [Entry]) -> [Entry] {
        entries.filter { BearyEphemeral.isEffectivelyPublic($0) || $0.isFriendsOnly }
    }

    /// 切换钮：显式目标态，无需确认；在途去重（pubBusyIds 复用）。
    /// 目标态按有效态算（2026-10-29 第 18 项根因修法）：过期限时篇 stored 仍为
    /// 公开、有效态为私密，旧口径按 stored 算会把“公开”点成“私密”（用户看
    /// 到的仍是私密 = “实际没公开”）；详情页一直用有效态，三处与之对齐。
    /// 即时反馈（2026-10-29 定版）：点按瞬间先按目标态同步本地（图标与操作行
    /// 门控立即变），回包成功对齐服务端值；失败回滚原态 + 拒绝动效。
    /// 2026-11-11 广场卡片 ⋯ 菜单迁底部弹窗（BearyConfirmSheet；原 actionSheet 文案/
    /// 顺序/语义全保留）：本人篇 编辑内容／修改权限／删除；他人公开篇
    /// 举报（已举报置灰）；取消垫底。点赞／收藏／分享是互动，仍在底部操作行，
    /// 不进菜单；长按菜单已随 ⋯ 归并删除。iPad popover 锚点随迁移删去，底部弹窗不再需要。
    /// 冲突清单第 4 条：编辑永久可改，不再按 15 分钟门控。
    /// 标签完整版（2026-11-18）：卡片标签点按——走容器统一标签路由；
    /// 行点按与作者头像转容器原有闭包（onEntrySelected／onOpenUser）。
    /// 第七轮审计 01：本页无导航栈，旧“自建标签页再 push”打不开，
    /// 改走 onOpenTag（SceneDelegate.presentTagPage 自成 modal nav）。
    private func openTagPage(_ tag: String) {
        onOpenTag?(tag)
    }

    private func presentCardMoreMenu(entry: Entry) {
        var actions: [BearyConfirmSheet.Action] = []
        if entry.isMine == true {
            actions.append(BearyConfirmSheet.Action(title: "编辑内容", style: .default) { [weak self] in
                self?.onEditEntry?(entry)
            })
            actions.append(BearyConfirmSheet.Action(title: "修改权限", style: .default) { [weak self] in
                self?.handleVisibilityToggle(entryId: entry.id ?? "")
            })
            actions.append(BearyConfirmSheet.Action(title: "删除", style: .destructive) { [weak self] in
                self?.onDeleteEntry?(entry)
            })
        } else if BearyEphemeral.isEffectivelyPublic(entry), let entryId = entry.id {
            let reported = BearyReportedStore.isReported(entryId: entryId)
            if reported {
                actions.append(BearyConfirmSheet.Action(title: "已举报", style: .default, isEnabled: false))
            } else {
                actions.append(BearyConfirmSheet.Action(title: "举报", style: .default) { [weak self] in
                    guard let strongSelf = self else { return }
                    // 扫荡 D：服务端举报要求登录（未登录调 POST /beary/api/reports 必 401）。
                    // 此前游客点 ⋯ → 举报 → 选完理由才收到“举报失败，请重试”，等于让用户
                    // 白走一趟理由选择；现与卡片点赞/收藏未登录口径对齐：登录态未知先给
                    // 网络不稳定 toast，未登录直接走容器登录门，登录后才进举报流程。
                    if SessionManager.shared.authUnknown {
                        BearyToast.show(in: strongSelf.view, message: NSLocalizedString("common.network_unstable", comment: ""))
                        return
                    }
                    if !SessionManager.shared.isLoggedIn {
                        strongSelf.onRequireLogin?()
                        return
                    }
                    BearyReportFlow.present(from: strongSelf, entryId: entryId, entryLabel: nil)
                })
            }
        }
        // 扫荡 D：无任何可点项时不 present——正常情况下到不了这里
        //（卡片 ⋯ 只在本人卡或他人公开卡上显示），但限时篇可在卡片渲染后、
        // 点 ⋯ 前过期，有效态翻私密后原菜单项全部落空，只剩一张空表。
        // 注意：他人公开卡本就只有“举报”1 项，故只拦“零项”，不拦“1 项”。
        if actions.isEmpty {
            return
        }
        BearyConfirmSheet.show(from: self, title: "", message: nil, actions: actions)
    }

    private func handleVisibilityToggle(entryId: String) {
        guard !entryId.isEmpty, let entry = entryModel(for: entryId), entry.isMine == true else { return }
        if pubBusyIds.contains(entryId) { return }
        // 审计 2026-11-02 第十节：三档选择器（私密/仅好友/公开），选同档即无变化；
        // 引用规则简化（2026-10-31）：切公开先过引用门禁、改私密先查引用数提醒、
        // 改仅好友为收紧方向直接放行；门禁/提醒期间占 busy 位，放弃时清位、
        // 原态未动（乐观落地只在 perform 里做）。
        BearyVisibility.presentPicker(from: self, entry: entry) { [weak self] targetVisibility in
            guard let strongSelf = self else { return }
            guard let current = strongSelf.entryModel(for: entryId),
                  !BearyVisibility.isNoChange(target: targetVisibility, for: current) else { return }
            strongSelf.pubBusyIds.insert(entryId)
            if BearyVisibility.isPublicValue(targetVisibility) {
                BearyQuoteGate.gatePublicToggle(from: strongSelf, entry: entry) { [weak self] result in
                    guard let strongSelf = self else { return }
                    switch result {
                    case .proceed:
                        strongSelf.performVisibilityToggle(entryId: entryId, targetVisibility: targetVisibility)
                    case .publishTogether(let sourceId):
                        BearyAPI.shared.setVisibility(id: sourceId, visibility: "public") { setResult in
                            DispatchQueue.main.async {
                                switch setResult {
                                case .success:
                                    strongSelf.performVisibilityToggle(entryId: entryId, targetVisibility: targetVisibility, publishTogetherSourceId: sourceId)
                                case .failure:
                                    strongSelf.pubBusyIds.remove(entryId)
                                    BearyToast.show(in: strongSelf.view, message: BearyRepeatedCopy.originalPublishFailedRetry)
                                }
                            }
                        }
                    case .aborted:
                        strongSelf.pubBusyIds.remove(entryId)
                    }
                }
            } else if targetVisibility == "private" {
                BearyQuoteGate.confirmPrivateToggleIfQuoted(from: strongSelf, entryId: entryId) { [weak self] confirmed in
                    guard let strongSelf = self else { return }
                    if confirmed {
                        strongSelf.performVisibilityToggle(entryId: entryId, targetVisibility: targetVisibility)
                    } else {
                        strongSelf.pubBusyIds.remove(entryId)
                    }
                }
            } else {
                strongSelf.performVisibilityToggle(entryId: entryId, targetVisibility: targetVisibility)
            }
        }
    }

    private func performVisibilityToggle(entryId: String, targetVisibility: String, publishTogetherSourceId: String? = nil) {
        guard !entryId.isEmpty, let entry = entryModel(for: entryId), entry.isMine == true else { return }
        let originalPublic = entry.isPublic ?? false
        let originalPublishedAt = entry.publishedAt
        let originalVisibility = entry.visibility
        let originalEphemeralUntil = entry.ephemeralUntil
        // 审计-广场：翻私密乐观删行后，失败必须能把行找回来——先快照整篇
        // 与原行号；回滚时行已不在表里，applyVisibilityState 自然 no-op，
        // 故失败分支在下面按快照插回（只影响失败路径，成功路径不动）。
        let originalEntrySnapshot = entry
        let originalRow = plazaRaw.firstIndex(where: { $0.id == entryId })
        // 先行：目标态立即落地（与成功路径同一同步函数，不重建行、不重播动效）。
        applyVisibilityState(entryId: entryId, isPublic: BearyVisibility.isPublicValue(targetVisibility), publishedAt: nil, visibility: targetVisibility, ephemeralUntil: nil)
        BearySoundPlayer.play(.visibilityClick)
        // 审计动效组：可见性翻转统一为“图标＋pill 文案”。（2026-11-19 震动精简：轻震去掉）
        BearyAPI.shared.setVisibility(id: entryId, visibility: targetVisibility) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                strongSelf.pubBusyIds.remove(entryId)
                switch result {
                case .success(let resp):
                    let isPublic = resp.visibility.map { BearyVisibility.isPublicValue($0) }
                        ?? resp.published.map { $0 == 1 }
                        ?? BearyVisibility.isPublicValue(targetVisibility)
                    // 秒开-网络层：转非公开成功即逐出本篇图片的本机缓存；失败
                    // 回滚分支不逐出（原态未变）。注意：转私密成功时行已在乐观
                    // 阶段删掉，entryModel 为 nil，逐出以快照图片键为准。
                    if !isPublic {
                        BearyImageLoader.shared.evictEntryImages(keys: originalEntrySnapshot.images ?? [])
                    }
                    strongSelf.applyVisibilityState(entryId: entryId, isPublic: isPublic, publishedAt: resp.publishedAt, visibility: resp.visibility ?? targetVisibility, ephemeralUntil: resp.ephemeralUntil)
                case .failure(let err):
                    strongSelf.applyVisibilityState(entryId: entryId, isPublic: originalPublic, publishedAt: originalPublishedAt, visibility: originalVisibility, ephemeralUntil: originalEphemeralUntil)
                    // 乐观删行后的失败恢复：行不在表里时按快照插回原位
                    // （失败路径才走 reloadData，正确性优先于删行动画）。
                    if strongSelf.plazaRaw.contains(where: { $0.id == entryId }) == false {
                        let at = min(originalRow ?? strongSelf.plazaRaw.count, strongSelf.plazaRaw.count)
                        strongSelf.plazaRaw.insert(originalEntrySnapshot, at: at)
                        strongSelf.firstPageIds = strongSelf.plazaRaw.prefix(strongSelf.firstPageLimit).compactMap { $0.id }
                        strongSelf.persistFeedHead()
                        strongSelf.tableView.reloadData()
                        strongSelf.updateOverlayState()
                    }
                    // r29-2：一并公开第二步失败时源篇已公开，尝试恢复回私密；
                    // toast 按恢复结果区分，不用泛化“切换失败”。
                    if let sourceId = publishTogetherSourceId {
                        BearyAPI.shared.setVisibility(id: sourceId, visibility: "private") { [weak self] restoreResult in
                            DispatchQueue.main.async {
                                guard let strongSelf = self else { return }
                                switch restoreResult {
                                case .success:
                                    BearyToast.show(in: strongSelf.view, message: "公开失败，原日记已恢复私密")
                                case .failure:
                                    BearyToast.show(in: strongSelf.view, message: BearyRepeatedCopy.publishFailedRestoreFailed)
                                }
                            }
                        }
                    } else {
                        // 失败原因透传：限流时服务端 message 比通用文案有用（entry_write
                        // 120/小时打满即 429）；其余失败仍走通用文案。
                        let message: String
                        if case .server(let code, _) = err, code == "rate_limited" { message = BearyRepeatedCopy.tooFrequentRetryLater }
                        else if case .http(let status, _) = err, status == 429 { message = BearyRepeatedCopy.tooFrequentRetryLater }
                        else { message = "切换失败，请重试" }
                        BearyToast.show(in: strongSelf.view, message: message)
                    }
                    for path in strongSelf.indexPaths(for: entryId) {
                        (strongSelf.tableView.cellForRow(at: path) as? BearyDiaryCardCell)?.playPublishDenyShake()
                    }
                }
            }
        }
    }

    /// 举报成功后立即同步模型和表格；可见卡片用快照退场，避免延迟删除时列表已被刷新。
    /// 快照挂 tableView（frame = cell.frame，表坐标）：0.26s 内用户滚动时快照随表走，
    /// 不会像挂 view 那样漂在原屏位；下方行 deleteRows .none 已立即上移，快照在其上淡出。
    @objc private func handleReportedEntryNotification(_ note: Notification) {
        guard let entryId = note.object as? String, !entryId.isEmpty else { return }
        guard let row = plazaRaw.firstIndex(where: { $0.id == entryId }) else { return }
        let path = IndexPath(row: row, section: 0)
        let snapshot: UIView?
        if !UIAccessibility.isReduceMotionEnabled,
           let cell = tableView.cellForRow(at: path),
           let captured = cell.snapshotView(afterScreenUpdates: false) {
            captured.frame = cell.frame
            captured.isUserInteractionEnabled = false
            tableView.addSubview(captured)
            snapshot = captured
        } else {
            snapshot = nil
        }
        plazaRaw.remove(at: row)
        firstPageIds.removeAll { $0 == entryId }
        BearyDiaryCardCell.invalidateQuote(forQuoteId: entryId)
        persistFeedHead()
        guard tableView.numberOfRows(inSection: 0) > row else {
            snapshot?.removeFromSuperview()
            tableView.reloadData()
            updateOverlayState()
            refillPlazaIfEmptiedAfterModeration()
            return
        }
        tableView.deleteRows(at: [path], with: .none)
        updateOverlayState()
        refillPlazaIfEmptiedAfterModeration()
        if let snapshot = snapshot {
            UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut], animations: {
                snapshot.alpha = 0
                snapshot.transform = CGAffineTransform(translationX: 0, y: -8)
            }, completion: { _ in
                snapshot.removeFromSuperview()
            })
        }
    }

    /// 拉黑成功广播：过滤该作者的全部广场条目（服务端列表本就排除，本地同步清掉残留行）。
    @objc private func handleBlockedUserNotification(_ note: Notification) {
        guard let userId = note.object as? Int else { return }
        let before = plazaRaw.count
        // 审计-广场：拉黑清行时同步失效被清篇目作为被引源的缓存。
        let removedIds = plazaRaw.compactMap { $0.authorId == userId ? $0.id : nil }
        plazaRaw.removeAll { $0.authorId == userId }
        firstPageIds.removeAll { removedIds.contains($0) }
        for id in removedIds { BearyDiaryCardCell.invalidateQuote(forQuoteId: id) }
        if plazaRaw.count != before {
            persistFeedHead()
            tableView.reloadData()
            updateOverlayState()
            refillPlazaIfEmptiedAfterModeration()
        }
    }

    /// 112 扫查：举报/拉黑清行后广场被清空、但分页未到末页时自动重拉首屏。
    /// 续拉入口（willDisplay 距末尾 3 行预取）依赖现有一行，空表时永不触发，
    /// 60 秒后台重拉与手动下拉之外用户会被空态卡住；首屏重拉失败走原有
    /// 空表失败态（plazaError + 重试行），不循环。在途首拉/分页（plazaLoading）
    /// 与已有失败行（plazaError，保留显式重试）时不抢，避免回包交错与盖掉失败态。
    private func refillPlazaIfEmptiedAfterModeration() {
        guard plazaRaw.isEmpty, plazaHasMore, !plazaLoading, !plazaError else { return }
        loadPlazaFirstPage()
    }

    private func feedCell(for tableView: UITableView, entry: Entry, indexPath: IndexPath) -> UITableViewCell {
        if let cell = tableView.dequeueReusableCell(withIdentifier: "BearyDiaryCardCell") as? BearyDiaryCardCell {
            cell.configure(with: entry)
            wireCell(cell, entry: entry)
            return cell
        }
        let fallback = BearyDiaryCardCell(style: .default, reuseIdentifier: "BearyDiaryCardCell", mode: .feed)
        fallback.configure(with: entry)
        wireCell(fallback, entry: entry)
        return fallback
    }
}

// MARK: - UITableViewDataSource / UITableViewDelegate

extension BearyFeedViewController: UITableViewDataSource, UITableViewDelegate, UITableViewDataSourcePrefetching {

    func numberOfSections(in tableView: UITableView) -> Int {
        return 1
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        // 加载三件套·骨架屏：无缓存首屏加载时先出 3 张骨架卡（与真实卡片同布局）。
        if let skeletonRows = skeletonState.rowCountIfShowing() {
            return skeletonRows
        }
        let count = plazaEntries().count
        if plazaError { return count + 1 }
        return count
    }

    func tableView(_ tableView: UITableView, estimatedHeightForRowAt indexPath: IndexPath) -> CGFloat {
        // 固定 estimatedRowHeight 220 与真实卡高（纯文字约 150、有图 400+）差近
        // 200pt，滚动中 contentSize 不断修正会漂移；按模型逐行估算。
        if showingSkeleton {
            return indexPath.row % 2 == 0 ? BearySkeletonCell.estimatedHeightWithImage : BearySkeletonCell.estimatedHeightWithoutImage
        }
        let entries = plazaEntries()
        guard indexPath.row >= 0, indexPath.row < entries.count else { return 220 }
        let entry = entries[indexPath.row]
        let expanded = BearyDiaryCardCell.expandedEntryIds.contains(entry.id ?? "")
        return BearyDiaryCardCell.estimatedCardHeight(for: entry, mode: .feed, expanded: expanded, firstRow: false, tableWidth: estimationTableWidth(using: tableView))
    }

    /// 估算用表宽：布局前 bounds 仍为 0 时按 view 宽、再按屏宽回落
    /// （iPad 600 列上限只在布局后体现在 bounds 上，布局前回落值会偏大，
    /// 估算行数偏少，真实布局后自动修正，不影响可见行）。
    private func estimationTableWidth(using tableView: UITableView) -> CGFloat {
        if tableView.bounds.width > 0 { return tableView.bounds.width }
        if view.bounds.width > 0 { return view.bounds.width }
        return UIScreen.main.bounds.width
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        // 加载三件套·骨架行（扫光在 cell 内自启动，减动效静态）。
        // 高矮搭配：0/2 行带图 370pt、1 行无图 154pt，夹住真实卡片高度区间。
        if showingSkeleton {
            if let cell = tableView.dequeueReusableCell(withIdentifier: BearySkeletonCell.reuseIdentifier) as? BearySkeletonCell {
                cell.configure(showsImage: indexPath.row % 2 == 0)
                return cell
            }
            let cell = BearySkeletonCell(style: .default, reuseIdentifier: BearySkeletonCell.reuseIdentifier)
            cell.configure(showsImage: indexPath.row % 2 == 0)
            return cell
        }
        // iCity：最近公开模块已删，行序 = [广场正流][失败行]；末页无文字行。
        let entries = plazaEntries()
        if indexPath.row >= 0, indexPath.row < entries.count {
            return feedCell(for: tableView, entry: entries[indexPath.row], indexPath: indexPath)
        }
        return errorCell(for: tableView, message: plazaHasGap ? NSLocalizedString("feed.gap_message", comment: "") : nil) { [weak self] in
            self?.retryPlazaAfterError()
        }
    }

    func tableView(_ tableView: UITableView, didHighlightRowAt indexPath: IndexPath) {
        let entries = plazaEntries()
        guard indexPath.row < entries.count || (plazaError && !plazaLoading) else { return }
        guard let cell = tableView.cellForRow(at: indexPath) else { return }
        BearyIconMotion.rowPressDown(on: cell.contentView)
    }

    func tableView(_ tableView: UITableView, didUnhighlightRowAt indexPath: IndexPath) {
        guard let cell = tableView.cellForRow(at: indexPath) else { return }
        BearyIconMotion.rowPressUp(on: cell.contentView)
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: !UIAccessibility.isReduceMotionEnabled)
        let entries = plazaEntries()
        if indexPath.row >= 0, indexPath.row < entries.count {
            tryNavigateEntry(entries[indexPath.row])
            return
        }
        if plazaError && !plazaLoading {
            retryPlazaAfterError()
        }
    }

    func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        let entries = plazaEntries()
        if entries.isEmpty { return }
        // S9：距末尾 3 行即预取（倒数第 3 行显示时触发）；loading 守卫与后续条件不动。
        if indexPath.row < entries.count - 3 { return }
        if plazaError || plazaLoading || !plazaHasMore { return }
        loadPlazaNextPage()
    }

    /// 动画批 11 号离屏停播：行离屏即停其全部表情（含回应流 chips）。
    func tableView(_ tableView: UITableView, didEndDisplaying cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        cell.stopAllBearyEmotes()
    }

    /// 动画批 11 号：切 tab 离页时停掉本页可见行全部表情（容器只改 isHidden，
    /// 不触发 didEndDisplaying、不离窗，播放器侧无法自停）。
    func stopVisibleEmotes() {
        for cell in tableView.visibleCells {
            cell.stopAllBearyEmotes()
        }
        // 秒开批·图片预热：离页即停，不在后台页继续下缩略图。
        BearyImagePrefetcher.shared.cancel()
    }

    /// 80 包 A5：与 stopVisibleEmotes 对称的恢复入口。
    /// 唯一实现在 pageDidEnter（handlePageEnter + resumeVisibleEmotesCore）；
    /// 本方法只是兼容别名，不再另写一份进页逻辑。容器切回首页只调
    /// pageDidEnter，勿与本方法同调——旧双调会让可见行 play() 跑两遍，
    /// 纵使播放器侧已幂等，也不应留双入口。
    func resumeVisibleEmotes() {
        pageDidEnter()
    }

    /// 秒开批·图片预热：以最后可见行为锚点，预热下一屏缩略图
    ///（切回本页时锚点即上次滑到的位置）。只传模型与锚点，窗口、
    ///流量口径与失败静默均由 BearyImagePrefetcher 定。
    private func prefetchNextScreen() {
        let entries = plazaEntries()
        let last = (tableView.indexPathsForVisibleRows ?? []).map { $0.row }.max() ?? -1
        BearyImagePrefetcher.shared.prefetch(entries: entries, lastVisibleIndex: last, viewerId: SessionManager.shared.currentUser?.id)
    }

    // MARK: - 加载三件套·离屏 300px 预加载

    func tableView(_ tableView: UITableView, prefetchRowsAt indexPaths: [IndexPath]) {
        guard !plazaEntries().isEmpty else { return }
        BearyLoadingUX.prefetchNearViewport(tableView: tableView, indexPaths: indexPaths, entryForRow: { [weak self] path in
            guard let self = self else { return nil }
            let entries = self.plazaEntries()
            guard path.row < entries.count else { return nil }
            return entries[path.row]
        }, viewerId: SessionManager.shared.currentUser?.id)
    }

    func tableView(_ tableView: UITableView, cancelPrefetchingForRowsAt indexPaths: [IndexPath]) {
        // 预取只暖缓存、无取消语义（在途预取由 BearyImagePrefetcher 预算管理）。
    }

    private func resumeVisibleEmotesCore() {
        func resume(_ view: UIView) {
            if let emote = view as? BearyEmoteView { emote.play() }
            for sub in view.subviews { resume(sub) }
        }
        for cell in tableView.visibleCells { resume(cell) }
    }

    /// 滚动藏栏（清单第 2 项首页部分）：主滚动视图向下相对位移超过 120pt 后藏栏、
    /// 向上即显栏；栏态变化时才调容器 helper（FAB 同隐同现由容器 helper 负责，本文件不动 FAB）。
    /// P2 首页纯逻辑：阈值改相对位移（y + contentInset.top，即从顶部滚过的真实距离），
    /// 不再用绝对偏移——顶栏显隐会改 contentInset.top，绝对阈值下有效滚动距离会漂移。
    /// 阈值 120pt 为本 lane 自定：避开顶部小幅滚动就藏栏；总协调可调。
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === tableView else { return }
        let y = scrollView.contentOffset.y
        // 下拉刷新图标跟随：消息页同款自定义头（手指行程 ×0.48，见 updateCustomPullIndicator）。
        updateCustomPullIndicator()
        let delta = y - lastFeedScrollOffsetY
        if delta > 2 {
            lastFeedScrollOffsetY = y
            if y + scrollView.contentInset.top > 120, feedChromeHidden == false {
                feedChromeHidden = true
                SceneDelegate.chrome?.setChromeHidden(true, animated: true)
            }
        } else if delta < -2 {
            lastFeedScrollOffsetY = y
            if feedChromeHidden {
                feedChromeHidden = false
                SceneDelegate.chrome?.setChromeHidden(false, animated: true)
            }
        }
        // “回到刚才的位置”入口只在顶部有效：手动下滚超 600pt 即撤掉
        //（与新内容 pill 出现阈值同口径），锚点同步清掉。
        if !previousPositionPill.isHidden, y + scrollView.contentInset.top > 600 {
            clearPillReturnAnchor()
        }
        // 加载三件套·加载更多：滑到离底部一屏时预加载下一页（willDisplay
        // 距末尾 3 行是兜底，滚动触发更早一屏；loading/失败/无更多时守卫拦住）。
        if !plazaLoading, plazaHasMore, !plazaError, !plazaEntries().isEmpty {
            let remaining = tableView.contentSize.height - (y + tableView.bounds.height - tableView.adjustedContentInset.bottom)
            if remaining <= tableView.bounds.height {
                loadPlazaNextPage()
            }
        }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        guard scrollView === tableView else { return }
        // 自定义下拉触发（消息页同款）：手指原始行程满 140pt 松手才刷新。
        let panTranslation = scrollView.panGestureRecognizer.translation(in: scrollView).y
        let fingerRaw = max(0, panTranslation - (pullEngageTranslation ?? panTranslation))
        pullEngageTranslation = nil
        if fingerRaw >= 140 && !isCustomPullRefreshing {
            BearyHaptics.press()
            beginCustomPullRefresh()
        }
        // 秒开批·图片预热：不减速即已停稳，直接预热下一屏。
        if !decelerate { prefetchNextScreen() }
    }

    /// 秒开批·图片预热：滚动停稳时预热下一屏；滚动开始时取消在途预热，
    /// 不与当前屏抢连接。
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        guard scrollView === tableView else { return }
        prefetchNextScreen()
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        guard scrollView === tableView else { return }
        feedUserHasScrolled = true
        BearyImagePrefetcher.shared.cancel()
    }

}

// MARK: - 失败空块 cell（F18）

class BearyFeedErrorCell: UITableViewCell {

    var onRetry: (() -> Void)?

    private let iconView: UIImageView =
        BearyIconImageView.make(image: BearyFeedIconCache.image(named: "icon_wifi_off", pointSize: 36))

    private let messageLabel: UILabel = {
        let lb = UILabel()
        lb.translatesAutoresizingMaskIntoConstraints = false
        // W3：与详情/编辑器同句式——整句“加载失败，重试”（按钮仍为“重试”动作）。
        lb.text = NSLocalizedString("common.load_failed", comment: "")
        lb.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 15))
        lb.adjustsFontForContentSizeCategory = true
        lb.textColor = BearyColors.ink
        lb.textAlignment = .center
        return lb
    }()

    private lazy var retryButton: BearyButton = {
        let btn = BearyButton(style: .secondaryOutline(.regular))
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.setImage(BearyFeedIconCache.image(named: "icon_refresh", pointSize: 15), for: .normal)
        btn.setTitle("重试", for: .normal)
        btn.titleLabel?.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 14))
        btn.titleLabel?.adjustsFontForContentSizeCategory = true
        btn.contentEdgeInsets = UIEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
        btn.titleEdgeInsets = UIEdgeInsets(top: 0, left: 6, bottom: 0, right: 0)
        btn.addTarget(self, action: #selector(retryTapped), for: .touchUpInside)
        btn.bearyAddPressFeedback()
        // P2-4：照抄点赞钮修法——按钮固有宽不含标题边距，显式给足实测字宽，
        // 否则标题会被裁：图宽 + titleEdgeInsets 左 6 + 实测标题宽 + contentEdgeInsets 左右各 12。
        // R8：宽/高改下限约束（默认尺寸不变），大字号时标题可向外生长、不被自身约束裁掉。
        let retryImageWidth = btn.currentImage?.size.width ?? 15
        let retryTitleWidth = ceil(("重试" as NSString).size(withAttributes: [NSAttributedString.Key.font: BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 14))]).width)
        btn.widthAnchor.constraint(greaterThanOrEqualToConstant: retryImageWidth + 6 + retryTitleWidth + 24).isActive = true
        return btn
    }()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = BearyColors.bg
        contentView.backgroundColor = BearyColors.bg
        let stack = UIStackView(arrangedSubviews: [iconView, messageLabel, retryButton])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 8
        stack.setCustomSpacing(14, after: messageLabel)
        contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 36),
            iconView.heightAnchor.constraint(equalToConstant: 36),
            retryButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            stack.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: contentView.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 24),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -8),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 缺口/失败文案：nil 复位默认“加载失败，重试”；复用时由 errorCell 重设。
    func configure(message: String?) {
        messageLabel.text = message ?? NSLocalizedString("common.load_failed", comment: "")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        // 80 包 A4：错峰改 cell.alpha/transform，对称复位。
        alpha = 1
        transform = .identity
        messageLabel.text = NSLocalizedString("common.load_failed", comment: "")
        onRetry = nil
    }

    /// 边框深浅切换重刷走工厂 refreshChrome（secondaryOutline 描边色重赋）。
    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            retryButton.refreshChrome()
        }
    }

    @objc private func retryTapped() {
        onRetry?()
    }
}

// MARK: - feedfast：主页首屏磁盘缓存（与本文件同模块，不新增文件、不改 pbxproj）

/// 缓存 = 上次窗口（首屏 12 篇 + 分页续拉的尾部，上限见 snapshotEntryLimit）
/// + 保存时间 + 是否还有更多。
/// 桶按身份隔离：登录用户 id / guest；游客与登录态绝不共桶。
/// 隐私：写入与读取时双重过滤——广场桶只认 BearyEphemeral.isEffectivelyPublic，
/// 正在关注桶另认仅好友篇（followingHead）；已删/已翻私密/限时过期的一律
/// 不进缓存、不出缓存；后台刷新 diff 会把窗口内消失的篇定向删行（见 applyFirstPageDiff）。
/// 注意：广场缓存只含公开内容，不含私密日记；点赞/收藏等 viewer
/// 字段随快照保存、属该桶身份的旧值，后台静默刷新回包即纠正；
/// 切账号/游客切换时换桶 + 退出/401 时清桶（见 SessionManager），
/// 旧身份的 viewer 字段绝不渲染给新身份。
enum BearyFeedCache {
    private static let filePrefix = "beary_feed_cache_"
    private static let lastUserIdKey = "beary.feed.lastUserId"

    struct Snapshot: Codable {
        var savedAt: TimeInterval
        var entries: [Entry]
        var hasMore: Bool
    }

    static func bucket(userId: Int?) -> String {
        if let id = userId { return "\(id)" }
        return "guest"
    }

    /// 正在关注段快照桶：与广场桶同账号隔离、文件名独立（"-following"
    /// 后缀）；也存仅好友篇（save 的 followingHead 过滤：有效公开或仅好友）。
    /// 仅好友篇绝不进广场桶；退出时两桶同清（见 SessionManager
    /// purgeLocalSnapshots）；进段仍静默刷新复核资格，取关后失资格的旧行
    /// 由刷新/广播清掉，不靠缓存自证。
    static func followingBucket(userId: Int?) -> String {
        return bucket(userId: userId) + "-following"
    }

    /// 标签页快照桶：账号桶＋标签分桶，不同标签互不串味。标签经百分号
    /// 编码后拼进文件名（斜杠／空格等非法字符全部编码，% 本身也编码，
    /// 故编码无碰撞）；中文等字母数字原样保留，文件名仍可读。
    static func tagBucket(ownerBucket: String, tag: String) -> String {
        let encoded = tag.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        return ownerBucket + "-tag-" + encoded
    }

    /// 上次已知登录用户 id（仅作冷启动桶提示：/me 回包前 currentUser
    /// 仍为 nil 时，凭它先渲染该用户桶；/me 回包后换桶纠正）。
    static func lastKnownUserId() -> Int? {
        let v = UserDefaults.standard.integer(forKey: lastUserIdKey)
        return v == 0 ? nil : v
    }

    static func rememberUserId(_ id: Int) {
        UserDefaults.standard.set(id, forKey: lastUserIdKey)
    }

    static func forgetUserId() {
        UserDefaults.standard.removeObject(forKey: lastUserIdKey)
    }

    /// 账号隔离：身份确认后的缓存桶（冷启动首帧用）。
    /// - currentUser 已立（vault 恢复或 /me 回包均算确认）：本号桶。
    /// - currentUser 为 nil 且 /me 已回包确认（游客）：guest 桶。
    /// - currentUser 为 nil 且 /me 未回包、本地有旧号：nil——身份未知，
    ///   绝不用旧号桶渲染，调用方显中性加载态、等 /me 回包后重调。
    /// - currentUser 为 nil 且 /me 未回包、本地无旧号：guest 桶（无私密数据可漏）。
    static func confirmedBucket() -> String? {
        if let id = SessionManager.shared.currentUser?.id { return bucket(userId: id) }
        if SessionManager.shared.identityResolved { return bucket(userId: nil) }
        if lastKnownUserId() != nil { return nil }
        return bucket(userId: nil)
    }

    static func visibleHead(_ entries: [Entry]) -> [Entry] {
        return entries.filter { $0.id != nil && !$0.id!.isEmpty && BearyEphemeral.isEffectivelyPublic($0) }
    }

    /// 正在关注段落盘/读盘口径：有效公开篇 + 仅好友篇（与 filteredFollowingEntries
    /// 同口径；服务端 scope=following 已按关注关系过滤，本地只收紧不放宽）。
    /// 仅广场桶用 visibleHead；仅好友篇只进 "-following" 桶，绝不进广场桶。
    static func followingHead(_ entries: [Entry]) -> [Entry] {
        return entries.filter { $0.id != nil && !$0.id!.isEmpty && (BearyEphemeral.isEffectivelyPublic($0) || $0.isFriendsOnly) }
    }

    private static func fileURL(bucket: String) -> URL? {
        guard let base = FileManager.appSupportDirectory else { return nil }
        return base.appendingPathComponent("\(filePrefix)\(bucket).json")
    }

    /// 审计 13：磁盘读写与编解码走独立串行队列，不再占主线程；读写同队
    /// 列，同一会话内“写后读”顺序有保证（删帖写回不会被旧快照读回冲掉）。
    /// 快照存首屏窗口 + 分页续拉的尾部（上限 snapshotEntryLimit 条）；
    /// 窗口外还有篇时 hasMore 强制为真——截断后的分页游标是窗口末条，
    /// before 续拉恰好取回被截掉的旧篇，续接不断。调用方仍传原始 hasMore，
    /// 截断修正由本函数统一做。调用方须传完整内存列表（plazaRaw / 合并后
    /// newList），只传首屏 12 篇时扩容存不满（见 saveCurrentFeedHead）。
    private static let ioQueue = DispatchQueue(label: "beary.feedCache.io", qos: .utility)

    /// C-P0-7 快照扩容灰度开关（UserDefaults 熔断；本仓无远端配置通道，
    /// 灰度/回滚走本开关）：默认开。关时上限回落 12、正在关注段回落仅公开篇（旧口径）。
    private static let snapshotExpansionFlagKey = "beary.feed.snapshotExpansionEnabled"
    static var isSnapshotExpansionEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: snapshotExpansionFlagKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: snapshotExpansionFlagKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: snapshotExpansionFlagKey) }
    }
    /// 扩容值 36 = 3 × 首屏 12：首屏 + 一页分页（20）再多 4 篇，离线可滑
    /// 约 3 屏；单文件几十 KB，写盘仍在 ioQueue 异步，不卡首帧；后台刷新
    /// 单次拉 36 条仍为一次请求（见 BearyBackgroundRefresh）。
    static let snapshotEntryLimitExpanded = 36
    static let snapshotEntryLimitLegacy = 12
    static var snapshotEntryLimit: Int {
        return isSnapshotExpansionEnabled ? snapshotEntryLimitExpanded : snapshotEntryLimitLegacy
    }

    /// 审计 22 项：按桶的失效代次。purge 同步推进代次、删除进 ioQueue；
    /// save/load 在调用时固定代次、队列内执行时再次校验。purge 前已排队
    /// 的写在执行时因代次已变被弃写，不再重新创建刚删除的旧账号缓存；
    /// purge 后排队的读因在删除块之后执行，读不到已删文件；purge 前排队
    /// 的读若执行时才发现代次已变，改发 nil，不把删除前的旧快照递给
    /// 退出后的界面。代次只由 purge 推进，不由 save/load 推进，故退出后
    /// 重新登录同一桶时新代次下的读写均正常通过。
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

    static func load(bucket: String, completion: @escaping (Snapshot?) -> Void) {
        let capturedGeneration = generation(for: bucket)
        ioQueue.async {
            var snap: Snapshot?
            if let url = fileURL(bucket: bucket), let data = try? Data(contentsOf: url) {
                let decoder = JSONDecoder()
                decoder.keyDecodingStrategy = .convertFromSnakeCase
                snap = try? decoder.decode(Snapshot.self, from: data)
            }
            // 代次已变（期间 purge 过）：旧快照不再递出，改发 nil。
            let result = capturedGeneration == generation(for: bucket) ? snap : nil
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// 写缓存：广场桶只存有效公开篇（visibleHead 过滤）；正在关注桶另存
    /// 仅好友篇（followingHead 过滤，调用方传 includeFriendsOnly: true）。
    /// hasMore 由调用方按本次首拉回包量给（不能从存后篇数反推——删篇后写回
    /// 时篇数会缩水），再叠加截断修正（见上）。写盘异步进行，调用方先应用
    /// 界面、不等写盘。审计 22 项：队列内写盘前验代次，purge 前已排队的写被弃写。
    static func save(bucket: String?, entries: [Entry], hasMore: Bool, includeFriendsOnly: Bool = false) {
        guard let bucket = bucket, !bucket.isEmpty else { return }
        let allowFriendsOnly = includeFriendsOnly && isSnapshotExpansionEnabled
        let head = allowFriendsOnly ? followingHead(entries) : visibleHead(entries)
        let capped = Array(head.prefix(snapshotEntryLimit))
        let storedHasMore = hasMore || head.count > snapshotEntryLimit
        let snap = Snapshot(savedAt: Date().timeIntervalSince1970, entries: capped, hasMore: storedHasMore)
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

    /// 审计 22 项：删除进入 ioQueue，不再同步删文件。同步删与异步写
    /// 不在同一队列时，删后仍在途的写会重新创建文件；现删除块排在
    /// 此前所有读写块之后执行，且代次屏障已先弃写 purge 前排队的写，
    /// 两者叠加保证删除后旧任务不能重新落盘。purge 后新发起的读写
    /// 属新代次，正常执行（退出后重登同一桶仍可重新缓存）。
    static func purge(bucket: String) {
        bumpGeneration(for: bucket)
        ioQueue.async {
            guard let url = fileURL(bucket: bucket) else { return }
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// 退出清理：删掉该账号名下全部标签快照桶（按文件名前缀枚举，
    /// 再逐桶走 purge——代次屏障＋ioQueue 删文件，与单桶同口径）。
    /// 切号不走这里，旧账号磁盘保留、仅由桶隔离，切回可复用。
    static func purgeTagBuckets(userId: Int?) {
        let prefix = filePrefix + bucket(userId: userId) + "-tag-"
        guard let base = FileManager.appSupportDirectory else { return }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: base.path)) ?? []
        for name in names where name.hasPrefix(prefix) && name.hasSuffix(".json") {
            let bucketName = String(name.dropFirst(filePrefix.count).dropLast(".json".count))
            purge(bucket: bucketName)
        }
    }
}
