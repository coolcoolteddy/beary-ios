import UIKit
import MapKit

// ===== beary 原生「我的」页（只此一文件）=====
// 2026-12-07 Li 定「头全撤，只留模块」：头部（封面／头像／名字／签名／
// 城市／年龄／handle／公开计数／回应墙）与日记／收藏 tab、日记列表全撤；
// 只留模块区（写作热力／写作统计／那年今日／随机漫步／年度回顾／
// 加载失败重试行）＋照片墙＋日记地图行。置顶入口已搬到时间线卡片 ••• 菜单，
// 收藏功能已删（审计 #12），编辑资料已挪进设置页。
// 2026-12-10 Li 定：身份顶栏加回（紧凑版）：头像＋名字＋@handle 在上，
// 签名和加入日期小字在下，模块区在它下面；2026-12-07「头全撤」就此作废。
// - 后端 ~/workspace/teddy_beary/worker.js（以它为准，见下方接口对照）。
// 批 C（2026-10-30）：三 tab 原位不动；日记 tab 只显最新 3 篇 + “更多日记”按钮
// （本人页跳时间线页；他人页无本人时间线可跳，故不显示该按钮，见 diaryMoreButtonVisible）；
// tab 内容下方固定照片区（脚部，与 tab 切换无关；无图时整区不出现）；
// 图标一律只用 beary-ui 官方包（icon_back / icon_chevron_right），不用 SF Symbol、不自绘。
// 约束：部署目标 iOS 15.0、Swift 5.0——只用闭包回调，不用 async/await，
// 不用 if-let 简写；颜色只走 BearyColors；不新增玻璃效果；不用 SF Symbol，
// 图标只走已有的 icon_* 资产与 BearyIconImages helper；无 force unwrap；
// 不用裸 `id` 作变量名（统一用带后缀的名字）。
//
// 接口对照（worker.js 核实）：
// - GET /beary/api/users/:id/profile 与 GET /beary/api/users/by-handle/:handle 共用
//   profilePayload，返回 {id, display_name, handle, avatar_url, cover_url, created_at,
//   diary_count, likes_received, emotes_received, emotes_total, plus, plus_free,
//   signature}；by-handle 另可能带 moved_from / moved_to（30 天内改名信号）。
//   两接口均为公开数据、免登录；查不到人返回 404。
// - 模块页（2026-12-10 Li 定：身份顶栏加回紧凑版，模块区在身份块下面）：
//   身份块＋模块区（写作热力、写作统计、那年今日、随机漫步、
//   年度回顾、加载失败重试行）＋照片墙＋日记地图行；页眉已随齿轮
//   一起撤掉。
//   编辑资料在设置页内；他人主页已删（审计 #4），本页恒为本人。
// - 回调约定（容器接线，本文件只定义）：模块卡点按走 onOpenEntry；
//   未登录时走 onRequireLogin。
// - BearyAPI 回调不在主线程：本文件所有碰 UI 的回调一律 DispatchQueue.main.async。


/// 110：个人页表专用滚动视图。个人页表 delaysContentTouches=false
/// （按钮按下立即响应）时，从照片墙按钮（大面积 UIControl）上起滑会
/// 滑不动——系统默认 touchesShouldCancel 对 UIControl 返回 false，
/// 手指先按住图片再拖动时滚动视图抢不到触摸（BearyCalloutPicker 横滑条
/// 同款先例，见该文件注释）。本子类一律返回 true：拖动即取消按钮跟踪
/// 并滚动，点按不动仍正常触发 touchUpInside；照片按钮本就无长按行为，
/// 点按与长按原有行为不变。只改本页表，不动首页/时间线表。
/// 2026-12-17 Li 报回顾页从模块区域起滑滑不动：模块卡内大面积按钮
/// （统计格／照片墙／年报钮）同理，且本子类此前丢失、moduleScrollView
/// 用裸 UIScrollView，现恢复并只对 UIControl 放行取消（slider 类需拖拽
/// 的控件本页没有；非控件走系统默认，不误伤）。
final class BearyProfileModuleScrollView: UIScrollView {
    #if DEBUG
    weak var viewportProbe: BearyReviewForegroundProbe?
    override var accessibilityValue: String? {
        get { viewportProbe?.viewportValue ?? super.accessibilityValue }
        set { super.accessibilityValue = newValue }
    }
    #endif

    override func touchesShouldCancel(in view: UIView) -> Bool {
        var current: UIView? = view
        while let candidate = current, candidate !== self {
            if candidate is UIControl { return true }
            current = candidate.superview
        }
        return super.touchesShouldCancel(in: view)
    }
}

class BearyProfileViewController: UIViewController {

    /// 滚动收栏方向跟踪（与时间线同口径，见 BearyChromeScrollTracker）。
    var chromeScrollTracker = BearyChromeScrollTracker()

    /// 列表行点按：传整条 Entry，容器接线到详情页。
    var onOpenEntry: ((Entry) -> Void)?
    /// 地图空态 CTA 接线（审查 G16）：地图页「写一篇带定位的日记」经本页转发到容器
    /// presentComposer（本页自身不直接开编辑器，见 SceneDelegate.ensureProfileVC）。
    var onCompose: (() -> Void)?

    /// 卡片标签点按：打开标签聚合页（容器接线，见 SceneDelegate.presentTagPage）。
    /// 第七轮审计 01：旧 openTagPage 自建标签页推在主页 modal nav 内，
    /// 点日记走主页的 dismiss-then-detail、连主页带标签页一起丢；
    /// 且标签页内作者头像是未接线的裸 push，改走容器统一路由。
    var onOpenTag: ((String) -> Void)?


    /// 全量照片页里灯箱“查看日记”点按：容器接线到详情页且来源记 .photos
    /// （锚点问照片墙要该篇首张照片的视口位置，而非本页列表行）；
    /// 未接线时调用方回落 onOpenEntry 原路径（modal 他人主页同款）。
    var onOpenEntryFromPhotos: ((Entry) -> Void)?


    /// 热力图点某天：传北京日 key，容器接线到时间线该日（仅本人页触发）。
    var onOpenTimelineDay: ((String) -> Void)?

    /// 自己主页未登录时调用：容器接线到登录页。
    var onRequireLogin: (() -> Void)?


    /// 照片页 / 地图 modal 的 EdgeDismiss 强持有（transitioningDelegate
    /// 弱引用；两页均由本页直接 present/push 入口开出，见各开页函数）。
    var profileSubpageEdgeDismiss: BearyEdgeDismissController?
    var mapSource = DiaryMapSource()
    /// C4：当前打开的全量照片页弱引用（morePhotosButtonTapped 内赋值，
    /// dismiss 后自动置空）。详情编辑/删除/可见性变化由容器扇到本页
    /// applyEditedEntry/removeDeletedEntry 时，本页再按 id 转发给照片页——
    /// 容器不持有照片页（与地图同款）。
    weak var presentedPhotosVC: BearyProfilePhotosViewController?


    // MARK: - 目标与观看者

    let viewerUserIdValue: Int?

    /// 打开「我的」页：viewer 为账号 id，或游客本地桶 -1（只读本地语料）。
    init(ownProfileViewerUserIdValue: Int?) {
        self.viewerUserIdValue = ownProfileViewerUserIdValue
        super.init(nibName: nil, bundle: nil)
        mapSource.profile = self
    }

    required init?(coder: NSCoder) {
        return nil
    }

    // MARK: - 状态

