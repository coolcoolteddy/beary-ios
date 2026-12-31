import UIKit

// ===== beary 原生时间线页（含写作日历卡）=====
// 对照源（以 worker.js 为准，网页版 beary.html 与设计稿 layout_rest.html 为形态对照）：
// - 列表：GET /beary/api/entries?scope=timeline&limit=12（首屏；秒开批：
//   首拉改为 12 条，对齐广场 firstPageLimit=12；后续分页仍 limit=20），
//   游标 before=created_at（毫秒）+ before_id=entry.id；服务端排序 created_at DESC, id DESC；
//   响应含 entries、trash_count、tl_counts{total, priv, pub, next_pub}；单条 is_public = now >= publish_at。
//   首屏另带 slim=1（后端 patch 未上线前服务端忽略该参数、回包不变；上线后仅裁
//   卡片不渲染的死字段 author_cover/recipient_*/publish_pending_until，
//   回应 emotes、引用 quote、图片 images+imgDims 等卡片渲染字段一律保留，首帧不缺块、不补布局）。
// - 日历：GET /beary/api/calendar?month=YYYY-MM（仅本人、需登录），按 created_at 北京日界
//   聚合 days{日: {pub, priv}} + month_total + streak（今天没写则从昨天往前连续计数）。
// - 当日：GET /beary/api/entries?scope=timeline&date=YYYY-MM-DD（同为北京日界过滤），
//   请求 limit=200（网页 loadCalDay 口径）；服务端 worker.js 实测 clamp 到 50，
//   日限 10 篇/天，故 50 已兜底，传 200 只是与网页请求口径对齐。
// 约束：部署目标 iOS 16.0、Swift 5.0——只用闭包回调，不用 async/await，不用 if-let 简写；
// BearyAPI.swift 一律不动：日历与当日两个方法以 extension 形式放在本文件内，走既有的
// BearyAPI.request 通用请求（URLSession.shared 共享 cookie，401 走 onUnauthorized 通知，
// 回调不在主线程，碰 UI 一律 DispatchQueue.main.async）；颜色只用 BearyColors，
// 不新增玻璃效果，不用 SF Symbol（图标一律 BearyIconImages + 既有 icon_* 资产），
// 无 force unwrap、无裸 id 变量名。本文件不接线：容器（SceneDelegate 侧）负责实例化、
// 设三个回调、做 600 居中列（宽 >=821 时）与底栏分段器/FAB 的避让（表底 inset 已留 90）。


// MARK: - 时间线页

class BearyTimelineViewController: UIViewController {
    private(set) var responsePicker = BearyBearResponse.Picker()
    var lockMenu = BearyDiaryLock.LockMenu()


    /// 时间线空态“写一篇”点按（容器接线：打开编辑器；本文件只定义回调，
    /// 不直接 present 编辑器——编辑器的 centered/sheet
    /// 呈现逻辑在容器侧，时间线侧直接 present 会走错呈现形态）。
    /// 注意：容器尚未接线本回调前，空态按钮点按无动作（见回执待办）。
    var onCompose: (() -> Void)?
    /// 当日/全部列表行点按，传整条 Entry（容器接线：打开详情）。
    var onOpenEntry: ((Entry) -> Void)?
    /// 标签 chip 点按（容器接线：统一标签路由 presentTagPage）。
    var onOpenTag: ((String) -> Void)?
    /// 未登录：首拉 401 时调用一次（另附“请先登录”空态内的“去登录”按钮可再次触发）。
    var onRequireLogin: (() -> Void)?
    /// 游客备份卡「开启 iCloud 同步」点按（容器接线：直达同步页，
    /// 不用登录 Beary 账号；呈现形态在容器侧，与设置页同口径）。
    var onOpenSyncSettings: (() -> Void)?
    /// TL-3 私密行编辑/删除/引用卡点按（容器接线，未接线时点按无动作）：
    /// 编辑 → 打开编辑器；删除 → 先按网页 confirmDelete 文案弹确认再删；
    /// 引用卡 → 打开被引用的日记（gone/locked 卡不可点，不触发）。
    var onEditEntry: ((Entry) -> Void)?
    var onDeleteEntry: ((Entry) -> Void)?
    /// 快照恢复（时间线卡片 ⋯ 菜单快照行，容器接线：开编辑器并预填快照文字）。
    var onRestoreSnapshotToEditor: ((Entry, BearyEntrySnapshot) -> Void)?
    /// 隐私页变化（时间线卡片 ⋯ 菜单隐私行，容器接线：刷新时间线＋个人页）。
    var onVaultChanged: ((Entry) -> Void)?
    var onQuoteEntry: ((String) -> Void)?
    /// TL-9 详情同款口径：时间线行互动字段在刷新后发生变化时通知容器
    /// （id、小熊回应列表）。容器接线由总协调收尾。
    var onInteractionChanged: ((String, [EmoteCount]?) -> Void)?

    enum LoadState {
        case idle
        case loading
        case loaded
        case failed
    }

    struct DaySection {
        var dayKey: String
        var title: String
        var entries: [Entry]
    }
    // The pinned section has its own sentinel day key. Keep the occurrence
    // across row inserts so closing detail returns to the same copy.
    var detailOccurrence: (id: String, dayKey: String)?

    // 提速：翻页页大小 50 → 20（翻页 hasMore 判定 count >= pageLimit
    // 全走本常量；日历圆点走月份请求、当日面板走
    // fetchDayEntries 或首屏派生回落，均不依赖页大小，见派生注释）。
    let pageLimit = 20
    /// 秒开·首屏再瘦：首屏只拉 12 条，对齐广场 firstPageLimit=12（屏上只看 5-8 条，
    /// 12 条已覆盖当日 10 篇/天上限 + 翻页余量）；后续分页仍用 pageLimit=20，不多发请求。
    let firstPageLimit = 12
    /// E-P1-9 灰度开关：时间线行预取（prefetchRowsAt）默认开；关掉即回到
    /// 仅 prefetchNextScreen（滚动停稳预热下一屏）的旧行为。仓库暂无统一
    /// 远端开关基建，先用本文件内开关，待基建落地再接。
    static var isTimelineRowPrefetchEnabled = true

    var timelineHeights = BearyTimelineHeights()

    /// R15 P2-8：分区快照——currentSections() 的构建结果缓存。
    /// 表格数据源（numberOfSections/rows/cellForRow、组头/高度/滑动操作/
    /// willDisplay 等约 20 处调用点）在一次数据不变的窗口内读同一份快照，
    /// 不再每次全量遍历 timelineEntries 按日分组重建；输入
    /// （dayEntries/timelineEntries/selectedDayKey）任一变化都经 didSet
    /// 同步清掉快照，下一次读取时重建一次——失效与改写同一步完成，
    /// 故任何一次读取都不可能读到过期快照。
    var cachedSections: [DaySection]? {
        didSet {
            // Every replacement or in-place edit is a new source revision, even
            // when id/updatedAt did not change. Reject pending fits as well.
            timelineHeights.invalidate()
            batchSelect?.invalidatePaperPaths()
            if oldValue != nil { batchSelect?.scheduleSourceChange() }
        }
    }

    /// 标签筛选命中快照（专家 E 组 07-1）：整桶扫描移后台预计算，
    /// buildSections 只读快照。快照身份＝标签＋当前本＋账号，失效
    /// 条件＝归档修订号（活盘日内容变化）或日记本状态文件戳（指派
    /// 变化）任一不同；失效时旧快照先显、后台重算后 diff 落表，
    /// 无快照时分区为空且 tagFilterSnapshotPending 为真，空态不得
    /// 在未就绪时宣称无命中。读写只在主线程，后台只算命中集。
    struct TagFilterSnapshot {
        let tag: String
        let bookId: String?
        let accountId: Int
        let marker: BearyEntrySyncStore.TagMarkerIdentity
        let revision: Int
        let bookStamp: String
        let owner: BearyBookmarkProjection.Owner
        let clear: BearyLocalClearDurableState.LocalMutationTicket
        let source: BearyEntrySyncStore.RowSnapshot
        let complete: Bool
        let entries: [Entry]
    }
    var tagFilterSnapshot: TagFilterSnapshot?
    var tagFilterSnapshotPending = false
    var tagFilterLoadSeq = 0
    var tagFilterLoadKey: String?
    var tagFilterUnavailableMarker: BearyEntrySyncStore.TagMarkerIdentity?
    var tagFilterUnavailableKey: String?
    var tagFilterRetryScheduled = false

    /// 审计 r18 第 37 项：dayKey／组标题缓存——dayKey 只由 createdAt 决定
    /// (创建后不变)，按 entry id／dayKey 缓存后 buildSections 重建时
    /// 不再逐条跑 Date＋Calendar 换算；无 id 的条目仍现算。
    var dayKeyCacheByEntryId: [String: String] = [:]
    var dayTitleCacheByKey: [String: String] = [:]

    private func revalidateLockMenu() {
        lockMenu.revalidate { source in
            func contains(_ rows: [Entry]) -> Bool {
                rows.contains { $0.id == source.id && BearyEntrySyncStore.sameDisplayedRow($0, source) }
            }
            return contains(timelineEntries) || (selectedDayKey != nil && contains(dayEntries))
                || (source.isPinned && (contains(dayEntries) || dayEntriesCache.values.contains(where: contains)))
        }
    }

