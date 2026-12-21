import UIKit

// ===== beary 原生「我的」页（只此一文件）=====
// 2026-12-07 Li 定「头全撤，只留模块」：头部（封面／头像／名字／签名／
// 城市／年龄／handle／公开计数／回应墙）与日记／收藏 tab、日记列表全撤；
// 只留模块区（去年的对话／写作热力／写作统计／那年今日／随机漫步／年度回顾／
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
//   身份块＋模块区（去年的对话、写作热力、写作统计、那年今日、随机漫步、
//   年度回顾、加载失败重试行）＋照片墙＋日记地图行；页眉已随齿轮
//   一起撤掉，设置只从抽屉进。
//   编辑资料在设置页内；他人主页已删（审计 #4），本页恒为本人。
// - 回调约定（容器接线，本文件只定义）：模块卡点按走 onOpenEntry；
//   未登录时走 onRequireLogin；设置只从抽屉进。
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
    /// C4：当前打开的地图子页弱引用（openDiaryMap 内赋值，
    /// pop 后自动置空）。详情编辑/删除/可见性变化由容器扇到本页
    /// applyEditedEntry/removeDeletedEntry 时，本页再按 id 转发给子页——
    /// 容器不持有子页。
    weak var presentedMapVC: BearyDiaryMapViewController?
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
    /// 已拉到的作者条目（分页累积、按 id 去重）；未完成且无部分态时 renderModules
    /// 不画卡——半截语料的空白是假空白，会撒谎；部分态（缓存快照 / 游标缺失）
    /// 时照常画已有语料，但重试行明示未完整，不冒充全量聚合。
    var modulesCorpus: [Entry] = []
    /// 语料两源：服务端 author 分页与本地桶（登录账号桶／游客 -1 桶）。
    /// modulesCorpus 恒为两源按 id 并集（mergeModulesCorpus），本地独有／
    /// 只留本机篇由此进全部模块；任一源更新即重并集。
    var modulesServerCorpus: [Entry] = []
    var modulesLocalCorpus: [Entry] = []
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
    /// 那年今日展开钮收起态文案（按年展开：「展开各年 N 篇」/「查看各年」；
    /// 展开栈里既有年份小标题又有篇行，行数 ≠ 篇数，收起文案须由渲染时记下、
    /// 不再由 thisDayExpandTapped 现算）。
    var thisDayExpandCollapsedTitle = ""
    /// 本页只显本人模块：他人主页已删（审计 #4），恒为本人。
    var isOwnProfile: Bool { true }

    /// 游客态：viewer 为本地 -1 桶。语料只读本地、不拉身份／服务端分页。
    var isGuestProfile: Bool { viewerUserIdValue == BearySampleDiaries.guestAccountId }

    /// 回顾页标题（2026-12-13 Li 定：个人资料块去掉，顶部放标题）。
    let reviewTitleLabel: UILabel = {
        let labelValue = UILabel()
        labelValue.translatesAutoresizingMaskIntoConstraints = false
        labelValue.text = NSLocalizedString("memory.tab.review", comment: "")
        labelValue.font = BearyDynamicType.largeTitleFont()
        labelValue.adjustsFontForContentSizeCategory = true
        labelValue.textColor = BearyColors.ink
        labelValue.accessibilityTraits = .header
        return labelValue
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

    /// 照片墙数据源：首屏 + 溢出页，按 id 去重（直接落点单篇可能与溢出页重叠）。
    /// 照片墙数据源：模块语料即作者全量分页结果，照片墙直接复用，不再单独立页拉取。
    var photoWallSourceEntries: [Entry] {
        modulesCorpus
    }

    var photoWallPhotosValue: [BearyProfilePhotoItem] {
        return BearyProfileViewController.profilePhotoItems(from: photoWallSourceEntries, isOwnProfile: isOwnProfile, isMutualFriend: isMutualFriend)
    }

    /// 照片墙基础签名：日记 ID + 可见性 + 公开态 + 全部图片 key（墙按全部
    /// 图片铺，只比首图不够）；任一变化即基础变。


    var photosWallItems: [BearyProfilePhotoItem] {
        return Array(photoWallPhotosValue.prefix(6))
    }

    /// 照片脚部缓存：签名 = 墙内 6 张 key + 全量张数 + 脚部宽度；
    /// 数据未变时复用旧视图，不重建、不重下图（防切 tab / 回填时墙闪一下）。
    var cachedPhotosFooterView: UIView?
    var cachedPhotosFooterSignature: String?
    /// 审计-个人页设置：照片墙淡入去重——上次已淡入过的墙签名，签名不变不重播。
    var lastPhotosFooterFadeSignature: String?
    /// 第三轮第 7 项：照片墙单格加载失败的图 key 集合（失败格显“重试”文案，
    /// 点按只重拉该格；成功即摘除；墙重建时按 key 重新比对，旧 key 不命中即自然失效）。
    var photosWallFailedKeys = Set<String>()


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
        stackValue.spacing = BearySpace.lg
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
    let statsTotalValueLabel = BearyProfilePersonalModulesCard.statValueLabel()
    let statsCharsValueLabel = BearyProfilePersonalModulesCard.statValueLabel()
    let statsMonthValueLabel = BearyProfilePersonalModulesCard.statValueLabel()
    let statsStreakValueLabel = BearyProfilePersonalModulesCard.statValueLabel()
    let statsRhythmValueLabel = BearyProfilePersonalModulesCard.statValueLabel()
    /// 写作统计 2×2 网格的两行：超大字号时改单列（见 updateStatsGridLayout）。
    var statsGridRowTop: UIStackView?
    var statsGridRowBottom: UIStackView?
    /// 写作统计在途代次：renderStats 每调一次即 +1；过期回调（旧语料 /
    /// 旧账号）到达时凭此丢弃，绝不覆盖新结果。
    var statsRequest = 0
    /// 那年今日卡：主显最近一年当天最晚一篇；同年多篇时展开列表；往年今天
    /// 没写整卡隐藏（Li 2026-12-17 定版，查看各年随卡藏），只在今天写了
    /// 日记时以同外壳留独立留话行（见 renderThisDayWithEntries）。
    let thisDayCard = BearyProfilePersonalModulesCard(title: NSLocalizedString("widget.history.title", comment: ""))
    let thisDayMetaLabel = BearyProfilePersonalModulesCard.metaLabel()
    let thisDayTitleLabel = BearyProfilePersonalModulesCard.entryTitleLabel()
    let thisDayBodyLabel = BearyProfilePersonalModulesCard.bodyLabel()
    /// 那年今日右侧 72×72 缩略图（2026-12-14 加；无图整块隐藏不占位）。
    let thisDayThumbView: UIImageView = {
        let imageView = UIImageView()
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.backgroundColor = BearyColors.surface2
        imageView.layer.cornerRadius = BearyCorners.single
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
    /// 留话锚点篇 id（渲染时冻结）：有往年主显篇锚主显篇；往年无篇但今天
    /// 写了锚今天篇（明年今天它即那年今日主显，等待/送达/服务端校验全走
    /// 原流程）；两者皆无为 nil，独立留话行不渲染（无原篇不硬造流程）。
    /// submit/revoke/retry 只读此冻结值，同步新篇/删篇不漂移。
    var pastSelfAnchorEntryId: String?
    /// 锚点是否为今天篇（独立留话行形态）：入口文案/提示语/chevron 据此切换。
    var pastSelfAnchorIsTodayEntry = false
    /// 地图行是否有带地点日记（renderModules 按地图聚合同源谓词缓存，
    /// layoutModuleLayer 只读；切账号清零，加载未到齐不露行）。
    var mapEntryHasLocatedEntries = false

    /// 随机漫步卡：点卡片进详情；「换一篇」只换卡片不跳转（官方 shuffle
    /// 图标左侧 16pt + 文字，不用 icon_refresh 顶替）。
    /// 过去的自己对话（不新开页）：送达卡在模块栈顶，那年今日卡内留话区在卡内。
    /// 仅本人可见（isOwnProfile 门控）；游客 / 他人页整组隐藏，绝不渲染内容。
    let pastSelfDeliveryCard = BearyProfilePersonalModulesCard(title: NSLocalizedString("pastself.conversation_title", comment: ""))
    let pastSelfDeliveryStack: UIStackView = {
        let stackValue = UIStackView()
        stackValue.translatesAutoresizingMaskIntoConstraints = false
        stackValue.axis = .vertical
        stackValue.spacing = BearySpace.lg
        return stackValue
    }()
    let pastSelfThisDaySection: UIStackView = {
        let stackValue = UIStackView()
        stackValue.translatesAutoresizingMaskIntoConstraints = false
        stackValue.axis = .vertical
        stackValue.spacing = 10
        stackValue.isHidden = true
        return stackValue
    }()
    let pastSelfEntryIconView = PastSelfIconView(imagesetName: "icon_past_present", pointSize: 20)
    lazy var pastSelfEntryButton: BearyHit44Button = {
        let buttonValue = BearyHit44Button(type: .system)
        buttonValue.translatesAutoresizingMaskIntoConstraints = false
        buttonValue.setTitle(NSLocalizedString("pastself.leave_message_button", comment: ""), for: .normal)
        // 审计-个人页设置：橙色正文对比度约 2.20:1 低于 AA，改深橙文字 token；
        // 只改使用处颜色，不改橙色 token 值（橙底白字与图标 tint 不动）。
        buttonValue.setTitleColor(BearyColors.ink, for: .normal)
        buttonValue.titleLabel?.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 14, weight: .bold)) // beary-lint: allow
        buttonValue.titleLabel?.adjustsFontForContentSizeCategory = true
        buttonValue.contentHorizontalAlignment = .leading
        buttonValue.addTarget(self, action: #selector(pastSelfEntryTapped), for: .touchUpInside)
        buttonValue.bearyAddPressFeedback()
        return buttonValue
    }()
    let pastSelfEntryRow: UIStackView = {
        let stackValue = UIStackView()
        stackValue.translatesAutoresizingMaskIntoConstraints = false
        stackValue.axis = .horizontal
        stackValue.spacing = BearySpace.sm
        stackValue.alignment = .center
        stackValue.isHidden = true
        return stackValue
    }()
    /// 独立留话行行尾 chevron（官方 icon_chevron_right，与地图行同款）；
    /// 卡内留话形态隐藏，独立行形态显示。
    let pastSelfEntryChevronView: UIImageView = {
        let imageView = BearyIconImageView.make(
            image: BearyIconImages.image(named: "icon_chevron_right", pointSize: 16),
            isHidden: true)
        let chevronHeight = imageView.heightAnchor.constraint(equalToConstant: 16)
        chevronHeight.priority = UILayoutPriority(rawValue: 998)
        NSLayoutConstraint.activate([
            imageView.widthAnchor.constraint(equalToConstant: 16),
            chevronHeight,
        ])
        return imageView
    }()
    let pastSelfComposeView = PastSelfComposeView(placeholder: NSLocalizedString("pastself.compose_placeholder", comment: ""))
    let pastSelfComposeHintLabel: UILabel = {
        let labelValue = UILabel()
        labelValue.translatesAutoresizingMaskIntoConstraints = false
        labelValue.font = BearyDynamicType.captionFont()
        labelValue.adjustsFontForContentSizeCategory = true
        labelValue.textColor = BearyColors.gray
        labelValue.numberOfLines = 0
        return labelValue
    }()
    lazy var pastSelfComposeSubmitButton: UIButton = {
        let buttonValue = BearyButton.make(style: .primaryPill(.ink), title: NSLocalizedString("local_notifications.past_self.title", comment: ""))
        buttonValue.translatesAutoresizingMaskIntoConstraints = false
        buttonValue.addTarget(self, action: #selector(pastSelfComposeSubmitTapped), for: .touchUpInside)
        buttonValue.bearyAddPressFeedback()
        return buttonValue
    }()
    lazy var pastSelfComposeCancelButton: UIButton = {
        let buttonValue = BearyButton.make(style: .secondaryOutline(.regular), title: NSLocalizedString("common.cancel", comment: ""))
        buttonValue.translatesAutoresizingMaskIntoConstraints = false
        buttonValue.addTarget(self, action: #selector(pastSelfComposeCancelTapped), for: .touchUpInside)
        buttonValue.bearyAddPressFeedback()
        return buttonValue
    }()
    let pastSelfComposeButtonsRow: UIStackView = {
        let stackValue = UIStackView()
        stackValue.translatesAutoresizingMaskIntoConstraints = false
        stackValue.axis = .horizontal
        stackValue.spacing = 10
        return stackValue
    }()
    let pastSelfComposeSection: UIStackView = {
        let stackValue = UIStackView()
        stackValue.translatesAutoresizingMaskIntoConstraints = false
        stackValue.axis = .vertical
        stackValue.spacing = BearySpace.sm
        stackValue.isHidden = true
        return stackValue
    }()
    let pastSelfWaitingStatusLabel: UILabel = {
        let labelValue = UILabel()
        labelValue.translatesAutoresizingMaskIntoConstraints = false
        labelValue.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 14, weight: .bold)) // beary-lint: allow
        labelValue.adjustsFontForContentSizeCategory = true
        // 审计-个人页设置：橙色正文改深橙文字 token（同 pastSelfEntryButton，token 值不动）。
        labelValue.textColor = BearyColors.ink
        // r25-48：未同步后缀（“仅保存在本机，等待同步”）较长，允许多行换行。
        labelValue.numberOfLines = 0
        return labelValue
    }()
    /// r21-A13：已留话状态行的官方对勾图标（icon_check 15pt，ink tint，
    /// 与编辑器草稿“已保存”状态组同口径）；文案只留文字，不再拼“✓”。
    /// 资产缺失时图标隐藏，状态行只剩文案，不留空位。
    let pastSelfWaitingStatusIconView: UIImageView = {
        let check = BearyIconImages.image(named: "icon_check", pointSize: 15)
        return BearyIconImageView.make(
            image: check, tintColor: BearyColors.ink, isHidden: check == nil)
    }()
    let pastSelfWaitingStatusRow: UIStackView = {
        let stackValue = UIStackView()
        stackValue.translatesAutoresizingMaskIntoConstraints = false
        stackValue.axis = .horizontal
        stackValue.spacing = BearySpace.iconTextGap
        stackValue.alignment = .center
        return stackValue
    }()
    /// 等待态同步说明（仅本设备行）：「仅保存在本设备，等待同步」；
    /// 已同步行不显示（原句即已同步态）。失败时改由重试钮接替本行。
    let pastSelfSyncPendingLabel: UILabel = {
        let labelValue = UILabel()
        labelValue.translatesAutoresizingMaskIntoConstraints = false
        labelValue.font = BearyDynamicType.secondaryFont()
        labelValue.adjustsFontForContentSizeCategory = true
        labelValue.textColor = BearyColors.gray
        labelValue.numberOfLines = 0
        labelValue.isHidden = true
        return labelValue
    }()
    /// 等待态同步失败重试（仅网络/5xx 创建失败过的行）：点按即重发创建，
    /// 在途守卫防重复提交。BearyHit44Button 保证 44pt 命中，不另占行高。
    lazy var pastSelfSyncRetryButton: BearyHit44Button = {
        let buttonValue = BearyHit44Button(type: .system)
        buttonValue.translatesAutoresizingMaskIntoConstraints = false
        buttonValue.setTitle(NSLocalizedString("profile.past_self_sync_failed", comment: ""), for: .normal)
        buttonValue.setTitleColor(BearyColors.ink, for: .normal)
        buttonValue.titleLabel?.font = BearyDynamicType.smallActionFont()
        buttonValue.titleLabel?.adjustsFontForContentSizeCategory = true
        buttonValue.contentHorizontalAlignment = .left
        buttonValue.isHidden = true
        buttonValue.addTarget(self, action: #selector(pastSelfSyncRetryTapped), for: .touchUpInside)
        buttonValue.bearyAddPressFeedback()
        return buttonValue
    }()
    let pastSelfWaitingBodyLabel: UILabel = {
        let labelValue = UILabel()
        labelValue.translatesAutoresizingMaskIntoConstraints = false
        labelValue.font = BearyDynamicType.buttonRegularFont()
        labelValue.adjustsFontForContentSizeCategory = true
        labelValue.textColor = BearyColors.ink
        labelValue.numberOfLines = 0
        return labelValue
    }()
    lazy var pastSelfRevokeButton: UIButton = {
        let buttonValue = BearyButton.make(style: .secondaryOutline(.regular), title: NSLocalizedString("pastself.withdraw_button", comment: ""))
        buttonValue.translatesAutoresizingMaskIntoConstraints = false
        buttonValue.addTarget(self, action: #selector(pastSelfRevokeTapped), for: .touchUpInside)
        buttonValue.bearyAddPressFeedback()
        return buttonValue
    }()
    let pastSelfWaitingSection: UIStackView = {
        let stackValue = UIStackView()
        stackValue.translatesAutoresizingMaskIntoConstraints = false
        stackValue.axis = .vertical
        stackValue.spacing = BearySpace.sm
        stackValue.isHidden = true
        return stackValue
    }()
    let pastSelfDueNoteLabel: UILabel = {
        let labelValue = UILabel()
        labelValue.translatesAutoresizingMaskIntoConstraints = false
        labelValue.font = BearyDynamicType.secondaryFont()
        labelValue.adjustsFontForContentSizeCategory = true
        labelValue.textColor = BearyColors.gray
        labelValue.numberOfLines = 0
        labelValue.isHidden = true
        return labelValue
    }()
    /// 那年今日卡内是否正展开留话输入（切账号 / 换目标时复位，防草稿串到新目标）。
    var pastSelfComposingThisDay = false
    var pastSelfThisDayDraft = ""
    var pastSelfThisDayDeliverOn = ""
    /// 送达卡内正在「再回一句」的链 id（nil = 无展开）；草稿按链 id 存，防多串互串。
    var pastSelfReplyingChainId: String?
    var pastSelfReplyDrafts: [String: String] = [:]
    /// 09：送达卡回复输入框按 chainId 缓存——服务端回包重建各节时复用
    /// 同一个框，不再新建（新建会丢焦点与选区；正文由 pastSelfReplyDrafts 保住）。
    /// 只留仍有节的串，renderPastSelfDelivery 末尾过滤。
    var pastSelfReplyComposeViews: [String: PastSelfComposeView] = [:]
    /// 创建在途守卫（按本地 id）：同步扫描与手动提交共用同一条创建任务——
    /// 现行两者调同一函数、无守卫，每调一次即发一次 POST，同一行会重复
    /// 创建；在途时后调者直接返回，等回包。
    var pastSelfCreateInFlight: Set<String> = []
    /// 创建失败过的本地 id（仅网络/5xx，见 pastSelfCreateErrorIsRetryable）：
    /// 等待态行给「同步失败，点按重试」；业务码拒绝不进本集（不重试，
    /// 行仍只显「仅保存在本设备，等待同步」）。只记内存——重启后个人页
    /// 加载即重跑同步，失败会重新记入。
    var pastSelfCreateFailedLocalIds: Set<String> = []
    /// 待撤回确认的 id：创建未回包时点的撤回记本地 id（服务端从未签发该
    /// id，不能拿本地 ps_… id 发撤回；创建回包一到即按服务端 id 补发，
    /// 见 pastSelfPushCreate 成功分支）；服务端已知行点的撤回记服务端
    /// id，撤回确认回包到了才提示「已撤回」（见 pastSelfPushRevoke）。
    var pastSelfPendingRevokeLocalIds: Set<String> = []
    /// 已送达留话 id（已在送达卡里出现过）：回前台 / 时间显著变化时复核
    /// 日期，只有此前没出现过的刚到期 id 才滑入；旧行不再重复动画。
    var pastSelfKnownDeliveredIds: Set<String> = []
    /// 送达卡当前栈内各节的链 id（与 pastSelfDeliveryStack 子视图一一对应，
    /// 供刚到期单节定点插入 / 原位替换时算位置；切目标时与展开态一起复位）。
    var pastSelfDeliveredChainIds: [String] = []
    /// 送达卡去年原篇栏的内联 GIF 覆盖层：[gif:] 在 UILabel 里只剩首帧，
    /// 动画靠它逐帧换附件播；右栏今年留话没有图片 key，不配。按 chainId
    /// 各配一个：一个覆盖层一次只能绑一个 label，多条链并存时单例后绑
    /// 的会把先绑的视图帧算错。
    var pastSelfOriginGIFOverlays: [String: BearyInlineGIFOverlay] = [:]

    /// 随机漫步卡：点卡片进详情；「换一篇」只换卡片不跳转（文字按钮——
    /// 洗牌图标官方包缺失，见本批缺图标清单，不用 icon_refresh 顶替）。
    let randomCard = BearyProfilePersonalModulesCard(title: NSLocalizedString("profile.random_walk_title", comment: ""))
    let randomMetaLabel = BearyProfilePersonalModulesCard.metaLabel()
    let randomTitleLabel = BearyProfilePersonalModulesCard.entryTitleLabel()
    let randomBodyLabel = BearyProfilePersonalModulesCard.bodyLabel()
    /// 记忆回访右侧 72×72 缩略图（2026-12-14 加；无图整块隐藏不占位）。
    let randomThumbView: UIImageView = {
        let imageView = UIImageView()
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.backgroundColor = BearyColors.surface2
        imageView.layer.cornerRadius = BearyCorners.single
        imageView.isHidden = true
        imageView.isAccessibilityElement = false
        return imageView
    }()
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
        let buttonValue = UIButton(type: .system)
        buttonValue.translatesAutoresizingMaskIntoConstraints = false
        buttonValue.setTitle(NSLocalizedString("profile.random_walk_another", comment: ""), for: .normal)
        buttonValue.setTitleColor(BearyColors.ink, for: .normal)
        buttonValue.titleLabel?.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 14, weight: .bold)) // beary-lint: allow
        buttonValue.titleLabel?.adjustsFontForContentSizeCategory = true
        buttonValue.setImage(BearyIconImages.image(named: "icon_shuffle", pointSize: 14), for: .normal)
        buttonValue.tintColor = BearyColors.ink
        buttonValue.titleEdgeInsets = UIEdgeInsets(top: 0, left: BearySpace.iconTextGap, bottom: 0, right: 0)
        // 展示审计 G2-08：次要操作改幽灵钮（透明底＋墨字＋细描边），
        // 不再用实心墨底抢随机日记本身的视觉重心。
        buttonValue.backgroundColor = .clear
        buttonValue.layer.borderWidth = 1
        buttonValue.layer.bearyDynamicBorderColor = BearyColors.line
        buttonValue.layer.cornerRadius = BearyCorners.single
        buttonValue.clipsToBounds = true
        buttonValue.addTarget(self, action: #selector(randomShuffleTapped), for: .touchUpInside)
        buttonValue.bearyAddPressFeedback()
        return buttonValue
    }()

    /// 年度回顾入口卡：只本人可见；平时只显示今年已写篇数与连续天数，
    /// 点进年报最小版（BearyYearReviewViewController）。
    let yearCard = BearyProfilePersonalModulesCard(title: NSLocalizedString("profile.year_review.title", comment: ""))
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
        labelValue.textColor = BearyColors.ink
        return labelValue
    }()
    lazy var yearOpenButton: UIButton = {
        let buttonValue = UIButton(type: .system)
        buttonValue.translatesAutoresizingMaskIntoConstraints = false
        buttonValue.setTitle(NSLocalizedString("profile.year_review.view_button", comment: ""), for: .normal)
        buttonValue.setTitleColor(BearyColors.ink, for: .normal)
        buttonValue.titleLabel?.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 14, weight: .bold)) // beary-lint: allow
        buttonValue.titleLabel?.adjustsFontForContentSizeCategory = true
        buttonValue.setImage(BearyIconImages.image(named: "icon_chevron_right", pointSize: 14), for: .normal)
        buttonValue.tintColor = BearyColors.ink
        buttonValue.titleEdgeInsets = UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 6)
        buttonValue.contentHorizontalAlignment = .leading
        buttonValue.addTarget(self, action: #selector(yearReviewTapped), for: .touchUpInside)
        buttonValue.bearyAddPressFeedback()
        return buttonValue
    }()


    /// 批 E 日记地图入口行（挪位后）：不再进 header，改由 refreshFooter 放进
    /// tableFooterView、排在批 C 照片区下方（与 tab 切换无关，不是 tab 内容行；
    /// tab 按钮/下划线/边线一律不动，header 底锚在 tab 区挪位后改为模块容器底）。
    /// 行内子视图与内部约束在 refreshFooter 里首次落位时一次接好（见
    /// mapEntryInternalConstraintsActivated），行本身逐次重设 frame 换进新脚部容器。
    /// 图标一律官方包：icon_location + icon_chevron_right（铁律，不用 SF Symbol、不自绘）。
    let mapEntryRow: UIView = {
        let viewValue = UIView()
        viewValue.translatesAutoresizingMaskIntoConstraints = false
        viewValue.backgroundColor = BearyColors.surface1
        viewValue.layer.cornerRadius = BearyCorners.single
        viewValue.layer.borderWidth = 0
        viewValue.clipsToBounds = true
        return viewValue
    }()

    let mapEntryIconView: UIImageView = BearyIconImageView.make(
        image: BearyLocationIcon.image(pointSize: 20),
        tintColor: BearyColors.ink)

    let mapEntryLabel: UILabel = {
        let lb = UILabel()
        lb.translatesAutoresizingMaskIntoConstraints = false
        lb.font = BearyDynamicType.secondaryFont()
        lb.adjustsFontForContentSizeCategory = true
        lb.textColor = BearyColors.ink
        lb.text = NSLocalizedString("map.title", comment: "")
        return lb
    }()

    let mapEntryChevronView: UIImageView =
        BearyIconImageView.make(image: BearyIconImages.image(named: "icon_chevron_right", pointSize: 16))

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
    var modulesFooterTopConstraint: NSLayoutConstraint?
    var modulesFooterLeadingConstraint: NSLayoutConstraint?
    var modulesFooterWidthConstraint: NSLayoutConstraint?
    var modulesFooterHeightConstraint: NSLayoutConstraint?


    // MARK: - 生命周期

    deinit {
        // r17-C7：补注销跨日通知（与 viewDidLoad 注册配对）。
        NotificationCenter.default.removeObserver(self, name: UIApplication.willEnterForegroundNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: UIApplication.significantTimeChangeNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: .bearyUserDidChange, object: nil)
        NotificationCenter.default.removeObserver(self, name: BearyImageLayout.didChangeNotification, object: nil)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyColors.bg
        view.bearyInstallTapToDismissKeyboard()
        buildModulesPage()
        // 给明年的自己：回前台或系统时间显著变化（跨日 / 改时间）时复核送达日，
        // 刚到期的那句滑入「已送达」（见 pastSelfRecheckDue，不走全量重建）。
        NotificationCenter.default.addObserver(self, selector: #selector(pastSelfRecheckDue(_:)), name: UIApplication.willEnterForegroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(pastSelfRecheckDue(_:)), name: UIApplication.significantTimeChangeNotification, object: nil)
        // r17-C7：跨 0 点停留本页时「那年今天」按北京时间换日——系统跨日
        // 通知与回前台时都复核一次（见 checkBeijingDayRollover）。
        NotificationCenter.default.addObserver(self, selector: #selector(handleBeijingDayRollover), name: UIApplication.significantTimeChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleBeijingDayRollover), name: UIApplication.willEnterForegroundNotification, object: nil)
        // R23-#2：账号切换时清旧页面模型、在途快照失效（见 handleProfileUserChanged）。
        NotificationCenter.default.addObserver(self, selector: #selector(handleProfileUserChanged), name: .bearyUserDidChange, object: nil)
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
        // 批 E 挪位：入口行已落位、但宽度与当前列宽失配时（旋转 / iPad 分栏）
        // 重建模块层；尚未落位时不动（等数据既有 refreshFooter 落位，
        // 避免布局早期抢跑出空态模块层）。
        do {
            let footerWidth = headerWidthValue > 0 ? headerWidthValue : moduleScrollView.bounds.width
            if footerWidth > 0, mapEntryRow.superview != nil,
               abs(mapEntryRow.frame.width - max(footerWidth - 40, 0)) > 0.5 {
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
        refreshPastSelfOriginGIFs()
        // 那年今日/随机一篇卡片 GIF 跟帧刷新（卡宽落位后算附件矩形）。
        thisDayTitleGIFOverlay.update()
        thisDayBodyGIFOverlay.update()
        randomTitleGIFOverlay.update()
        randomBodyGIFOverlay.update()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // r17-C7：回到本页时复核北京时间日期——跨 0 点后「那年今天」换日。
        checkBeijingDayRollover()
        playModulesEntranceIfNeeded()
        if !modulesEmptyStateView.isTargetHidden {
            modulesEmptyStateView.replayMoodAnimationIfNeeded()
        }
        chromeScrollTracker.reset()
        SceneDelegate.chrome?.setChromeHidden(false, animated: false)
    }

    /// 列宽：modal 态且仅 iPad 宽 ≥821 时内容列 600 居中（D-1）；容器页态 view 本身
    /// 已被容器锁 600（宽 <821），不加第二层收窄。
    var isDesktopColumn: Bool {
        BearyDesktop.isWide(view.bounds.width)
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
            updatePastSelfSideRowsLayout()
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
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.backgroundColor = BearyColors.bg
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
        let mapRemoval: BearyDiaryMapViewController.MapDeleteRemoval?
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