    // MARK: - 批 D 个性化模块状态（语料 = 作者 scope 全量分页结果，只走已有字段聚合）
    /// 模块语料所属 profile id；与当前 profile 不一致即视为切账号/换目标，语料与
    /// 随机上一次 id 全复位（scheduleModulesRefresh 内处理，不靠调用方记得清）。
    var modulesProfileId: Int?
    /// 语料代次：每次刷新 +1；在途旧代次回包直接丢弃，防切账号后旧页覆盖新语料。
    var modulesGeneration = 0
    weak var statsSnapshotWrite: BearyProfileStatsCache.Write?
    /// 已拉到的作者条目（分页累积、按 id 去重）；未完成且无部分态时 renderModules
    /// 不画卡——半截语料的空白是假空白，会撒谎；部分态（缓存快照 / 游标缺失）
    /// 时照常画已有语料，但重试行明示未完整，不冒充全量聚合。
    var modulesCorpus: [Entry] = [] { didSet { retireReviewProjection() } }
    /// 语料两源：服务端 author 分页与本地桶（登录账号桶／游客 -1 桶）。
    /// modulesCorpus 恒为两源按 id 并集（mergeModulesCorpus），本地独有／
    /// 只留本机篇由此进全部模块；任一源更新即重并集。
    var modulesServerCorpus: [Entry] = []
    var modulesLocalCorpus: [Entry] = [] { didSet { retireReviewProjection() } }
    var modulesCorpusComplete = false
    /// 新一轮 06：当前展示的语料是“未完整”的——本地缓存快照（未被网络核对）
    /// 或游标缺失截断的已加载部分。renderModules 遇此旗时照常画已有语料
    /// 各卡，重试行明示“只加载了部分日记，请重试”；网络全量到齐 / 失败态
    /// 接管时复位（失败态自带同款明示，不再需要本旗）。
    var modulesCorpusPartial = false
    /// r17-C7：统计卡磁盘快照——最近一次完整语料算出的数字、年度分组与
    /// 那年今日条目；语料未到齐时先显快照，新语料到齐后替换。只缓存本人页。
    var cachedStatsSnapshot: BearyProfileStatsCache.Snapshot?
    /// r17-C7：当前统计卡是否正显快照（刷新失败时保留快照数字并标明
    /// “显示的是上次的数据”，不清空）。
    var showingCachedStats = false
    /// r17-C7：上次渲染「那年今天」的北京时间日期（yyyy-MM-dd）——跨
    /// 0 点停留本页时与今日比对，变了即藏旧卡、重拉新语料。
    var lastBeijingDateRendered: String?
    /// 那年今日锚点走查看设备时区：上次渲染「那年今天」的设备时区日期
    /// （yyyy-MM-dd，.current），与 lastBeijingDateRendered 同口径并行比对。
    var lastDeviceDateRendered: String?
    var statsReviewClock: BearyProfileStatsCache.ReviewClock?
    var reviewStatsMidnightTimer: Timer?
    var renderedYearEntrance: AnnualReportFillLogic.Entrance?
    var renderedYearEntranceOwner: BearyBookmarkProjection.Owner?
    var yearReviewLocalOwner: BearyBookmarkProjection.Owner?
    var yearReviewServerOwner: BearyBookmarkProjection.Owner?
    var yearReviewPageActive = false
    var peopleRecognitionScanScope: BearyPeopleStore.ExposureScope?
    let peopleRecognitionScanOwner = UUID()
    var yearReviewBoundaryTimer: Timer?
    /// 113 模块分页失败态：失败不再静默全灭——本轮已拉到的页（或旧全量语料）
    /// 照常渲染，另加重试行明示失败；从未拉到页时只显重试行。
    var modulesLoadFailed = false
    /// 113 重试在途：重试行显加载态、重试钮禁用，成功/失败回包后复位。
    var modulesRetrying = false
    /// 自动重试一次（模块语料）：分页失败时静默重拉一次；语料到齐后复位。
    var modulesAutoRetryUsed = false
    /// 随机漫步当前卡片与上一次 id（换篇排除上一篇；语料刷新后当前卡仍在池内则保留，
    /// 不在用户眼皮底下换卡；单篇池换不出新篇时换篇按钮只提示、不跳空卡）。
    var currentWalkEntry: Entry?
    var lastWalkId: String?
    /// 随机漫步换篇过渡令牌：正在淡变的目标篇 id。连续点按时新点按改写
    /// 该令牌，旧过渡完成回调凭此丢弃，绝不把旧篇内容写进新卡；
    /// beginFromCurrentState 使新过渡从当前呈现态接手，可随时打断。
    var randomWalkSwapEntryId: String?
    /// 那年今日同年多篇展开态（默认收起）。
    var thisDayExpanded = false
    /// 那年今日展开列表行内联 GIF 覆盖层：按 entry id 登记；section
    /// 每次重建时整批 clear（见 renderThisDayWithEntries），行被摘掉
    /// 不留 overlay、不漏播。
    var thisDayRowGIFOverlays: [String: BearyInlineGIFOverlay] = [:]
    /// 那年今日展开钮收起态文案（按年展开：「展开各年 N 篇」，仅多篇时出现；
    /// 展开栈里既有年份小标题又有篇行，行数 ≠ 篇数，收起文案须由渲染时记下、
    /// 不再由 thisDayExpandTapped 现算）。
    var thisDayExpandCollapsedTitle = ""
    /// 本页只显本人模块：他人主页已删（审计 #4），恒为本人。
    var isOwnProfile: Bool { true }

    /// 游客态：viewer 为本地 -1 桶。语料只读本地、不拉身份／服务端分页。
    var isGuestProfile: Bool { viewerUserIdValue == BearySampleDiaries.guestAccountId }

    /// 回顾页标题（2026-12-13 Li 定：个人资料块去掉，顶部放标题）。
    #if DEBUG
    var reviewForegroundProbe: BearyReviewForegroundProbe? { reviewTitleLabel as? BearyReviewForegroundProbe }
    #endif
    let sprout = BearySprout()
    let reviewTitleLabel: UILabel = {
        #if DEBUG
        let labelValue: UILabel = BearyScreenshotSeed.isReviewForegroundProbe ? BearyReviewForegroundProbe() : UILabel()
        #else
        let labelValue = UILabel()
        #endif
        labelValue.translatesAutoresizingMaskIntoConstraints = false
        labelValue.text = NSLocalizedString("memory.tab.review", comment: "")
        labelValue.font = BearyDynamicType.largeTitleFont()
        labelValue.numberOfLines = 0
        labelValue.adjustsFontForContentSizeCategory = true
        labelValue.textColor = BearyColors.ink
        labelValue.accessibilityTraits = .header
        return labelValue
    }()
    // The same existing loading copy, but independent of the failure/retry row:
    // a proof-bound first layout has not yet resolved the top module.
    let reviewPreparingLabel: UILabel = {
        let label = UILabel()
        label.font = BearyDynamicType.secondaryFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.gray
        label.text = BearyRepeatedCopy.loading
        label.numberOfLines = 0
        return label
    }()
    var reviewTitleTopConstraint: NSLayoutConstraint?
    var reviewTitleLeadingConstraint: NSLayoutConstraint?
    var reviewTitleWidthConstraint: NSLayoutConstraint?
    var reviewTitleHeightConstraint: NSLayoutConstraint?

    /// 审计-个人页设置：互关判定（主列表 / 照片区 / 脚部模块过滤共用）。
    /// 2026-12-06 本地优先收窄：关注／好友全删，互关不再存在，恒为 false；
    /// 调用方传参口径不动，过滤逻辑按非互关走。
    var isMutualFriend: Bool { false }

    /// 日记 tab 展示的日记（最新 3 篇）；赞过/收藏 tab 仍为原有全量模型。

    /// “更多日记”按钮行是否显示：仅日记 tab、有展示日记、且为本人页。
    /// 他人页没有“本人时间线”可跳（时间线页只显观看者自己的时间线），
    /// 故他人页不显示该按钮——3 篇公开 + 照片区结构仍与本人页相同。

// MARK: - 照片墙：数据源 = 模块语料（作者全量分页结果），不再单独立页拉取。

    let reviewMoment = BearyReviewMomentView(frame: .zero)
    var reviewWeek: BearyReviewWeek?
    var reviewSlot = 0
    var reviewWeekRequest = 0
    var reviewWeekPendingRequest: Int?
    var reviewWeekPending: Bool { reviewWeekPendingRequest == reviewWeekRequest }
    var reviewActivationHandled = false
    var reviewForegroundLayoutDeferred = false
    weak var reviewInactiveSource: BearyProfilePhotoSource?
    private var reviewDeferredConnection: UUID?
    weak var reviewDeferredShield: UIView? {
        didSet { if reviewDeferredShield == nil { reviewDeferredConnection = nil } }
    }
    var reviewRetainedDate: Date?
    var reviewRetainedOwner: BearyBookmarkProjection.Owner?
    weak var reviewDaySheet: BearyReviewDayViewController?

    var photoSource: BearyProfilePhotoSource? { didSet { retireReviewProjection() } }
    var serverPhotoSource: BearyProfilePhotoSource? { didSet { retireReviewProjection() } }
    var photoRefreshPending = false
    weak var photoWallViewer: BearyEntryImageViewerViewController?
    let reviewPeopleMedia = BearyReviewMediaRetirement()
    weak var reviewPeopleDetail: BearyPersonDetailViewController?
    var photoSourceIsCurrent: Bool {
        guard let source = photoSource, source.isCurrent, source.proof != nil,
              yearReviewCurrentSourceOwner() == source.owner else { return false }
        return modulesServerCorpus.isEmpty || serverPhotoSource?.isCurrent == true
    }