    /// timelineEntries 代际：后台合并（mergeLocalOnlyIntoTimeline）
    /// 以入参快照算 overlay＋签名，回主线程凭代际未变才落模型，
    /// 期间模型被分页／刷新改过则重算，不拿旧快照盖新模型。
    var paperPinsCurrent: (() -> Bool)?
    var paperPinScan: BlockOperation?
    var onPaperPinCommitted: ((BearyEntrySyncStore.PaperPinReceipt) -> Void)?
    var paperPinEpoch = 0
    var timelineEntriesVersion = 0
    var timelineEntries: [Entry] = [] {
        didSet {
            cachedSections = nil
            timelineEntriesVersion += 1
            revalidateLockMenu()
        }
    }
    var timelineHasMore = false
    var timelineState = LoadState.idle
    /// 账号隔离：冷启动首帧因身份未确认跳过加载的标记（见 loadTimelineCachedOrRefresh）；
    /// 任何一次真实加载（本函数放行、loadTimelineFirstPage）即清掉；容器凭它在
    /// /me 回包后补调首帧。须为 internal（SceneDelegate 读它）。
    var identityPendingFirstLoad = false
    /// 80 包 B2：viewDidLoad 首拉已发起的标记（引导预加载步骤据此去重，不复发第二拉）。
    var initialLoadStarted = false
    var timelineUnauthorized = false
    /// 首拉失败分流：true 才是真网络错误（.network），失败态副文案说
    /// 「检查网络连接后重试」；服务器／解析等其余失败说服务器出错，
    /// 不把服务端问题甩给用户的网络。登录失效仍走 timelineUnauthorized。
    var timelineFailureIsNetwork = false
    var timelineLoadingMore = false
    /// 时间线可见性筛子（好友第一期 §八）：五档互斥，默认全部。
    /// 档位名不用 `private` 作 case 名（关键字），另取 privatePosts 等名、
    /// queryValue 映射回后端 vis 取值；全部档 queryValue 为 nil（不发参数）。
    /// 可见性筛选已整支撤掉（时间线改版 v14）：时间线恒出全部档，
    /// 筛子钮、底 sheet 与切档状态机一并删除，不留死状态。
    /// 冷启动框架先行：首个宽就绪布局时先画日历框（当日周/月格＋占位圆点），
    /// 月份圆点由随后回包异步填入；只 prime 一次，后续由月份回包驱动。
    var calendarFramePrimed = false
    // 崩溃 1（21:33/21:50 两次 Invalid_Batch_Updates）：首屏加载此前无在途守卫，
    // 重拍 tab/下拉/登录翻转/发布都可重入 loadTimelineFirstPage；旧回包按陈旧
    // oldSections diff 时表早已不是旧快照即崩。seq 令牌：每次首屏加载 +1，
    // 回包 seq 不符直接丢弃（不碰模型、不 diff、不 reload、不调 completion，
    // 新加载的回包自会渲染）。当前无调用方传 completion（仅 reloadTimeline
    // 无参调用），故陈旧回包不调 completion 是安全的；日后若有调用方传
    // completion，需自行处理陈旧语义。
    var timelineFirstPageSeq = 0
    // Cache requests may overlap before either starts the first-page fetch.
    var timelineCacheLoad: UInt64 = 0
    /// 112 分段去重：首屏在途标记（seq 只丢弃旧回包，不阻止重复发请求；
    /// 下拉/重拍/详情回写/静默对齐重叠时曾并发多份同样的 12 条首拉）。
    /// 在途时新调用直接跳过（不 bump seq，否则在途回包会被 seq 守卫丢弃、
    /// 等于白白重拉一次）；在途回包自会结束下拉头并更新模型。
    /// force=true 的硬重载（reloadTimeline 非 keepDay：登录翻转/取消编辑等）
    /// 绕过此标记——旧身份在途请求绝不能吞掉新身份的硬刷新。
    var timelineFirstPageInFlight = false
    /// 112：在途跳过时暂存的 completion（refreshAfterDetailChange 的互动
    /// 变化回调等），在途回包匹配完成时统一补调；陈旧丢弃分支不补调
    ///（新请求自会完成并补调，避免按过期快照发互动变化）。
    var timelineFirstPagePendingCompletions: [() -> Void] = []
    /// 112 手势下拉节流时钟：最近一次首屏网络成功的时间。
    var lastTimelineFirstPageSuccessAt: Date?
    var navigationThrottle = TapThrottle()
    /// 112 增量当日面板：keepDay 刷新时暂存选中日，不立即另发当日请求；
    /// 首屏回包若已覆盖该日（页内出现更早日的篇），直接从首屏派生面板，
    /// 否则回落正向 fetchDayEntries；首屏失败时同样回落正向拉取。
    var deferredDayKeyForFirstPage: String?
    /// 秒开-启动瘦身：时间线次级请求（日历月份、当日面板）不再与列表首拉并行，
    /// 改由首拉 completion 触发（见 flushDeferredTimelineSecondary）。与上行
    /// deferredDayKeyForFirstPage 分工不同：那是 keepDay 的“派生或回落”语义，
    /// 这里是“先列表、后次级”的纯时序延后；keepDay 时当日仍走上行机制，
    /// 本组只延后日历。首拉失败时 completion 同样跑（见 finishTimelineFirstPage），
    /// 故次级不会被首拉失败拖死；首拉迟迟不终结时 5 秒兜底同样放行。
    var deferredCalendarFetch = false
    var deferredDayKey: String?
    var deferredDayClear = false
    var deferredSecondaryFallback: DispatchWorkItem?
    // G15：分页失败标记——脚部保持“加载失败，重试”可重试。
    var timelinePageFailed = false
    /// 审计 r16 第 17 项：分页失败退避——连续失败次数与下次可重试的最早时刻；
    /// 指数退避 2s 起、翻倍、上限 30s；分页成功或首拉重开即清零。拦在
    /// loadTimelineNextPage 入口，自动触发与手动重试同拦，防低速网络下
    /// 滑动中连续触发分页；手动点按被拦时给 toast 提示，自动触发被拦时静默。
    var timelinePageFailureCount = 0
    /// 审计 r18 第 36 项：退避窗口锚单调时钟(ProcessInfo.systemUptime 秒数，
    /// 非 Date 墙钟)——改系统时间不再提前或推后窗口。
    var timelinePageRetryNotBefore: TimeInterval?
    // M2：分页新增行的错峰滑入队列（willDisplay 时按原始序号起播，播过即摘；
    // 用序号字典而非数组，避免摘除后后续序号前移导致错峰失效）。
    var staggerInsertOrder: [IndexPath: Int] = [:]
    /// 审计 r16 第 10 项：staggerInsertOrder 本次队列是首屏／筛子切换
    ///（60ms 步进、8pt 上移）还是分页追加（50ms 步进、24pt 下滑入），
    ///见 BearyEntranceConfig；减动效时队列为空，不播。
    var staggerInsertFirstLoad = false
    /// 纯本地定版（Li 2026-12-16）：时间线不出骨架屏，本地数据直接显示
    /// （布局跳动批 17 撤旧骨架视图与 didShowTimelineSkeleton 死代码；
    /// 图片模糊占位保留，不在此列）。
    /// 本页是否已展示过日记行：首进冷启动的首屏直接落位，不播 60ms/8px
    /// 入场错峰（行先摆低 8pt 再上移即“往上移动一下”）；之后重载
    /// 仍按旧口径错峰入场。
    var hasShownTimelineRows = false
    /// 加载三件套·底部脚部（加载中 3 个跳动圆点 / 没有更多了 / 失败重试）。
    let timelineLoadMoreFooterView = BearyLoadMoreFooterView()
    var lastTimelineFooterSignature = ""
    /// 80 包 A2-3②：错峰队列代际——切日/清选区时 +1，队列写入时记录当时
    /// 代际；willDisplay 发现代际不符即丢弃残留条目，不在新数据行上重播。
    var staggerGeneration = 0
    var staggerQueueGeneration = 0
    /// 切页/整表重载时清掉未播的错峰队列：分页追加后未显示的行若带着 stagger
    /// 条目切走 tab，切回时 willDisplay 会补播滑入——行已是既有内容，不得重播。
    /// 容器切离时间线页与 reloadTimeline 整表重载时调用；分页追加本身不调
    ///（新行首显仍需滑入；willDisplay 播过即摘，不影响正常路径）。
    func clearStaggerEntries() {
        staggerInsertOrder.removeAll()
        staggerInsertFirstLoad = false
        // N3：切日错峰队列与组头淡入标志同生命周期，一并清掉，
        // 防旧队列在新数据行上重播（已有元素不重播）。
        daySwitchStagger.removeAll()
        daySwitchTitleFade = false
        daySwitchArrivalKey = nil
        daySwitchSlideDirection = nil
    }
    var trashCountValue = 0
    /// B5：回收站计数是否已知——首屏/增量刷新取到服务端值或缓存恢复后为真；
    /// 为假时彻底删除不做本地 -1，回落整页重拉校验，不谎报。
    var trashCountKnown = false
    var countsValue: TlCounts?
    var loginNotified = false