    var annualReadRequest = 0
    var reviewDayTimer: Timer?
    var reviewPhotoRevision = 0
    var reviewPhotoPending: Int?
    var reviewIndex: ReviewPhotoIndex?
    struct ReviewPhotoIndex {
        let revision: Int
        let rows: [Entry]
        let items: [BearyProfilePhotoItem]
        let pages: BearyProfilePhotoPages
        let offsets: [BearyProfilePhotoID: Int]
        let firstByEntry: [String: BearyProfilePhotoID]
        let idsByEntry: [String: [BearyProfilePhotoID]]
    }

    func retireReviewProjection() {
        statsSnapshotWrite?.cancel()
        reviewInactiveSource = nil
        reviewDeferredShield = nil
        reviewPeopleMedia.withdraw()
        reviewPeopleDetail?.withdrawReviewPrints()
        for map in mapSource.maps.allObjects { map.withdrawReviewMapPrints() }
        reviewPhotoRevision &+= 1
        reviewPhotoPending = nil
        reviewIndex = nil
        clearReviewMemoryPrints()
        cachedPhotosFooterView?.isHidden = true
        cachedPhotosFooterView = nil
        cachedPhotosFooterSignature = nil
        cachedPhotoIDs = []
        cachedPreviewIDs = []
        if reviewWeek != nil || !sprout.button.isHidden { withdrawReviewWeek() }
    }

    var profilePhotoEntries: [Entry] {
        guard photoSourceIsCurrent else { return [] }
        return reviewIndex?.rows ?? []
    }

    var photoWallPhotosValue: [BearyProfilePhotoItem] {
        guard photoSourceIsCurrent else { return [] }
        return reviewIndex?.items ?? []
    }

    // One transient, proof-bound projection per accepted corpus, never a fallback.
    func prepareReviewPhotos() {
        guard reviewIndex == nil, reviewPhotoPending == nil, photoSourceIsCurrent,
              let original = photoSource, let proof = original.proof else { return }
        let revision = reviewPhotoRevision
        reviewPhotoPending = revision
        let merged = modulesCorpus, local = modulesLocalCorpus
        let own = isOwnProfile, mutual = isMutualFriend
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let rows = BearyProfilePhotoItem.sourceRows(merged, local: local)
            let items = Self.profilePhotoItems(from: rows, proof: proof, isOwnProfile: own, isMutualFriend: mutual)
            let pages = BearyProfilePhotoPages(items)
            let offsets = pages.offsets.filter { $0.value >= 0 }
            let firstByEntry = Dictionary(pages.ids.map { ($0.entryId, $0) }, uniquingKeysWith: { first, _ in first })
            let idsByEntry = Dictionary(grouping: pages.ids.filter { offsets[$0] != nil }, by: \.entryId)
            let index = ReviewPhotoIndex(revision: revision, rows: rows, items: items, pages: pages,
                                         offsets: offsets, firstByEntry: firstByEntry, idsByEntry: idsByEntry)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.reviewPhotoPending == revision else { return }
                self.reviewPhotoPending = nil
                guard self.reviewPhotoRevision == revision, self.photoSource === original,
                      self.photoSourceIsCurrent else { return }
                self.reviewIndex = index
                self.reviewPeopleDetail?.reviewPhotosChanged()
                self.updatePhotoSurfaces()
                self.refreshReviewWeek()
                self.reconcileReviewLeaves()
            }
        }
    }

    var cachedPhotoIDs: [BearyProfilePhotoID] = []
    var cachedPreviewIDs: [BearyProfilePhotoID] = []
    /// 照片脚部缓存：签名 = 墙内 6 张 key + 全量张数 + 脚部宽度；
    /// 数据未变时复用旧视图，不重建、不重下图（防切 tab / 回填时墙闪一下）。
    var cachedPhotosFooterView: UIView?
    var cachedPhotosFooterSignature: String?
    /// 人物模块缓存：签名未变复用同一视图与整卡按钮。layoutModuleLayer
    /// 每次整层重建若都新建人物模块，同步广播频繁刷新时点按会在
    /// touchDown 与 touchUp 之间被换掉按钮而取消，表现为点不进去。
    var cachedPeopleModuleView: UIView?
    var cachedPeopleModuleSignature: String?
    /// 审计-个人页设置：照片墙淡入去重——上次已淡入过的墙签名，签名不变不重播。
    var lastPhotosFooterFadeSignature: String?


    /// 下拉刷新指示：官方刷新图标（消息页同款自定义下拉头，统一手感批）。

    /// 自定义下拉指示器（消息页同款）：固定高 116、藏在表内容上方
    /// （content y=-116..0），指示高按手指行程 ×0.48 阻尼（上限 116），
    /// 不拦截触摸；刷新中改固定 84 高。

    /// 自定义下拉基线：即 applyHeaderTopInset 算出的属性顶距（显示 60 / 收起 0，
    /// modal 恒 0）；刷新中内边距 = 基线 +84、图标中心 = 基线 +54（相对表顶）。

    enum FestivalTheme: String {
        case none, halloween, spring, china, usa, japan, germany, canada, korea, qixi, christmas, newyear, easter, lantern, midautumn, muertos
        var wallpaperTheme: BearyFestivalWallpaperView.Theme? {
            switch self {
            case .none: return nil
            case .halloween: return .halloween
            case .spring: return .spring
            case .china, .usa, .japan, .germany, .canada, .korea, .qixi, .christmas, .newyear, .easter, .lantern, .midautumn, .muertos: return nil
            }
        }
        var coverTheme: ProfileCoverTheme? {
            switch self {
            case .china: return .china
            case .usa: return .usa
            case .japan: return .japan
            case .germany: return .germany
            case .canada: return .canada
            case .korea: return .korea
            case .qixi: return .qixi
            case .christmas: return .christmas
            case .newyear: return .newyear
            case .easter: return .easter
            case .lantern: return .lantern
            case .midautumn: return .midautumn
            case .muertos: return .muertos
            case .none, .halloween, .spring: return nil
            }
        }
        var title: String {
            switch self {
            case .none: return NSLocalizedString("depth_picker.theme_default", comment: "")
            case .halloween: return NSLocalizedString("emote_picker.festival.halloween", comment: "")
            case .spring: return NSLocalizedString("emote_picker.festival.spring", comment: "")
            case .china: return NSLocalizedString("depth_picker.theme_china", comment: "")
            case .usa: return NSLocalizedString("depth_picker.theme_usa", comment: "")
            case .japan: return NSLocalizedString("depth_picker.theme_japan", comment: "")
            case .germany: return NSLocalizedString("depth_picker.theme_germany", comment: "")
            case .canada: return NSLocalizedString("depth_picker.theme_canada", comment: "")
            case .korea: return NSLocalizedString("depth_picker.theme_korea", comment: "")
            case .qixi: return NSLocalizedString("depth_picker.theme_qixi", comment: "")
            case .christmas: return NSLocalizedString("depth_picker.theme_christmas", comment: "")
            case .newyear: return NSLocalizedString("depth_picker.theme_newyear", comment: "")
            case .easter: return NSLocalizedString("depth_picker.theme_easter", comment: "")
            case .lantern: return NSLocalizedString("depth_picker.theme_lantern", comment: "")
            case .midautumn: return NSLocalizedString("depth_picker.theme_midautumn", comment: "")
            case .muertos: return NSLocalizedString("depth_picker.theme_muertos", comment: "")
            }
        }
    }


    // MARK: - 小熊回应墙（emotes_total > 0 才显示）


    /// 模块容器（tab 区挪位后：标签之后）：内为纵向 stack，各卡按预览顺序排列；
    /// 单卡隐藏即从 stack 塌掉（UIStackView 对 hidden 的 arrangedSubview 不占位），
    /// 各卡全隐藏时容器本身以 0 高约束塌掉，不留空标题区。
    let modulesContainer: UIView = {
        let viewValue = UIView()
        viewValue.translatesAutoresizingMaskIntoConstraints = false
        viewValue.backgroundColor = .clear
        viewValue.isHidden = true
        // 2026-12-13 Li 定：容器不裁角——旧分隔圆角按屏幕角裁首卡顶角，
        // 回顾页首卡（写作热力）上两角成巨大弧度；各卡自身 12pt 四角一致。
        return viewValue
    }()

    let modulesStack: UIStackView = {
        let stackValue = UIStackView()
        stackValue.translatesAutoresizingMaskIntoConstraints = false
        stackValue.axis = .vertical
        stackValue.spacing = BearySpace.xxxl
        stackValue.alignment = .fill
        return stackValue
    }()

    /// 回顾整页空态（语料到齐且零篇时整页只显它，不逐卡空态）。
    let modulesEmptyStateView: BearyStateView = {
        let stateView = BearyStateView()
        stateView.translatesAutoresizingMaskIntoConstraints = false
        stateView.isHidden = true
        stateView.configure(kind: .empty,
                            title: NSLocalizedString("profile.modules.empty_title", comment: ""),
                            subtitle: nil,
                            iconName: "icon_grid_four",
                            actionTitle: nil,
                            mood: .review)
        return stateView
    }()
    /// 模块入场只播一次（错峰淡入上移）；数据刷新不重播。
    var modulesEntrancePlayed = false

    /// 写作统计卡：2×2 小数字格 + 最常用心情 / 天气行（小数字，不做报表）。
    let statsCard = BearyProfilePersonalModulesCard(title: NSLocalizedString("profile.writing_stats_title", comment: ""))
    /// 写作热力图模块：GitHub 式 27 周 × 7 天格子，放写作统计卡上方（预览 v5 定版）。
    let heatmapView = BearyHeatmapView()
    let statsTotalValueLabel: UILabel = {
        let label = BearyProfilePersonalModulesCard.statValueLabel()
        label.font = BearyDynamicType.reviewMetricFont(primary: true)
        label.numberOfLines = 0
        return label
    }()
    let statsCharsValueLabel = BearyProfilePersonalModulesCard.statValueLabel()
    let statsMonthValueLabel = BearyProfilePersonalModulesCard.statValueLabel()
    let statsStreakValueLabel: UILabel = {
        let label = BearyProfilePersonalModulesCard.statValueLabel()
        label.font = BearyDynamicType.reviewMetricFont(primary: false)
        label.numberOfLines = 0
        return label
    }()
    let statsRhythmValueLabel = BearyProfilePersonalModulesCard.statValueLabel()
    /// 书页统计：辅助功能字号改为单列（见 updateStatsGridLayout）。
    var statsGridRowTop: UIStackView?
    /// 写作统计在途代次：renderStats 每调一次即 +1；过期回调（旧语料 /
    /// 旧账号）到达时凭此丢弃，绝不覆盖新结果。
    var statsRequest = 0
    /// 那年今日卡：主显最近一年当天最晚一篇；同年多篇时展开列表；往年今天
    /// 没写整卡隐藏（Li 2026-12-17 定版，展开入口随卡藏）。
    let thisDayCard = BearyProfilePersonalModulesCard(title: NSLocalizedString("widget.history.title", comment: ""))
    let thisDayMetaLabel = BearyProfilePersonalModulesCard.metaLabel()
    let thisDayBookmarkMarker = BearyBookmarkMarkerView(frame: .zero)
    let thisDayTitleLabel = BearyProfilePersonalModulesCard.entryTitleLabel()
    let thisDayBodyLabel = BearyProfilePersonalModulesCard.bodyLabel()
    let reviewYears = BearyReviewYearTabs(frame: .zero)
    var leafCursor = BearyReviewLeafCursor<BearyBookmarkProjection.Owner>()
    var reviewPastYear: Int? {
        get { leafCursor.year }
        set { leafCursor.year = newValue }
    }
    var reviewLeafScope: BearyPeopleStore.ExposureScope?
    let reviewSlip = UIStackView()
    let reviewSlipDate = BearyReviewInkDate(frame: .zero)
    let pastPrint = ProfilePhotoButton(type: .custom)
    let memoryPrint = ProfilePhotoButton(type: .custom)
    let memorySecondPrint = ProfilePhotoButton(type: .custom)
    let reviewFragment = UIStackView()
    /// The selected anniversary print and its handwritten diary date.
    let thisDayThumbView: UIImageView = {
        let imageView = BearyReviewPaperEdgePhotoView()
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.backgroundColor = BearyColors.surface2
        imageView.isHidden = true
        imageView.isAccessibilityElement = false
        return imageView
    }()
    /// 那年今日/随机一篇卡片标题/正文内联 GIF 覆盖层（卡片同款）：
    /// 无本层时 [gif:] 只显首帧静图。
    let thisDayTitleGIFOverlay = BearyInlineGIFOverlay()
    let thisDayBodyGIFOverlay = BearyInlineGIFOverlay()
    let randomTitleGIFOverlay = BearyInlineGIFOverlay()
    let randomBodyGIFOverlay = BearyInlineGIFOverlay()
    let thisDayContentStack: BearyAccessibleContentStackView = {
        let stackValue = BearyAccessibleContentStackView()
        stackValue.translatesAutoresizingMaskIntoConstraints = false
        stackValue.axis = .vertical
        stackValue.spacing = 6
        return stackValue
    }()
    /// 那年今日卡标签行（卡片 refreshTagsRow 同款）：横向滚动 chips，点按进
    /// 标签聚合页；无标签时整行隐藏、不占位。注意：行放在卡片内容栈里、
    /// 内容栈（带点按进详情手势）之外，chip 点按不触发进详情。
    lazy var thisDayTagsStack: UIStackView = {
        let stackValue = UIStackView()
        stackValue.translatesAutoresizingMaskIntoConstraints = false
        stackValue.axis = .horizontal
        stackValue.spacing = BearySpace.sm
        stackValue.alignment = .center
        return stackValue
    }()
    lazy var thisDayTagsScrollView: UIScrollView = {
        let scrollValue = UIScrollView()
        scrollValue.translatesAutoresizingMaskIntoConstraints = false
        scrollValue.showsHorizontalScrollIndicator = false
        scrollValue.scrollsToTop = false
        scrollValue.isHidden = true
        scrollValue.addSubview(thisDayTagsStack)
        NSLayoutConstraint.activate([
            thisDayTagsStack.topAnchor.constraint(equalTo: scrollValue.contentLayoutGuide.topAnchor),
            thisDayTagsStack.bottomAnchor.constraint(equalTo: scrollValue.contentLayoutGuide.bottomAnchor),
            thisDayTagsStack.leadingAnchor.constraint(equalTo: scrollValue.contentLayoutGuide.leadingAnchor),
            thisDayTagsStack.trailingAnchor.constraint(equalTo: scrollValue.contentLayoutGuide.trailingAnchor),
            thisDayTagsStack.heightAnchor.constraint(equalToConstant: 44).bearyPriority998(),
        ])
        return scrollValue
    }()
    lazy var thisDayTagsHeightConstraint: NSLayoutConstraint = {
        thisDayTagsScrollView.heightAnchor.constraint(equalToConstant: 44).bearyPriority998()
    }()
    lazy var thisDayExpandButton: UIButton = {
        // polish-p1-16：Hit44 扩命中至 44，帧高 32 视觉不变。
        let buttonValue = BearyHit44Button(type: .system)
        buttonValue.translatesAutoresizingMaskIntoConstraints = false
        buttonValue.setImage(BearyIconImages.image(named: "icon_chevron_down", pointSize: 14), for: .normal)
        buttonValue.setTitleColor(BearyColors.gray, for: .normal)
        buttonValue.tintColor = BearyColors.gray
        buttonValue.titleLabel?.font = BearyDynamicType.secondaryFont()
        buttonValue.titleLabel?.adjustsFontForContentSizeCategory = true
        buttonValue.titleEdgeInsets = UIEdgeInsets(top: 0, left: BearySpace.iconTextGap, bottom: 0, right: 0)
        buttonValue.contentHorizontalAlignment = .leading
        buttonValue.addTarget(self, action: #selector(thisDayExpandTapped), for: .touchUpInside)
        buttonValue.bearyAddPressFeedback()
        buttonValue.isHidden = true
        return buttonValue
    }()
    let thisDayExpandStack: UIStackView = {
        let stackValue = UIStackView()
        stackValue.translatesAutoresizingMaskIntoConstraints = false
        stackValue.axis = .vertical
        stackValue.spacing = BearySpace.sm
        stackValue.isHidden = true
        return stackValue
    }()
    var thisDayMainEntry: Entry?
    /// 地图行是否有带地点日记（renderModules 按地图聚合同源谓词缓存，
    /// layoutModuleLayer 只读；切账号清零，加载未到齐不露行）。
    var mapEntryHasLocatedEntries = false
    var renderedMapThumbnailCoordinates: [CLLocationCoordinate2D] = []

    /// 随机漫步卡：点卡片进详情；「换一篇」只换卡片不跳转（文字按钮——
    /// 洗牌图标官方包缺失，见本批缺图标清单，不用 icon_refresh 顶替）。
    let randomCard = BearyProfilePersonalModulesCard(title: NSLocalizedString("profile.random_walk_title", comment: ""))
    let randomMetaLabel = BearyProfilePersonalModulesCard.metaLabel()
    let randomPersonMemoryLabel: UILabel = {
        let label = BearyProfilePersonalModulesCard.metaLabel()
        label.textAlignment = .right
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.isAccessibilityElement = false
        label.isHidden = true
        return label
    }()
    // The whole card remains one accessibility element. Hold its original
    // date/title/body separately so an invalidated relation can be withdrawn.
    var randomMemoryAccessibilityParts: [String] = []
    var randomMemoryAXRevoked = false
    var randomMemoryDisplayedEntry: Entry?
    var randomMemoryDisplayRevision = 0
    var randomMemoryRequestKey: BearyRandomPersonMemoryKey?
    var randomMemoryWork: BearyRandomPersonMemoryWork?
    let randomBookmarkMarker = BearyBookmarkMarkerView(frame: .zero)
    var bookmarkPresentationProjection: BearyBookmarkProjection?
    var bookmarkPresentationObservation: BearyBookmarkStore.Observation?
    var reviewBookmarkCorpusOwner: BearyBookmarkProjection.Owner?
    var randomBookmarkEntrySourceOwner: BearyBookmarkProjection.Owner?
    let randomTitleLabel: UILabel = {
        let label = BearyProfilePersonalModulesCard.entryTitleLabel()
        label.font = BearyDynamicType.reviewExcerptTitleFont()
        return label
    }()
    let randomBodyLabel = BearyProfilePersonalModulesCard.bodyLabel()
    /// First memory print. The full viewer still contains every occurrence.
    let randomThumbView: UIImageView = {
        let imageView = UIImageView()
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.contentMode = .scaleAspectFit
        imageView.clipsToBounds = true
        imageView.backgroundColor = BearyColors.surface2
        imageView.isHidden = true
        imageView.isAccessibilityElement = false
        return imageView
    }()
    let randomSecondThumbView: UIImageView = {
        let imageView = UIImageView()
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.contentMode = .scaleAspectFit
        imageView.clipsToBounds = true
        imageView.backgroundColor = .clear
        imageView.isHidden = true
        imageView.isAccessibilityElement = false
        return imageView
    }()
    lazy var memoryPrintsHost = BearyMemoryPrintsHost(primary: randomThumbView, secondary: randomSecondThumbView)
    var memoryPrintsCompactWidth: NSLayoutConstraint?
    var memoryPrintsWideWidth: NSLayoutConstraint?
    /// 记忆回访配图高度约束：换篇时先拆旧约束再装新约束。
    var randomThumbHeightConstraint: NSLayoutConstraint?
    var randomPhotoKeys: [String] = []
    let randomContentStack: BearyAccessibleContentStackView = {
        let stackValue = BearyAccessibleContentStackView()
        stackValue.translatesAutoresizingMaskIntoConstraints = false
        stackValue.axis = .vertical
        stackValue.spacing = 6
        return stackValue
    }()
    /// 随机漫步卡标签行（那年今日卡同款）：横向滚动 chips，点按进标签聚合页；
    /// 无标签时整行隐藏、不占位；行放在内容栈（带点按进详情手势）之外。
    lazy var randomTagsStack: UIStackView = {
        let stackValue = UIStackView()
        stackValue.translatesAutoresizingMaskIntoConstraints = false
        stackValue.axis = .horizontal
        stackValue.spacing = BearySpace.sm
        stackValue.alignment = .center
        return stackValue
    }()
    lazy var randomTagsScrollView: UIScrollView = {
        let scrollValue = UIScrollView()
        scrollValue.translatesAutoresizingMaskIntoConstraints = false
        scrollValue.showsHorizontalScrollIndicator = false
        scrollValue.scrollsToTop = false
        scrollValue.isHidden = true
        scrollValue.addSubview(randomTagsStack)
        NSLayoutConstraint.activate([
            randomTagsStack.topAnchor.constraint(equalTo: scrollValue.contentLayoutGuide.topAnchor),
            randomTagsStack.bottomAnchor.constraint(equalTo: scrollValue.contentLayoutGuide.bottomAnchor),
            randomTagsStack.leadingAnchor.constraint(equalTo: scrollValue.contentLayoutGuide.leadingAnchor),
            randomTagsStack.trailingAnchor.constraint(equalTo: scrollValue.contentLayoutGuide.trailingAnchor),
            randomTagsStack.heightAnchor.constraint(equalToConstant: 44).bearyPriority998(),
        ])
        return scrollValue
    }()
    lazy var randomTagsHeightConstraint: NSLayoutConstraint = {
        randomTagsScrollView.heightAnchor.constraint(equalToConstant: 44).bearyPriority998()
    }()
    lazy var randomShuffleButton: UIButton = {
        let buttonValue = BearyHit44Button(type: .system)
        buttonValue.translatesAutoresizingMaskIntoConstraints = false
        buttonValue.setTitle(NSLocalizedString("profile.random_walk_another", comment: ""), for: .normal)
        buttonValue.setTitleColor(BearyColors.gray, for: .normal)
        buttonValue.titleLabel?.font = BearyDynamicType.secondaryFont()
        buttonValue.titleLabel?.adjustsFontForContentSizeCategory = true
        buttonValue.addTarget(self, action: #selector(randomShuffleTapped), for: .touchUpInside)
        buttonValue.bearyAddPressFeedback()
        return buttonValue
    }()

    /// 年度回顾入口卡：只本人可见；平时只显示今年已写篇数与连续天数，
    /// 点进年报最小版（BearyYearReviewViewController）。
    let yearCard = BearyProfilePersonalModulesCard(title: NSLocalizedString("profile.year_review.title", comment: ""), showsChevron: true)
    /// 113 模块分页失败重试行：surface2 底圆角行 + 灰字说明 + 现成重试 pill；
    /// 只在 modulesLoadFailed 时显，成功态永不进栈视觉（isHidden）。
    lazy var modulesRetryLabel: UILabel = {
        let labelValue = UILabel()
        labelValue.translatesAutoresizingMaskIntoConstraints = false
        labelValue.font = BearyDynamicType.secondaryFont()
        labelValue.adjustsFontForContentSizeCategory = true
        labelValue.textColor = BearyColors.gray
        labelValue.numberOfLines = 0
        return labelValue
    }()
    lazy var modulesRetryButton: BearyButton = {
        let buttonValue = BearyButton.retryPill()
        buttonValue.translatesAutoresizingMaskIntoConstraints = false
        buttonValue.setTitle(NSLocalizedString("common.retry", comment: ""), for: .normal)
        buttonValue.addTarget(self, action: #selector(modulesRetryTapped), for: .touchUpInside)
        buttonValue.bearyAddPressFeedback()
        return buttonValue
    }()
    lazy var modulesRetryRow: UIView = {
        let rowValue = UIView()
        rowValue.translatesAutoresizingMaskIntoConstraints = false
        rowValue.backgroundColor = BearyColors.surface2
        rowValue.layer.cornerRadius = BearyCorners.single
        rowValue.clipsToBounds = true
        rowValue.isHidden = true
        let stackValue = UIStackView(arrangedSubviews: [modulesRetryLabel, modulesRetryButton])
        stackValue.translatesAutoresizingMaskIntoConstraints = false
        stackValue.axis = .horizontal
        stackValue.spacing = BearySpace.sm
        stackValue.alignment = .center
        rowValue.addSubview(stackValue)
        NSLayoutConstraint.activate([
            stackValue.topAnchor.constraint(equalTo: rowValue.topAnchor, constant: 8),
            stackValue.leadingAnchor.constraint(equalTo: rowValue.leadingAnchor, constant: BearySpace.cardInset),
            stackValue.trailingAnchor.constraint(equalTo: rowValue.trailingAnchor, constant: -BearySpace.cardInset),
            stackValue.bottomAnchor.constraint(equalTo: rowValue.bottomAnchor, constant: -8),
        ])
        return rowValue
    }()
    let yearSummaryLabel: UILabel = {
        let labelValue = UILabel()
        labelValue.translatesAutoresizingMaskIntoConstraints = false
        labelValue.font = BearyDynamicType.secondaryFont()
        labelValue.adjustsFontForContentSizeCategory = true
        labelValue.textColor = BearyColors.gray
        labelValue.numberOfLines = 0
        return labelValue
    }()
    /// 批 E 日记地图入口行（挪位后）：不再进 header，改由 refreshFooter 放进
    /// tableFooterView、排在批 C 照片区下方（与 tab 切换无关，不是 tab 内容行；
    /// tab 按钮/下划线/边线一律不动，header 底锚在 tab 区挪位后改为模块容器底）。
    /// 行内子视图与内部约束在 refreshFooter 里首次落位时一次接好（见
    /// mapEntryInternalConstraintsActivated），行本身逐次重设 frame 换进新脚部容器。
    /// 回顾地图标题用折页图，地点标记和右箭头沿用原图标。
    let mapEntryRow: UIView = {
        let viewValue = UIView()
        viewValue.translatesAutoresizingMaskIntoConstraints = false
        viewValue.backgroundColor = .clear
        viewValue.layer.cornerRadius = 0
        viewValue.layer.borderWidth = 0
        viewValue.clipsToBounds = false
        return viewValue
    }()

    /// 地图小缩略：不可交互，只露定位点；点位只取可露篇
    /// 坐标，暗格上锁地点不进（renderModules 填）。
    let mapThumbnailView: MKMapView = {
        let mapView = MKMapView()
        mapView.translatesAutoresizingMaskIntoConstraints = false
        mapView.isUserInteractionEnabled = false
        mapView.showsUserLocation = false
        mapView.layer.cornerRadius = BearyCorners.single
        mapView.clipsToBounds = true
        mapView.isAccessibilityElement = false
        return mapView
    }()

    let mapEntryMark = BearyReviewPaper.glyph(.map)
    let mapEntryLabel: UILabel = {
        let lb = UILabel()
        lb.translatesAutoresizingMaskIntoConstraints = false
        lb.font = BearyDynamicType.titleBoldFont()
        lb.adjustsFontForContentSizeCategory = true
        lb.textColor = BearyColors.ink
        lb.numberOfLines = 0
        lb.text = NSLocalizedString("map.title", comment: "")
        return lb
    }()

    let mapEntryChevronView: UIImageView =
        BearyIconImageView.make(image: BearyIconImages.image(named: "icon_chevron_right", pointSize: 16), tintColor: BearyColors.gray)

    lazy var mapEntryButton: UIButton = {
        let button = UIButton(type: .custom)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.accessibilityLabel = NSLocalizedString("map.open_accessibility", comment: "")
        button.addTarget(self, action: #selector(openDiaryMap), for: .touchUpInside)
        button.bearyAddPressFeedback()
        return button
    }()


    /// tab 与卡片贴在一起（2026-10-31）：模块容器已不在 header，改由
    /// refreshFooter 放进 tableFooterView（表格行下方、照片区之前），故
    /// 不再有模块顶约束；模块隐藏时只靠下面的 0 高约束塌掉。
    lazy var modulesHeightConstraint: NSLayoutConstraint = modulesContainer.heightAnchor.constraint(equalToConstant: 0)
    /// 脚部模块宽度锚点（2026-10-31 真机报“我的页下方模块右侧被压缩”）：
    /// #257 前模块容器在 header 里有 leading+20/trailing-20 的宽度锚点；
    /// 搬到 tableFooterView 后那两个锚点被删，容器只剩内部 stack 边约束
    /// （+ 隐藏时才激活的 0 高约束），且 translates 仍为 false，
    /// 故 refreshFooter 手动设的 frame 在下一次布局时被引擎按内容内在宽度
    /// 重算，卡片缩到最宽一行内容的宽度、右侧被压窄。
    /// 修法：脚部每次重建容器时用这组约束把模块组宽度锚死在内容列宽上，
    /// 不再只靠 frame（容器每轮新建，旧约束随旧容器失效，激活前先关掉上一轮的）。
    var modulesEmptyLayoutConstraints: [NSLayoutConstraint] = []
    var modulesFooterTopConstraint: NSLayoutConstraint?
    var modulesFooterLeadingConstraint: NSLayoutConstraint?
    var modulesFooterWidthConstraint: NSLayoutConstraint?
    var modulesFooterHeightConstraint: NSLayoutConstraint?


    // MARK: - 生命周期

    deinit {
        statsSnapshotWrite?.cancel()
        randomMemoryWork?.cancel()
        BearyFaceScanner.cancel(owner: peopleRecognitionScanOwner)
        yearReviewBoundaryTimer?.invalidate()
        reviewStatsMidnightTimer?.invalidate()
        // r17-C7：补注销跨日通知（与 viewDidLoad 注册配对）。
        NotificationCenter.default.removeObserver(self, name: UIApplication.willEnterForegroundNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: UIApplication.significantTimeChangeNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: .NSSystemTimeZoneDidChange, object: nil)
        NotificationCenter.default.removeObserver(self, name: .bearyPeoplePrivacySourcesDidChange, object: nil)
        NotificationCenter.default.removeObserver(self, name: .bearyLocalEntriesDidChange, object: nil)
        NotificationCenter.default.removeObserver(self, name: BearyLocalClearDurableState.didBeginNotification, object: nil)
        let removed: Set<Notification.Name> = [.bearyPeoplePrivacySourcesDidChange, .bearyLocalEntriesDidChange,
                                               BearyLocalClearDurableState.didBeginNotification]
        for name in BearyProfilePhotoSource.invalidations where !removed.contains(name) {
            NotificationCenter.default.removeObserver(self, name: name, object: nil)
        }
        NotificationCenter.default.removeObserver(self, name: .bearyPeopleExposureDidChange, object: nil)
        NotificationCenter.default.removeObserver(self, name: .bearyPeopleGroupsDidChange, object: nil)
        NotificationCenter.default.removeObserver(self, name: .bearyPeopleNamesDidChange, object: nil)
        NotificationCenter.default.removeObserver(self, name: UIApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: BearyImageLayout.didChangeNotification, object: nil)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        BearyReviewPaper.apply(to: self)
        view.bearyInstallTapToDismissKeyboard()
        buildModulesPage()
        installReviewWeek()
        #if DEBUG
        reviewForegroundProbe?.owner = self
        reviewForegroundProbe?.accessibilityIdentifier = "beary.review.foreground"
        if reviewForegroundProbe != nil { reviewMoment.more.accessibilityIdentifier = "beary.review.more" }
        if let probe = reviewForegroundProbe, ProcessInfo.processInfo.arguments.contains("-BearyReviewViewportProbe"),
           let scroll = moduleScrollView as? BearyProfileModuleScrollView {
            probe.tracksViewport = true
            scroll.viewportProbe = probe
            scroll.accessibilityIdentifier = "beary.review.viewport"
        }
        #endif
        installReviewLeaves()
        for name in BearyProfilePhotoSource.invalidations {
            NotificationCenter.default.addObserver(self, selector: #selector(photoAuthorityChanged), name: name, object: nil)
        }
        refreshReviewBookmarkMarkers(BearyBookmarkStore.currentProjection())
        bookmarkPresentationObservation = BearyBookmarkStore.Observation { [weak self] projection in
            self?.refreshReviewBookmarkMarkers(projection)
        }
        // r17-C7：跨 0 点停留本页时「那年今天」按北京时间换日——系统跨日
        // 通知与回前台时都复核一次（见 checkBeijingDayRollover）。
        NotificationCenter.default.addObserver(self, selector: #selector(handleBeijingDayRollover), name: UIApplication.significantTimeChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleReviewTimeZoneChange(_:)), name: .NSSystemTimeZoneDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleBeijingDayRollover), name: UIApplication.willEnterForegroundNotification, object: nil)
        // R23-#2：账号切换时清旧页面模型、在途快照失效（见 handleProfileUserChanged）。
        NotificationCenter.default.addObserver(self, selector: #selector(handleProfileUserChanged), name: .bearyUserDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handlePeopleExposureChanged),
            name: .bearyPeopleExposureDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handlePeopleExposureChanged),
            name: .bearyPeopleGroupsDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshRandomPersonMemory),
            name: .bearyPeopleNamesDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(reviewDidBecomeActive),
            name: UIApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(clearRandomPersonMemory),
            name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(clearRandomPersonMemory),
            name: .bearyPeoplePrivacySourcesDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(clearRandomPersonMemory),
            name: .bearyLocalEntriesDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(clearRandomPersonMemory),
            name: BearyLocalClearDurableState.didBeginNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(resetPeopleRecognitionVisit),
            name: UIApplication.willResignActiveNotification, object: nil)
        // 清除本机数据：语料两源清掉并重拉，回顾立即空态。
        NotificationCenter.default.addObserver(self, selector: #selector(handleLocalDataDidClear), name: .bearyLocalDataDidClear, object: nil)
        // 图片排版切档时重刷照片墙与模块（设置里改完当场生效，含老日记）。
        NotificationCenter.default.addObserver(self, selector: #selector(handleImageLayoutChanged), name: BearyImageLayout.didChangeNotification, object: nil)
        // 开发者模式变化：日期 / 假日记 / 速切 / 预览 / 字号（见 handleDevModeChanged）。
        NotificationCenter.default.addObserver(self, selector: #selector(handleDevModeChanged(_:)), name: .bearyDeveloperModeChanged, object: nil)
        // 回顾页去登录墙：游客（viewer=-1）照常建模块，语料只读本地桶；
        // 统计快照桶对游客返回（bucket nil）。
        // r17-C7：冷开先显上次的统计数字（语料未到齐前的快照首屏）。
        loadStatsSnapshot()
        scheduleModulesRefresh()
    }


    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateColumnLayout()
        updateModuleScrollInsets()
        if moduleContentView.frame.width > 0, headerWidthValue > 0,
           abs(moduleContentView.frame.width - headerWidthValue) > 0.5 {
            refreshFooter()
        }
        // 批 E 挪位：入口行已落位、但宽度与当前列宽失配时（旋转 / iPad 分栏）
        // 重建模块层；尚未落位时不动（等数据既有 refreshFooter 落位，
        // 避免布局早期抢跑出空态模块层）。
        do {
            let footerWidth = headerWidthValue > 0 ? headerWidthValue : moduleScrollView.bounds.width
            if footerWidth > 0, mapEntryRow.superview != nil,
               abs(mapEntryRow.frame.width - max(footerWidth - 2 * reviewSectionInset, 0)) > 0.5 {
                refreshFooter()
            }
        }
        // 批 C：列宽变化（旋转 / iPad 分栏）时照片墙格宽跟着变；脚部宽度变了
        // 才重建（签名含宽度，refreshFooter 内复用守卫兜底，不逐帧重建）。
        if cachedPhotosFooterView != nil {
            let footerWidth = headerWidthValue > 0 ? headerWidthValue : moduleScrollView.bounds.width
            let widthPart = String(Int(footerWidth))
            if let signature = cachedPhotosFooterSignature, !signature.hasSuffix("|w" + widthPart) {
                refreshFooter()
            }
        }
        refreshThisDayRowGIFs()
        // 那年今日/随机一篇卡片 GIF 跟帧刷新（卡宽落位后算附件矩形）。
        thisDayTitleGIFOverlay.update()
        thisDayBodyGIFOverlay.update()
        randomTitleGIFOverlay.update()
        randomBodyGIFOverlay.update()
    }

    private func isCurrentReview(on window: UIWindow) -> Bool {
        guard let chrome = window.rootViewController as? BearyChromeViewController,
              chrome.currentPage == .me, chrome.profileVC === self, parent === chrome,
              chrome.presentedViewController == nil, presentedViewController == nil, reviewDaySheet == nil,
              chrome.splitDetailVC == nil, chrome.splitComposerVC == nil,
              yearReviewPageActive, isOwnProfile, viewIfLoaded?.window === window, !view.isHidden,
              reviewTitleLabel.superview === moduleContentView, moduleContentView.window === window,
              moduleScrollView.bounds.width > 0 else { return false }
        return true
    }

    // Synchronous, with the original shield still on top. Never grant exposure here.
    func drainReviewBeforeUncover(on window: UIWindow, connection: UUID) {
        #if DEBUG
        reviewForegroundProbe?.uncovers += 1
        #endif
        guard reviewForegroundLayoutDeferred, !reviewActivationHandled, reviewDeferredConnection == connection,
              let shield = reviewDeferredShield, window.subviews.last === shield,
              BearyAppLockScene.hasInstalledShield(on: window),
              let source = reviewInactiveSource, source === photoSource else { return }
        guard photoSourceIsCurrent else {
            withdrawProfilePhotos()
            return
        }
        guard isCurrentReview(on: window), reviewWeek == nil, reviewMoment.isHidden else { return }
        reviewDeferredShield = nil
        reviewForegroundLayoutDeferred = false
        let photos = cachedPhotosFooterView.flatMap { $0.superview === moduleContentView && !$0.isHidden ? $0 : nil }
        UIView.performWithoutAnimation {
            layoutModuleLayer(photosView: photos, footerWidth: moduleScrollView.bounds.width, withdrawalOnly: true)
            moduleContentView.layoutIfNeeded()
        }
        #if DEBUG
        reviewForegroundProbe?.didDrainViewport(on: window, shield: shield, connection: connection)
        #endif
    }

    private var canDeferReviewLayout: Bool {
        guard let window = viewIfLoaded?.window, let scene = window.windowScene,
              scene.activationState == .foregroundInactive || scene.activationState == .background,
              let delegate = scene.delegate as? SceneDelegate, delegate.window === window, delegate.ownsHandoffRoute,
              BearyAppLockScene.hasInstalledShield(on: window), isCurrentReview(on: window),
              let source = reviewInactiveSource, source === photoSource, photoSourceIsCurrent else { return false }
        return true
    }

    @objc private func handlePeopleExposureChanged(_ notification: Notification) {
        guard isViewLoaded else { return }
        let exposureChanged = notification.name == .bearyPeopleExposureDidChange
        if UIApplication.shared.applicationState != .active {
            #if DEBUG
            reviewForegroundProbe?.beginInactiveEvent()
            defer { reviewForegroundProbe?.endInactiveEvent(exposureChanged: exposureChanged) }
            #endif
            // Revoke synchronously even when the window is completely covered.
            withdrawReviewWeek()
            clearRandomPersonMemory()
            if exposureChanged { withdrawReviewLeaves() }
            reviewForegroundLayoutDeferred = true
            reviewDeferredShield = nil
            guard canDeferReviewLayout else {
                refreshFooter()
                return
            }
            let window = viewIfLoaded?.window
            reviewDeferredShield = window?.subviews.last
            reviewDeferredConnection = (window?.windowScene?.delegate as? SceneDelegate)?.reviewConnection
            #if DEBUG
            reviewForegroundProbe?.deferrals += 1
            #endif
            BearyPeopleStore.requestExposure()
            return
        }
        // The new proof can arrive before our didBecomeActive observer.
        if !reviewActivationHandled {
            reviewForegroundLayoutDeferred = true
            reviewDidBecomeActive()
            return
        }
        if exposureChanged { reconcileReviewLeaves(layout: false) }
        refreshReviewWeek()
        refreshRandomPersonMemory()
        refreshFooter()
        startPeopleRecognitionIfNeeded()
    }

    @objc private func reviewDidBecomeActive() {
        guard UIApplication.shared.applicationState == .active, !reviewActivationHandled else { return }
        reviewActivationHandled = true
        // Keep the exact departing source until the resumed week settles.
        // It is a layout identity only; all reads still require current proof.
        // retireReviewProjection clears it immediately on any source replacement.
        let deferred = reviewForegroundLayoutDeferred
        reviewForegroundLayoutDeferred = false
        #if DEBUG
        reviewForegroundProbe?.activations += 1
        if reviewDeferredShield != nil { reviewForegroundProbe?.activeFirst += 1 }
        #endif
        reviewDeferredShield = nil
        reconcileReviewLeaves(layout: !deferred)
        refreshReviewWeek()
        // A transient inactive interval can cross midnight without a foreground notification.
        if yearReviewPageActive { checkBeijingDayRollover() }
        refreshRandomPersonMemory()
        if deferred { refreshFooter() }
        startPeopleRecognitionIfNeeded()
    }

    /// The Review section is intentionally absent when neither named people
    /// nor authorized unnamed groups exist. Start its existing scanner from
    /// the visible Review page, not from a module that cannot yet be opened.
    @objc func startPeopleRecognitionIfNeeded() {
        guard yearReviewPageActive, isOwnProfile, isViewLoaded, !view.isHidden,
              view.window != nil, UIApplication.shared.applicationState == .active else { return }
        guard let proof = BearyPeopleStore.currentExposure() else {
            resetPeopleRecognitionVisit()
            BearyPeopleStore.requestExposure()
            return
        }
        guard proof.sourceVerified, peopleRecognitionScanScope != proof.scope else { return }
        // Mark before starting: scanner completion and group notification may
        // be synchronous; reentrant refresh must not endlessly scan no-face photos.
        peopleRecognitionScanScope = proof.scope
        let started = BearyFaceScanner.scanIfEnabled(exposure: proof, owner: peopleRecognitionScanOwner, mayContinue: { [weak self] in
            guard let self else { return false }
            return self.yearReviewPageActive && self.isViewLoaded && !self.view.isHidden
                && self.view.window != nil && UIApplication.shared.applicationState == .active
        }) {}
        if !started { peopleRecognitionScanScope = nil }
    }

    @objc func resetPeopleRecognitionVisit() {
        peopleRecognitionScanScope = nil
        BearyFaceScanner.cancel(owner: peopleRecognitionScanOwner)
    }

    @objc private func handleLocalDataDidClear() {
        clearStatsForSourceChange()
        modulesGeneration += 1
        modulesCorpus = []
        modulesServerCorpus = []
        modulesLocalCorpus = []
        modulesCorpusComplete = false
        modulesCorpusPartial = false
        currentWalkEntry = nil
        lastWalkId = nil
        mapEntryHasLocatedEntries = false
        renderModules()
        scheduleModulesRefresh()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        yearReviewPageActive = true
        refreshRandomPersonMemory()
        startPeopleRecognitionIfNeeded()
        if sprout.button.isHidden { refreshReviewWeek() }
        mapSource.requestIfNeeded()
        // r17-C7：回到本页时复核北京时间日期——跨 0 点后「那年今天」换日。
        checkBeijingDayRollover()
        playModulesEntranceIfNeeded()
        if !modulesEmptyStateView.isTargetHidden {
            modulesEmptyStateView.replayMoodAnimationIfNeeded()
        }
        chromeScrollTracker.reset()
        SceneDelegate.chrome?.setChromeHidden(false, animated: false)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        refreshRandomPersonMemory()
        startPeopleRecognitionIfNeeded()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        yearReviewPageActive = false
        clearRandomPersonMemory()
        resetPeopleRecognitionVisit()
        retireSproutVisit()
        cancelYearReviewBoundary()
        cancelReviewStatsMidnight()
    }

    /// 列宽：modal 态且仅 iPad 宽 ≥821 时内容列 600 居中（D-1）；容器页态 view 本身
    /// 已被容器锁 600（宽 <821），不加第二层收窄。
    var isDesktopColumn: Bool {
        BearyDesktop.isWide(view.bounds.width)
    }

    var reviewSectionInset: CGFloat {
        isDesktopColumn ? 0 : BearySpace.lg + BearySpace.xs
    }

    var headerWidthValue: CGFloat {
        if isDesktopColumn {
            return BearyDesktop.columnWidth
        }
        return view.bounds.width
    }

    /// modal 判定：被 present 的导航栈根（容器页态的 parent 是容器、navigationController 为 nil）。

    /// 上滑 header 搭建（v22，2026-10-30）：容器钉页顶（通宽、高 = 安全区顶 + 60），层级在 table
    /// 之上、modal 顶栏之下（modal 顶栏在前，返回 / 分享不受影响）；骨架屏后加，
    /// 故骨架屏在 header 之上（加载态 header 被骨架盖住，无干扰）。
    /// 层级 = 跟踪图（含默认背景 wordmark）→ 用户名；跟踪图到锁定点后顶冻结、
    /// 带内恒为封面底部本身（不另起模糊层、不洗向底色）。

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        // 深浅切换时心情图需换深浅版（emote_<key> / emote_<key>_dark），
        // 月历格重绘一次即可换版；语料不动、不重拉。部分态也在屏上画着卡，
        // 同款重渲染。
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle,
           modulesCorpusComplete || modulesCorpusPartial {
            renderModules()
        }
        // 112：字号档变化时模块层高度重算。模块高度与照片区高度只在
        // refreshFooter() 现算，只刷颜色会让旧模块层高度钉住，
        // 字变大后照片区与模块卡溢出/重叠；深浅切换口径不动。
        if previousTraitCollection != nil,
           previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            // 超大字号单列：字号档变化时网格布局同步翻转（见 updateStatsGridLayout），
            // 再重算模块层高度。
            updateStatsGridLayout()
            updateReviewFragmentLayout()
            refreshReviewWeek()
            refreshFooter()
        }
    }


    /// 同 tab 连点刷新在途锁：模块重试在途时，重拍刷新一律不重复触发。
    var isRefreshingForRetap: Bool {
        modulesRetrying
    }

    /// 主题氛围开关点：默认墨色现行（= 现行底色，视觉零变化）；三档色值见
    /// BearyProfileThemeTint。可自选功能与 theme_tint 列均未开通——开通时只需把
    /// 这里的 .ink 换成该用户的档位（届时 profile 需先接 theme_tint 字段），
    /// 卡片布局与本函数签名不动。他人页同理：档位来自该用户资料，而非观看者。

    // MARK: 批 D —— 个人签名

    // 2026-10-30 起纯展示：本人页与他人页同一口径——有签名显示全文（ink 色），
    // 未设整行塌掉（容器 hidden + 0 高约束，不留空行、不留占位入口）；
    // 编辑统一走编辑资料页，本页不再带点按入口与编辑钮。

    // MARK: 批 D —— 模块语料（作者 scope 全量分页）

    /// r17-C7：北京时间日历（Asia/Shanghai）——写作统计（连续天数）与
    /// 快照失效日串仍按北京时间；「那年今天」与年度回顾的“今天／今年”
    /// 改走查看设备日历（2026-11-21 v20 §二），条目归属按各篇自身时区。
    static var beijingCalendar: Calendar {
        BearyBeijingDay.calendar(tzName: nil)
    }


    // MARK: - 模块层装配

    /// 批 E 挪位：地图入口行内约束（图标/文案/箭头/热区）只激活一次；
    /// 行本身在 refreshFooter 里逐次重设 frame 并换进新脚部容器。
    var mapEntryInternalConstraintsActivated = false

    /// 跳动修复（第 8 轮第 2 项）：拖动/减速中跳过的墙底位移补偿，滚动结束
    /// 后再算一次。按当前脚部重算新墙底与新脚部顶，守卫与直接补偿相同
    /// （墙底确实移动、行区没动、重建时与现在的视口顶都在旧墙底之下），
    /// 通过才按当前偏移 + 墙底位移落位（不拿旧锚点直接盖，避免抹掉手势
    /// 期间的位移）；上下限钳制与直接补偿一致。无论补没补，待办只用一次。

    // MARK: - 模块滚动层

    /// 模块区是底层、日记层是盖在上面的卡片；收起时日记层盖满全屏、底部
    /// 盖牢、无露出条。打开时日记层整层上滑（transform，不动 Auto Layout），
    /// 露出底下的模块层；两态、无多档停靠。
    /// 上下两条带子已删（2026-11-30 Li 定：带子不该存在）：没有封底带、
    /// 没有模块顶栏；打开是日记滑到底后继续上拉，盖回是模块滚到顶再下滑。
    /// 进模块区的提示是底部开口（2026-12-01 Li 定：首次进页轻抬已删）。
    /// 他人页无模块，抽屉不可用，脚部走原路径一字不动。

    /// 抽屉可用条件：本人页且未注销（游客／他人页无模块，脚部走原路径）。

    /// 打开位移 = 日记层整层高（整层滑出屏）。

    /// 模块层：与日记层同框、插在日记层之下；内容是模块内容视图
    /// （模块组／照片区／地图行），由 layoutModuleLayer 装配。
    lazy var moduleScrollView: UIScrollView = {
        let scroll = BearyProfileModuleScrollView()
        BearyReviewPaper.keepTopClear(scroll)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.backgroundColor = BearyReviewPaper.page
        scroll.showsVerticalScrollIndicator = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.delaysContentTouches = false
        scroll.scrollsToTop = true
        scroll.keyboardDismissMode = .interactive
        scroll.delegate = self
        scroll.addSubview(moduleContentView)
        return scroll
    }()

    let moduleContentView = UIView()

    lazy var moduleLeadingConstraint: NSLayoutConstraint = moduleScrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor)
    lazy var moduleTrailingConstraint: NSLayoutConstraint = moduleScrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
    lazy var moduleCenterXConstraint: NSLayoutConstraint = moduleScrollView.centerXAnchor.constraint(equalTo: view.centerXAnchor)
    lazy var moduleWidthConstraint: NSLayoutConstraint = moduleScrollView.widthAnchor.constraint(equalToConstant: BearyDesktop.columnWidth)

    /// 乐观删除回滚位点（本批 ①）：remove 时记下的原位；失败时
    /// restoreDeletedEntry 按位插回（index 为 nil 表示当时不在语料里）。
    struct ProfileDeleteRemoval {
        let modulesIndex: Int?
        let mapRemoval: UUID?
        let photosRemoval: BearyProfilePhotosViewController.PhotosDeleteRemoval?
    }
}

extension BearyProfileViewController: UIScrollViewDelegate {
    /// 滚动收栏（Li 2026-12-13 定，与时间线同口径）：上滑藏底栏与
    /// 悬浮 +（本页无顶栏），下滑/近顶恢复。只认模块主滚动。
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === moduleScrollView else { return }
        if let progress = chromeScrollTracker.update(
            offsetY: scrollView.contentOffset.y,
            topInset: scrollView.adjustedContentInset.top,
            userScrolling: scrollView.isDragging || scrollView.isDecelerating,
            currentProgress: SceneDelegate.chrome?.chromeHideProgress ?? 0) {
            SceneDelegate.chrome?.applyChromeHideProgress(progress)
        }
    }
}


// 滚动收栏吸附（2026-12-21 统一进度）：松手／减速停稳后吸附终态。
extension BearyProfileViewController {
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        guard scrollView === moduleScrollView, !decelerate else { return }
        SceneDelegate.chrome?.settleChromeHideProgress()
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        guard scrollView === moduleScrollView else { return }
        SceneDelegate.chrome?.settleChromeHideProgress()
    }
}