    var calendarCache: [String: BearyCalendarMonthResponse] = [:]
    var calendarFetching: Set<String> = []
    /// 本地现算合并在途月份（快照/缓存命中触发，防同月叠读盘）。
    var calendarLocalMerging: Set<String> = []
    var calendarFailed: Set<String> = []
    /// r17-C1：已尝试过落盘恢复的月份 key（无文件时不再重复读盘；
    /// 账号切换清掉；invalidateStatsLine 不清——删缓存后走网络重拉，
    /// 不得用旧落盘把刚失效的缓存顶回去）。
    var calendarSnapshotRestoreTried: Set<String> = []
    /// 64 包反馈修（第 3 项）+ 本批新规矩：统计行已渲染数值（streak|monthTotal，
    /// 失败/空态另计）。签名故意不含月份 key——切月时数值不变即一字不碰，
    /// 旧签名含月份 key 是闪的根因（数值未变仍整行重建）。
    /// 签名只在写新日记时由 invalidateStatsLine 清掉（删除/回收站恢复走
    /// refreshAfterDetailChange 强制重拉，值变了签名自然不同、无需另清）。
    var calendarMode: BearyCalendarCardView.ViewMode = .week
    var calendarAnchor: (year: Int, month: Int, day: Int)?
    var calendarDisplayedMonth: (year: Int, month: Int)?
    var selectedDayKey: String? {
        didSet {
            cachedSections = nil
            if oldValue != selectedDayKey {
                lockMenu.leave()
                responsePicker.leave()
            }
        }
    }
    /// 标签筛选（2026-12-13 整理负一屏 v8）：nil 为全部；非 nil 时时间线
    /// 只展示带该标签的本机可见日记（暗格／上锁口径与抽屉篇数一致），
    /// 日历收起，顶部出筛选条。只影响展示，不删数据。
    var selectedTagFilter: String? {
        didSet {
            cachedSections = nil
            if oldValue != selectedTagFilter {
                lockMenu.leave()
                responsePicker.leave()
            }
        }
    }
    /// 当前日记本 id（标签附属当前本，2026-12-13 Li 定）：标签筛选只在
    /// 本内取篇，同名标签在不同本互不影响；nil 为全部范围（含未归本）。
    /// 切换时已选标签重置回「全部」（setBookScope）。
    var selectedBookId: String? {
        didSet {
            cachedSections = nil
            if oldValue != selectedBookId {
                lockMenu.leave()
                responsePicker.leave()
            }
        }
    }
    /// 筛选切换过渡（预览定版③）：旧内容快照层与代际——快速连切时旧
    /// 快照立即摘掉、新一轮接管，旧 completion 不得摘新快照／复位新行。
    var filterTransitionSnapshot: UIView?
    var filterTransitionGeneration = 0
    /// 详情页置顶后返回待高亮的目标篇（本页不在屏时置顶瞬时
    /// 重排，viewWillAppear 消费一次短高亮帮落点）。
    var pendingPinHighlightEntryId: String?
    /// 筛选变化通知容器（同步抽屉选中态）。
    var onTagFilterChanged: ((String?) -> Void)?
    /// 筛选条（表头内，日历卡上方；筛选态显示、日历隐藏）。
    let tagFilterBar = UIView()
    let tagFilterLabel = UILabel()
    let tagFilterClearButton = BearyHit44Button(type: .custom)
    /// 第 3 项翻周/翻月选区跟随：新视图月份缓存未到齐时挂起，到达后在
    /// fetchCalendarMonth 回包里重试（tryStepFollowSelection）。
    var pendingStepFollow = false
    /// 第 4 项 calFixSel 守卫：删除后（refreshAfterDetailChange 置位）或
    /// 月份补拉到达后复核选中日计数；2026-11-04 不跳日口径：计数为 null/0
    /// 也不跳转、不清选区，只清挂起、走正常空态（平时月份到达本就不触发）。
    var pendingFixSelCheck = false
    /// 第 2 项 A 初次进入 / 下拉刷新守卫：只在 viewDidLoad 与自定义下拉刷新
    /// 两处设置；2026-11-04 不跳日口径：选中日无日记时不再跳最近有篇日，
    /// 只清挂起、走正常空态。故意不用 pendingFixSelCheck 承载，
    /// 避免守卫漏到翻页（tryStepFollowSelection）路径：翻页到全无有篇日时
    /// 必须保留原选区，本标志在当日/月份回包到达时即被消费或清掉。
    var pendingEntryJumpCheck = false
    /// 6A gotoEntry 定位挂起：定位目标 id + 目标北京日；当日回包尾部消费一次。
    /// 用户手动切日（非定位触发的 selectDay）即作废，避免之后无故跳转。
    var pendingLocateEntryId: String?
    var pendingLocateDayKey: String?
    /// 定位滚动落定后才闪的高亮挂起：滚动动画结束（或兜底确认静止）
    /// 时消费一次；用户拖动/新定位即作废。generation 防旧兜底误消费。
    var pendingLocateHighlight: (path: IndexPath, entryId: String, generation: Int)?
    var locateHighlightGeneration = 0
    /// 6A：本次 selectDay 是否由定位触发（是则保留 pending，否则清掉）。
    var locateDaySelection = false

    // Fallback disk reads must not overwrite a model/cache mutation that landed
    // while the worker was reading (edits, pin/lock changes, sync, or clear).
    var dayPanelMutationVersion = 0
    var dayEntries: [Entry] = [] {
        didSet {
            cachedSections = nil
            revalidateLockMenu()
            dayPanelMutationVersion += 1
        }
    }
    var dayState = LoadState.idle
    var dayKeyForLoad: String?
    /// 按日请求递增序号：快速切日 A→B→A 时，切回 A 的新请求会把 dayKeyForLoad
    /// 置回 A，旧 A 回包只验日期反而能通过；序号让旧回包一律作废（账号、
    /// 筛子档、dayKey 校验原样保留）。
    var dayLoadSeq = 0
    var dayEntriesKey: String?
    /// N2：已加载过的当日数据缓存（key=北京日，value=该日成功回包的条目）。
    /// 日历缓存（calendarCache）只含计数、不含条目，故切日此前必重拉；
    /// 本缓存只由 fetchDayEntries 成功回包写入，失败不写、不污染。
    /// 缓存是“先显示、后台再对齐”的底子，过期由每次切日的静默刷新纠正，
    /// 不设 TTL（当日数据变化只来自本人的写/删/公开操作，见删除时的清缓存）。
    var dayEntriesCache: [String: [Entry]] = [:] {
        didSet {
            revalidateLockMenu()
            dayPanelMutationVersion += 1
        }
    }
    /// 日缓存版本（key=北京日）：每次经 cacheDayEntries 的权威写缓存都 +1；
    /// 相邻日预取发出时捕获当时版本，回调写缓存前比对——期间主动加载已写过
    /// 该日缓存时版本已变，旧预取拒写，不覆盖新数据。预取写缓存本身也推进
    /// 版本，使更早的预取同样被拒；预取从不阻塞主动加载，只丢弃自己的写。
    var dayCacheVersions: [String: Int] = [:]
    /// 140 新发日记不见止血：服务端当日列表不含本地新篇
    /// （localOrigin／deviceOnly，只在本机日文件里），整表替换会把
    /// 新篇从面板与落盘一起删掉。显示与缓存写盘前先把盘上同日
    /// 缺席的本地独有篇并回（单日文件同步读，与游客当日面板同口径）。
    func mergingDiskLocalOnly(key: String, entries: [Entry]) -> [Entry] {
        guard let uid = SessionManager.shared.currentUser?.id else { return entries }
        let disk = BearyEntrySyncStore.loadDay(accountId: uid, dayKey: key) ?? []
        return BearyEntrySyncStore.mergingLocalOnlyEntries(into: entries, existing: disk)
    }

    /// 全量同步落盘：落盘是 dayEntriesCache 的持久层，不是第二套真相——
    /// 读顺序永远是内存 → 落盘 → 网络；每次网络日成功都同时写内存与落盘。
    /// 返回合并本地独有篇后的集合，调用方拿它落模型（面板显示同款）。
    @discardableResult
    func cacheDayEntries(key: String, entries: [Entry], premerged: [Entry]? = nil) -> [Entry] {
        dayCacheVersions[key, default: 0] += 1
        // A synchronous caller may already have merged this exact input for
        // display/jump checks. Don't read the same day a second time.
        let merged = premerged ?? mergingDiskLocalOnly(key: key, entries: entries)
        dayEntriesCache[key] = merged
        if let uid = SessionManager.shared.currentUser?.id {
            // 落盘写走同步队列（不卡主线程，同时记写盘代际供全量同步提交守卫判断）；
            // 内存态已同步更新，UI 不等落盘。写盘在队列内按执行时盘面
            // 再合并一次（saveDayPreservingLocalOnly，入队的是未合并的
            // entries）：删帖的 removeEntry 同队先行时，合并读到的是
            // 删后盘面，已删篇不被写回；发布 upsert 同队先行时，
            // 刚落盘的新篇也并得回来。
            BearyEntrySync.shared.runDiaryDiskWrite(accountId: uid) {
                // r17-C2：落盘写返回结果，失败记日志（内存态已更新，静默刷新会纠正）。
                let ok = BearyEntrySyncStore.saveDayPreservingLocalOnly(accountId: uid, dayKey: key, entries: entries)
                if !ok { BearyLog.debug(tag: "BearyEntrySync", "saveDay failed account=%d day=%@", uid, key) }
            }
        }
        return merged
    }
    /// 审计四轮增量 06：切日落盘读专用串行队列——单日落盘文件通常不大，
    /// 但 Data(contentsOf:)＋JSON 解码仍在切日首帧上；内存未命中时读盘
    /// 改走这里，回主线程后按代次/选中日/账号复核再更新面板。
    let dayDiskReadQueue = DispatchQueue(label: "beary.timeline.day-disk-read")
    /// R15 P2-7：切日磁盘预读在途集合（key=北京日；与正向单槽无关，
    /// 同日只读一次，读完即摘，失败不留痕）。
    var dayDiskLoadInFlight: Set<String> = []
    /// R15 P2-7：点日期即准备数据——内存未命中时把落盘读 + 解码放到后台
    /// （BearyEntrySync.swift:78–81 的 loadDay 是纯同步实现，
    /// Data(contentsOf:) + JSONDecoder.decode，旧路在主线程调它会卡住切日），
    /// 与旧日退场动画并行；读到后回主线程回填内存缓存（与旧同步回填
    /// 同款语义），退场结束的提交只读内存，永不在主线程碰磁盘。
    /// 校验：日缓存是全部档行；回填前比对账号（uid 分桶，中途切号的旧账号
    /// 落盘绝不写进新账号缓存）与日期（按 key 回填），并复用日缓存版本
    /// 检查（与相邻日预取同款）：期间网络已写过该日则版本已变、或槽位
    /// 已被占，迟到的磁盘结果拒写，不覆盖新数据。
    func prepareDayEntriesInBackground(key: String) {
        guard dayEntriesCache[key] == nil,
              !dayDiskLoadInFlight.contains(key),
              let uid = SessionManager.shared.currentUser?.id else { return }
        dayDiskLoadInFlight.insert(key)
        // 缓存版本快照：发出时记下该日版本，回调写缓存前比对——期间
        // 主动加载已写过该日时版本已变，旧预读直接拒写，不覆盖新缓存。
        let requestCacheVersion = dayCacheVersions[key] ?? 0
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let disk = BearyEntrySyncStore.loadDay(accountId: uid, dayKey: key)
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.dayDiskLoadInFlight.remove(key)
                guard SessionManager.shared.currentUser?.id == uid else { return }
                guard (self.dayCacheVersions[key] ?? 0) == requestCacheVersion else { return }
                guard self.dayEntriesCache[key] == nil else { return }
                if let disk = disk {
                    self.dayEntriesCache[key] = disk
                }
            }
        }
    }
    /// 账号切换时清日缓存：内存日缓存与预取在途集合都不跨账号（落盘已按 uid
    /// 分桶，不动）；由 SceneDelegate onUserChanged 的 userChanged 分支在
    /// reloadTimeline 之前调用，登录与退出两个方向都覆盖。时间线 VC 换账号
    /// 不重建，故必须显式清，否则新账号当日面板会先闪出旧账号的日缓存。
    func clearDayCacheForAccountChange() {
        timelineCacheLoad &+= 1
        timelineSyncRefresh.retire()
        dayEntriesCache.removeAll()
        dayCacheVersions.removeAll()
        dayPrefetchInFlight.removeAll()
        // R15 P2-7：磁盘预读在途集合同样清——旧账号的读在回填前有 uid 校验
        // 不会污染新账号，但不占位，新账号同日可立即重读。
        dayDiskLoadInFlight.removeAll()
        // r17-C1：内存月历缓存同样不跨账号（此前只清日缓存；旧号的圆点/
        // 统计会先闪在新号页上，直至网络回包纠正）。落盘按 uid 分桶不动，
        // 切号后恢复走新号自己的落盘（见 fetchCalendarMonthsForCurrentView）。
        calendarCache.removeAll()
        calendarLocalMerging.removeAll()
        calendarFailed.removeAll()
        calendarSnapshotRestoreTried.removeAll()
        // 切号清当前本与标签筛选：旧号的本与标签不得筛新号日记。
        tagFilterSnapshot = nil
        tagFilterSnapshotPending = false
        tagFilterLoadSeq += 1
        tagFilterLoadKey = nil
        tagFilterUnavailableMarker = nil
        tagFilterUnavailableKey = nil
        selectedBookId = nil
        if selectedTagFilter != nil {
            selectedTagFilter = nil
            onTagFilterChanged?(nil)
            updateTagFilterBar()
        }
    }

    /// 切换当前日记本（抽屉点本／点全部）：标签范围随之重算，
    /// 已选标签重置回「全部」，筛选条收起、时间线回全量展示。
    /// 内容过渡走 transitionFilterContent（同级切换，新内容自下方入）。
    func setBookScope(_ bookId: String?) {
        guard selectedBookId != bookId else { return }
        selectedBookId = bookId
        clearStaggerEntries()
        if selectedTagFilter != nil {
            setTagFilter(nil, entryDirection: 1)
        } else {
            transitionFilterContent(entryDirection: 1) {
                self.updateTagFilterBar()
                self.tableView.reloadData()
            }
        }
    }

    /// 设置／清除标签筛选（抽屉单选与筛选条清除钮共用入口）。
    /// 方向语义（预览定版③ ±12pt）：进入筛选（收窄）新内容自下方
    /// +12 上移入、旧内容向上淡出；退出筛选（放宽回全部）反向，
    /// 新内容自上方 −12 下移入——进／退可逆，有钻入／返回的空间感；
    /// 标签 A→B 同级切换与换本统一自下方入，不假装层级变化。
    /// entryDirection 只供 setBookScope 覆盖（换本顺带清标签仍是同级切换）。
    func setTagFilter(_ tag: String?, entryDirection: CGFloat? = nil) {
        guard selectedTagFilter != tag else { return }
        let direction: CGFloat = entryDirection ?? (tag == nil ? -1 : 1)
        selectedTagFilter = tag
        tagFilterUnavailableMarker = nil
        tagFilterUnavailableKey = nil
        tagFilterLoadSeq += 1
        tagFilterLoadKey = nil
        onTagFilterChanged?(tag)
        clearStaggerEntries()
        transitionFilterContent(entryDirection: direction) {
            self.updateTagFilterBar()
            self.tableView.reloadData()
            self.updateChrome()
            if tag != nil {
                // 滚动重置在提交内、快照层之下完成，新行按顶位入场，
                // 不与入场位移打架；清除筛选保持原滚动位置（旧口径）。
                self.tableView.setContentOffset(CGPoint(x: 0, y: -self.tableView.adjustedContentInset.top), animated: false)
            }
        }
    }

    /// 筛选／换本内容过渡（预览定版③）：旧表快照层盖住提交瞬间，
    /// 旧内容 micro 淡出并沿入场反方向移 12pt，新可见行 normal
    /// 淡入并自 entryDirection×12pt 落位；只动 transform／opacity。
    /// 提交（reload／筛选条／滚动重置）同步完成，数据源与表计数
    /// 全程一致，不靠延后提交换动画。减动效／多选态／不在窗／
    /// 截不到快照时直接提交瞬时落终值。空态背景走 updateChrome
    /// 自有淡入，在快照层之下完成，不叠第二套行入场；骨架同理。
    func transitionFilterContent(entryDirection: CGFloat, changes: () -> Void) {
        filterTransitionGeneration += 1
        let generation = filterTransitionGeneration
        filterTransitionSnapshot?.removeFromSuperview()
        filterTransitionSnapshot = nil
        guard BearyMotion.animated(true), tableView.window != nil, !view.isHidden,
              batchSelect?.isActive != true,
              !tableView.visibleCells.contains(where: {
                  ($0 as? BearyTimelineCell)?.footerProjectionEntry?.isFaceLocked == true
              }),
              let snapshot = tableView.snapshotView(afterScreenUpdates: false) else {
            changes()
            return
        }
        snapshot.frame = tableView.frame
        snapshot.isUserInteractionEnabled = false
        view.addSubview(snapshot)
        filterTransitionSnapshot = snapshot
        changes()
        tableView.layoutIfNeeded()
        // 新行与分区头同入场：旧写法只淡行、组头/空态硬出现，
        // 与快照打架。组头一并 alpha+位移同钟。
        var newCells: [UIView] = tableView.visibleCells
        for section in 0..<tableView.numberOfSections {
            if let header = tableView.headerView(forSection: section) {
                newCells.append(header)
            }
        }
        for cell in newCells {
            cell.alpha = 0
            cell.transform = CGAffineTransform(translationX: 0, y: entryDirection * BearySpace.md)
        }
        UIView.animate(withDuration: BearyMotion.micro, delay: 0,
                       options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction],
                       animations: {
            snapshot.alpha = 0
            snapshot.transform = CGAffineTransform(translationX: 0, y: -entryDirection * BearySpace.md)
        }, completion: { [weak self] _ in
            snapshot.removeFromSuperview()
            if self?.filterTransitionSnapshot === snapshot {
                self?.filterTransitionSnapshot = nil
            }
        })
        UIView.animate(withDuration: BearyMotion.normal, delay: 0,
                       options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction],
                       animations: {
            for cell in newCells {
                cell.alpha = 1
                cell.transform = .identity
            }
        }, completion: { [weak self] _ in
            // 被更新一轮筛选打断时不复位：新一轮已接管这些行。
            guard self?.filterTransitionGeneration == generation else { return }
            for cell in newCells {
                cell.alpha = 1
                cell.transform = .identity
            }
        })
    }

    /// 筛选条显隐与文案（筛选态藏日历卡，表头高度随之重算）。
    /// 互换走 0.15s crossfade＋表头高度同钟（旧写法瞬时互换、
    /// 高度跳变）；同态重复调用只刷文案不重播。减动效/未进
    /// 窗口直设终值。 outgoing 用快照叠层淡出，incoming 淡入。
    func updateTagFilterBar() {
        let willShowFilter = selectedTagFilter != nil
        let visibilityChanged = tagFilterBar.isHidden == willShowFilter
        let outgoing: UIView? = visibilityChanged ? (willShowFilter ? calendarCard : tagFilterBar) : nil
        let outgoingSnapshot: UIView? = {
            guard let outgoing = outgoing, BearyMotion.animated(true),
                  outgoing.window != nil, !outgoing.isHidden,
                  let snapshot = outgoing.snapshotView(afterScreenUpdates: false) else { return nil }
            snapshot.frame = outgoing.convert(outgoing.bounds, to: view)
            snapshot.isUserInteractionEnabled = false
            return snapshot
        }()
        let oldHeaderHeight = headerContainer.frame.height
        if let tag = selectedTagFilter {
            var text = tag
            if let selectedBookId = selectedBookId {
                let accountId = SessionManager.shared.currentUser?.id ?? -1
                if let bookName = BearyDiaryBookStore.loadState(accountId: accountId).books
                    .first(where: { $0.id == selectedBookId })?.name {
                    text += " · " + bookName
                }
            }
            tagFilterLabel.text = text + " · " + NSLocalizedString("drawer.tag_filtering", comment: "")
            tagFilterBar.isHidden = false
            calendarCard.isHidden = true
        } else {
            tagFilterBar.isHidden = true
            calendarCard.isHidden = false
        }
        refreshHeaderHeight()
        guard visibilityChanged, BearyMotion.animated(true), view.window != nil else {
            outgoingSnapshot?.removeFromSuperview()
            return
        }
        let incoming: UIView = willShowFilter ? tagFilterBar : calendarCard
        let newHeaderHeight = headerContainer.frame.height
        if let snapshot = outgoingSnapshot {
            view.addSubview(snapshot)
        }
        incoming.alpha = 0
        // 高度同钟：表头先回旧高，动画块内落新高并 layout，
        // 表体行随高度平滑让位（performCalendarTransition 同款）。
        if abs(newHeaderHeight - oldHeaderHeight) >= 1, oldHeaderHeight > 0 {
            headerContainer.frame = CGRect(x: 0, y: 0, width: tableView.bounds.width, height: oldHeaderHeight)
            tableView.tableHeaderView = headerContainer
        }
        UIView.animate(withDuration: 0.15, delay: 0, // beary-lint: allow（筛选条/日历卡互换定版 0.15s）
                       options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction],
                       animations: {
            incoming.alpha = 1
            outgoingSnapshot?.alpha = 0
            if abs(newHeaderHeight - oldHeaderHeight) >= 1, oldHeaderHeight > 0 {
                self.headerContainer.frame = CGRect(x: 0, y: 0, width: self.tableView.bounds.width, height: newHeaderHeight)
                self.tableView.tableHeaderView = self.headerContainer
                self.tableView.layoutIfNeeded()
            }
        }, completion: { _ in
            outgoingSnapshot?.removeFromSuperview()
            incoming.alpha = 1
        })
    }
    /// 相邻日预取在途集合（key=北京日）：独立通道专用，与正向单槽
    /// （dayKeyForLoad + dayState）完全分开；同日只发一次，失败不留痕。
    var dayPrefetchInFlight: Set<String> = []
    /// 换日滑入方向：以新旧选中日（yyyy-MM-dd，可直接按字典序比）比较定——
    /// 新日更早往下翻、更晚往上翻。
    enum DaySwitchSlideDirection {
        case earlier  // 新日更早：往下翻，新行自下方（+y）滑入
        case later    // 新日更晚：往上翻，新行自上方（−y）滑入
    }
    /// N3：切日入场错峰队列（willDisplay 起播，播过即摘；代际见
    /// daySwitchGeneration，与分页 staggerInsertOrder 同机制不同队列，
    /// 步进 0.03s、封顶 0.24s，下偏 12pt）。selectDay / 清选区 / 整表重载时清掉。
    /// 切日行仍走本口径（与月历一致），不套首屏入场配置。
    var daySwitchStagger: [IndexPath: Int] = [:]
    var daySwitchGeneration = 0
    /// 换日定向滑入方向：新日更早往下翻（行自下方滑入）、更晚往上翻（行自上方滑入），
    /// 以新旧选中日比较定（selectDay 里置位，提交与回包到达分支共用）。
    /// 置位时 willDisplay 不走逐行错峰，整版同向齐滑 0.26s；减动效时不置位；
    /// 与 daySwitchStagger 同生命周期（clearStaggerEntries 清掉）。
    var daySwitchSlideDirection: DaySwitchSlideDirection?
    /// N3：切日组头淡入一次性标志（willDisplayHeaderView 消费一次，不重播）。
    var daySwitchTitleFade = false
    /// N3：切日回包到达时的入场错峰归属（仅 clear:true 的换日回包设置，
    /// 回包消费后清掉；非换日回包不设，避免旧队列在刷新行上重播）。
    var daySwitchArrivalKey: String?

    // MARK: - 视图


    lazy var tableView: UITableView = {
        // 不吸顶（第 10 项）：grouped 风格的 section header 随内容滚动、不悬浮；
        // plain 的悬浮吸顶是问题根源。sectionHeaderTopPadding 置 0，避免 grouped
        // 默认的首组顶距改变原有纵向节奏；其余布局（自定义头视图、行高、表头）不变。
        let tv = UITableView(frame: .zero, style: .grouped)
        tv.sectionHeaderTopPadding = 0
        tv.translatesAutoresizingMaskIntoConstraints = false
        tv.backgroundColor = BearyColors.bg
        tv.separatorStyle = .none
        tv.rowHeight = UITableView.automaticDimension
        tv.estimatedRowHeight = 180
        tv.estimatedSectionHeaderHeight = 40
        tv.contentInset = UIEdgeInsets(top: 0, left: 0, bottom: BearyChrome.chromeBottomInset(includesFab: true, width: view.bounds.width, safeAreaBottom: view.safeAreaInsets.bottom), right: 0)
        tv.showsVerticalScrollIndicator = false
        // 顶栏透度批：与 Feed 同理，表框贴页顶（view.top），关自动调整使属性内边距即视觉顶距。
        tv.contentInsetAdjustmentBehavior = .never
        // 116 后扫查：与广场/个人页同口径——关掉 delaysContentTouches，滚动容器里的点按立即响应，不等滚动判定。
        tv.delaysContentTouches = false
        tv.scrollsToTop = true
        // 2026-11-14 Li 定：减速不设 .fast，与我的页一致走默认 .normal，
        // 一甩滑得远、手感统一（原跟手批 .fast 让时间线一甩就停）。
        tv.register(BearyTimelineCell.self, forCellReuseIdentifier: BearyTimelineCell.reuseIdentifier)
        tv.delegate = self
        tv.dataSource = self
        // E-P1-9：离屏 300px 预加载（见 tableView(_:prefetchRowsAt:)），
        // 与 BearyFeedViewController :678 同口径。
        tv.prefetchDataSource = self
        return tv
    }()

    /// 下拉同步进行中（Li 2026-12-16）：手势保留、进度驱动顶栏
    /// 同步缝线橙墨，不再画下拉图标/转圈、不占刷新头高度。
    var pullSyncRefreshing = false
    var pullEngageTranslation: CGFloat?
    var seamGeometry = SyncSeamGeometry()

    /// 已有内容刷新失败条（RefreshFailedBanner）：已有内容时首拉失败不 toast、
    /// 不清列表，内容顶下方出“未能刷新 · 重试”常驻条；成功或下次刷新时收起。
    let refreshFailedBanner = RefreshFailedBanner(retryAccessibilityHint: NSLocalizedString("timeline.refresh_retry_hint", comment: ""))
    var refreshFailedBannerTopConstraint: NSLayoutConstraint?

    /// 表头容器：标题行 + 统计小字 + 连续写作行 + 日历卡 + 筛选行。
    /// 用 tableHeaderView 承载（随列表一起滚走，不常驻占位）；高度每次渲染后重算。
    /// 统计小字 + 连续写作行紧贴标题「时间线」下方（2026-11-12 Li 定位置）。
    /// TL-7：当日列表不替换整个时间线，而是表格的
    /// 第一个分区（当日面板），时间线分区紧随其后（与网页 #calDay + #tlBody 并存一致）。
    /// 顶栏透度批：容器最后一次发来的栏态（viewDidLayoutSubviews 安全区变化时按此重算）。
    var headerTopInsetVisible = false
    /// 日期吸顶（2026-12-17 重做，方案 B：置顶不吸顶）。表保持 grouped
    /// 不动（第 10 项红线：不得改回 plain 悬浮吸顶），吸顶条是 VC view 上
    /// 的独立覆盖层，只跟随滚动偏移顶替，不参与表布局、不拦截触摸。
    /// 顶替裁剪容器顶边跟顶栏显隐／失败条让位走，clipsToBounds 裁掉
    /// 顶替上滑出界的部分，旧日期渐渐被裁没、永不滑进状态栏区。
    let stickyHeaderContainer = UIView()
    /// 吸顶条与真实组头共用同一组件（BearyTimelineDayHeaderView），指标单源。
    let stickyHeaderView = BearyTimelineDayHeaderView(kind: .date)
    var stickyHeaderTopConstraint: NSLayoutConstraint?
    /// 统一收起进度在本页的落位值（容器同拍写入，吸顶线按它算）。
    var stickyChromeProgress: CGFloat = 0
    /// 刷新失败条目标显隐（setRefreshFailedBannerVisible 同步；淡出中途也按目标态让位）。
    var stickyBannerVisible = false
    // 吸顶头状态栏区底色：只盖 view 顶到安全区顶沿这一段（吸顶头自身已盖安全区下方）。
    // 常驻不随吸顶头显隐：换日期头那一下吸顶头会先藏后显，若底色同显同隐，
    // 藏的那几帧里正在滑进状态栏区的日记内容就会从状态栏区透出来（本次根因）。
    // 底色与页面底同色，常驻在视觉上无变化，只堵透底。
    let statusBarBgView = UIView()
    var stickyHeaderCurrentSection: Int?
    var stickyHeaderCurrentTitle: String?
    let headerContainer = UIView()
    /// 节日飘落覆盖层（2026-12-15 Li 定版）：进页时按节日判定挂载，
    /// 飘完/滑动/点按淡出后清引用；nil = 没在飘。
    var festivalFallOverlay: BearyFestivalFallOverlayView?
    /// 圣诞雪花覆盖层（2026-12-16 Li 定，2026-12-19 改持续全屏）：
    /// 圣诞期间替代节日飘落，持续飘，与节日飘落互斥。
    var christmasSnowOverlay: BearyChristmasSnowOverlayView?
    var festivalFallTapRecognizer: UITapGestureRecognizer?
    var batchSelect: BearyBatchSelectController?
    /// 滚动收栏方向跟踪（上滑藏顶栏/底栏/+、下滑恢复，见 BearyChromeScrollTracker）。
    var chromeScrollTracker = BearyChromeScrollTracker()
    lazy var paperArrival = PaperArrival(tableView)
    var oldestPaperFirst = UserDefaults.standard.bool(forKey: "beary.timeline.paper.oldest")
    let calendarCard = BearyCalendarCardView()
    /// 留灯·回来卡片：离上一篇超过 7 天时在表头顶部轻轻放一张
    /// （视图见 BearyTimelineHeader.BearyWelcomeBackCardView，
    /// 评估见 refreshWelcomeBackCard）；点卡片进那篇，× 关掉。
    var welcomeBackCardView: BearyWelcomeBackCardView?
    var welcomeBackEntry: Entry?
    struct WelcomeBackScope: Equatable {
        let accountId: Int
        let authEpoch: Int
    }
    struct WelcomeBackRead: Equatable {
        let scope: WelcomeBackScope
        let generation: UInt64
    }
    var welcomeBackGeneration: UInt64 = 0
    var welcomeBackActiveRead: WelcomeBackRead?
    var welcomeBackDeferred: (read: WelcomeBackRead, revision: Int, entry: Entry, date: Date)?
    var welcomeBackPresentedScope: WelcomeBackScope?
    var welcomeBackPresentedId: String?
    var welcomeBackRefreshWork: DispatchWorkItem?
    /// 游客备份提示轻卡（视图见 BearyTimelineHeader.BearyGuestBackupCardView，
    /// 评估见 refreshGuestBackupCard）；guestBackupEntryCount 是上次评估
    /// 的本地篇数，× 关闭时记给第二次阈值用。
    var guestBackupCardView: BearyGuestBackupCardView?
    var guestBackupEntryCount = 0
    /// 同步完成时正在滚动：挂起自动刷新，停稳后消费一次。
    var timelineSyncRefresh = BearyEntrySyncStore.TimelineSyncRefreshGate()
    var syncRefreshAppearanceSuspended = true
    // Chrome's column policy already distinguishes an interactive iPad
    // timeline from an edge-swipe underlay. Observe only real transitions.
    var syncRefreshPageVisible = false {
        didSet {
            guard oldValue != syncRefreshPageVisible else { return }
            if syncRefreshPageVisible { restoreVisibleSongActions() }
            else { cancelVisibleSongRequests() }
        }
    }
    private var songHostID = UUID()
    /// 置顶区分区标识：dayKey 哨兵（"__pinned__"），不与任何真实日期键
    /// "YYYY-MM-DD" 重叠。置顶区不另起 struct、不改 DaySection，沿现有分区
    /// 结构走；当日面板改按 dayKey 认（== selectedDayKey），不再按 section 0
    /// 认——置顶区在最前面时会把面板顶到第 1 组。
    static let pinnedSectionDayKey = "__pinned__"
    var lastHeaderWidth: CGFloat = 0

    private var bookmarkProjectionObservation: BearyBookmarkStore.Observation?
    private var footerProjectionGeneration = 0
    private var footerProjectionScheduled = false
    private var footerReadInFlight = false
    private var footerCorpusIdentity: BearyBookmarkProjection.Owner?
    private var footerCorpusRows = Set<BearyBookmarkStore.CardRowSource>()

    /// Register only at an actual local corpus read acceptance point. Not
    /// configure(), where a section may still belong to a previous session.
    func registerFooterCorpus(entries: [Entry], owner: BearyBookmarkProjection.Owner, replacing: Bool = false) {
        guard owner == BearyBookmarkStore.currentOwner() else { return }
        lockMenu = lockMenu.bound(to: owner)
        if replacing || footerCorpusIdentity != owner { footerCorpusRows.removeAll() }
        responsePicker = responsePicker.bound(to: owner)
        footerCorpusIdentity = owner
        footerCorpusRows.formUnion(entries.compactMap(BearyBookmarkStore.CardRowSource.init))
        scheduleCardFooterProjection()
    }

    func footerCorpusOwner(for entry: Entry) -> BearyBookmarkProjection.Owner? {
        guard let owner = footerCorpusIdentity, owner == BearyBookmarkStore.currentOwner(),
              let source = BearyBookmarkStore.CardRowSource(entry),
              footerCorpusRows.contains(source) else { return nil }
        return owner
    }

    // MARK: - 生命周期


    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyColors.bg
        buildHeader()
        view.addSubview(tableView)
        // 已有内容刷新失败条（RefreshFailedBanner，四页共用）：常驻于内容顶下方、列表上方
        //（非弹框、非 toast，失败不消失直至下次成功）；点“重试”走下拉同入口，
        // 只重拉，不改列表与滚动位置。
        refreshFailedBanner.onRetry = { [weak self] in self?.reloadTimeline(keepSelectedDay: true) }
        view.addSubview(refreshFailedBanner)
        refreshFailedBannerTopConstraint = refreshFailedBanner.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: (headerTopInsetVisible ? 60 : 0) + (SceneDelegate.chrome?.devBannerReservedHeight ?? BearyDeveloperMode.shared.devBannerInset))
        refreshFailedBannerTopConstraint?.isActive = true
        // 表顶恒贴 view 顶：失败条是覆盖浮层（不透明底），显隐不改表框。
        tableView.topAnchor.constraint(equalTo: view.topAnchor).isActive = true
        NSLayoutConstraint.activate([
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            refreshFailedBanner.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            refreshFailedBanner.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        setupStickyHeader()
        // R15-L1：悬浮日历失败横幅已由卡内重试行取代，不再建横幅；
        // 旧 loadMoreButton 已由 BearyLoadMoreFooterView 取代（#924），此处不再配按钮样式。
        // 开发者模式变化：日期 / 假日记 / 强制态 / 字号（见 handleDevModeChanged）。
        NotificationCenter.default.addObserver(self, selector: #selector(handleDevModeChanged(_:)), name: .bearyDeveloperModeChanged, object: nil)
        // 发布后补拉待办变迁（第三批体验检查第 1 项）：选中日有待办入队/落盘时刷新当日面板（表头“同步中”）。
        NotificationCenter.default.addObserver(self, selector: #selector(handlePendingRefetchChanged(_:)), name: .bearyPendingRefetchDidChange, object: nil)
        // 图片排版切档时重刷各行（设置里改完当场生效，含老日记）。
        calendarCard.refreshWeekdayOrder()
        NotificationCenter.default.addObserver(self, selector: #selector(weekStartChanged), name: BearyBeijingDay.weekStartChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleImageLayoutChanged), name: BearyImageLayout.didChangeNotification, object: nil)
        // 留灯·回来卡片：发布新日记落盘后重评估（写了新日记卡即消失）。
        NotificationCenter.default.addObserver(self, selector: #selector(handlePublishedEntryLanded), name: .bearyPublishedEntryDidLand, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleWelcomeBackArchiveChange(_:)), name: .bearyLocalEntriesDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleWelcomeBackIdentityChange), name: .bearyUserDidChange, object: nil)
        for name in [BearyDiaryLock.revealClearedNotification, BearyLocalClearDurableState.didBeginNotification,
                     UIApplication.didReceiveMemoryWarningNotification, UIApplication.didEnterBackgroundNotification,
                     UIContentSizeCategory.didChangeNotification, NSLocale.currentLocaleDidChangeNotification,
                     BearyAppLanguage.didChangeNotification, BearyAPI.authEpochDidChange] { // local-first: allow local invalidation only
            NotificationCenter.default.addObserver(self, selector: #selector(invalidateTimelineHeights), name: name, object: nil)
        }
        bookmarkProjectionObservation = BearyBookmarkStore.Observation(includeCardChanges: true,
            onInvalidation: { [weak self] name in
                // The store fences each recorded fit at the actual write.
                if name != BearyProfileAssetsStore.changedName { self?.invalidateTimelineHeights() }
                // Privacy, identity, and clear transitions revoke the old
                // count immediately; ordinary asset/marker changes keep the
                // current row stable until the latest projection arrives.
                if name == .bearyUserDidChange || name == .bearyLocalDataDidClear {
                    self?.batchSelect?.leavePapers()
                    self?.footerCorpusIdentity = nil
                    self?.footerCorpusRows.removeAll()
                }
                if name == .bearyUserDidChange || name == .bearyLocalEntriesDidChange
                    || name == .bearyLocalDataDidClear || name == .bearyPeoplePrivacySourcesDidChange {
                    self?.clearVisibleCommentCounts()
                    self?.retireTagFilterProjectionForSourceChange()
                }
            }) { [weak self] projection in
                self?.refreshVisibleBookmarkProjection(projection)
            }
        NotificationCenter.default.addObserver(self, selector: #selector(handleWelcomeBackSceneActivation(_:)), name: UIScene.didActivateNotification, object: nil)
        // 局域网/iCloud 同步完成：静默重拉本地数据，不用下拉（游客 -1 同路）。
        NotificationCenter.default.addObserver(self, selector: #selector(handleSyncDidComplete(_:)), name: .bearySyncDidComplete, object: nil)
        // 清除本机数据：专用广播清内存缓存并重拉空态（同步广播带
        // 单桶号会被真号守卫丢弃，见 bearyLocalDataDidClear）。
        NotificationCenter.default.addObserver(self, selector: #selector(handleLocalDataDidClear), name: .bearyLocalDataDidClear, object: nil)
        for name in [BearyAPI.authEpochDidChange, BearyLocalClearDurableState.didBeginNotification] { // local-first: allow local invalidation
            NotificationCenter.default.addObserver(self, selector: #selector(retireTagFilterProjectionForSourceChange), name: name, object: nil)
            NotificationCenter.default.addObserver(self, selector: #selector(retirePaperSelection), name: name, object: nil)
        }

        // 游客备份卡：在同步页开了 iCloud 后关页不走 viewWillAppear，
        // 靠同步状态发布重评估收卡（判定前置检查便宜，不读盘）。
        NotificationCenter.default.addObserver(self, selector: #selector(refreshGuestBackupCard), name: .bearySyncStateDidPublish, object: nil)
        // MCP 收编（本地化批4支20）：中转队列落本地／退役置位后刷新首屏。
        NotificationCenter.default.addObserver(self, selector: #selector(handleMCPInboxDidLand), name: BearyMCPInboxSync.didLandNotification, object: nil)
        // G15 toast 已委托 B 批统一 BearyToast（见 showTimelineToast），
        // 此处不再建常驻 toast 容器。
        // 第 2 项 A 调用点 1/2（初次进入）：置守卫挂起；2026-11-04 不跳日口径：
        // 选中日（今天）无日记时不再跳最近有篇日，只清挂起、走正常空态；
        // 标志不放在 reloadTimeline 内，以免空态重试等其他 reloadTimeline
        // 调用点也被接上守卫。
        pendingEntryJumpCheck = true
        initialLoadStarted = true
        loadTimelineCachedOrRefresh()
        refreshWelcomeBackCard()
        refreshGuestBackupCard()
        installBatchSelect()
        // 节日飘落点按淡出：覆盖层本身穿透，点按靠这个手势感知；
        // 不取消原触摸、与列表手势同时识别，不挡点开日记。
        let festivalTap = UITapGestureRecognizer(target: self, action: #selector(festivalFallTapped))
        festivalTap.cancelsTouchesInView = false
        festivalTap.delegate = BearyFestivalFallTapDelegate.shared
        view.addGestureRecognizer(festivalTap)
        festivalFallTapRecognizer = festivalTap
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // 冷启动框架先行：宽一就绪即先画日历框、并行拉当月数据，不等时间线
        // 首拉完成（此前日历格要等首拉 completion 才出现、表头随之跳高，整页
        // 被拖后腿）。月份数据无落盘缓存（仅内存），故首屏格子先以加载占位
        // 画出、回包后填圆点；时间线快照的缓存先行已由审计 13 实现，本支不动。
        // 延后逻辑（deferredCalendarFetch）保留：已在途/已缓存时其后补调是
        // no-op，失败时仍由它重试，不改原有重试语义。
        if !calendarFramePrimed, tableView.bounds.width > 0 {
            calendarFramePrimed = true
            if calendarAnchor == nil {
                calendarAnchor = BearyBeijingDay.todayComponents(timeZone: .current)
            }
            if calendarDisplayedMonth == nil, let anchor = calendarAnchor {
                calendarDisplayedMonth = (anchor.year, anchor.month)
            }
            if selectedDayKey == nil, let today = BearyBeijingDay.todayComponents(timeZone: .current) {
                selectedDayKey = BearyBeijingDay.dayKey(year: today.year, month: today.month, day: today.day)
            }
            renderCalendar()
            fetchCalendarMonthsForCurrentView()
        }
        // 顶栏透度批：安全区变化时按已存栏态重算（容器 viewDidLayoutSubviews 也会重发，双重 no-op）。
        applyHeaderTopInset(visible: headerTopInsetVisible)
        // 宽为 0 时丢弃的表头高度重算在此消费：宽一就绪即重算。
        if headerHeightNeedsRefresh, tableView.bounds.width > 0 {
            refreshHeaderHeight()
        }
        if abs(tableView.bounds.width - lastHeaderWidth) > 0.5 {
            refreshHeaderHeight()
            updateStickyHeader()
            return
        }
        // Fitting no longer mutates the installed header; equal geometry
        // needs neither frame restoration nor a tableHeaderView assignment.
        let oldHeight = headerContainer.frame.height
        let fitting = fittingHeaderHeight()
        if abs(fitting - oldHeight) > 0.5 {
            refreshHeaderHeight()
        }
        // 追加项二：布局落定后重算悬浮头（旋转/安全区变化/重载后跟随）。
        updateStickyHeader()
        // 空态表尾高随表高／表头高／顶距走，布局落定后重算（同值 no-op）。
        resizeTimelineEmptyFooter()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshVisibleBookmarkProjection(BearyBookmarkStore.currentProjection())
        // 详情页置顶/取消后返回：行已瞬时重排，目标行短高亮
        // 帮视线落点（见 BearyTimelinePin pendingPinHighlightEntryId）。
        if let entryId = pendingPinHighlightEntryId {
            pendingPinHighlightEntryId = nil
            DispatchQueue.main.async { [weak self] in
                self?.flashPinHighlight(entryId: entryId)
            }
        }
        // 留灯·回来卡片：回页时重评估（已展示过的同一篇留着不动，不闪藏）。
        refreshWelcomeBackCard()
        // 游客备份卡：回页重评估（从同步页回来开了 iCloud 即收起；
        // modal 在场时延后的评估也在此补上）。
        refreshGuestBackupCard()
        // 节日飘落回页触发（2026-12-16 Li 报开发者开关没飘：原先只挂
        // 切页钩子 pageDidEnter，关设置/详情回时间线不走钩子就不飘；
        // 正常节日当天已飘有记录挡重复，开发者指定每次回页都飘）。
        maybeShowFestivalFall()
        // 回到本页时栏恢复可见（不带动画，避免进页先闪一下栏）；
        // 多选激活时栏须给操作条让位，不恢复。滚动收栏见
        // BearyTimelineHeader.scrollViewDidScroll（Li 2026-12-13 定）。
        if batchSelect?.isActive == true {
            // 多选态回页按状态重申藏栏（详情返回等路径栏可能已被恢复，
            // 不重申就会顶/底栏与多选条合并、计数全选被盖）。
            SceneDelegate.chrome?.setBarsVisible(false, animated: false)
        } else {
            chromeScrollTracker.reset()
            SceneDelegate.chrome?.setChromeHidden(false, animated: false)
        }
        // 第四批第 11 条：关编辑器／详情回时间线走本钩子（切页走
        // pageDidEnter），两处都试一次系统评分请求，内部有在途守卫
        // 与延迟复核，无弹层无键盘才真弹、只弹一次。
        requestReviewIfEligible()
    }

    /// 系统评分请求入口（见 BearyReviewPrompt）：容器仍在时间线页、
    /// 无 modal／两栏内嵌页、启动 veil 已退场才算「回到时间线」；
    /// 多选操作条在场时不打断。
    private func requestReviewIfEligible() {
        guard batchSelect?.isActive != true, let chrome = SceneDelegate.chrome else { return }
        BearyReviewPrompt.requestIfEligible(from: chrome) { [weak self, weak chrome] in
            // 多选在 1.2 秒延迟期内才进入的，复检时同样拦下。
            guard let self = self, self.batchSelect?.isActive != true,
                  let chrome = chrome else { return false }
            return chrome.currentPage == .timeline
                && chrome.presentedViewController == nil
                && chrome.splitComposerVC == nil
                && chrome.splitDetailVC == nil
                && chrome.launchVeilView == nil
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        syncRefreshAppearanceSuspended = false
        restoreVisibleSongActions()
        consumePendingSyncRefreshIfNeeded()
        consumeDeferredWelcomeBack()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        BearyShareImageOptionsViewController.hostDidDisappear(self)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        syncRefreshAppearanceSuspended = true
        cancelVisibleSongRequests()
        seamGeometry.suspend()
        timelineSyncRefresh.cancelIdleRetry()
        responsePicker.presenterWillDisappear()
        lockMenu.leave()
        calendarCard.invalidateHorizontalDrag()
    }


    /// 切页生命周期 7 号（最小化）：容器切页只改 isHidden，本回调不触发，
    /// 故容器 showPage 在离页/进页时显式调这两个钩子
    ///（栏恢复已有 showPage 的 setBarsVisible/setHeaderVisible 兜底，不重复）。
    private func refreshVisibleBookmarkProjection(_ projection: BearyBookmarkProjection) {
        for case let cell as BearyTimelineCell in tableView.visibleCells {
            cell.refreshBookmarkProjection(projection)
        }
        scheduleCardFooterProjection()
    }

    private func clearVisibleCommentCounts() {
        for case let cell as BearyTimelineCell in tableView.visibleCells { cell.applyCommentCount(0) }
    }

    /// One runloop-coalesced read for visible rows, not one archive read per
    /// cell or a full table reload. A changed owner/row/generation revokes it.
    func scheduleCardFooterProjection() {
        footerProjectionGeneration &+= 1
        enqueueCardFooterProjection()
    }

    private func enqueueCardFooterProjection() {
        guard !footerProjectionScheduled, !footerReadInFlight else { return }
        footerProjectionScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.footerProjectionScheduled = false
            guard !self.footerReadInFlight else { return }
            let owner = BearyBookmarkStore.currentOwner()
            let generation = self.footerProjectionGeneration
            let entries = self.tableView.visibleCells.compactMap { cell -> Entry? in
                guard let diaryCell = cell as? BearyTimelineCell,
                      let entry = diaryCell.footerProjectionEntry else { return nil }
                let proof = self.footerCorpusOwner(for: entry)
                diaryCell.bindFooterSourceIfUnproved(proof)
                guard proof == owner, diaryCell.footerRenderedOwner == owner else { return nil }
                diaryCell.onMeasuredHeight?.row.awaitFooter(generation)
                return entry
            }
            guard !entries.isEmpty,
                  let privacy = BearyBookmarkStore.CardPrivacyProof.current(accountId: owner.accountId)
            else { self.clearVisibleCommentCounts(); return }
            self.footerReadInFlight = true
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let projection = BearyBookmarkStore.cardCommentProjection(entries: entries, owner: owner, privacy: privacy)
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.footerReadInFlight = false
                    guard generation == self.footerProjectionGeneration,
                          owner == BearyBookmarkStore.currentOwner() else {
                        if owner != BearyBookmarkStore.currentOwner() { self.clearVisibleCommentCounts() }
                        self.enqueueCardFooterProjection()
                        return
                    }
                    guard projection.privacy.isCurrent() else {
                        self.clearVisibleCommentCounts()
                        self.scheduleCardFooterProjection()
                        return
                    }
                    let currentDays = Set(projection.dayFingerprints.compactMap { day, fingerprint in
                        BearyEntrySyncStore.dayFileFingerprint(accountId: owner.accountId, dayKey: day)
                            == fingerprint ? day : nil
                    })
                    // The bounded per-day stat pass can overlap a mutation.
                    // Recheck both source authorities and the active corpus
                    // after it, then sample publication at the final boundary.
                    guard currentDays.count == projection.dayFingerprints.count,
                          generation == self.footerProjectionGeneration,
                          owner == BearyBookmarkStore.currentOwner(),
                          projection.sourcesCurrent(),
                          projection.privacy.isCurrent() else {
                        self.clearVisibleCommentCounts()
                        self.scheduleCardFooterProjection()
                        return
                    }
                    for case let cell as BearyTimelineCell in self.tableView.visibleCells {
                        guard let entry = cell.footerProjectionEntry, self.footerCorpusOwner(for: entry) == owner else {
                            cell.applyCommentCount(0)
                            continue
                        }
                        cell.refreshCardCommentProjection(projection, currentDays: currentDays, generation: generation)
                    }
                }
            }
        }
    }

    func pageDidEnter() {
        setSyncRefreshPageVisible(true)
        refreshVisibleBookmarkProjection(BearyBookmarkStore.currentProjection())
        refreshWelcomeBackCard()
        consumeDeferredWelcomeBack()
        // 80 包 A5：进页恢复可见行表情播放（与 stopVisibleEmotes 对称）。
        resumeVisibleEmotes()
        // 节日飘落（2026-12-15 Li 定版）：节日当天首次进时间线飘一次；
        // 开发者模式指定节日时每次进页都飘。判定在 BearyFestivalFall。
        maybeShowFestivalFall()
        // 底栏复位：时间线页从不藏栏；首页/个人页下滚藏栏后，离场页减速尾巴
        // 的滚动回调可能在切页恢复之后又藏一次，而时间线滚动/筛子/跳转原先
        // 都不碰栏，栏一旦藏住便无恢复路径。进页、切档、跳转、刷新完成四处
        // 均显式亮回（animated:false，不与在途动画打架），不靠“再滚一下”。
        restoreChromeAfterTimelineAction()
        // 第四批第 11 条：切 tab 回时间线试一次系统评分请求
        // （关编辑器回页走 viewWillAppear 同款入口）。
        requestReviewIfEligible()
    }


    func presentSongButton(_ button: BearySongPlaybackButton, in cell: BearyTimelineCell) {
        guard syncRefreshPageVisible, !syncRefreshAppearanceSuspended else { return }
        let id = songHostID
        // willDisplay may precede attachment. Check the actual visible row at
        // invocation and delivery, never infer authority from window alone.
        button.presentTimelineSong(hostID: id) { [weak self, weak cell] in
            guard let self, let cell, self.songHostID == id,
                  self.syncRefreshPageVisible, !self.syncRefreshAppearanceSuspended,
                  let host = self.viewIfLoaded, host.window != nil, !host.isHidden,
                  host.isUserInteractionEnabled, !self.isBeingDismissed, !self.isMovingFromParent,
                  cell.isDescendant(of: self.tableView) else { return false }
            return self.tableView.visibleCells.contains { $0 === cell }
        }
    }

    private func restoreVisibleSongActions() {
        guard syncRefreshPageVisible, !syncRefreshAppearanceSuspended, isViewLoaded else { return }
        for case let cell as BearyTimelineCell in tableView.visibleCells { cell.receiveSongHost(self) }
    }

    private func cancelVisibleSongRequests() {
        songHostID = UUID()
        guard isViewLoaded else { return }
        for case let cell as BearyTimelineCell in tableView.visibleCells { cell.cancelSongRequests() }
    }

    @objc private func retirePaperSelection() {
        batchSelect?.leavePapers()
    }

    func pageDidLeave() {
        batchSelect?.leavePapers()
        paperArrival.stop()
        // A true → false transition retires via didSet. An already hidden
        // host must also invalidate any retained callbacks.
        if !syncRefreshPageVisible { cancelVisibleSongRequests() }
        setSyncRefreshPageVisible(false)
        BearyShareImageOptionsViewController.retireHost(self)
        responsePicker.leave()
        lockMenu.leave()
        calendarCard.invalidateHorizontalDrag()
        // 离页即收掉飘落，回来按判定重新决定（开发者指定会再飘，
        // 正常节日当天已记已飘、不会重复）。
        festivalFallOverlay?.dismiss()
        christmasSnowOverlay?.dismiss()
    }

    /// 节日飘落挂载：顶栏底部 = 安全区顶 + 60（开发者横幅在时再下移
    /// 横幅高，免得表情从横幅后面出来）。已在飘时不叠第二层。
    func maybeShowFestivalFall() {
        guard festivalFallOverlay == nil, christmasSnowOverlay == nil,
              view.window != nil, !view.isHidden else { return }
        // 圣诞期间只下雪花、与节日飘落互斥（2026-12-16 Li 定）；
        // 减动效不飘，静态积雪照常。
        if BearyChristmasHat.isChristmasPeriod {
            let snow = BearyChristmasSnow.showSnowIfNeeded(in: view)
            christmasSnowOverlay = snow
            snow?.onFinished = { [weak self] in
                self?.christmasSnowOverlay = nil
            }
            return
        }
        let topBarBottom = view.safeAreaInsets.top + 60
            + (SceneDelegate.chrome?.devBannerReservedHeight
                ?? BearyDeveloperMode.shared.devBannerInset)
        let overlay = BearyFestivalFall.showIfNeeded(in: view, topBarBottom: topBarBottom)
        festivalFallOverlay = overlay
        overlay?.onFinished = { [weak self] in
            self?.festivalFallOverlay = nil
        }
    }

    @objc func festivalFallTapped() {
        // 飘雪持续飘，点按不收（2026-12-19 Li 定）；只收节日飘落。
        festivalFallOverlay?.dismiss()
    }

    /// 底栏复位（时间线页从不藏栏，故任何时刻亮回都是正确态；animated:false
    /// 直达终值，不与在途 0.26s 栏动画打架）。
    /// 可见性守卫：本页被切走（isHidden）或不在窗内时不碰栏——否则后台
    /// 首拉回包会在首页下滚藏栏后又把栏亮出来，破坏首页滚动藏栏。
    func restoreChromeAfterTimelineAction() {
        guard view.window != nil, !view.isHidden else { return }
        if batchSelect?.isActive == true {
            SceneDelegate.chrome?.setBarsVisible(false, animated: false)
            return
        }
        chromeScrollTracker.reset()
        SceneDelegate.chrome?.setChromeHidden(false, animated: false)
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

    /// 80 包 A5：与 stopVisibleEmotes 对称的恢复入口：
    /// 只恢复可见行内 BearyEmoteView 的播放，不重播整页入场。
    /// 唯一进页入口是 pageDidEnter（其内调本方法）；容器切回时间线只调
    /// pageDidEnter，勿再另调本方法，否则可见行恢复跑两遍。
    func resumeVisibleEmotes() {
        func resume(_ view: UIView) {
            if let emote = view as? BearyEmoteView { emote.play() }
            for sub in view.subviews { resume(sub) }
        }
        for cell in tableView.visibleCells { resume(cell) }
        prefetchNextScreen()
    }

    /// 秒开批·图片预热：分区表先展平成顺序模型，再以最后可见行
    /// 的展平下标为锚点预热下一屏（切回本页时锚点即上次滑到的位置）。
    func prefetchNextScreen() {
        let sections = currentSections()
        var flat: [Entry] = []
        var flatIndexByPath: [IndexPath: Int] = [:]
        for (section, sec) in sections.enumerated() {
            for (row, entry) in sec.entries.enumerated() {
                flatIndexByPath[tableIndexPath(forEntryRow: row, section: section)] = flat.count
                flat.append(entry)
            }
        }
        let last = (tableView.indexPathsForVisibleRows ?? []).compactMap { flatIndexByPath[$0] }.max() ?? -1
        BearyImagePrefetcher.shared.prefetch(entries: flat, lastVisibleIndex: last, viewerId: SessionManager.shared.currentUser?.id)
    }

    /// 动画批 11 号离屏停播：行离屏即停其全部表情（含心情位）。
    func tableView(_ tableView: UITableView, didEndDisplaying cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        paperArrival.end(cell)
        (cell as? BearyTimelineCell)?.cancelSongRequests()
        cell.stopAllBearyEmotes()
    }

    deinit {
        welcomeBackRefreshWork?.cancel()
        NotificationCenter.default.removeObserver(self, name: .bearyLocalEntriesDidChange, object: nil)
        NotificationCenter.default.removeObserver(self, name: UIScene.didActivateNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: UIResponder.keyboardWillShowNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: UIResponder.keyboardWillHideNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: .bearyUserDidChange, object: nil)
        NotificationCenter.default.removeObserver(self, name: BearyImageLayout.didChangeNotification, object: nil)
    }

    // MARK: - 表头搭建

    /// 表头高度待重算：refreshHeaderHeight 在表宽为 0 时置位，
    /// 宽一就绪即由 viewDidLayoutSubviews 消费重算，不静默丢弃。
    var headerHeightNeedsRefresh = false
    var lastStatsLineSignature: String?
    /// 统计行上次渲染的数值（与签名分离：数值段替换时也要同步，供下次比对）。
    var lastStatsMonthTotal: Int?

    // MARK: - 统计行与日历失败态（R15-L1：悬浮条已收掉，重试只留卡内）

    // MARK: - 列表分区与空态/脚部

    /// 空态上次种类（种类切换时新空态淡入，同种类重复调用不重播；
    /// 减动效时直显）。
    var lastChromeEmptyKind: String?
    /// 整表空态容器（登录／失败／标签筛选／真空四态共用一槽）：
    /// 挂 tableFooterView 进滚动内容，与表头月历同层——下拉回弹、
    /// 同步条占位推挤都同拍，不再挂 backgroundView 贴表框分家
    /// （Li 2026-12-21 截图：下拉只月历往下、空态不动）。
    var timelineEmptyFooterView: UIView?
    /// 空态内容签名（种类＋标签名＋失败分流）：签名不变不重建容器，
    /// 只重算表尾高，免 updateChrome 高频调用重启漂浮动画。
    var timelineEmptySignature = ""

    // MARK: - 日记置顶（单槽位，乐观更新总口径；2026-12-07 由个人页卡片菜单搬来）



    /// 置顶在途锁：一次只发一个置顶请求，防连点。
    var pinBusy = false
}


extension BearyTimelineViewController {
    func installBatchSelect() {
        let controller = BearyBatchOperations.makeController(
            host: self, actions: BearyBatchOperations.standardActions(),
            allowsSelectAll: true, // 全选动态图标组（Li 2026-12-13：今天新做了要用）
            entries: { [weak self] in
                self?.currentSections().flatMap { $0.entries }.filter { $0.canJoinPaperSelection } ?? []
            },
            visibleRows: { [weak self] in
                guard let self = self else { return [] }
                let sections = self.currentSections()
                return BearyBatchOperations.tableVisibleRows(
                    tableView: self.tableView, hostView: self.view) { indexPath in
                    guard let path = self.batchSelect?.paperSourcePath(indexPath),
                          sections.indices.contains(path.section),
                          sections[path.section].entries.indices.contains(path.row),
                          sections[path.section].entries[path.row].canJoinPaperSelection else { return nil }
                    return sections[path.section].entries[path.row].id
                }
            },
            reload: { [weak self] in self?.reloadTimeline(keepSelectedDay: true) })
        batchSelect = controller
        controller.installPapers(in: tableView) { [weak self] in
            self?.currentSections().map { $0.entries } ?? []
        }
        controller.installEntryGesture()
    }
}
